from fastapi import APIRouter, Depends, Query

from app.core.api_errors import api_error
from app.core.bounded_body import LARGE_JSON_BODY_LIMIT, json_body
from app.core.sqlite_limits import SQLITE_INTEGER_MAX
from app.database.history import HistoryEventConflict
from app.library import Library, current_library
from app.models.change_stream import ChangeStreamAnswer
from app.models.history import GetHistoryChangesResponse, PostHistoryRequest
from app.routers.start_marks import compare_start_mark

router = APIRouter(prefix="/history")


@router.get("/changes", response_model=GetHistoryChangesResponse)
def get_history_changes(
    after: int = Query(0, ge=0, le=SQLITE_INTEGER_MAX),
    limit: int = Query(200, ge=1, le=1000),
    library: Library = Depends(current_library),
    server: ChangeStreamAnswer = Depends(compare_start_mark),
) -> GetHistoryChangesResponse:
    events, latest_revision, next_cursor = library.get_history_changes(after, limit)
    return GetHistoryChangesResponse(
        events=[] if server.restored else events,
        nextCursor=None if server.restored else next_cursor,
        latestRevision=latest_revision,
        startMark=server.startMark,
        restored=server.restored,
    )


@router.post("", response_model=None)
def post_history(
    library: Library = Depends(current_library),
    body: PostHistoryRequest = Depends(json_body(PostHistoryRequest, LARGE_JSON_BODY_LIMIT)),
) -> dict[str, list[str]]:
    try:
        acknowledged = library.insert_history_events(body.events)
    except HistoryEventConflict as exc:
        raise api_error(
            409,
            "history_event_conflict",
            "An event with this ID already has different values.",
            retryable=False,
            conflicting_event_uuids=exc.event_uuids,
        ) from exc
    return {"acknowledged": acknowledged}
