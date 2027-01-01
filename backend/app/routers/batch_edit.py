"""The batch edit: one album or one artist, in one database save."""

from uuid import UUID

from fastapi import APIRouter, Depends, Request
from fastapi.responses import JSONResponse

from app.core.bounded_body import json_body
from app.database.batch_edit_jobs import RefusedBatch, UnendedBatch
from app.database.batch_edits import batch_answer
from app.library import Library, current_library, writable_library
from app.models.batch_edit import (
    BatchEditAccepted,
    BatchEditRefused,
    BatchEditResponse,
    BatchEditStatus,
    TrackBatchEditRequest,
)
from app.models.write_mode import WriteMode
from app.routers.tracks import tag_edit_slot
from app.services.batch_edit_worker import run_batch_edit
from app.services.tag_edit_answers import batch_edit_errors
from app.services.track_edit_errors import batch_edit_not_found
from app.services.track_locks import TAG_EDIT_WAIT_S

# Room for ``BATCH_EDIT_MAX_TRACKS`` listed tracks of up to about 83 bytes each.
BATCH_EDIT_BODY_LIMIT = 4 * 1024 * 1024

# The most tracks a batch may have to be answered with its result at once, fewer when it
# writes their files; a larger one is accepted and runs in the background.
BATCH_EDIT_INLINE_LIMIT = 200
BATCH_EDIT_INLINE_WRITE_LIMIT = 20

router = APIRouter()


@router.post(
    "/tracks/batch-edit",
    response_model=BatchEditResponse,
    responses={202: {"model": BatchEditAccepted}},
)
def batch_edit_tracks(
    http_request: Request,
    library: Library = Depends(writable_library),
    request: TrackBatchEditRequest = Depends(
        json_body(TrackBatchEditRequest, BATCH_EDIT_BODY_LIMIT)
    ),
) -> BatchEditResponse | JSONResponse:
    """Apply one edit to every track of one album or one artist, all or nothing.
    With ``new_artist_name`` the edit renames the artist, on every track that has the
    old name as Artist or Album artist; a name another artist has merges the two,
    which ``expected_merge_artist_id`` must name.

    A batch of more than ``BATCH_EDIT_INLINE_LIMIT`` tracks, or of more than
    ``BATCH_EDIT_INLINE_WRITE_LIMIT`` that writes their files, is answered 202 with its
    batch id, before any check of its tracks; ``GET /tracks/batch-edit/{batch_id}``
    says where it stands. The same request again gets the same 202 until the batch
    has ended, and its result once it is saved.

    A refused edit saves nothing; ``tag_edit_answers`` has the answer to each refusal.
    When the file of one track stops the batch, the answer has its ``uuid_id``."""
    inline_limit = (
        BATCH_EDIT_INLINE_WRITE_LIMIT
        if request.write_mode is WriteMode.db_and_master
        else BATCH_EDIT_INLINE_LIMIT
    )
    with batch_edit_errors():
        if len(request.tracks) > inline_limit or library.has_unended_batch_edit(request):
            saved = library.accept_batch_edit(request)
            if saved is not None:
                unfinished = library.unfinished_batch_files(saved)
                return batch_answer(str(request.batch_id), saved, unfinished)
            for worker in http_request.app.state.batch_edit_worker or ():
                worker.wake()
            accepted = BatchEditAccepted(batch_id=str(request.batch_id))
            return JSONResponse(accepted.model_dump(), status_code=202)
        with tag_edit_slot(http_request, library, request.write_mode) as slot:
            return run_batch_edit(
                library,
                request,
                track_editor=http_request.app.state.track_editor,
                track_locks=http_request.app.state.track_locks,
                lock_wait_s=TAG_EDIT_WAIT_S,
                slot=slot,
            )


@router.get("/tracks/batch-edit/{batch_id:uuid}", response_model=BatchEditStatus | BatchEditRefused)
def get_batch_edit_status(
    batch_id: UUID, library: Library = Depends(current_library)
) -> BatchEditStatus | BatchEditRefused:
    """Where a batch of the caller stands, one that was answered at once too. One refused
    in the background comes with the error the POST would have answered. An error of this
    route says nothing of the batch but for one:

    - 404 ``batch_edit_not_found``: no batch of the caller has this id, or it was
      refused at once."""
    found = library.get_batch_edit(str(batch_id))
    if found is None:
        raise batch_edit_not_found().to_http()
    if isinstance(found, RefusedBatch):
        return BatchEditRefused(batch_id=str(batch_id), status="refused", **found._asdict())
    if isinstance(found, UnendedBatch):
        return BatchEditStatus(batch_id=str(batch_id), result=None, **found._asdict())
    unfinished = library.unfinished_batch_files(found)
    return BatchEditStatus(
        batch_id=str(batch_id),
        status="saved",
        track_count=len(found.tracks),
        tracks_prepared=len(found.tracks),
        result=batch_answer(str(batch_id), found, unfinished),
    )
