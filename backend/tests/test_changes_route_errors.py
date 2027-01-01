"""What GET /changes answers when its read fails.

A busy database answers the shared 503 (code, Retry-After, retryable) so the
app retries its sync pass. Any other fault is left to the server, which answers
its plain 500 and logs the traceback.
"""

import logging
from typing import NoReturn

import pytest
from fastapi.testclient import TestClient

from app.core.api_errors import database_busy_error
from tests.conftest import AppClient
from tests.sqlite_helpers import sqlite_error


def _quiet_client(client: AppClient) -> TestClient:
    """The same started app, answering an unhandled error with a 500 instead
    of raising it into the test."""
    quiet = TestClient(client.app, raise_server_exceptions=False)
    quiet.headers.update({"Authorization": client.headers["Authorization"]})
    return quiet


def _library_get_changes_raises(
    monkeypatch: pytest.MonkeyPatch, client: AppClient, error: Exception
) -> list[dict[str, object]]:
    calls: list[dict[str, object]] = []

    def fake(*args: object, **kwargs: object) -> NoReturn:
        calls.append(kwargs)
        raise error

    monkeypatch.setattr(client.app.state.database, "get_changes", fake)
    return calls


def test_only_a_sync_fault_that_is_not_busy_reaches_the_server(
    app_client: AppClient, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    caplog.set_level(logging.ERROR)
    quiet = _quiet_client(app_client)
    calls = _library_get_changes_raises(monkeypatch, app_client, sqlite_error("database is locked"))

    busy = quiet.get("/changes")

    assert calls
    assert busy.status_code == 503, busy.text
    assert busy.headers["Retry-After"] == "1"
    assert busy.json() == {"detail": database_busy_error().detail}

    _library_get_changes_raises(monkeypatch, app_client, RuntimeError("boom"))

    failed = quiet.get("/changes")

    assert failed.status_code == 500
    assert failed.text == "Internal Server Error"
    # The server logs what reaches it, with the traceback; a line of the app's
    # own would report the fault a second time.
    with pytest.raises(RuntimeError, match="boom"):
        app_client.get("/changes")
    assert [r.getMessage() for r in caplog.records if r.levelno >= logging.ERROR] == []
