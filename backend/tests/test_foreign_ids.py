"""The admin gets no exception for another user's track; warming, /changes and
history changes hold only the caller's rows.

``test_foreign_id_matrix.py`` probes each route's IDs as a user who is not the admin.
These tests send no credentials: every request acts as the master admin (``current_library``).
The other user exists only as rows a test creates.
"""

import uuid
from pathlib import Path
from typing import TypedDict

import httpx
import pytest

from app.library import Library
from app.models import Track
from app.models.history import HistoryEvent
from app.services.encoder_coordinator import PrefetchOutcome
from tests.conftest import AppClient
from tests.owned_database import add_test_user
from tests.rows import MARKER, library_track
from tests.sqlite_helpers import sql_rows

TwoUsers = tuple[AppClient, Track, Track]


class _EventBody(TypedDict):
    event_uuid: str
    kind: str
    entity_type: str
    entity_ref: str
    occurred_at: int
    seconds_played: float
    track_length: float


@pytest.fixture
def two_users(app_client: AppClient, tmp_path: Path) -> TwoUsers:
    """The admin and sam both own "Radiohead / OK Computer"."""
    db = app_client.app.state.database
    sam = Library(db, add_test_user(db, "sam"))
    mine = library_track(
        app_client.app.state.admin_library,
        tmp_path / "music" / "admin" / "Airbag.flac",
        title="Airbag",
        artist="Radiohead",
        album="OK Computer",
        write=MARKER,
    )
    theirs = library_track(
        sam,
        tmp_path / "music" / "sam" / "Lucky.flac",
        title="Lucky",
        artist="Radiohead",
        album="OK Computer",
        write=MARKER,
    )
    return app_client, mine, theirs


@pytest.mark.parametrize(
    ("method", "path", "body"),
    [
        ("GET", "", None),
        ("GET", "/stream?quality=original", None),
        ("PATCH", "", {"title": "Stolen"}),
        ("PATCH", "", {"title": "Stolen", "write_mode": "db_and_master"}),
    ],
    ids=["read", "stream", "edit", "edit with the file"],
)
def test_the_admin_finds_no_track_of_another_user(
    two_users: TwoUsers, method: str, path: str, body: dict[str, str] | None
) -> None:
    client, _, theirs = two_users
    sent = None if body is None else {"base_revision": theirs.revision, **body}

    r = client.request(method, f"/tracks/{theirs.uuid_id}{path}", json=sent)

    assert r.status_code == 404, r.text
    assert sql_rows(
        client, "SELECT title FROM trackmetadata WHERE uuid_id = ?", (theirs.uuid_id,)
    ) == [("Lucky",)]


# ── warming and changes: only the caller's rows ─────────────────────────────


def test_default_quality_warming_iterates_only_the_admins_tracks(two_users: TwoUsers) -> None:
    client, mine, _ = two_users

    assert list(client.app.state.encoder_coordinator.all_uuids_fn()) == [mine.uuid_id]


def test_changes_list_only_the_callers_tracks_with_the_callers_latest_revision(
    two_users: TwoUsers,
) -> None:
    client, mine, _ = two_users
    my_revision = client.app.state.admin_library.get_track_by_uuid(mine.uuid_id).revision

    body = client.get("/changes", params={"after_revision": 0}).json()

    assert [c["uuid_id"] for c in body["changes"]] == [mine.uuid_id]
    assert body["latestRevision"] == my_revision


# ── history ──────────────────────────────────────────────────────────────────


def _history_event() -> _EventBody:
    return {
        "event_uuid": str(uuid.uuid4()),
        "kind": "listen",
        "entity_type": "track",
        "entity_ref": "t",
        "occurred_at": 1,
        "seconds_played": 1.0,
        "track_length": 2.0,
    }


def _sam_library(client: AppClient) -> Library:
    db = client.app.state.database
    [(sam,)] = sql_rows(client, "SELECT id FROM users WHERE username_key = 'sam'")
    return Library(db, sam)


def test_history_changes_list_only_the_callers_events(two_users: TwoUsers) -> None:
    client, _, _ = two_users
    mine = _history_event()
    assert client.post("/history", json={"events": [mine]}).status_code == 200
    _sam_library(client).insert_history_events([HistoryEvent(**_history_event())])

    body = client.get("/history/changes").json()

    assert [e["event_uuid"] for e in body["events"]] == [mine["event_uuid"]]
    assert body["latestRevision"] == body["events"][0]["revision"]


# ── warm ─────────────────────────────────────────────────────────────────────


class _RecordingCoordinator:
    """Stands in for the encoder: records what warm enqueues."""

    def __init__(self) -> None:
        self.enqueued: list[str] = []

    def enqueue_prefetch(self, uuids: list[str], quality: str) -> list[PrefetchOutcome]:
        self.enqueued.extend(uuids)
        return [PrefetchOutcome.QUEUED for _ in uuids]

    def shutdown(self) -> None:
        pass


def _warm(client: AppClient, uuids: list[str], **body: int) -> httpx.Response:
    return client.post(
        "/tracks/warm",
        json={
            "quality": "128",
            "track_uuids": uuids,
            **body,
        },
    )


def test_warm_filters_the_requested_window_not_the_whole_list(two_users: TwoUsers) -> None:
    client, mine, theirs = two_users
    coordinator = _RecordingCoordinator()
    client.app.state.encoder_coordinator = coordinator

    body = _warm(client, [theirs.uuid_id, mine.uuid_id], count=1).json()

    assert coordinator.enqueued == []
    assert (body["prefetch_queued"], body["prefetch_skipped"]) == (0, 0)
