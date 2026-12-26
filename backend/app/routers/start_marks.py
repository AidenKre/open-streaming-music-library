"""The start mark in a question about changes, for each route that answers one."""

from fastapi import Query, Request

from app.models.change_stream import ChangeStreamAnswer


def compare_start_mark(
    request: Request, start_mark: str | None = Query(None)
) -> ChangeStreamAnswer:
    """The mark of this run, and whether the server has forgotten the one the client
    stored (``start_mark``; None: it stored none)."""
    newest, is_known = request.app.state.database.compare_start_mark(start_mark)
    return ChangeStreamAnswer(startMark=newest, restored=start_mark is not None and not is_known)
