"""The track locks of ``POST /tracks/batch-edit``: only the caller's tracks get
one, and a batch does not wait for a busy one without limit."""

import threading
import uuid
from pathlib import Path

import pytest

from app.routers import batch_edit as batch_edit_router
from tests.conftest import AppClient
from tests.owned_database import add_test_user
from tests.rows import must, track_of


def test_a_foreign_or_unknown_uuid_in_a_batch_creates_no_track_lock(
    app_client: AppClient, tmp_path: Path
) -> None:
    db = app_client.app.state.database
    owner = app_client.app.state.admin_library.owner_id
    sam = add_test_user(db, "sam")
    mine = track_of(tmp_path / "music" / "admin" / "mine.flac", "Mine", album="OK Computer")
    sams = track_of(tmp_path / "music" / "sam" / "sams.flac", "Sams", album="OK Computer")
    assert db.add_track(mine, owner_id=owner)
    assert db.add_track(sams, owner_id=sam)
    stored = must(db.get_track_by_uuid(mine.uuid_id, owner_id=owner))
    unknown = str(uuid.uuid4())

    response = app_client.post(
        "/tracks/batch-edit",
        json={
            "batch_id": str(uuid.uuid4()),
            "album_id": stored.metadata.album_id,
            "genre": "Rock",
            "tracks": [
                {"uuid_id": u, "base_revision": stored.revision}
                for u in (mine.uuid_id, sams.uuid_id, unknown)
            ],
        },
    )

    assert response.status_code == 404, response.text
    assert response.json()["detail"] == "Track not found"
    locks = app_client.app.state.track_locks
    assert mine.uuid_id in locks
    assert sams.uuid_id not in locks
    assert unknown not in locks


def test_a_batch_with_a_busy_track_answers_server_busy_and_frees_the_other_locks(
    app_client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db = app_client.app.state.database
    owner = app_client.app.state.admin_library.owner_id
    added = [
        track_of(tmp_path / "music" / "admin" / f"{name}.flac", name, album="OK Computer")
        for name in ("Airbag", "Lucky", "Electioneering")
    ]
    for track in added:
        assert db.add_track(track, owner_id=owner)
    stored = [must(db.get_track_by_uuid(t.uuid_id, owner_id=owner)) for t in added]
    first, busy, last = sorted(t.uuid_id for t in stored)
    locks = app_client.app.state.track_locks
    monkeypatch.setattr(batch_edit_router, "TAG_EDIT_SLOT_WAIT_S", 0.05)
    held = locks.lock_for(busy)
    assert held.acquire(blocking=False)
    # Frees the track if the batch waits for it anyway, so that the test ends.
    unstick = threading.Timer(5, held.release)
    unstick.start()

    response = app_client.post(
        "/tracks/batch-edit",
        json={
            "batch_id": str(uuid.uuid4()),
            "album_id": stored[0].metadata.album_id,
            "genre": "Rock",
            "tracks": [{"uuid_id": t.uuid_id, "base_revision": t.revision} for t in stored],
        },
    )
    unstick.cancel()

    assert response.status_code == 503, response.text
    detail = response.json()["detail"]
    assert (detail["error"], detail["retryable"]) == ("server_busy", True)
    assert held.locked()
    assert not locks.lock_for(first).locked()
    assert not locks.lock_for(last).locked()
    assert [must(db.get_track_by_uuid(t.uuid_id, owner_id=owner)) for t in added] == stored
    held.release()
