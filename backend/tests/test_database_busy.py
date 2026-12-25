"""One busy answer on every route: 503 ``database_busy`` with ``Retry-After: 1``.

A write that cannot get SQLite's write lock is tested over HTTP with a second
connection holding the lock. A read is not blocked by a held write lock in WAL
mode, so each read route gets the error injected into the read it makes.
Anything that is not a busy database stays a 500.
"""

import os
import sqlite3
from collections.abc import Callable, Iterator
from typing import NoReturn, Unpack

import httpx
import pytest
from fastapi.testclient import TestClient

from app.database import core as database_core
from app.database.database import Database
from app.models.track import Track
from tests.conftest import AppClient, _OpenOptions
from tests.jobs_api_fixtures import _post_job
from tests.rows import MARKER, library_track
from tests.sqlite_helpers import sqlite_error

BUSY_BODY = {
    "detail": {
        "error": "database_busy",
        "message": "The server is busy. Try again in a moment.",
        "retryable": True,
        "retry_after_s": 1,
    }
}

LISTEN_EVENT = {
    "event_uuid": "7a1f0d2e-1b2c-4d3e-8f4a-5b6c7d8e9f01",
    "kind": "listen",
    "entity_type": "track",
    "entity_ref": "t",
    "occurred_at": 1,
    "seconds_played": 1.0,
    "track_length": 2.0,
}


def assert_busy(response: httpx.Response) -> None:
    assert response.status_code == 503
    assert response.headers["Retry-After"] == "1"
    assert response.json() == BUSY_BODY


@pytest.fixture
def write_lock_held(
    module_app_client: AppClient, monkeypatch: pytest.MonkeyPatch
) -> Iterator[None]:
    """Another connection holds the write lock, and a server connection gives
    up on it at once instead of after five seconds."""
    real_open = database_core.open_connection

    def short_wait(
        path: str | os.PathLike[str], **kwargs: Unpack[_OpenOptions]
    ) -> sqlite3.Connection:
        kwargs["timeout"] = 0.0
        return real_open(path, **kwargs)

    monkeypatch.setattr(database_core, "open_connection", short_wait)
    conn = sqlite3.connect(module_app_client.app.state.database.context.database_path)
    conn.execute("BEGIN IMMEDIATE")
    yield
    conn.rollback()
    conn.close()


@pytest.fixture(scope="module")
def seeded() -> dict[str, Track]:
    """The track the module app is seeded with."""
    return {}


@pytest.fixture(scope="module")
def module_app_seed(seeded: dict[str, Track]) -> Callable[[AppClient], None]:
    def seed(client: AppClient) -> None:
        library = client.app.state.admin_library
        seeded["track"] = library_track(
            library, library.root / "Radiohead" / "Airbag.flac", title="Airbag", write=MARKER
        )

    return seed


@pytest.fixture
def track(module_app_client: AppClient, seeded: dict[str, Track]) -> Track:
    return seeded["track"]


def _fail_with(
    monkeypatch: pytest.MonkeyPatch, method: str, message: str = "database is locked"
) -> None:
    def fail(self: Database, *args: object, **kwargs: object) -> NoReturn:
        raise sqlite_error(message)

    monkeypatch.setattr(Database, method, fail)


def test_a_track_edit_with_the_write_lock_held_answers_database_busy(
    module_app_client: AppClient, track: Track, write_lock_held: None
) -> None:
    response = module_app_client.patch(
        f"/tracks/{track.uuid_id}",
        json={"title": "New", "base_revision": track.revision, "write_mode": "db_only"},
    )

    assert_busy(response)


def test_a_history_write_with_the_write_lock_held_answers_database_busy(
    module_app_client: AppClient, write_lock_held: None
) -> None:
    assert_busy(module_app_client.post("/history", json={"events": [LISTEN_EVENT]}))


@pytest.mark.parametrize(
    ("method", "path"),
    [
        ("get_tracks_count", "/tracks"),
        ("get_artists_count", "/artists"),
        ("get_albums_count", "/albums"),
        ("get_search_results", "/search?q=song"),
        ("list_conversion_jobs", "/jobs"),
        ("get_owned_cover_art", "/cover_art/1"),
        ("list_upload_batches", "/tracks/uploads"),
        ("get_history_changes", "/history/changes"),
    ],
)
def test_a_read_that_meets_a_busy_database_answers_database_busy(
    module_app_client: AppClient, monkeypatch: pytest.MonkeyPatch, method: str, path: str
) -> None:
    _fail_with(monkeypatch, method)

    assert_busy(module_app_client.get(path))


def test_a_job_request_that_meets_a_busy_database_answers_database_busy(
    module_app_client: AppClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    from app.services.conversion import ConversionOrchestrator

    def fail(*args: object, **kwargs: object) -> NoReturn:
        raise sqlite_error("database is locked")

    monkeypatch.setattr(ConversionOrchestrator, "enqueue", fail)
    track_uuid = "00000000-0000-4000-8000-000000000001"

    response = _post_job(module_app_client, track_uuid, "aac", 1, 192)

    assert_busy(response)


def test_a_sign_in_check_that_meets_a_busy_database_answers_database_busy(
    module_app_client: AppClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    _fail_with(monkeypatch, "get_live_session")

    response = module_app_client.get("/artists")

    assert_busy(response)
    assert (
        response.headers["X-Server-Instance-Id"] == module_app_client.app.state.server_instance_id
    )


def test_a_sign_in_check_fault_that_is_not_busy_is_not_answered_as_busy(
    module_app_client: AppClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    _fail_with(monkeypatch, "get_live_session", "database disk image is malformed")

    with pytest.raises(sqlite3.OperationalError, match="malformed"):
        module_app_client.get("/artists")


def test_a_busy_error_from_the_route_behind_the_sign_in_check_still_reaches_the_handler(
    module_app_client: AppClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    _fail_with(monkeypatch, "get_artists_count")
    reached: list[BaseException] = []
    from app.core import api_errors

    real = api_errors.is_sqlite_busy

    def spy(exc: BaseException) -> bool:
        reached.append(exc)
        return real(exc)

    monkeypatch.setattr(api_errors, "is_sqlite_busy", spy)

    response = module_app_client.get("/artists")

    assert_busy(response)
    assert (
        response.headers["X-Server-Instance-Id"] == module_app_client.app.state.server_instance_id
    )
    assert len(reached) == 1


@pytest.fixture
def lenient_client(module_app_client: AppClient) -> TestClient:
    """The signed-in client, but one that turns a fault the server re-raises
    into the plain 500 a real client receives."""
    from fastapi.testclient import TestClient

    return TestClient(
        module_app_client.app,
        raise_server_exceptions=False,
        headers=dict(module_app_client.headers),
    )


@pytest.mark.parametrize(
    "message",
    ["database disk image is malformed", "no such table: tracks", "disk I/O error"],
)
def test_a_database_fault_that_is_not_busy_answers_a_plain_500_and_reaches_the_server(
    module_app_client: AppClient,
    lenient_client: TestClient,
    monkeypatch: pytest.MonkeyPatch,
    message: str,
) -> None:
    _fail_with(monkeypatch, "get_artists_count", message)

    response = lenient_client.get("/artists")

    assert response.status_code == 500
    assert response.text == "Internal Server Error"
    assert "Retry-After" not in response.headers
    with pytest.raises(sqlite3.OperationalError, match=message):
        module_app_client.get("/artists")


@pytest.mark.parametrize(
    ("method", "request_args"),
    [
        ("get_history_changes", ("get", "/history/changes", {})),
        ("insert_history_events", ("post", "/history", {"json": {"events": [LISTEN_EVENT]}})),
    ],
)
def test_a_history_route_answers_500_for_a_fault_that_is_not_busy(
    lenient_client: TestClient,
    monkeypatch: pytest.MonkeyPatch,
    method: str,
    request_args: tuple[str, str, dict[str, object]],
) -> None:
    _fail_with(monkeypatch, method, "database disk image is malformed")
    verb, path, kwargs = request_args

    response = getattr(lenient_client, verb)(path, **kwargs)

    assert response.status_code == 500
    assert "history_unavailable" not in response.text
    assert "Retry-After" not in response.headers


def test_the_tag_edit_pending_swap_answer_is_not_a_busy_answer(
    module_app_client: AppClient, track: Track, monkeypatch: pytest.MonkeyPatch
) -> None:
    from app.services.track_editor import MasterSwapPending, TrackEditor

    def fail(*args: object, **kwargs: object) -> NoReturn:
        raise MasterSwapPending(track.revision + 1)

    monkeypatch.setattr(TrackEditor, "apply_edit", fail)

    response = module_app_client.patch(
        f"/tracks/{track.uuid_id}",
        json={"title": "New", "base_revision": track.revision, "write_mode": "db_only"},
    )

    assert response.status_code == 200
    assert response.json() == {
        "uuid_id": track.uuid_id,
        "revision": track.revision + 1,
        "master_written": False,
        "master_pending": True,
    }
    assert "Retry-After" not in response.headers
