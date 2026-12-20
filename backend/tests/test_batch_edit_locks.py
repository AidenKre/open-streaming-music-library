"""The track locks of ``POST /tracks/batch-edit``: only the caller's tracks get one."""

import uuid
from pathlib import Path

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
