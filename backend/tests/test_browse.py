"""The change-stream read logs a fault once, in one place.

A busy database during a sync read is an ordinary, retryable answer (503) and
is not an error in the operator's log; any other database fault is answered
with a 500 and logged once at ERROR, naming the revision and the error class.
"""

import contextlib
import logging
import sqlite3
import sys

import pytest
from fastapi.testclient import TestClient

from tests.conftest import AppClient
from tests.sqlite_helpers import sqlite_error


def _client_with_failing_connection(
    app_client: AppClient, monkeypatch: pytest.MonkeyPatch, error: sqlite3.Error
) -> TestClient:
    database = app_client.app.state.database
    real_connection = database._connection

    def failing_connection(
        *args: object, **kwargs: object
    ) -> contextlib.AbstractContextManager[sqlite3.Connection]:
        # Only the change-stream read fails; sign-in and the rest of the app
        # still reach the database.
        if sys._getframe(1).f_code.co_name == "get_changes":
            raise error
        return real_connection(*args, **kwargs)

    monkeypatch.setattr(database, "_connection", failing_connection)
    quiet = TestClient(app_client.app, raise_server_exceptions=False)
    quiet.headers.update({"Authorization": app_client.headers["Authorization"]})
    return quiet


def _errors(caplog: pytest.LogCaptureFixture) -> list[logging.LogRecord]:
    return [r for r in caplog.records if r.levelno >= logging.ERROR]


def test_a_busy_sync_read_answers_503_and_logs_no_error(
    app_client: AppClient, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    client = _client_with_failing_connection(
        app_client, monkeypatch, sqlite_error("database is locked")
    )

    with caplog.at_level(logging.DEBUG):
        response = client.get("/changes", params={"after_revision": 7})

    assert response.status_code == 503, response.text
    assert _errors(caplog) == []


def test_another_database_fault_is_logged_once_naming_revision_and_class(
    app_client: AppClient, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    client = _client_with_failing_connection(
        app_client, monkeypatch, sqlite3.DatabaseError("disk I/O error")
    )

    with caplog.at_level(logging.DEBUG):
        response = client.get("/changes", params={"after_revision": 7})

    assert response.status_code == 500, response.text
    errors = _errors(caplog)
    assert len(errors) == 1, [r.getMessage() for r in errors]
    assert errors[0].getMessage() == ("change stream read failed after revision 7: DatabaseError")
