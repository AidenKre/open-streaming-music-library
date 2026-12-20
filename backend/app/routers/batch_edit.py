"""The batch edit: one album or one artist, in one database save."""

from fastapi import APIRouter, Depends, Request

from app.core.bounded_body import json_body
from app.library import Library, current_library
from app.models.batch_edit import BatchEditResponse, TrackBatchEditRequest

# A batch lists every track of its target (about 75 bytes each).
BATCH_EDIT_BODY_LIMIT = 256 * 1024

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
    Holds the lock of every listed track that is the caller's, taken in uuid
    order within ``TAG_EDIT_SLOT_WAIT_S``, around ``TrackEditor.apply_batch_edit``.

    Errors, each saving nothing:

    - 404 ``"Track not found"``: a listed track is not the caller's;
    - 404 ``"Album not found"`` / ``"Artist not found"``: the caller has no
      track under the target;
    - 409 ``track_pending_deletion``: a listed track is being deleted;
    - 409 ``{"error": "revision_conflict", "conflicts": [{"uuid_id",
      "current_revision"}, ...]}``, ordered by uuid;
    - 409 ``operation_conflict`` (not retryable): the batch id was used for a
      different request;
    - 422: a listed track is not under the target, or the edit would leave a
      track with no title, artist, album or album artist;
    - 413: the body is over ``BATCH_EDIT_BODY_LIMIT`` (about 3,500 tracks), so
      a larger target cannot be batch edited;
    - 503 ``server_busy`` (retryable): a listed track's lock was not free in
      time."""
    import time
    from contextlib import ExitStack

    from fastapi import HTTPException

    from app.database import (
        BatchRevisionConflict,
        BatchTargetMismatch,
        BatchTargetNotFound,
        EmptyTrackEdit,
        TrackNotFound,
        TrackPendingDeletion,
    )
    from app.database.operation_receipts import OperationConflict
    from app.routers.tracks import TAG_EDIT_SLOT_WAIT_S
    from app.services.deletion_errors import operation_conflict, track_pending_deletion_error
    from app.services.track_edit_errors import EMPTY_EDIT_DETAIL, server_busy

    with ExitStack() as locks:
        # A foreign or unknown uuid must neither wait on nor create a track lock.
        owned = library.filter_owned_track_uuids([str(t.uuid_id) for t in request.tracks])
        # One order for every batch, so that two of them cannot deadlock, and one
        # deadline: a busy track never keeps the others locked for long.
        deadline = time.monotonic() + TAG_EDIT_SLOT_WAIT_S
        for uuid_id in sorted(owned):
            lock = http_request.app.state.track_locks.lock_for(uuid_id)
            if not lock.acquire(timeout=max(0.0, deadline - time.monotonic())):
                raise server_busy().to_http()
            locks.callback(lock.release)
        try:
            return http_request.app.state.track_editor.apply_batch_edit(library, request)
        except TrackNotFound as err:
            raise HTTPException(status_code=404, detail="Track not found") from err
        except BatchTargetNotFound as err:
            detail = f"{err.entity.capitalize()} not found"
            raise HTTPException(status_code=404, detail=detail) from err
        except TrackPendingDeletion as err:
            raise track_pending_deletion_error(409) from err
        except BatchRevisionConflict as err:
            conflicts = [{"uuid_id": u, "current_revision": r} for u, r in err.conflicts]
            raise HTTPException(
                status_code=409, detail={"error": "revision_conflict", "conflicts": conflicts}
            ) from err
        except OperationConflict as err:
            raise operation_conflict().to_http() from err
        except BatchTargetMismatch as err:
            raise HTTPException(
                status_code=422, detail="A listed track is not under the edited album or artist"
            ) from err
        except EmptyTrackEdit as err:
            raise HTTPException(status_code=422, detail=EMPTY_EDIT_DETAIL) from err
