"""``POST /tracks/batch-edit`` looks at each album and artist it touches once per
batch, not once per track: the save holds the database write lock."""

import uuid
from collections import Counter
from collections.abc import Callable
from pathlib import Path
from sqlite3 import Connection

import pytest

from app.database.database import Database
from tests.conftest import AppClient
from tests.rows import must, track_of


def test_a_batch_of_many_tracks_reconciles_each_parent_once(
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
    # The tracks go into an album that is there: one that is not would be their own, renamed.
    there = track_of(
        tmp_path / "music" / "admin" / "Creep.flac",
        "Creep",
        artist="On a Friday",
        album="Pablo Honey",
    )
    assert db.add_track(there, owner_id=owner)
    stored = [must(db.get_track_by_uuid(t.uuid_id, owner_id=owner)) for t in added]
    old = stored[0].metadata
    calls: Counter[tuple[str, int | None]] = Counter()

    def counted(name: str) -> None:
        real: Callable[[Connection, int | None], None] = getattr(Database, name)

        def spy(conn: Connection, row_id: int | None) -> None:
            calls[name, row_id] += 1
            real(conn, row_id)

        monkeypatch.setattr(Database, name, staticmethod(spy))

    for name in ("_recompute_named_album_year", "_orphan_gc_album", "_orphan_gc_artist"):
        counted(name)

    response = app_client.post(
        "/tracks/batch-edit",
        json={
            "batch_id": str(uuid.uuid4()),
            "album_id": old.album_id,
            "artist": "On a Friday",
            "album": "Pablo Honey",
            "year": 1993,
            "tracks": [{"uuid_id": t.uuid_id, "base_revision": t.revision} for t in stored],
        },
    )

    assert response.status_code == 200, response.text
    new = must(db.get_track_by_uuid(added[0].uuid_id, owner_id=owner)).metadata
    assert calls == {
        ("_orphan_gc_album", old.album_id): 1,
        ("_orphan_gc_artist", old.artist_id): 1,
        ("_recompute_named_album_year", old.album_id): 1,
        ("_recompute_named_album_year", new.album_id): 1,
    }
