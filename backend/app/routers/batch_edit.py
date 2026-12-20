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
    Holds every listed track's lock, taken in uuid order, around
    ``TrackEditor.apply_batch_edit``.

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
      track with no title, artist, album or album artist."""
    from contextlib import ExitStack

    from fastapi import HTTPException

    from app.core.api_errors import api_error
    from app.database import (
        BatchRevisionConflict,
        BatchTargetMismatch,
        BatchTargetNotFound,
        EmptyTrackEdit,
        TrackNotFound,
        TrackPendingDeletion,
    )
    from app.database.operation_receipts import OperationConflict
    from app.services.deletion_errors import track_pending_deletion_error

    with ExitStack() as locks:
        # One order for every batch, so that two of them cannot deadlock.
        for uuid_id in sorted(str(t.uuid_id) for t in request.tracks):
            locks.enter_context(http_request.app.state.track_locks.lock(uuid_id))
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
            raise api_error(
                409,
                "operation_conflict",
                "This operation ID was already used for a different request.",
                retryable=False,
            ) from err
        except BatchTargetMismatch as err:
            raise HTTPException(
                status_code=422, detail="A listed track is not under the edited album or artist"
            ) from err
        except EmptyTrackEdit as err:
            raise HTTPException(
                status_code=422,
                detail="Edit would leave the track with no title, artist, album, or album artist",
            ) from err
