"""The HTTP answers to the errors of a tag edit, of one track and of a batch.

A route answers with ``single_edit_errors`` or ``batch_edit_errors``; the worker that
runs a batch in the background keeps what ``batch_edit_answer`` gives."""

from collections.abc import Callable, Iterator, Mapping
from contextlib import AbstractContextManager, contextmanager
from typing import Any, assert_never

from fastapi import HTTPException

from app.core.api_errors import operation_conflict, server_busy
from app.database import (
    AlbumNameInUse,
    BatchPlanChanged,
    BatchRevisionConflict,
    BatchTargetMismatch,
    BatchTargetNotFound,
    EmptyTrackEdit,
    RevisionConflict,
    TrackNotFound,
    TrackPendingDeletion,
    UnexpectedArtistMerge,
)
from app.database.operation_receipts import OperationConflict
from app.library import permission_folder_error
from app.services.conversion import LibraryFolderUnusable
from app.services.deletion_errors import track_pending_deletion_error
from app.services.keyed_locks import LocksBusy
from app.services.metadata import TagWriteError
from app.services.storage_ledger import InsufficientStorage
from app.services.track_edit_errors import (
    MasterFileRefused,
    NewFolderRefused,
    TagEditDiskFull,
    TrackEditError,
    album_name_in_use,
    batch_revision_conflict,
    batch_target_mismatch,
    batch_target_not_found,
    earlier_change_unfinished,
    empty_edit,
    file_never_written,
    file_not_written,
    file_unreadable,
    folder_not_writable,
    name_in_use,
    new_path_occupied,
    revision_conflict,
    tag_edit_disk_full,
    tag_edit_storage_refused,
    track_not_found,
    unexpected_artist_merge,
)
from app.services.track_editor import (
    EarlierChangeRefused,
    MasterWriteError,
    NameInUse,
    NewPathOccupied,
    TrackFileStopsEdit,
)

# Per type of error, what makes its answer.
type _Answers = Mapping[type[Exception], Callable[[Any], HTTPException]]


def _stopped_by_a_track(stop: TrackFileStopsEdit) -> HTTPException:
    match stop.error:
        case NameInUse():
            answer = name_in_use(stop.uuid_id, stop.title)
        case NewPathOccupied():
            answer = new_path_occupied(stop.uuid_id, stop.title)
        case MasterFileRefused():
            answer = file_unreadable(stop.uuid_id, stop.title)
        case NewFolderRefused():
            answer = folder_not_writable(stop.uuid_id, stop.title)
        case EarlierChangeRefused():
            answer = earlier_change_unfinished(stop.uuid_id, stop.title)
        case TagWriteError(is_final=True):
            answer = file_never_written(stop.uuid_id, stop.title)
        case TagWriteError() | MasterWriteError():
            answer = file_not_written(stop.uuid_id, stop.title, stop.error)
        case unknown:
            assert_never(unknown)
    return answer.to_http()


_EITHER_EDIT: _Answers = {
    LocksBusy: lambda _: server_busy().to_http(),
    TrackNotFound: lambda _: track_not_found(),
    TrackPendingDeletion: lambda _: track_pending_deletion_error(409),
    EmptyTrackEdit: lambda _: empty_edit(),
    LibraryFolderUnusable: lambda _: permission_folder_error(),
    TrackFileStopsEdit: _stopped_by_a_track,
    InsufficientStorage: lambda err: tag_edit_storage_refused(err).to_http(),
    TagEditDiskFull: lambda _: tag_edit_disk_full().to_http(),
}

_SINGLE_EDIT: _Answers = {
    **_EITHER_EDIT,
    RevisionConflict: lambda err: revision_conflict(err.current_revision),
}

_BATCH_EDIT: _Answers = {
    **_EITHER_EDIT,
    BatchPlanChanged: lambda _: server_busy().to_http(),
    BatchTargetNotFound: lambda err: batch_target_not_found(err.entity),
    BatchTargetMismatch: lambda _: batch_target_mismatch(),
    BatchRevisionConflict: lambda err: batch_revision_conflict(err.conflicts),
    OperationConflict: lambda _: operation_conflict(TrackEditError).to_http(),
    AlbumNameInUse: lambda err: album_name_in_use(err.name).to_http(),
    UnexpectedArtistMerge: lambda err: unexpected_artist_merge(err.artist_id, err.name).to_http(),
}


def _answer(answers: _Answers, err: Exception) -> HTTPException | None:
    return next((make(err) for kind, make in answers.items() if isinstance(err, kind)), None)


def batch_edit_answer(err: Exception) -> HTTPException | None:
    """The answer to a refusal of a batch edit; None for any other error."""
    return _answer(_BATCH_EDIT, err)


@contextmanager
def _answered(answers: _Answers) -> Iterator[None]:
    try:
        yield
    except Exception as err:
        answer = _answer(answers, err)
        if answer is None:
            raise
        raise answer from err


def single_edit_errors() -> AbstractContextManager[None]:
    """Answer every refusal of the edit of one track."""
    return _answered(_SINGLE_EDIT)


def batch_edit_errors() -> AbstractContextManager[None]:
    """Answer every refusal of a batch edit."""
    return _answered(_BATCH_EDIT)
