"""GET /changes answers a database error itself.

A busy database answers the shared 503 (code, Retry-After, retryable) so the
app retries its sync pass; any other fault is answered with the plain 500 and
logged once at ERROR with its type.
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


def test_a_busy_database_answers_503_with_retry_after(
    app_client: AppClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    calls = _library_get_changes_raises(monkeypatch, app_client, sqlite_error("database is locked"))

    response = _quiet_client(app_client).get("/changes")

    assert calls
    assert response.status_code == 503, response.text
    assert response.headers["Retry-After"] == "1"
    assert response.json() == {"detail": database_busy_error().detail}


def test_another_fault_is_not_turned_into_a_text_without_a_log_line(
    app_client: AppClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    _library_get_changes_raises(monkeypatch, app_client, RuntimeError("boom"))

    response = _quiet_client(app_client).get("/changes")

    assert response.status_code == 500
    assert "Failed to fetch changes" not in response.text


def test_another_fault_is_answered_500_and_logged_once_with_its_type(
    app_client: AppClient, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    _library_get_changes_raises(monkeypatch, app_client, RuntimeError("boom"))
    loud = TestClient(app_client.app, raise_server_exceptions=True)
    loud.headers.update({"Authorization": app_client.headers["Authorization"]})

    with caplog.at_level(logging.ERROR):
        response = loud.get("/changes")

    assert response.status_code == 500
    errors = [r for r in caplog.records if r.levelno >= logging.ERROR]
    assert len(errors) == 1
    assert "RuntimeError" in errors[0].getMessage()
