"""Upload API: /tracks/uploads/..."""

import time
from collections.abc import AsyncIterator
from contextlib import AbstractContextManager
from uuid import UUID

import anyio.to_thread
from fastapi import APIRouter, Depends, HTTPException, Query, Request
from fastapi.responses import JSONResponse, Response, StreamingResponse
from starlette.datastructures import State
from starlette.requests import ClientDisconnect

from app.auth.principal import current_principal
from app.core.api_errors import answer_errors, api_error, cover_art_not_found
from app.core.bounded_body import bounded_body, json_body
from app.core.byte_range import ranged_file_response
from app.library import Library, current_library, writable_library
from app.models.uploads import (
    AllocationRequest,
    CommitRequest,
    KnownFilesOut,
    KnownFilesRequest,
    ResolveDuplicateRequest,
    RetryRequest,
    UploadBatchOut,
    UploadBatchPage,
    UploadItemOut,
    UploadItemPage,
    UploadUsageOut,
)
from app.routers.request_slot import request_slot
from app.services import uploads as upload_rules
from app.services.lost_tracks import gone_tracks
from app.services.upload_cover import UPLOAD_COVER_WAIT_S, has_no_cover, read_upload_cover
from app.services.upload_errors import UploadError, range_not_satisfiable
from app.services.upload_limits import effective_upload_limits
from app.services.upload_receipt import ClientGone, receive_content
from app.services.work_pool import WorkSource

router = APIRouter(prefix="/tracks/uploads")

# A staged file, or a part of it, is only its owner's: kept nowhere, never opened as a page.
_STAGED_FILE_HEADERS = {
    "X-Content-Type-Options": "nosniff",
    "Content-Disposition": "attachment",
    "Cache-Control": "private, no-store",
}


def upload_clock() -> int:
    """Unix seconds for upload rows; tests override it through dependency_overrides."""
    return int(time.time())


def refresh_upload_sources(state: State, *names: str) -> None:
    """Refresh the named upload sources (all of them when none is named); a name
    that is not registered is skipped. Only the routes call this: a worker
    refreshes through the ``sources`` mapping it was handed."""
    sources = state.upload_sources
    for name in names or tuple(sources):
        source = sources.get(name)
        if source is not None:
            source.refresh()


def _api_errors() -> AbstractContextManager[None]:
    """Every upload route runs its service call inside this: UploadError
    becomes the typed HTTP error."""
    return answer_errors(UploadError)


async def _allocation_body(request: Request) -> AllocationRequest:
    """The allocation body, capped by what the configured file count could need."""
    cap = upload_rules.allocation_body_cap(
        effective_upload_limits(request.app.state.settings).max_files_per_batch
    )
    declared = request.headers.get("content-length", "")
    if declared.isascii() and declared.isdigit() and int(declared) > cap:
        # Refused on the declared length alone: not one byte of the body is read.
        raise api_error(
            413, "request_too_large", "Request body exceeds the size limit.", retryable=False
        )
    return await json_body(AllocationRequest, cap)(await bounded_body(cap)(request))


@router.post("")
def post_allocation(
    request: Request,
    library: Library = Depends(writable_library),
    body: AllocationRequest = Depends(_allocation_body),
    now: int = Depends(upload_clock),
) -> JSONResponse:
    limits = effective_upload_limits(request.app.state.settings)
    with _api_errors():
        created, response = upload_rules.allocate(
            library,
            limits,
            body,
            now=now,
            default_limit_bytes=request.app.state.settings.storage_limit_default_bytes,
        )
    return JSONResponse(response.model_dump(mode="json"), status_code=201 if created else 200)


@router.post("/known-files", response_model=KnownFilesOut)
def post_known_files(
    library: Library = Depends(current_library),
    body: KnownFilesRequest = Depends(json_body(KnownFilesRequest, 256 * 1024)),
) -> KnownFilesOut:
    """Which of the listed files the caller's library already has, or is waiting on."""
    files = [(entry.sha256, entry.byte_length) for entry in body.files]
    known = library.known_uploaded_files(files)
    named = [entry["track_uuid"] for entry in known if entry["status"] == "in_library"]
    if gone := gone_tracks(library, named):
        known = library.known_uploaded_files(files, gone=gone)
    return KnownFilesOut(known=known)


@router.post("/items/{item_uuid:uuid}/retry", response_model=UploadItemOut)
def retry_upload_item(
    item_uuid: UUID,
    request: Request,
    library: Library = Depends(writable_library),
    body: RetryRequest = Depends(json_body(RetryRequest, 256 * 1024)),
    now: int = Depends(upload_clock),
) -> UploadItemOut:
    with _api_errors():
        item = upload_rules.retry(
            library,
            str(item_uuid),
            body.expected_review_version,
            now=now,
            uploads_root=request.app.state.upload_receipt.uploads_root,
        )
    if item.state == "validating":
        refresh_upload_sources(request.app.state, "upload_check")
    return item


@router.post("/items/{item_uuid:uuid}/commit")
def commit_upload_item(
    item_uuid: UUID,
    request: Request,
    library: Library = Depends(writable_library),
    body: CommitRequest = Depends(json_body(CommitRequest, 256 * 1024)),
    now: int = Depends(upload_clock),
) -> JSONResponse:
    with _api_errors():
        status, item = upload_rules.commit(
            library,
            body,
            str(item_uuid),
            now=now,
            uploads_root=request.app.state.upload_receipt.uploads_root,
        )
    if status == 202:
        refresh_upload_sources(request.app.state, "upload_import")
    return JSONResponse(item.model_dump(mode="json"), status_code=status)


@router.post("/items/{item_uuid:uuid}/resolve-duplicate", response_model=UploadItemOut)
def resolve_upload_duplicate(
    item_uuid: UUID,
    request: Request,
    library: Library = Depends(writable_library),
    body: ResolveDuplicateRequest = Depends(json_body(ResolveDuplicateRequest, 256 * 1024)),
    now: int = Depends(upload_clock),
) -> UploadItemOut:
    with _api_errors():
        return upload_rules.resolve_duplicate(
            library,
            body,
            str(item_uuid),
            now=now,
            uploads_root=request.app.state.upload_receipt.uploads_root,
        )


@router.get("/items/{item_uuid:uuid}/preview", name="preview_upload_item")
def preview_upload_item(
    item_uuid: UUID,
    request: Request,
    library: Library = Depends(current_library),
) -> StreamingResponse:
    """The owner's own review-ready staged file, with Range support."""
    with _api_errors():
        handle, mime = upload_rules.open_preview(
            library, str(item_uuid), request.app.state.upload_receipt.uploads_root
        )
        try:
            # The helper owns the handle and closes it when it raises.
            return ranged_file_response(
                handle,
                media_type=mime,
                range_header=request.headers.get("range"),
                headers=_STAGED_FILE_HEADERS,
                chunk_size=1024 * 1024,
            )
        except HTTPException as exc:
            raise range_not_satisfiable(exc.headers) from None


@router.get("/items/{item_uuid:uuid}/cover")
def get_upload_item_cover(
    item_uuid: UUID,
    request: Request,
    library: Library = Depends(current_library),
) -> Response:
    """The picture inside the owner's own review-ready staged file."""
    state = request.app.state
    uploads_root = state.upload_receipt.uploads_root
    with _api_errors():
        # An item or a picture that is not there is answered at once, not after a wait for a slot.
        if has_no_cover(library, str(item_uuid), uploads_root):
            raise cover_art_not_found()
        with request_slot(state, WorkSource.UPLOAD_COVER, wait_s=UPLOAD_COVER_WAIT_S) as slot:
            # It looks at the item again: the review may have ended during the wait.
            cover = read_upload_cover(library, str(item_uuid), uploads_root, slot)
    if cover is None:
        raise cover_art_not_found()
    return Response(cover.data, media_type=cover.mime, headers=_STAGED_FILE_HEADERS)


@router.get("/items/{item_uuid:uuid}", response_model=UploadItemOut)
def get_upload_item(item_uuid: UUID, library: Library = Depends(current_library)) -> UploadItemOut:
    with _api_errors():
        return upload_rules.get_item(library, str(item_uuid))


@router.get("/usage", response_model=UploadUsageOut)
def get_upload_usage(
    request: Request, library: Library = Depends(current_library)
) -> UploadUsageOut:
    snapshot = request.app.state.work_pool.snapshot()
    with _api_errors():
        return upload_rules.upload_usage(
            library,
            default_limit_bytes=request.app.state.settings.storage_limit_default_bytes,
            background_paused=snapshot.adaptive and snapshot.budget == 0,
        )


@router.get("/{batch_uuid:uuid}", response_model=UploadBatchOut)
def get_upload_batch(
    batch_uuid: UUID, library: Library = Depends(current_library)
) -> UploadBatchOut:
    with _api_errors():
        return upload_rules.get_batch(library, str(batch_uuid))


@router.get("", response_model=UploadBatchPage)
def list_upload_batches(
    after: str | None = Query(None),
    limit: int = Query(25, ge=1, le=100),
    library: Library = Depends(current_library),
) -> UploadBatchPage:
    with _api_errors():
        return upload_rules.list_batches(library, after, limit)


@router.get("/{batch_uuid:uuid}/items", response_model=UploadItemPage)
def list_upload_items(
    batch_uuid: UUID,
    after: str | None = Query(None),
    limit: int = Query(25, ge=1, le=100),
    library: Library = Depends(current_library),
) -> UploadItemPage:
    with _api_errors():
        return upload_rules.list_items(library, str(batch_uuid), after, limit)


@router.delete("/items/{item_uuid:uuid}", response_model=UploadItemOut)
def cancel_upload_item(
    item_uuid: UUID,
    request: Request,
    library: Library = Depends(writable_library),
    now: int = Depends(upload_clock),
) -> UploadItemOut:
    janitor = getattr(request.app.state, "upload_janitor_thread", None)
    with _api_errors():
        return upload_rules.cancel(
            library,
            str(item_uuid),
            now=now,
            tokens=request.app.state.upload_cancel_tokens,
            uploads_root=request.app.state.upload_receipt.uploads_root,
            wake_janitor=janitor.wake if janitor is not None else None,
        )


async def _body(request: Request) -> AsyncIterator[bytes]:
    """The request body as chunks; a client that goes away mid-body is ClientGone."""
    try:
        async for chunk in request.stream():
            yield chunk
    except ClientDisconnect:
        raise ClientGone() from None


@router.put("/items/{item_uuid:uuid}/content", response_model=UploadItemOut)
async def put_upload_content(
    item_uuid: UUID,
    request: Request,
    library: Library = Depends(writable_library),
    now: int = Depends(upload_clock),
) -> UploadItemOut:
    """The raw body is read here, as a stream, never through a body parameter."""
    limits = effective_upload_limits(request.app.state.settings)
    with _api_errors():
        row = await receive_content(
            request.app.state.upload_receipt,
            library,
            limits,
            str(item_uuid),
            _body(request),
            declared_length=request.headers.get("content-length"),
            session_hash=current_principal(request).session_hash,
            now=now,
        )
    if row["state"] == "validating":
        # A refresh queries the database and takes the pool's lock: never on the event loop.
        await anyio.to_thread.run_sync(refresh_upload_sources, request.app.state, "upload_check")
    return await anyio.to_thread.run_sync(upload_rules.item_out, row, library)
