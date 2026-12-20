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
    raise NotImplementedError
