import contextlib
import hashlib
import os
import re
from collections.abc import Callable
from concurrent.futures import Future, wait
from dataclasses import dataclass, field
from io import BytesIO
from pathlib import Path, PurePath
from threading import Lock

import imagehash
from PIL import Image, UnidentifiedImageError

from app.core.disk_full import is_disk_full
from app.core.durable_fs import fsync_dir, fsync_file
from app.core.invariant import not_none
from app.core.log_text import escape_unprintable
from app.core.operator_log import operator_logger
from app.database import ANY_OWNER, DatabaseConstraintError, DatabaseError, DatabaseRefused
from app.database.database import Database
from app.models.track import Track
from app.services.cover_art_thumbnails import (
    THUMBNAIL_SIZES,
    remove_with_thumbnails,
    thumbnail_bytes,
    thumbnail_path,
)
from app.services.ffmpeg_runner import FfmpegProcessRegistry, ToolOptions
from app.services.metadata import (
    COVER_ART_MAX_PIXELS,
    CoverArtTooLarge,
    extract_cover_art_bytes,
    tool_options,
)
from app.services.waiting_work import RoomNeeded, WaitingWork
from app.services.work_pool import Slot, WorkPool, WorkSource, acquire_for, submit_for

_FORMAT_TO_EXT = {
    "JPEG": ".jpg",
    "PNG": ".png",
    "WEBP": ".webp",
    "GIF": ".gif",
    "BMP": ".bmp",
    "TIFF": ".tiff",
}


@dataclass(frozen=True)
class CoverArtContext:
    cover_art_dir: Path
    database: Database
    # Names a track in operator lines by its path inside this folder.
    music_library_dir: Path | None = None


@dataclass(frozen=True)
class CoverArtAddResult:
    cover_art_id: int
    was_created: bool


# The one key the backfill waits under: one entry for the whole pass, not one
# per track (the pass run again works on the tracks owed when it was registered).
BACKFILL_WAIT_KEY = ("cover_art", "backfill")
_OWNER = "the owner of a stored track"

_NOT_STORED_LINE = (
    "Cover art for %d %s could not be stored (no room on the disk, "
    "or the database refused the write); %s"
)
_AGAIN_WHEN_ROOM = "it is tried again by itself when there is room."
_AGAIN = "it is tried again by itself."
_FAILED_UNEXPECTEDLY_LINE = (
    "Cover art for %d %s failed unexpectedly (%s); it is tried again at the next start."
)
# A live pass that failed outside one track's work: some of the tracks it was
# owed may have got their art before, so it gives no count.
_PASS_FAILED_LINE = (
    # Reason: A log line about a cover art pass; the word pass is not a password.
    "A pass of cover art for the tracks that were owed failed unexpectedly (%s); "  # noqa: S105
    "those still without art are read again at the next start."
)
# The start-up pass's own: the next start may meet the same error, so it
# promises a read, not a success.
_FAILED_AT_START_UP_LINE = "Cover art for %d %s failed unexpectedly (%s); %s"
_READ_AGAIN_AT_START = {
    True: "it has no cover art and is read again at the next start.",
    False: "they have no cover art and are read again at the next start.",
}


@dataclass
class _Owed:
    """What a pass could not store: the tracks, and the largest image whose
    write found no room (None: every failed write was refused by the database)."""

    uuids: set[str] = field(default_factory=set)
    largest_without_room: int | None = None

    @property
    def count(self) -> int:
        return len(self.uuids)


class CoverArtTooManyPixels(ValueError):
    """A picture with more pixels than cover art may have."""


class _Stopped(Exception):
    """The stop was set before a track's write: the live pass ends, quietly."""


def _never() -> bool:
    return False


@dataclass(frozen=True)
class _Waiting:
    work: WaitingWork
    pool: WorkPool
    should_stop: Callable[[], bool]
    floor: int
    registry: FfmpegProcessRegistry | None = None


class _RunningPass:
    """The live pass as the teardown sees a listed worker: it is joined, and
    the instance lock is kept while it runs. The import stop flag, set before
    any worker is asked to stop, is what stops it."""

    def __init__(self, manager: "CoverArtManager") -> None:
        self._manager = manager

    @property
    def done(self) -> Future | None:
        return self._manager._running_pass

    def request_stop(self) -> None:
        pass

    def join(self, timeout: float | None = None) -> bool:
        future = self._manager._running_pass
        if future is not None:
            wait([future], timeout=timeout)
        return not self.is_alive()

    def is_alive(self) -> bool:
        future = self._manager._running_pass
        return future is not None and not future.done()


_PARTIAL_SUFFIX = ".partial"
# Only the writer's own temporary: a dot, the image's 64-character name, its extension.
_OWN_TEMPORARY = re.compile(
    r"^\.[0-9a-f]{64}("
    + "|".join(re.escape(e) for e in _FORMAT_TO_EXT.values())
    + r"|_[0-9]+\.jpg)"
    + re.escape(_PARTIAL_SUFFIX)
    + "$"
)


def _temporary_name(path: Path) -> Path:
    """Where an image is written before it is renamed to its own name."""
    return path.with_name(f".{path.name}{_PARTIAL_SUFFIX}")


def _is_whole(path: Path, image_bytes: bytes) -> bool:
    """The file at ``path`` holds as many bytes as the image: not a partial one."""
    try:
        return path.stat().st_size == len(image_bytes)
    except FileNotFoundError:
        return False


def _write_whole(path: Path, image_bytes: bytes, *, unless_made_meanwhile: bool = False) -> bool:
    """Write the image under a temporary name beside ``path``, sync it, then
    rename it onto ``path``: a kill leaves at most the temporary file, never a
    partial image under ``path``. A temporary file a killed run left is removed
    first, never taken for the image. With ``unless_made_meanwhile`` a file
    another writer put at ``path`` meanwhile is kept and False is answered."""
    temporary = _temporary_name(path)
    temporary.unlink(missing_ok=True)
    try:
        with temporary.open("xb") as f:
            f.write(image_bytes)
        fsync_file(temporary)
        if unless_made_meanwhile and path.exists():
            return False
        os.replace(temporary, path)
    finally:
        temporary.unlink(missing_ok=True)
    fsync_dir(path.parent)
    return True


def _no_room_or_refused(error: Exception) -> bool:
    """A write that found no room on the disk, or one the database refused
    (full, busy): neither the file's nor its picture's fault."""
    return isinstance(error, DatabaseRefused) or is_disk_full(error)


class CoverArtManager:
    def __init__(self, ctx: CoverArtContext) -> None:
        self.ctx = ctx
        self.ctx.cover_art_dir.mkdir(parents=True, exist_ok=True)
        # A temporary file a killed run left is never an image: removed.
        for left in self.ctx.cover_art_dir.glob(f".*{_PARTIAL_SUFFIX}"):
            if not _OWN_TEMPORARY.match(left.name):
                continue
            with contextlib.suppress(OSError):
                left.unlink(
                    missing_ok=True
                )  # Never read as an image; the next write of its name removes it.
        self._lock = Lock()
        # The list of waiting work and the pool, once given; what a pass before
        # them left owed.
        self._waiting: _Waiting | None = None
        self._owed: _Owed | None = None
        # The tracks owed when the backfill began to wait: all a live pass works on.
        self._owed_ids: frozenset[str] = frozenset()
        # The pass last handed to the pool (None before the first).
        self._running_pass: Future | None = None

    def add_album_art(self, image_bytes: bytes, *, owner_id: int) -> int:
        return self.add_album_art_with_status(image_bytes, owner_id=owner_id).cover_art_id

    def add_album_art_with_status(self, image_bytes: bytes, *, owner_id: int) -> CoverArtAddResult:
        """If an identical image already exists (any owner's), its row is
        reused (``was_created`` False) instead of creating a duplicate; an
        image that only looks alike is stored as its own.

        Raises ValueError if image_bytes is not a valid image.
        """
        try:
            img = Image.open(BytesIO(image_bytes), formats=tuple(_FORMAT_TO_EXT))
            if img.size[0] * img.size[1] > COVER_ART_MAX_PIXELS:
                raise CoverArtTooManyPixels(
                    "Invalid image bytes: the picture has more pixels than cover art may have"
                )
            img.load()
        except (UnidentifiedImageError, OSError, SyntaxError, Image.DecompressionBombError) as e:
            raise ValueError(f"Invalid image bytes: {e}") from e

        # A JPEG with a multi-picture header opens as "MPO"; its first frame is a plain JPEG.
        image_format = "JPEG" if img.format == "MPO" else img.format
        if image_format not in _FORMAT_TO_EXT:
            raise ValueError(
                "Invalid image bytes: the picture's format is not one kept as cover art"
            )
        ext = _FORMAT_TO_EXT[image_format]

        sha256 = hashlib.sha256(image_bytes).hexdigest()
        phash = imagehash.phash(img)
        phash_str = str(phash)
        phash_prefix = phash_str[:2]

        with self._lock:
            existing = self.ctx.database.get_cover_art_by_sha256(sha256)
            if existing is not None:
                self._restore_missing_file(existing.file_path, image_bytes)
                return CoverArtAddResult(cover_art_id=existing.id, was_created=False)

            file_path = self.ctx.cover_art_dir / f"{sha256}{ext}"
            created_file = False
            try:
                if not _is_whole(file_path, image_bytes):
                    # A file here that is not whole (a killed run's) is replaced.
                    # It is ours from here on: a failure below removes it.
                    created_file = True
                    _write_whole(file_path, image_bytes)

                try:
                    cover_art_id = self.ctx.database.insert_cover_art(
                        sha256=sha256,
                        phash=phash_str,
                        phash_prefix=phash_prefix,
                        file_path=str(file_path),
                    )
                    return CoverArtAddResult(
                        cover_art_id=cover_art_id,
                        was_created=True,
                    )
                except DatabaseConstraintError:
                    # Another worker won the race to persist this image.
                    existing = self.ctx.database.get_cover_art_by_sha256(sha256)
                    if existing is not None:
                        return CoverArtAddResult(
                            cover_art_id=existing.id,
                            was_created=False,
                        )

                    raise
            except Exception:
                # A failed read is not "no row": the file is kept and the first error leaves.
                with contextlib.suppress(Exception):
                    if created_file and self.ctx.database.get_cover_art_by_sha256(sha256) is None:
                        file_path.unlink(missing_ok=True)
                raise

    @staticmethod
    def _restore_missing_file(file_path: Path, image_bytes: bytes) -> None:
        """A row found by the hash of these very bytes is reused only with its
        file: when the file is gone, or not whole (a killed run's), these
        bytes are written to the row's own path again, whole."""
        if file_path.exists():
            if not _is_whole(file_path, image_bytes):
                _write_whole(file_path, image_bytes)
            return
        file_path.parent.mkdir(parents=True, exist_ok=True)
        _write_whole(file_path, image_bytes, unless_made_meanwhile=True)

    def get_album_art(self, cover_art_id: int) -> Path | None:
        """Return the file path for a cover art ID, or None if not found."""
        row = self.ctx.database.get_cover_art_by_id(cover_art_id)
        if row is None:
            return None
        return row.file_path

    def get_thumbnail(self, cover_art_id: int, size: int) -> Path | None:
        """The thumbnail of this cover art, produced at ``thumbnail_path`` on the
        first request and served from there afterwards. It keeps the picture's
        aspect ratio with its longer side ``size`` pixels, never enlarged, and is
        never there partly written. None when the row or its file is gone.
        Releasing the art removes its thumbnails with it.

        Raises ValueError for a size not in ``THUMBNAIL_SIZES``.
        """
        if size not in THUMBNAIL_SIZES:
            raise ValueError(f"thumbnail size {size} is not offered")
        original = self.get_album_art(cover_art_id)
        if original is None or not original.is_file():
            return None
        target = thumbnail_path(original, size)
        with self._lock:
            if not original.is_file():
                return None
            if not target.is_file():
                _write_whole(target, thumbnail_bytes(original, size))
        return target

    def release_if_unreferenced(self, cover_art_id: int, *, keep_journaled: bool = False) -> bool:
        """Remove the row and file only when no track references them. The file
        is removed inside the row's delete transaction, before the commit: a
        failed removal raises and keeps the row, so a later call can finish.
        With ``keep_journaled`` (the backfill's own release) they are kept too
        while any upload commit journal names the art, checked in the same
        transaction."""
        with self._lock:
            row = self.ctx.database.get_cover_art_by_id(cover_art_id)
            if row is None:
                return False
            return self.ctx.database.delete_cover_art(
                cover_art_id,
                owner_id=ANY_OWNER,
                remove_file=lambda: remove_with_thumbnails(row.file_path),
                keep_if_journaled="any" if keep_journaled else None,
            )

    def release_for_commit(self, cover_art_id: int, *, owner_id: int, operation_uuid: str) -> bool:
        """Like ``release_if_unreferenced``, and refused too while any upload
        commit journal other than this commit's own ``(owner_id,
        operation_uuid)`` names the art. Both checks are made inside the
        delete's transaction, so a journal written after the caller looked
        still keeps the art. False when the row is already gone."""
        with self._lock:
            row = self.ctx.database.get_cover_art_by_id(cover_art_id)
            if row is None:
                return False
            return self.ctx.database.delete_cover_art(
                cover_art_id,
                owner_id=ANY_OWNER,
                remove_file=lambda: remove_with_thumbnails(row.file_path),
                keep_if_journaled=(owner_id, operation_uuid),
            )

    def backfill_cover_art(self) -> None:
        """Backfill cover_art_id for tracks that have album art but no cover_art_id:
        the start-up pass, over every such track."""
        try:
            tracks = self.ctx.database.get_tracks_missing_cover_art(owner_id=ANY_OWNER)
        # Reason: The start-up pass goes on with no tracks when the read fails for any reason.
        except Exception as e:  # noqa: BLE001
            operator_logger.error("Failed to get tracks missing cover art: %s", e)
            tracks = []
        deleting = self.ctx.database.get_deleting_user_ids()
        tracks = [t for t in tracks if t.owner_id not in deleting]
        if not tracks:
            self._settle(None)
            return

        total = len(tracks)
        operator_logger.info("Backfilling cover art for %d tracks...", total)

        owed = _Owed()
        failed: list[str] = []
        for i, track in enumerate(tracks, 1):
            self._backfill_guarded(i, total, track, owed, failed)

        if failed:
            operator_logger.warning(
                _FAILED_AT_START_UP_LINE,
                len(failed),
                "track" if len(failed) == 1 else "tracks",
                ", ".join(sorted(set(failed))),
                _READ_AGAIN_AT_START[len(failed) == 1],
            )
        self._settle(owed if owed.count else None)
        operator_logger.info("Cover art backfill complete.")

    def wait_when_owed(
        self,
        *,
        waiting_work: WaitingWork,
        pool: WorkPool,
        should_stop: Callable[[], bool],
        floor: int,
        registry: FfmpegProcessRegistry | None = None,
    ) -> _RunningPass:
        """From now on a pass that leaves art owed waits in ``waiting_work`` and
        is run again on ``pool`` when it is handed back, its extractions under
        ``registry`` (closing it kills a running one). Art a pass before this
        left owed waits now; that pass already wrote its line. Answers the
        pass run again, for the teardown to join."""
        self._waiting = _Waiting(waiting_work, pool, should_stop, floor, registry)
        owed, self._owed = self._owed, None
        if owed is not None:
            self._wait(owed, announced=True)
        return _RunningPass(self)

    def _backfill_guarded(
        self,
        i: int,
        total: int,
        track: Track,
        owed: _Owed,
        failed: list[str],
        should_stop: Callable[[], bool] = _never,
    ) -> None:
        """One track's work in either pass: an unexpected error is counted in
        ``failed`` and the pass goes on. A stop still ends the pass."""
        try:
            self._backfill_one(i, total, track, owed, should_stop)
        except _Stopped:
            raise
        # Reason: One track's unexpected error is counted and the pass goes on to the next.
        except Exception as e:  # noqa: BLE001
            # Not done in this pass, and not owed: read again at the next start.
            owed.uuids.discard(track.uuid_id)
            # The pass's first one carries its traceback; later ones a line each.
            operator_logger.warning(
                "  [%d/%d] Cover art of %s met an unexpected error",
                i,
                total,
                self._track_name(track),
                exc_info=not failed,
            )
            failed.append(type(e).__name__)

    def _track_name(self, track: Track) -> str:
        """A track as an operator line names it: its path inside its owner's
        library folder (the file name when that cannot be told) and its owner.
        Never raises: it is used while an error is being handled."""
        try:
            path = track.file_path
            shown = path.name
            root = self.ctx.music_library_dir
            if root is not None:
                try:
                    below = PurePath(path).relative_to(root)
                except ValueError:
                    below = PurePath(path.resolve()).relative_to(root.resolve())
                if len(below.parts) > 1:
                    shown = "/".join(below.parts[1:])
            return f'"{escape_unprintable(shown)}" of user {track.owner_id}'
        # Reason: A log line's track name falls back to the file name on any error.
        except Exception:  # noqa: BLE001
            return f'"{escape_unprintable(str(track.file_path.name))}" of user {track.owner_id}'

    def _mark_unusable(self, track: Track) -> str | None:
        """Mark the track's art unusable; the end of its line, None when there was
        nothing to mark (the track got art or is gone). A failed mark is logged and
        the track is read again at the next start."""
        try:
            marked = self.ctx.database.mark_cover_art_unusable(
                track.uuid_id, owner_id=not_none(track.owner_id, _OWNER)
            )
        except DatabaseError as e:
            operator_logger.error(
                "Failed to mark cover art unusable for track %s: %s", track.uuid_id, e
            )
            return "read again at the next start"
        return "not read again" if marked else None

    def _backfill_one(
        self,
        i: int,
        total: int,
        track: Track,
        owed: _Owed,
        should_stop: Callable[[], bool] = _never,
    ) -> None:
        art_bytes = self._extract(i, total, track, should_stop)
        if art_bytes is not None:
            self._store_and_assign(i, total, track, owed, should_stop, art_bytes)

    def _extract(
        self, i: int, total: int, track: Track, should_stop: Callable[[], bool]
    ) -> bytes | None:
        """The track's embedded picture; None when there is none to store now (the
        track's line written, an unusable picture marked)."""
        if not track.file_path.exists():
            operator_logger.warning(
                "  [%d/%d] Skipping %s (file not found)",
                i,
                total,
                self._track_name(track),
            )
            return None

        try:
            art_bytes = extract_cover_art_bytes(track.file_path)
        except CoverArtTooLarge as e:
            if should_stop():
                raise _Stopped from e
            ending = self._mark_unusable(track)
            if ending is not None:
                operator_logger.warning(
                    "  [%d/%d] Art of %s is too large; %s",
                    i,
                    total,
                    self._track_name(track),
                    ending,
                )
            return None
        if should_stop():
            # Before any write: the database may be closing.
            raise _Stopped
        if art_bytes == b"":
            ending = self._mark_unusable(track)
            if ending is not None:
                operator_logger.warning(
                    "  [%d/%d] No art extracted for %s; %s",
                    i,
                    total,
                    self._track_name(track),
                    ending,
                )
            return None
        if not art_bytes:
            # Nobody could look (a tool failure or time-out): unknown, not
            # absent, so the track is read again at the next backfill.
            operator_logger.warning(
                "  [%d/%d] No art extracted for %s",
                i,
                total,
                self._track_name(track),
            )
            return None
        return art_bytes

    def _store_and_assign(
        self,
        i: int,
        total: int,
        track: Track,
        owed: _Owed,
        should_stop: Callable[[], bool],
        art_bytes: bytes,
    ) -> None:
        owner = not_none(track.owner_id, _OWNER)
        try:
            result = self.add_album_art_with_status(art_bytes, owner_id=owner)
            cover_art_id = result.cover_art_id
            if should_stop():
                # Stored, not yet assigned, and the database may be closing: an image created
                # for this track is released, never left without its track.
                if result.was_created:
                    # Reason: kept as a try so that its broad catch stays visible to the lint.
                    try:  # noqa: SIM105
                        self.release_if_unreferenced(cover_art_id, keep_journaled=True)
                    # Reason: The pass is stopping; any release failure is left to the next start's
                    # adoption.
                    except Exception:  # noqa: BLE001, S110
                        pass  # Ending quietly: the next start adopts it by its hash.
                raise _Stopped
            try:
                updated = self.ctx.database.update_track_cover_art_id(
                    track.uuid_id, cover_art_id, owner_id=owner
                )
            except DatabaseRefused:
                # Refused (full, busy): not marked, read again by the next pass.
                owed.uuids.add(track.uuid_id)
                updated = None
            if updated:
                operator_logger.debug(
                    "  [%d/%d] Updated %s -> cover_art_id=%s",
                    i,
                    total,
                    self._track_name(track),
                    cover_art_id,
                )
            else:
                if updated is not None:
                    # Declined by the assignment's guard (the track got art
                    # meanwhile, or the image row is gone): no fault, not owed.
                    operator_logger.debug(
                        "  [%d/%d] cover_art_id=%s not assigned to %s",
                        i,
                        total,
                        cover_art_id,
                        self._track_name(track),
                    )
                if result.was_created:
                    # Art created for this track only: release it, not an orphan.
                    try:
                        self.release_if_unreferenced(cover_art_id, keep_journaled=True)
                    except (ValueError, OSError, DatabaseRefused) as e:
                        # Refused too (full, busy): the track is already
                        # counted once for the pass's line.
                        operator_logger.warning(
                            "  [%d/%d] Cover art stored for %s could not be removed after it was "
                            "not assigned (%s)",
                            i,
                            total,
                            self._track_name(track),
                            type(e).__name__,
                        )
        except ValueError as e:
            ending = self._mark_unusable(track)
            if ending is not None:
                if isinstance(e, CoverArtTooManyPixels):
                    operator_logger.warning(
                        "  [%d/%d] Art of %s is too large; %s",
                        i,
                        total,
                        self._track_name(track),
                        ending,
                    )
                else:
                    operator_logger.warning(
                        "  [%d/%d] Art of %s is not an image this server can read; %s",
                        i,
                        total,
                        self._track_name(track),
                        ending,
                    )
            operator_logger.debug(
                "  [%d/%d] Why the art of %s was not read as an image: %s",
                i,
                total,
                self._track_name(track),
                e,
            )
        except (OSError, DatabaseError) as e:
            if _no_room_or_refused(e):
                # Counted for the pass's one line; not marked.
                owed.uuids.add(track.uuid_id)
                if isinstance(e, OSError):
                    # The bytes were in hand: the room the next try needs.
                    owed.largest_without_room = max(owed.largest_without_room or 0, len(art_bytes))
                return
            operator_logger.warning(
                "  [%d/%d] Cover art of %s was not stored (%s); "
                "it is tried again at the next start",
                i,
                total,
                self._track_name(track),
                type(e).__name__,
            )

    def _settle(self, owed: _Owed | None) -> None:
        """The end of a pass: art still owed waits (one entry for the whole
        backfill, which keeps the owed tracks' ids), else the wait ends."""
        waiting = self._waiting
        self._owed_ids = frozenset(owed.uuids) if owed is not None else frozenset()
        if owed is None:
            self._owed = None
            if waiting is not None:
                waiting.work.forget(BACKFILL_WAIT_KEY)
            return
        if waiting is None:
            # No list yet (the start-up pass): the line now, the wait once it is given.
            operator_logger.warning("%s", self._not_stored_line(owed))
            self._owed = owed
            return
        self._wait(owed)

    def _wait(self, owed: _Owed, *, announced: bool = False) -> None:
        waiting = not_none(self._waiting, "the list of waiting work")
        room = None
        if owed.largest_without_room is not None:
            room = RoomNeeded(self.ctx.cover_art_dir, owed.largest_without_room, waiting.floor)
        # The list writes the line once per reason: none at each look, none
        # when the same reason holds after a pass run again.
        waiting.work.wait(
            BACKFILL_WAIT_KEY,
            None,
            () if announced else self._not_stored_line(owed),
            self._hand_back,
            room=room,
            own="room" if room is not None else "refused",
        )

    @staticmethod
    def _not_stored_line(owed: _Owed) -> str:
        again = _AGAIN_WHEN_ROOM if owed.largest_without_room is not None else _AGAIN
        return _NOT_STORED_LINE % (owed.count, "track" if owed.count == 1 else "tracks", again)

    def _hand_back(self) -> None:
        waiting = not_none(self._waiting, "the list of waiting work")
        # The pool may start the job before its submit returns: the pass counts as
        # running for the teardown from here, and ends when the job has ended.
        running = self._running_pass = Future()
        try:
            future = submit_for(waiting.pool, WorkSource.COVER_ART, self._pass_on_pool)
        except BaseException:
            running.set_result(None)
            raise

        def refused(job: Future[None]) -> None:
            # A pool that refused the job (closed) cancels it, and one whose thread could
            # not start fails it: the art waits on, as it was. Cancelled is asked first,
            # because a cancelled job's exception() raises.
            try:
                if job.cancelled() or job.exception() is not None:
                    waiting.work.again(BACKFILL_WAIT_KEY, None)
            finally:
                running.set_result(None)

        future.add_done_callback(refused)

    def _pass_on_pool(self, slot: Slot) -> None:
        """The backfill run again while the server runs, on the tracks owed when
        it began to wait: a cover-art slot around each track's work, the stop
        checked before each track and before its write."""
        # The job's own slot only starts the pass; each track's work takes one of its own.
        slot.release()
        waiting = not_none(self._waiting, "the list of waiting work")
        should_stop = waiting.should_stop
        owed_ids = self._owed_ids
        try:
            self._live_pass(waiting, should_stop, owed_ids)
        except Exception as e:
            if should_stop():
                # The pass could not run to its end: the backfill waits on, as it was.
                waiting.work.again(BACKFILL_WAIT_KEY, None)
                raise
            # A fault outside one track's work would meet the pass again at
            # each hand-back: the wait ends, the tracks are read at the next start.
            waiting.work.forget(BACKFILL_WAIT_KEY)
            operator_logger.warning(_PASS_FAILED_LINE, type(e).__name__)

    def _live_pass(
        self, waiting: _Waiting, should_stop: Callable[[], bool], owed_ids: frozenset[str]
    ) -> None:
        try:
            tracks = self.ctx.database.get_tracks_missing_cover_art(owner_id=ANY_OWNER)
            deleting = self.ctx.database.get_deleting_user_ids()
        except DatabaseRefused:
            # A failed read is not "nothing owed": the art waits on, refused by the database.
            if not should_stop():
                self._wait(_Owed(uuids=set(owed_ids)))
            return
        # A track gone or given art meanwhile is not in the read: skipped quietly.
        tracks = [t for t in tracks if t.uuid_id in owed_ids and t.owner_id not in deleting]
        if not tracks:
            self._settle(None)
            return

        total = len(tracks)
        # At debug: a pass run again is not a new event for the operator.
        operator_logger.debug("Backfilling cover art for %d tracks...", total)
        owed = _Owed()
        failed: list[str] = []
        for i, track in enumerate(tracks, 1):
            if should_stop():
                return
            held = acquire_for(waiting.pool, WorkSource.COVER_ART, should_stop=should_stop)
            if held is None:
                return
            with held, tool_options(ToolOptions(held=held, registry=waiting.registry)):
                try:
                    self._backfill_guarded(i, total, track, owed, failed, should_stop)
                except _Stopped:
                    return
        if should_stop():
            return
        if failed:
            operator_logger.warning(
                _FAILED_UNEXPECTEDLY_LINE,
                len(failed),
                "track" if len(failed) == 1 else "tracks",
                ", ".join(sorted(set(failed))),
            )
        self._settle(owed if owed.count else None)
        operator_logger.debug("Cover art backfill complete.")
