"""The single way to open a track's audio."""

import logging
import os
import threading
from dataclasses import dataclass
from pathlib import Path
from typing import BinaryIO, Literal, overload

from fastapi import HTTPException

from app.core.api_errors import api_error
from app.core.invariant import not_none
from app.core.operator_log import operator_logger
from app.core.permission_refusal import (
    ENTER_FOLDER,
    OPEN_FOR_READING,
    PERMISSION_REFUSED_MESSAGE,
    READ_DETAILS,
    permission_refused_error,
    report_permission_refusal,
)
from app.database import ANY_OWNER
from app.database.database import Database
from app.database.track_writes import StagedMaster
from app.library import Library, folder_entry_refusal, permission_folder_error
from app.models import Track
from app.services.deletion_errors import track_pending_deletion_error
from app.services.encoder_coordinator import (
    EncodeCause,
    EncoderCoordinator,
    EncodeResult,
    GenerationToken,
    SourceAudio,
    SourceChanged,
    SourceRefused,
    SourceUnavailable,
)
from app.services.ffmpeg_runner import ToolLane
from app.services.keyed_locks import LocksBusy
from app.services.track_locks import FILE_SWAP_WAIT_S, TrackLocks

logger = logging.getLogger(__name__)

_FILE_NOT_OPENED = "The track's file could not be opened right now"

# The users for whom a track file the server cannot examine, for a fault that
# is not a refusal of access, was already reported: a player retries a refused
# stream, the operator needs the line once per server start.
_reported_unreadable_files: set[int] = set()
_reported_lock = threading.Lock()


def _report_unreadable_file(owner_id: int, exc: OSError) -> None:
    with _reported_lock:
        if owner_id in _reported_unreadable_files:
            return
        _reported_unreadable_files.add(owner_id)
    operator_logger.warning(
        "A track file of user %s cannot be read by the server (%s). Streaming it is"
        " refused until its permissions are fixed.",
        owner_id,
        type(exc).__name__,
    )


class TrackSourceError(Exception):
    """A refusal to open a track; ``http()`` is what the route raises.

    No message carries a filesystem path."""

    def __init__(self, status: int, detail: str) -> None:
        super().__init__(detail)
        self.status = status
        self.detail = detail

    def http(self) -> HTTPException:
        return HTTPException(status_code=self.status, detail=self.detail)


class TrackGone(TrackSourceError):
    """Unknown, foreign or tombstoned: answers exactly like an unknown uuid."""

    def __init__(self, uuid_id: str) -> None:
        super().__init__(404, f"Could not find track with uuid: {uuid_id}")


class TrackFileMissing(TrackSourceError):
    """The library has the track and no file is at its path."""

    def __init__(self, uuid_id: str) -> None:
        super().__init__(404, f"Source file for track {uuid_id} is no longer available")


class StreamTrackPendingDeletion(TrackSourceError):
    def __init__(self) -> None:
        super().__init__(410, "This track is being deleted.")

    def http(self) -> HTTPException:
        return track_pending_deletion_error(self.status)


class StreamFolderUnusable(TrackSourceError):
    """The library folder cannot be entered: the folder's own refusal."""

    def __init__(self) -> None:
        super().__init__(503, "The library folder is not usable")

    def http(self) -> HTTPException:
        return permission_folder_error()


class StreamFileRefused(TrackSourceError):
    """A look at or an open of the track's own file refused by permission."""

    def __init__(self) -> None:
        super().__init__(503, PERMISSION_REFUSED_MESSAGE)

    def http(self) -> HTTPException:
        return permission_refused_error(503, "track_file_unreadable")


class StreamFileChanged(TrackSourceError):
    """The address names another version of the track's file than the one there is."""

    def __init__(self) -> None:
        super().__init__(409, "The track's file on the server is another one now.")

    def http(self) -> HTTPException:
        return api_error(self.status, "track_file_changed", self.detail, retryable=False)


class StreamFileChanging(TrackSourceError):
    """A conversion is saved and its new file is not in place yet."""

    def __init__(self) -> None:
        super().__init__(503, "The track's file is changing on the server. Try again in a moment.")

    def http(self) -> HTTPException:
        exc = api_error(
            self.status, "track_file_changing", self.detail, retryable=True, retry_after_s=1
        )
        exc.headers = {"Retry-After": "1"}
        return exc


class StreamFileWaitsForRestart(TrackSourceError):
    """A conversion is saved, and only the server's next start puts its new file in place."""

    def __init__(self) -> None:
        super().__init__(
            503,
            "The track's converted file is put in place when the server is next started."
            " Until then it cannot be played in this quality.",
        )

    def http(self) -> HTTPException:
        return api_error(self.status, "track_file_waits_for_restart", self.detail, retryable=False)


@dataclass(frozen=True)
class OpenedTrackSource:
    file: BinaryIO
    encode: EncodeResult
    # The pre-open row, with an earlier revision when the file is from before its
    # last edit; response headers come from it.
    track: Track


def _after_row_read(track: Track) -> None:
    """Test seam: runs right after the pre-open row read, before the encode / open."""


def _source_audio(track: Track) -> SourceAudio:
    # None = unknown; a real 0 is kept so the header can report it.
    kbps = track.metadata.bitrate_kbps
    return SourceAudio(track.metadata.codec, None if kbps is None else int(kbps))


def _open_source(path: Path) -> BinaryIO:
    return Path(path).open("rb")


def _still_waiting(staged: StagedMaster | None) -> StagedMaster | None:
    """The new file the row already describes, while the old one is in its place."""
    return staged if staged is not None and os.path.lexists(staged.path) else None


def _is_busy(track_locks: TrackLocks, uuid_id: str, timeout_s: float) -> bool:
    """Whether a writer still holds the track's lock after ``timeout_s``."""
    try:
        with track_locks.lock_all((uuid_id,), timeout_s):
            return False
    except LocksBusy:
        return True


def _open_result(
    library: Library,
    track: Track,
    result: EncodeResult,
    version: int | None,
    track_locks: TrackLocks,
) -> tuple[BinaryIO, Track]:
    """The file to serve, and the row that describes it.

    The master itself is waited for while a new one is about to replace it: the
    writer holds the track's lock from its save until the encodes of the old file
    are dropped. So is an encode that may be of the file before a conversion, except
    that a request without a version gets it at once, as an older one, while that file
    is still in place. An encode outlives new tags.
    A conversion that is not over after the wait is ``StreamFileChanging``. Any other
    old file or old sound goes out as older than the row's revision.

    A converted file that waits while no writer has the lock stays there until the
    server's next start: it is sent from there, and an encode that is asked for by
    version is ``StreamFileWaitsForRestart``."""
    uuid_id = track.uuid_id
    staged = library.staged_master_copy(uuid_id)
    waiting = _still_waiting(staged)
    if result.transcoded:
        # Once the new file is in place, only the caller's look at the cache generation
        # tells which file the encode is of.
        converting = staged is not None and staged.converted
        must_wait = converting and (waiting is None or version is not None)
    else:
        must_wait = waiting is not None
    busy = False
    if must_wait:
        busy = _is_busy(track_locks, uuid_id, FILE_SWAP_WAIT_S)
        if busy and result.transcoded:
            raise StreamFileChanging()
        waiting = _still_waiting(library.staged_master_copy(uuid_id))
    if waiting is not None and waiting.converted:
        if not result.transcoded:
            if busy:
                raise StreamFileChanging()
            return _open_source(Path(waiting.path)), track
        if version is not None:
            raise StreamFileWaitsForRestart()
    if waiting is not None and (waiting.converted or not result.transcoded):
        # Revisions only go up, so the one below is from before the saved change.
        track = track.model_copy(update={"revision": track.revision - 1})
    return _open_source(result.path), track


def _changed_while_opening() -> TrackSourceError:
    return TrackSourceError(503, "The track's file changed while it was being opened. Try again.")


def _read_live_row(library: Library, uuid_id: str, version: int | None) -> Track:
    track = library.get_track_by_uuid(uuid_id)
    if track is None:
        raise TrackGone(uuid_id)
    if library.is_pending_deletion(uuid_id):
        raise StreamTrackPendingDeletion()
    if version is not None and version != track.file_version:
        raise StreamFileChanged()
    return track


def _changed(
    library: Library, uuid_id: str, track: Track, token: GenerationToken, version: int | None
) -> bool:
    """Re-read the row: raises if gone, pending or no longer of ``version``; True
    when the master moved.

    Compares the file path and the cache generation, never ``revision``, so a
    DB-only edit does not trigger a retry."""
    current = _read_live_row(library, uuid_id, version)
    return current.file_path != track.file_path or token.moved()


def _report_refusal(
    library: Library, path: Path | None, attempt: str, exc: PermissionError
) -> None:
    """The operator's line for a refusal under the library root; none without a root."""
    if library.root is not None and path is not None:
        report_permission_refusal(
            user_id=library.owner_id,
            root=library.root,
            path=path,
            attempt=attempt,
            exc=exc,
        )


def _error_after_refused_look(library: Library, track: Track, exc: OSError) -> TrackSourceError:
    """The answer when the first look at the master failed. Raises
    ``StreamFolderUnusable`` when it is the library folder that cannot be entered."""
    folder = folder_entry_refusal(library.root) if library.root is not None else None
    if folder is not None:
        _report_refusal(library, library.root, ENTER_FOLDER, folder)
        raise StreamFolderUnusable() from exc
    if isinstance(exc, PermissionError) and library.root is not None:
        _report_refusal(library, track.file_path, READ_DETAILS, exc)
        return StreamFileRefused()
    _report_unreadable_file(library.owner_id, exc)
    return TrackSourceError(503, _FILE_NOT_OPENED)


def _error_after_failed_open(
    library: Library, track: Track, result: EncodeResult, exc: OSError
) -> TrackSourceError:
    """The answer when the file to serve could not be opened. Only proof of
    absence of the master itself is "gone": a missing encoded cache file is just
    a prune, and any other open error may pass. Never logs the path."""
    if isinstance(exc, PermissionError) and not result.transcoded and library.root is not None:
        _report_refusal(library, track.file_path, OPEN_FOR_READING, exc)
        return StreamFileRefused()
    logger.warning("track file could not be opened: %s", type(exc).__name__)
    if isinstance(exc, (FileNotFoundError, NotADirectoryError)) and not result.transcoded:
        return TrackSourceError(404, "The track's file is no longer available")
    return TrackSourceError(503, _FILE_NOT_OPENED)


@overload
def _attempt(
    library: Library,
    uuid_id: str,
    quality: str,
    coordinator: EncoderCoordinator,
    track_locks: TrackLocks,
    *,
    version: int | None,
    final: Literal[True],
) -> OpenedTrackSource: ...
@overload
def _attempt(
    library: Library,
    uuid_id: str,
    quality: str,
    coordinator: EncoderCoordinator,
    track_locks: TrackLocks,
    *,
    version: int | None,
    final: Literal[False],
) -> OpenedTrackSource | None: ...
def _attempt(
    library: Library,
    uuid_id: str,
    quality: str,
    coordinator: EncoderCoordinator,
    track_locks: TrackLocks,
    *,
    version: int | None,
    final: bool,
) -> OpenedTrackSource | None:
    """One full open. None means the master changed underneath it: retry."""
    # Before the row is read: an eviction after this drops the encode of a replaced master.
    token = coordinator.capture_generation(uuid_id, quality, owner_id=library.owner_id)
    track = _read_live_row(library, uuid_id, version)
    _after_row_read(track)

    def failed(error: TrackSourceError) -> OpenedTrackSource | None:
        # Re-read first: a gone or pending track answers 404/410, not 500.
        if _changed(library, uuid_id, track, token, version) and not final:
            return None
        raise error

    try:
        # The encoder's own first look at the master: only
        # a refused look at the source is answered here.
        Path(track.file_path).is_symlink()
    except OSError as exc:
        return failed(_error_after_refused_look(library, track, exc))

    try:
        result = coordinator.encode_for_stream(
            uuid_id,
            quality,
            source_audio=_source_audio(track),
            source_path=track.file_path,
            owner_id=track.owner_id,
            generation=token,
            cause=EncodeCause.STREAM,
            held=ToolLane.PLAYBACK,
        )
    except SourceRefused as exc:
        _report_refusal(library, track.file_path, OPEN_FOR_READING, exc.error)
        return failed(StreamFileRefused())
    except SourceUnavailable:
        # Row exists but its source file is not at its path: 404 says the file
        # is gone, not a passing failure (clients keep the track).
        return failed(TrackFileMissing(uuid_id))
    except SourceChanged:
        return failed(_changed_while_opening()) if final else None
    if result is None:
        if token.moved():
            return failed(_changed_while_opening())
        unable = f"Unable to encode track {uuid_id} at quality {quality}"
        return failed(TrackSourceError(500, unable))

    # Opened before the response starts: the encoded cache may unlink the path at any
    # time, and on Unix the open file stays readable.
    try:
        f, described = _open_result(library, track, result, version, track_locks)
    except (StreamFileChanging, StreamFileWaitsForRestart) as exc:
        return failed(exc)
    except OSError as exc:
        return failed(_error_after_failed_open(library, track, result, exc))

    try:
        changed = _changed(library, uuid_id, track, token, version)
    except BaseException:
        f.close()
        raise
    if changed:
        f.close()
        if final:
            # The row still exists (the re-read raised otherwise): a passing state.
            raise _changed_while_opening()
        return None
    return OpenedTrackSource(file=f, encode=result, track=described)


def open_track_source(
    library: Library,
    uuid_id: str,
    quality: str,
    *,
    coordinator: EncoderCoordinator,
    track_locks: TrackLocks,
    version: int | None = None,
) -> OpenedTrackSource:
    """The opened file of a track; with ``version``, only of that file version.
    Raises a ``TrackSourceError``."""
    # At most two attempts: one retry when the master changed mid-open.
    opened = _attempt(
        library, uuid_id, quality, coordinator, track_locks, version=version, final=False
    )
    if opened is None:
        opened = _attempt(
            library, uuid_id, quality, coordinator, track_locks, version=version, final=True
        )
    return opened


def _live_track_any_owner(database: Database, uuid_id: str) -> Track | None:
    """The track row for a uuid across owners, or None when absent or pending deletion."""
    track = database.get_track_by_uuid(uuid_id, owner_id=ANY_OWNER)
    if track is None or database.is_pending_deletion(
        uuid_id, owner_id=not_none(track.owner_id, "the track's owner")
    ):
        return None
    return track


def live_track_owner(database: Database, uuid_id: str) -> int | None:
    """Background encoder owner lookup, answered only for a live track.

    Queued prefetch / warm work skips a uuid that is no longer live at task
    start; there is no cancel API."""
    track = _live_track_any_owner(database, uuid_id)
    return track.owner_id if track is not None else None


def live_source_audio(database: Database, uuid_id: str) -> SourceAudio | None:
    """What the library knows of the file the encoder reads, answered only for a
    live track."""
    track = _live_track_any_owner(database, uuid_id)
    return None if track is None else _source_audio(track)


def live_source_path(database: Database, uuid_id: str) -> Path | None:
    """Background encoder source lookup, answered only for a live track."""
    track = _live_track_any_owner(database, uuid_id)
    return track.file_path if track is not None else None
