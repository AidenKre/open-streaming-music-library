"""The HTTP answers to the errors of a tag edit, for the code that runs one: the
routes, and the worker that runs a batch in the background."""

from collections.abc import Iterator
from contextlib import contextmanager

from app.core.api_errors import operation_conflict, server_busy
from app.core.permission_refusal import permission_refused_error
from app.database import (
    AlbumNameInUse,
    BatchPlanChanged,
    BatchRevisionConflict,
    BatchTargetMismatch,
    BatchTargetNotFound,
    EmptyTrackEdit,
    TrackNotFound,
    TrackPendingDeletion,
)
from app.database.operation_receipts import OperationConflict
from app.library import permission_folder_error
from app.services.conversion import LibraryFolderUnusable
from app.services.deletion_errors import track_pending_deletion_error
from app.services.keyed_locks import LocksBusy
from app.services.metadata import TagWriteError
from app.services.storage_ledger import InsufficientStorage
from app.services.track_edit_errors import (
    TagEditDiskFull,
    TrackEditError,
    album_name_in_use,
    batch_edit_disk_full,
    batch_edit_storage_refused,
    batch_revision_conflict,
    batch_target_mismatch,
    batch_target_not_found,
    empty_edit,
    master_write_failed,
    name_in_use,
    new_path_occupied,
    track_not_found,
)
from app.services.track_editor import (
    MasterFileRefused,
    MasterWriteError,
    NameInUse,
    NewPathOccupied,
)


@contextmanager
def file_write_errors() -> Iterator[None]:
    """Answer the refusals of a file write that one track's edit and a batch
    share; a full disk is worded by each."""
    try:
        yield
    except NameInUse as err:
        raise name_in_use().to_http() from err
    except NewPathOccupied as err:
        raise new_path_occupied().to_http() from err
    except LibraryFolderUnusable as err:
        raise permission_folder_error() from err
    except MasterFileRefused as err:
        raise permission_refused_error(500, "track_file_unreadable") from err
    except (TagWriteError, MasterWriteError) as err:
        raise master_write_failed(err) from err


@contextmanager
def batch_edit_errors() -> Iterator[None]:
    """Answer every refusal of a batch edit, ``file_write_errors`` included."""
    try:
        with file_write_errors():
            yield
    except (LocksBusy, BatchPlanChanged) as err:
        raise server_busy().to_http() from err
    except TrackNotFound as err:
        raise track_not_found() from err
    except BatchTargetNotFound as err:
        raise batch_target_not_found(err.entity) from err
    except TrackPendingDeletion as err:
        raise track_pending_deletion_error(409) from err
    except BatchRevisionConflict as err:
        raise batch_revision_conflict(err.conflicts) from err
    except OperationConflict as err:
        raise operation_conflict(TrackEditError).to_http() from err
    except AlbumNameInUse as err:
        raise album_name_in_use(err.name).to_http() from err
    except BatchTargetMismatch as err:
        raise batch_target_mismatch() from err
    except EmptyTrackEdit as err:
        raise empty_edit() from err
    except InsufficientStorage as err:
        raise batch_edit_storage_refused(err).to_http() from err
    except TagEditDiskFull as err:
        raise batch_edit_disk_full().to_http() from err
