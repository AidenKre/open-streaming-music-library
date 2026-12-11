"""Deletion API: /tracks/deletions/..."""

import logging
import time
from contextlib import AbstractContextManager
from uuid import UUID

from fastapi import APIRouter, Depends, Query, Request
from fastapi.responses import JSONResponse

from app.core.api_errors import answer_errors
from app.core.bounded_body import json_body
from app.library import Library, current_library
from app.models.deletions import (
    DeletionJobOut,
    DeletionJobPage,
    DeletionJobRequest,
    DeletionPreviewRequest,
    DeletionPreviewResponse,
)
from app.services import deletions as deletion_rules
from app.services.deletion_errors import DeletionError, library_delete_disabled

DELETION_BODY_LIMIT = 64 * 1024

router = APIRouter(prefix="/tracks/deletions")


def deletion_clock() -> int:
    return int(time.time())


def _api_errors() -> AbstractContextManager[None]:
    """Service calls run inside this: DeletionError becomes the typed HTTP error."""
    return answer_errors(DeletionError)


logger = logging.getLogger(__name__)


def _wake_deletion_worker(request: Request) -> None:
    """``main.py`` sets app.state.deletion_worker at start-up; job
    creation tells it there is work."""
    worker = getattr(request.app.state, "deletion_worker", None)
    if worker is not None:
        try:
            worker.wake()
        # Reason: The job is already committed; a failed wake never fails the request.
        except Exception as exc:  # noqa: BLE001
            logger.warning("deletion worker wake failed: %s", type(exc).__name__)


def require_library_delete_enabled(request: Request) -> None:
    """The operator switch: answers before any database access or body read."""
    if not request.app.state.settings.library_delete_enabled:
        raise library_delete_disabled().to_http()


@router.post(
    "/preview",
    dependencies=[Depends(require_library_delete_enabled)],
    response_model=DeletionPreviewResponse,
)
def preview_deletion(
    library: Library = Depends(current_library),
    body: DeletionPreviewRequest = Depends(json_body(DeletionPreviewRequest, DELETION_BODY_LIMIT)),
) -> DeletionPreviewResponse:
    return deletion_rules.preview(library, body)


@router.post("", dependencies=[Depends(require_library_delete_enabled)])
def create_deletion(
    request: Request,
    library: Library = Depends(current_library),
    body: DeletionJobRequest = Depends(json_body(DeletionJobRequest, DELETION_BODY_LIMIT)),
    now: int = Depends(deletion_clock),
) -> JSONResponse:
    with _api_errors():
        created, job = deletion_rules.create_job(library, body, now=now)
    if created:
        _wake_deletion_worker(request)
    return JSONResponse(job.model_dump(mode="json"), status_code=202)


@router.get("/{operation_uuid:uuid}", response_model=DeletionJobOut)
def get_deletion_job(
    operation_uuid: UUID,
    library: Library = Depends(current_library),
) -> DeletionJobOut:
    """Readable with the switch off, so accepted jobs stay inspectable."""
    with _api_errors():
        return deletion_rules.get_job(library, str(operation_uuid))


@router.get("", response_model=DeletionJobPage)
def list_deletions(
    after: str | None = Query(None),
    limit: int = Query(25, ge=1, le=100),
    unfinished: bool = Query(False),
    library: Library = Depends(current_library),
) -> DeletionJobPage:
    """Keyset page of the caller's jobs (only the unfinished ones with
    ``unfinished=true``); readable with the switch off."""
    return deletion_rules.list_jobs(library, after, limit, unfinished=unfinished)
