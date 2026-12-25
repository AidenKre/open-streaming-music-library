"""The single way to open a track's audio."""

import logging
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
from app.library import Library, folder_entry_refusal, permission_folder_error
from app.models import Track
from app.services.deletion_errors import track_pending_deletion_error
from app.services.encoder_coordinator import (
    EncodeCause,
    EncoderCoordinator,
    EncodeResult,
    GenerationToken,
    SourceAudio,
    SourceRefused,
    SourceUnavailable,
)
from app.services.ffmpeg_runner import ToolLane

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


@dataclass(frozen=True)
class OpenedTrackSource:
    file: BinaryIO
    encode: EncodeResult
    track: Track  # the pre-open row; response headers come from it


def _after_row_read(track: Track) -> None:
    """Test seam: runs right after the pre-open row read, before the encode / open."""


def _open_source(path: Path) -> BinaryIO:
    return Path(path).open("rb")


def _open_result(
    library: Library, track: Track, result: EncodeResult, version: int | None
) -> BinaryIO:
    """The file to serve. The row can be a step ahead of the master's place: who
    asks for a version gets the file of that version, still in its staged copy."""
    if version is not None and not result.transcoded:
        staged = library.staged_master_copy(track.uuid_id)
        if staged is not None:
            try:
                return _open_source(Path(staged.path))
            except FileNotFoundError:
                pass  # Moved into the master's place since.
    return _open_source(result.path)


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
    *,
    version: int | None,
    final: Literal[False],
) -> OpenedTrackSource | None: ...
def _attempt(
    library: Library,
    uuid_id: str,
    quality: str,
    coordinator: EncoderCoordinator,
    *,
    version: int | None,
    final: bool,
) -> OpenedTrackSource | None:
    """One full open. None means the master changed underneath it: retry."""
    # Captured before the row is read: an eviction after this point
    # makes the encode's insert drop instead of caching a replaced master.
    token = coordinator.capture_generation(uuid_id, quality, owner_id=library.owner_id)
    track = _read_live_row(library, uuid_id, version)
    _after_row_read(track)
    # None = unknown; a real 0 is kept so the header can report it.
    source_bitrate = (
        int(track.metadata.bitrate_kbps) if track.metadata.bitrate_kbps is not None else None
    )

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
            source_bitrate_kbps=source_bitrate,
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
        gone = f"Source file for track {uuid_id} is no longer available"
        return failed(TrackSourceError(404, gone))
    if result is None:
        unable = f"Unable to encode track {uuid_id} at quality {quality}"
        return failed(TrackSourceError(500, unable))

    # Open eagerly (before the response starts) so the file descriptor pins the
    # inode. EncodedCache pruning and default-quality changes may unlink the
    # path after we validate it but before a lazy generator would open it; on
    # Unix the open handle keeps the data readable even after unlink, so
    # streaming survives concurrent cache eviction.
    try:
        f = _open_result(library, track, result, version)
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
            raise TrackSourceError(
                503, "The track's file changed while it was being opened. Try again."
            )
        return None
    return OpenedTrackSource(file=f, encode=result, track=track)


def open_track_source(
    library: Library,
    uuid_id: str,
    quality: str,
    *,
    coordinator: EncoderCoordinator,
    version: int | None = None,
) -> OpenedTrackSource:
    """The opened file of a track; with ``version``, only of that file version.
    Raises a ``TrackSourceError``."""
    # At most two attempts: one retry when the master changed mid-open.
    opened = _attempt(library, uuid_id, quality, coordinator, version=version, final=False)
    if opened is None:
        opened = _attempt(library, uuid_id, quality, coordinator, version=version, final=True)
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
    """What the library knows of the file the background encoder reads, answered
    only for a live track."""
    raise NotImplementedError


def live_source_path(database: Database, uuid_id: str) -> Path | None:
    """Background encoder source lookup, answered only for a live track."""
    track = _live_track_any_owner(database, uuid_id)
    return track.file_path if track is not None else None
