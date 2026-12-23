"""The batch edit: one album or one artist, in one database save."""

from fastapi import APIRouter, Depends, Request

from app.core.api_errors import operation_conflict
from app.core.bounded_body import json_body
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
from app.library import Library, current_library
from app.models.batch_edit import BatchEditResponse, TrackBatchEditRequest
from app.routers.tracks import file_write_errors, tag_edit_slot
from app.services.deletion_errors import track_pending_deletion_error
from app.services.keyed_locks import LocksBusy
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
    server_busy,
    track_not_found,
)
from app.services.track_locks import TAG_EDIT_WAIT_S, TrackLocks

# A batch lists every track of its target (about 75 bytes each).
BATCH_EDIT_BODY_LIMIT = 256 * 1024

# The most tracks a batch may have to be answered with its result at once; a larger one
# is accepted and runs in the background.
BATCH_EDIT_INLINE_LIMIT = 200

router = APIRouter()


@router.post("/tracks/batch-edit", response_model=BatchEditResponse)
def batch_edit_tracks(
    http_request: Request,
    library: Library = Depends(current_library),
    request: TrackBatchEditRequest = Depends(
        json_body(TrackBatchEditRequest, BATCH_EDIT_BODY_LIMIT)
    ),
) -> BatchEditResponse:
    """Apply one edit to every track of one album or one artist, all or nothing.
    With ``new_artist_name`` the edit renames the artist, on every track that has the
    old name as Artist or Album artist; a name another artist has merges the two.
    Holds the lock of every listed track that is the caller's,
    taken within ``TAG_EDIT_WAIT_S``, around ``TrackEditor.apply_batch_edit``;
    a batch that writes files holds one ``tag_edit_slot`` around the locks.

    Errors, each saving nothing:

    - 404 ``"Track not found"``: a listed track is not the caller's;
    - 404 ``"Album not found"`` / ``"Artist not found"``: the caller has no
      track under the target;
    - 409 ``track_pending_deletion``: a listed track is being deleted;
    - 409 ``{"error": "revision_conflict", "conflicts": [{"uuid_id",
      "current_revision"}, ...]}``, ordered by uuid;
    - 409 ``operation_conflict`` (not retryable): the batch id was used for a
      different request;
    - 409 ``album_name_in_use`` (not retryable): in a merge both artists have an
      album of one name, and the name it would get is taken too;
    - 422: a listed track is not under the target, or the edit would leave a
      track with no title, artist, album or album artist;
    - 413: the body is over ``BATCH_EDIT_BODY_LIMIT`` (about 3,500 tracks), so
      a larger target cannot be batch edited;
    - 503 ``server_busy`` (retryable): a listed track's lock or the slot was not
      free in time, or the merge's names changed while its files were copied;
    - 507 ``insufficient_storage`` (retryable): no room for the copies of the
      files, or the disk filled;
    - for any one file, what the single edit answers (``file_write_errors``)."""
    # A foreign or unknown uuid must neither wait on nor create a track lock.
    owned = library.filter_owned_track_uuids([str(t.uuid_id) for t in request.tracks])
    track_locks: TrackLocks = http_request.app.state.track_locks
    try:
        with (
            tag_edit_slot(http_request, library, request.write_mode) as slot,
            file_write_errors(),
            track_locks.lock_all(owned, TAG_EDIT_WAIT_S),
        ):
            return http_request.app.state.track_editor.apply_batch_edit(library, request, slot=slot)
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
