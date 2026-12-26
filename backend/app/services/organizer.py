import contextlib
import logging
import os
import stat
import threading
import unicodedata
from collections.abc import Callable, Iterator
from dataclasses import dataclass
from enum import Enum
from pathlib import Path
from typing import Any, Literal

from app.core.durable_fs import fsync_file
from app.core.internal_dirs import is_internal_path
from app.core.invariant import not_none
from app.core.log_text import escape_unprintable
from app.core.operator_log import operator_logger
from app.database import DatabaseError
from app.database.core import CoverArtGone, TrackPathTaken, _fold_path, effective_artist
from app.models.track import Track
from app.models.track_meta_data import TrackMetaData
from app.services.audio_identity import AudioIdentity, ExactAudioHash, ExactUnavailable, exact_match
from app.services.cover_art_manager import CoverArtAddResult, CoverArtTooManyPixels
from app.services.ffmpeg_runner import FfmpegProcessRegistry, ToolOptions

# The file helpers live in file_ops.py and are also importable from here
# (``organizer.move_file`` ...), together with the folder locks.
from app.services.file_ops import (  # noqa: F401
    FALLBACK_ERRNOS,
    HardLinkError,
    LinkUnknown,
    OpenedSource,
    _directory_locks,
    directory_lock_key,
    flush_move,
    is_own_hard_link,
    left_its_path,
    move_back,
    move_file,
    opened_source,
    place_no_replace,
    prune_empty_dirs,
    rollback_move,
    same_bytes,
    same_file,
    temp_name_for,
)
from app.services.folder_tracks import family_number, numbered_name, stored_hash
from app.services.identity_reasons import is_content_failure
from app.services.import_outcome import (
    FileSignature,
    ImportOutcome,
    file_identity,
    file_signature,
    importing_archive_members,
    tell_operator,
)
from app.services.lost_tracks import LossUnknown, LostTrack, LostTracks
from app.services.metadata import (
    CoverArtTooLarge,
    ProbeUnavailable,
    extract_cover_art_bytes,
    get_track_metadata,
    probe_registration,
    probe_unavailable_raises,
    tool_options,
)
from app.services.path_sanitize import (
    PathEscapesRoot,
    UnsafePathComponent,
    assert_within,
    sanitize_file_name,
    sanitize_path_component,
)
from app.services.work_pool import WIDE_DECODE_SLOTS, Slot, needs_wide_decode

logger = logging.getLogger(__name__)

type _Exact = ExactAudioHash | ExactUnavailable | None
type _Source = OpenedSource | None

# Library paths a file is being moved to in this process, until its row is committed
# or the move is undone. A file at such a path is not a leftover of an interrupted import.
_placing_lock = threading.Lock()
_placing: dict = {}


@contextlib.contextmanager
def _being_placed(path: Path) -> Iterator[None]:
    key = directory_lock_key(path)
    with _placing_lock:
        _placing[key] = _placing.get(key, 0) + 1
    try:
        yield
    finally:
        with _placing_lock:
            _placing[key] -= 1
            if _placing[key] == 0:
                del _placing[key]


def _is_being_placed(path: Path) -> bool:
    key = directory_lock_key(path)
    with _placing_lock:
        return key in _placing


def name_attempts(hard_max: int) -> int:
    """The rounds of "choose a name, the move was refused because the name was
    just taken" an import may take. Each refused round means a concurrent
    import placed a file in that folder; one owner's folder is fed by at most
    two watchers of ``max(8, hard_max)`` workers each, so twice that suffices,
    and the cap ends it as MOVE_FAILED otherwise."""
    return 2 * max(8, hard_max)


class _AudioNotReadableNow(Exception):
    """The audio of the file already under a taken name cannot be read now: the
    import is a temporary failure with ``outcome``, retried later."""

    def __init__(self, outcome: ImportOutcome) -> None:
        super().__init__(outcome.value)
        self.outcome = outcome


@dataclass(frozen=True)
class _Leftover:
    """A library file with the very same bytes as an archive member and no
    track row: perhaps what an interrupted import of that member left."""

    path: Path


class _Retry(Enum):
    """_make_leftover_a_track's answers that choose the name again."""

    CHOOSE_AGAIN = "choose_again"
    # The database refused the leftover's row (TrackPathTaken): the same leftover
    # chosen again is a duplicate.
    ROW_REFUSED = "row_refused"


@dataclass
class _Art:
    """An import's cover art: its image bytes and the add result now in effect."""

    image: bytes | None = None
    result: CoverArtAddResult | None = None


@dataclass(frozen=True)
class _Prepared:
    before: FileSignature | None
    metadata: TrackMetaData
    destination: Path
    art: _Art


# The text tags an import stores, NFC-normalised once so an NFD spelling (as
# macOS tools often write) lands in the same row and folder as the NFC one.
NFC_TEXT_FIELDS = ("title", "artist", "album", "album_artist", "genre", "date")


def nfc_text[T](value: T) -> T | str:
    """``value`` NFC-normalised when it is a string; anything else unchanged."""
    return unicodedata.normalize("NFC", value) if isinstance(value, str) else value


def nfc_track_metadata(meta: TrackMetaData) -> TrackMetaData:
    """A copy of ``meta`` with its text tags NFC-normalised (codec and numbers untouched)."""
    return meta.model_copy(update={f: nfc_text(getattr(meta, f)) for f in NFC_TEXT_FIELDS})


# For now, organization is as follows:
# If a song has an artist it will go somewhere in music_library_dir / artist
# Only if a song has an artist and an album, it will go somewhere in
# music_library_dir / artists / album
# All otherwise, just go in music_library_dir


def _signature(file_path: Path, source: _Source) -> FileSignature | None:
    """The size and mtime of the file: through its opened folder when ``source`` is given (a link
    is not followed), else through the path; None when it cannot be read."""
    if source is None:
        return file_signature(file_path)
    try:
        st = os.stat(source.name, dir_fd=source.folder, follow_symlinks=False)
    except OSError:
        return None
    return FileSignature(st.st_size, st.st_mtime_ns)


@dataclass(frozen=True)
class OrganizerContext:
    music_library_dir: Path
    should_organize_files: bool
    should_copy_files: bool
    add_to_database: Callable[[Track], bool]
    # (image bytes, owner id): one context serves one owner's import.
    add_cover_art: Callable[[bytes, int | None], CoverArtAddResult] | None = None
    release_cover_art: Callable[[int], bool] | None = None
    # Called once after a successful import with the track and the signature
    # the file was read at (settle check).
    on_imported: Callable[[Track, FileSignature | None], None] | None = None
    # Computes the exact audio identity of a file (path, codec hint); run on the
    # source just before the move and carried into add_track. None = not computed.
    compute_identity: Callable[[Path, str | None], Any] | None = None
    # True while the app is shutting down: the organizer then skips the hash and
    # leaves the identity pending for the worker.
    should_stop: Callable[[], bool] | None = None
    # Whether a track already uses a path (any owner); register_in_place refuses
    # such a path. organize() does not use it.
    path_in_use: Callable[[Path], bool] | None = None
    # The metadata probe runs registered here, so closing it at shutdown ends it.
    probe_registry: FfmpegProcessRegistry | None = None
    # The tracks whose master file sits in a folder, with their stored exact
    # hash (Database.track_identities_in_folder rows). None: only the disk is
    # consulted when a library name is taken, and no stored hash is known.
    folder_tracks: Callable[[Path], list[dict]] | None = None
    # The owner's tracks whose file is gone. None: a file never takes a lost one's place.
    lost_tracks: LostTracks | None = None
    # Whose import it is (a user id): its cover art is registered for this
    # owner and its log lines name it; None: not known.
    owner_id: int | None = None
    # The rounds of choosing a name after a refused move (``name_attempts``
    # of the pool's hard maximum); 16 where no pool gives one.
    name_attempts: int = 16
    # Whether a journal names a library path (an upload commit's final path, an
    # edit journal's paths), of any owner. None: no file under a taken name is
    # ever made a track in place.
    path_claimed: Callable[[Path], bool] | None = None

    def __post_init__(self) -> None:
        if not self.should_organize_files and self.should_copy_files:
            raise ValueError(
                "If files are not being organized (should_organize_files is False), "
                "then files remain in their existing location. "
                "Therefore, should_copy_files must be False."
            )


class Organizer:
    def __init__(self, ctx: OrganizerContext) -> None:
        self.ctx = ctx

    def _held_wide_enough(self, codec: str | None) -> bool:
        """When this import holds a pool slot of fewer than ``WIDE_DECODE_SLOTS``
        and ``codec`` needs a wide decode, ask for that many (no slot held, or a
        tool lane: nothing to do). False when a stop came while waiting: the
        slot is then given back and the import ends with nothing moved."""
        if not needs_wide_decode(codec):
            return True
        with probe_registration() as current:
            held = current.held
        if not isinstance(held, Slot) or held.count >= WIDE_DECODE_SLOTS:
            return True
        should_stop = self.ctx.should_stop or (lambda: False)
        return held.reweigh(WIDE_DECODE_SLOTS, should_stop=should_stop)

    def _compute_identity(self, file_path: Path, codec: str | None) -> AudioIdentity | None:
        """The exact layer of the source file, or None (left pending for the worker) when not
        configured, stopping, or the compute fails. For the incoming file it never changes the
        import outcome (for a library file under a taken name, see ``_decode_existing``)."""
        ctx = self.ctx
        if ctx.compute_identity is None or (ctx.should_stop is not None and ctx.should_stop()):
            return None
        try:
            return ctx.compute_identity(file_path, codec)
        # Reason: The identity never changes the import outcome; a failure leaves it pending.
        except Exception as e:  # noqa: BLE001
            logger.warning("audio identity compute failed at ingest: %s", type(e).__name__)
            return None

    def organize(self, file_path: Path) -> ImportOutcome:
        if not self.ctx.should_organize_files:
            raise NotImplementedError("Organizer does not support in place organization yet")

        if self.ctx.should_copy_files:
            raise NotImplementedError("Organizer does not support copying yet")

        # The case of organizing and moving (not copying).
        # A loose import file is looked at and moved inside its folder, opened once by the ingest.
        source = opened_source.get()
        if source is not None and source.path != file_path:
            source = None
        prepared = self._prepare(file_path, source)
        if isinstance(prepared, ImportOutcome):
            return prepared
        outcome = self._place(file_path, source, prepared)
        if outcome is not ImportOutcome.IMPORTED:
            self._cleanup_cover_art(prepared.art)
        return outcome

    def _prepare(self, file_path: Path, source: _Source) -> _Prepared | ImportOutcome:
        """Everything before the placement: the file's metadata, its library name and its
        registered art; an outcome when the import ends before anything is stored."""
        before = _signature(file_path, source)
        # A move across filesystems cannot succeed: refuse before the probe, art and decode work.
        try:
            other_device = os.stat(file_path).st_dev != os.stat(self.ctx.music_library_dir).st_dev
        except OSError:
            other_device = False
        if other_device:
            if importing_archive_members.get():
                logger.warning(
                    "could not move a file: MUSIC_LIBRARY_DIR/.import-unpack, "
                    "where archives are unpacked,"
                    " and the user's music folder are on different filesystems"
                )
            else:
                logger.warning(
                    "could not move a file: the import folder and the music library are on "
                    "different filesystems"
                )
            return ImportOutcome.MOVE_FAILED
        try:
            with (
                probe_unavailable_raises(),
                tool_options(ToolOptions(registry=self.ctx.probe_registry)),
            ):
                trackmetadata = get_track_metadata(file_path=file_path)
        except ProbeUnavailable:
            tell_operator(
                "ffprobe unavailable for %s of user %s", file_path.name, self.ctx.owner_id
            )
            return ImportOutcome.TOOL_UNAVAILABLE

        if trackmetadata is None or trackmetadata.is_empty():
            # A file that left its path during the check is an
            # attempt to redo, not a refusal of its content.
            if left_its_path(file_path, source):
                return ImportOutcome.CHANGED
            operator_logger.warning(
                "%s of user %s was not imported: its tags and audio details could not be read.",
                file_path.name,
                self.ctx.owner_id,
            )
            return ImportOutcome.FAILS_CHECK
        # A wide codec's decode (the hash below) runs on as many slots as it uses.
        if not self._held_wide_enough(trackmetadata.codec):
            return ImportOutcome.STOPPED
        # Before the destination is computed, so the folders and the database agree.
        trackmetadata = nfc_track_metadata(trackmetadata)

        try:
            safe_name = sanitize_file_name(file_path.name)
        except UnsafePathComponent:
            operator_logger.warning(
                "%s of user %s has an unusable file name", file_path.name, self.ctx.owner_id
            )
            return ImportOutcome.FAILS_CHECK

        destination_path = sanitized_destination_path(
            safe_name, trackmetadata, self.ctx.music_library_dir
        )

        # Explicit raise (not assert) so it holds under ``python -O``; checked
        # before anything touches the disk.
        assert_within(destination_path, self.ctx.music_library_dir)

        # Internal dirs (.staging, .uploads, ...) are never a library home.
        if is_internal_path(destination_path, self.ctx.music_library_dir):
            operator_logger.warning(
                "Destination %s is inside an internal directory.",
                os.path.relpath(destination_path, self.ctx.music_library_dir),
            )
            return ImportOutcome.FAILS_CHECK

        trackmetadata, art = self._register_cover_art(file_path, trackmetadata)
        return _Prepared(before, trackmetadata, destination_path, art)

    def _place(self, file_path: Path, source: _Source, prepared: _Prepared) -> ImportOutcome:
        """Move the file under a free library name and add its track; the art is
        the caller's to clean up for any outcome but IMPORTED."""
        art = prepared.art
        # Changed since it was read: abandon without touching the file.
        if _signature(file_path, source) != prepared.before or (
            source is not None and left_its_path(file_path, source)
        ):
            return ImportOutcome.CHANGED

        identity = self._compute_identity(file_path, prepared.metadata.codec)

        # move_file never replaces: a refusal on a name that now exists means a
        # concurrent import took it, and the database refusing the row
        # (TrackPathTaken) is handled the same way. Either way the name is chosen again.
        base_path = prepared.destination
        incoming = getattr(identity, "exact", None)
        refused_leftover: Path | None = None
        for _ in range(self.ctx.name_attempts):
            try:
                choice = self._choose_destination(base_path, file_path, incoming)
            except DatabaseError as e:
                return self._tracks_not_read(e)
            except _AudioNotReadableNow as e:
                logger.info("import deferred: the file under this name cannot be checked now")
                return e.outcome
            except Exception:
                self._cleanup_cover_art(art)
                raise
            if choice in (ImportOutcome.DUPLICATE, ImportOutcome.ALREADY_IN):
                logger.info(
                    "import refused: the same audio is already in the library under this name"
                )
                return choice
            if isinstance(choice, _Leftover):
                if choice.path == refused_leftover:
                    # A row of another spelling names it, and the folder's rows do not show it.
                    logger.info(
                        "import refused: the same audio is already in the library under this name"
                    )
                    return ImportOutcome.DUPLICATE
                try:
                    outcome = self._make_leftover_a_track(
                        choice.path, file_path, prepared.metadata, identity, art
                    )
                except DatabaseError as e:
                    return self._tracks_not_read(e)
                if outcome is _Retry.ROW_REFUSED:
                    refused_leftover = choice.path
                    continue
                if outcome is _Retry.CHOOSE_AGAIN:
                    continue
                if outcome is ImportOutcome.DUPLICATE:
                    logger.info(
                        "import refused: the same audio is already in the library under this name"
                    )
                return outcome
            if isinstance(choice, LostTrack):
                placed = self._put_back(choice, file_path, source, prepared, identity)
            else:
                placed = self._move_and_add(file_path, choice, source, prepared, identity)
            if placed is None:
                continue
            if isinstance(placed, ImportOutcome):
                return placed
            if choice != base_path:
                logger.info(
                    "import placed under a numbered name: a different track already uses the name"
                )
            self._tell_imported(placed, prepared.before)
            return ImportOutcome.IMPORTED
        return ImportOutcome.MOVE_FAILED

    def _put_back(
        self,
        lost: LostTrack,
        file_path: Path,
        source: _Source,
        prepared: _Prepared,
        identity: AudioIdentity | None,
    ) -> ImportOutcome | None:
        """Move the file to the place of the track's lost one. None to choose the name
        again: the track is not lost any more, or its place was just taken."""
        try:
            with not_none(self.ctx.lost_tracks, "lost_tracks").held(lost) as still_lost:
                if not still_lost:
                    return None
                placed = self._move_and_add(file_path, lost.path, source, prepared, identity, lost)
        except LossUnknown as e:
            tell_operator("import deferred: %s", e)
            return self._not_now().outcome
        except DatabaseError as e:
            return self._tracks_not_read(e)
        if not isinstance(placed, Track):
            return placed
        self._cleanup_cover_art(prepared.art)  # the track keeps the art it has
        logger.info("import finished in the place of a track's lost file")
        self._tell_imported(placed, prepared.before)
        return ImportOutcome.IMPORTED

    def _tell_imported(self, track: Track, signature: FileSignature | None) -> None:
        if self.ctx.on_imported is not None:
            self.ctx.on_imported(track, signature)

    @staticmethod
    def _tracks_not_read(e: DatabaseError) -> ImportOutcome:
        logger.warning(
            "import failed: the library's tracks could not be read: %s", type(e).__name__
        )
        return ImportOutcome.DATABASE_ERROR

    def _move_and_add(
        self,
        file_path: Path,
        destination_path: Path,
        source: _Source,
        prepared: _Prepared,
        identity: AudioIdentity | None,
        lost: LostTrack | None = None,
    ) -> Track | ImportOutcome | None:
        """Move the file to ``destination_path`` and add its track, or give it to the
        ``lost`` one: the track, the outcome that ends the import, or None to choose
        the name again."""
        # Not the very file the ingest checked (a folder on the way swapped for a link): not moved.
        if source is not None and (
            file_identity(source.name, dir_fd=source.folder) != source.identity
            or left_its_path(file_path, source)
        ):
            return ImportOutcome.CHANGED
        with _being_placed(destination_path):
            moved = (
                move_file(file_path=file_path, destination_path=destination_path)
                if source is None
                else move_file(
                    file_path=file_path, destination_path=destination_path, source=source
                )
            ).moved
            if not moved:
                if not file_path.is_file() or not os.path.lexists(destination_path):
                    return ImportOutcome.MOVE_FAILED
                return None
            if importing_archive_members.get():
                # The archive may be deleted once its rows
                # are in: the rename first reaches the disk.
                flush_move(destination_path, file_path, self.ctx.music_library_dir)
            track = Track(
                file_path=destination_path, metadata=prepared.metadata, audio_identity=identity
            )
            try:
                if lost is None:
                    was_added = self._add_track(track, prepared.art)
                else:
                    track.uuid_id = lost.uuid_id
                    was_added = not_none(self.ctx.lost_tracks, "lost_tracks").record_new_file(track)
            except TrackPathTaken:
                if rollback_move(
                    destination_path=destination_path, original_path=file_path, source=source
                ):
                    return None
                tell_operator(
                    "Failed to add track to database after move: %s",
                    os.path.relpath(destination_path, self.ctx.music_library_dir),
                )
                return ImportOutcome.DATABASE_ERROR
            if not was_added:
                tell_operator(
                    "Failed to add track to database after move: %s",
                    os.path.relpath(destination_path, self.ctx.music_library_dir),
                )
                rollback_move(
                    destination_path=destination_path, original_path=file_path, source=source
                )
                return ImportOutcome.DATABASE_ERROR
        return track

    def _make_leftover_a_track(
        self,
        path: Path,
        source: Path,
        metadata: TrackMetaData,
        identity: AudioIdentity | None,
        art: _Art,
    ) -> ImportOutcome | _Retry:
        """Make the file an interrupted import of this archive member left at
        ``path`` (the very same bytes as ``source``, no track row) the member's
        track, in place. Returns (IMPORTED, DUPLICATE when something else may
        account for the file, DATABASE_ERROR when the row was not written,
        or a ``_Retry``). Never moves, renames, writes or removes a file."""
        if _is_being_placed(path):
            return ImportOutcome.DUPLICATE
        try:
            st = os.lstat(path)
        except FileNotFoundError:
            return _Retry.CHOOSE_AGAIN
        except OSError:
            return ImportOutcome.DUPLICATE
        if not stat.S_ISREG(st.st_mode) or st.st_nlink != 1:
            return ImportOutcome.DUPLICATE
        if not_none(self.ctx.path_claimed, "path_claimed")(path):
            return ImportOutcome.DUPLICATE
        # The file may have changed since the folder was read.
        try:
            if not same_bytes(source, path):
                return _Retry.CHOOSE_AGAIN
        except OSError:
            return ImportOutcome.DUPLICATE
        # The kill may have come before the earlier attempt's flush, and the
        # archive may be deleted once this row is in. A file of another origin
        # with these very bytes was never flushed by an unpack: its own bytes first.
        try:
            fsync_file(path)
        except OSError:
            return ImportOutcome.DUPLICATE
        flush_move(path, path, self.ctx.music_library_dir)
        signature = file_signature(path)
        track = Track(file_path=path, metadata=metadata, audio_identity=identity)
        try:
            was_added = self._add_track(track, art)
        except TrackPathTaken:  # a row came to name it: the next choice answers ALREADY_IN
            return _Retry.ROW_REFUSED
        if (
            not was_added
        ):  # Database.add_track logs its own line; the archive is kept and tried again
            return ImportOutcome.DATABASE_ERROR
        logger.info("import finished on the file an interrupted import left under this name")
        self._tell_imported(track, signature)
        return ImportOutcome.IMPORTED

    def register_in_place(
        self, file_path: Path, metadata: TrackMetaData, identity: AudioIdentity | None = None
    ) -> str | None:
        """Make a file that already lies inside the library root a track, without
        moving it. Returns the new track's uuid, or None (nothing touched) for a
        path outside the root, in an internal folder, not a regular file, already
        used by a track, or refused by the database."""
        root = self.ctx.music_library_dir
        try:
            assert_within(file_path, root)
        except PathEscapesRoot:
            return None
        if is_internal_path(file_path, root):
            return None
        try:
            if not stat.S_ISREG(os.lstat(file_path).st_mode):
                return None
        except OSError:
            return None
        if self.ctx.path_in_use is not None and self.ctx.path_in_use(file_path):
            return None
        metadata, art = self._register_cover_art(file_path, metadata)
        track = Track(file_path=file_path, metadata=metadata, audio_identity=identity)
        try:
            was_added = self._add_track(track, art)
        except TrackPathTaken:  # refused by the database: used by a track after all
            was_added = False
        if not was_added:
            self._cleanup_cover_art(art)
            return None
        return track.uuid_id

    def _register_cover_art(
        self, file_path: Path, metadata: TrackMetaData
    ) -> tuple[TrackMetaData, _Art]:
        """Extract and register the file's cover art, if it has any. Returns the
        metadata (pointing at the art) and the art."""
        art = _Art()
        if metadata.has_album_art and self.ctx.add_cover_art is not None:
            try:
                with tool_options(ToolOptions(registry=self.ctx.probe_registry)):
                    art.image = extract_cover_art_bytes(file_path)
            except CoverArtTooLarge:
                art.image = None
            if art.image:
                try:
                    art.result = self.ctx.add_cover_art(art.image, self.ctx.owner_id)
                    metadata = metadata.model_copy(update={"cover_art_id": art.result.cover_art_id})
                except ValueError as e:
                    operator_logger.warning(
                        'Art of "%s" of user %s %s; the track is imported without it and '
                        "its art is read again at the next start",
                        escape_unprintable(file_path.name),
                        self.ctx.owner_id,
                        "is too large"
                        if isinstance(e, CoverArtTooManyPixels)
                        else "is not an image this server can read",
                    )
                except DatabaseError as e:
                    operator_logger.warning(
                        'Cover art of "%s" of user %s was not stored (%s); the track is '
                        "imported without it and its art is read again at the next start",
                        escape_unprintable(file_path.name),
                        self.ctx.owner_id,
                        type(e).__name__,
                    )
        return metadata, art

    def _add_track(self, track: Track, art: _Art) -> bool:
        """Insert the track; if its shared art was released between add_cover_art
        and the insert, re-register the art (``art.result`` follows) and retry
        exactly once. Returns whether it was added."""
        try:
            return self.ctx.add_to_database(track)
        except CoverArtGone:
            if art.image and self.ctx.add_cover_art is not None:
                try:
                    art.result = self.ctx.add_cover_art(art.image, self.ctx.owner_id)
                    track.metadata = track.metadata.model_copy(
                        update={"cover_art_id": art.result.cover_art_id}
                    )
                    return self.ctx.add_to_database(track)
                except CoverArtGone:
                    pass
                # Reason: Any failure of the retry ends as not added, with a line for the operator.
                except Exception as e:  # noqa: BLE001
                    operator_logger.warning(
                        "Retry after vanished cover art failed for %s: %s",
                        track.file_path.name,
                        getattr(e, "strerror", None) or type(e).__name__,
                    )
            return False

    def _choose_destination(
        self, base: Path, source: Path, incoming: _Exact
    ) -> Path | Literal[ImportOutcome.DUPLICATE, ImportOutcome.ALREADY_IN] | _Leftover | LostTrack:
        """The track of that name or a numbered one that has lost its file with the
        same audio; else ``base`` when the name is free; DUPLICATE when it or any of its
        numbered names holds the same audio as ``source`` (ALREADY_IN when that
        file holds the very same bytes and a live track names it; a read error
        answers DUPLICATE); otherwise the next
        numbered name, one above the highest in use (the base counts as 1; gaps
        are not reused). The folder is listed and its tracks read once.
        For an archive member (with ``path_claimed`` set), a file of the family
        with the very same bytes and no row is the candidate an interrupted
        import may have left: ``_Leftover`` of it when no other entry of the
        family holds the same audio (that entry's answer wins; a second
        candidate answers DUPLICATE)."""
        folder = base.parent
        try:
            names = os.listdir(folder)
        except OSError:
            names = []  # a missing folder holds nothing
        # Folded name -> every [existing path, its track row or None] under it:
        # each file on disk, a track row joining the file it names.
        taken: dict[str, list[list]] = {}
        for name in names:
            taken.setdefault(_fold_path(name), []).append([folder / name, None])
        rows = self.ctx.folder_tracks(folder) if self.ctx.folder_tracks is not None else []
        for row in rows:
            row_path = Path(row["file_path"])
            entries = taken.setdefault(_fold_path(row_path.name), [])
            on_disk = next((e for e in entries if e[1] is None and same_file(e[0], row_path)), None)
            if on_disk is not None:
                on_disk[1] = row
            else:
                entries.append([row_path, row])
        lost = self._lost_track(base, incoming, rows)
        if lost is not None:
            return lost
        base_key = _fold_path(base.name)
        if base_key not in taken:
            if not os.path.lexists(base):
                return base
            taken[base_key] = [[base, None]]

        stem, ext = os.path.splitext(base.name)
        family = list(taken[base_key])
        highest = 1
        for key, entries in taken.items():
            n = family_number(base.name, key)
            if n is not None and key != base_key:
                family.extend(entries)
                highest = max(highest, n)
        # A certain duplicate wins over a copy that cannot be read now.
        not_now: _AudioNotReadableNow | None = None
        candidate: Path | None = None
        leftovers_count = importing_archive_members.get() and self.ctx.path_claimed is not None
        for existing, row in family:
            try:
                if self._same_audio(source, incoming, existing, row):
                    try:
                        identical = same_bytes(source, existing)
                    except OSError:
                        identical = False
                    # A file an interrupted import of this member may have left:
                    # decided after the rest of the family.
                    if identical and row is None and leftovers_count and candidate is None:
                        candidate = existing
                        continue
                    # Already in only behind a live track: a file with no row
                    # or a track being deleted is no track of the library.
                    live = row is not None and bool(row.get("live"))
                    return (
                        ImportOutcome.ALREADY_IN if identical and live else ImportOutcome.DUPLICATE
                    )
            except _AudioNotReadableNow as e:
                not_now = not_now or e
        if not_now is not None:
            raise not_now
        if candidate is not None:
            return _Leftover(candidate)
        return folder / numbered_name(stem, highest + 1, ext)

    def _lost_track(self, base: Path, incoming: _Exact, rows: list[dict]) -> LostTrack | None:
        if self.ctx.lost_tracks is None:
            return None
        try:
            return self.ctx.lost_tracks.find(base, incoming, rows)
        except LossUnknown as e:
            tell_operator("import deferred: %s", e)
            raise self._not_now() from e

    def _same_audio(self, source: Path, incoming: _Exact, existing: Path, row: dict | None) -> bool:
        """Does ``existing`` hold the same audio as ``source`` (exact hash ``incoming``)? Its
        stored hash answers when current; otherwise it is decoded once. A hash missing on either
        side, or a file unreadable for good, compares the bytes. Raises ``_AudioNotReadableNow``
        when ``existing`` (or, for the bytes, either file) cannot be read now."""
        if isinstance(incoming, ExactAudioHash):
            theirs = stored_hash(row) or self._decode_existing(existing)
            if isinstance(theirs, ExactAudioHash):
                return exact_match(incoming, theirs)
        try:
            return same_bytes(source, existing)
        except OSError as e:
            raise self._not_now() from e

    def _not_now(self) -> _AudioNotReadableNow:
        """The deferral of an import: STOPPED while stopping, else TOOL_UNAVAILABLE."""
        stopping = self.ctx.should_stop is not None and self.ctx.should_stop()
        return _AudioNotReadableNow(
            ImportOutcome.STOPPED if stopping else ImportOutcome.TOOL_UNAVAILABLE
        )

    def _require_readable_now(self, path: Path) -> None:
        """Raise the deferral unless ``path`` can be opened and read now or is
        gone: ffprobe and ffmpeg report a file they cannot open (EACCES, EIO) like
        a refusal or a decode error, so their answer alone is no proof that it
        is unreadable for good."""
        try:
            with open(path, "rb") as f:
                f.read(1)
        except FileNotFoundError:
            return  # gone: the bytes answer "not the same"
        except OSError as e:
            raise self._not_now() from e

    def _decode_existing(self, path: Path) -> _Exact:
        """The exact hash of a library file without a stored one, or None when there is none for
        good (not configured, not a regular file, refused by ffprobe, unsupported, a content
        failure, each once the file is shown to be readable now): the bytes then decide. Raises
        ``_AudioNotReadableNow`` when it cannot be read now: STOPPED while stopping, else
        TOOL_UNAVAILABLE (a path that cannot be examined, a probe or decode that cannot run or
        failed outside the file's content)."""
        if self.ctx.compute_identity is None:
            return None
        try:
            if not path.is_file():  # missing, not a folder, a symlink loop: False
                return None
        except OSError as e:  # Python 3.12 raises the others (EACCES, EIO ...)
            raise self._not_now() from e
        try:
            with (
                probe_unavailable_raises(),
                tool_options(ToolOptions(registry=self.ctx.probe_registry)),
            ):
                meta = get_track_metadata(file_path=path)
        except ProbeUnavailable as e:
            raise self._not_now() from e
        if meta is None:
            self._require_readable_now(path)
            return None
        identity = self._compute_identity(path, meta.codec)
        if identity is None:  # stopping, or the compute raised
            raise self._not_now()
        exact = getattr(identity, "exact", None)
        if isinstance(exact, ExactUnavailable):
            if exact.state != "unsupported" and not is_content_failure(exact.reason):
                raise self._not_now()
            self._require_readable_now(path)
        return exact

    def _cleanup_cover_art(self, art: _Art) -> None:
        cover_art_result = art.result
        if cover_art_result is None or not cover_art_result.was_created:
            return
        if self.ctx.release_cover_art is None:
            return
        try:
            self.ctx.release_cover_art(cover_art_result.cover_art_id)
        except ValueError as e:
            operator_logger.warning(
                "Failed to remove cover art %s: %s",
                cover_art_result.cover_art_id,
                e,
            )
        except DatabaseError as e:
            operator_logger.warning(
                "Cover art stored for an import that did not land could not be removed (%s); "
                "the image stays in the cover art folder",
                type(e).__name__,
            )


def sanitized_destination_path(filename: str, trackmetadata: TrackMetaData, root_dir: Path) -> Path:
    """Where a track named ``filename`` belongs under ``root_dir`` given its
    (new) metadata, with artist/album sanitized for on-disk use.

    The DB row and the file's tags keep the **raw** artist/album; only the
    folder names are sanitized — so ``AC/DC`` stays ``AC/DC`` in metadata but is
    foldered as ``AC_DC``. Files go under the artist folder, and under the album
    folder only when there is an artist. The caller compares this against the current
    path to decide in-place vs relocation, and uses ``move_file`` to place the
    (already-tagged) staged file.
    """
    # Pick the winning raw artist first (matching the DB identity layer's
    # priority exactly), then sanitize only that winner -- sanitizing each
    # candidate independently before choosing would let the two layers pick
    # different artists whenever the raw winner collapses under sanitization
    # but the loser doesn't.
    raw_artist = effective_artist(trackmetadata.album_artist, trackmetadata.artist)
    destination_dir = root_dir
    artist = _safe_component(raw_artist)
    if artist:
        destination_dir /= artist
        album = _safe_component(trackmetadata.album)
        if album:
            destination_dir /= album
    return destination_dir / filename


def _safe_component(value: str | None) -> str | None:
    """Sanitize a folder-name component, collapsing an unusable value (empty,
    ``.``/``..``, all-illegal) to ``None`` so the track simply isn't foldered
    under it rather than raising mid-relocation."""
    if value is None or not value.strip():
        return None
    try:
        return sanitize_path_component(value)
    except UnsafePathComponent:
        return None
