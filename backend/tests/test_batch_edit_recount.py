"""``POST /tracks/batch-edit`` looks at each album and artist it touches once per
batch, not once per track, and reads its tracks in one go before it changes the first:
the save holds the database write lock."""

import sqlite3
import threading
import uuid
from collections import Counter
from collections.abc import Callable
from itertools import takewhile
from pathlib import Path
from sqlite3 import Connection

import pytest

from app.database.database import Database
from app.models.batch_edit import TrackBatchEditRequest
from tests.batch_edit_rig import Body, Rig
from tests.conftest import AppClient
from tests.rows import must, track_of
from tests.sqlite_helpers import sql_rows, trace_connections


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
    # Without an album of that name the save would rename the tracks' own album instead.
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


def _changes_the_library(statement: str) -> bool:
    """Whether the statement writes anything but the batch's own receipt."""
    writes = statement.startswith(("INSERT", "UPDATE", "DELETE"))
    return writes and "operation_receipts" not in statement


class _StatementsOfThisThread(list[str]):
    """Keeps only what the thread that made the list appends: the app's background
    threads open connections too."""

    def __init__(self) -> None:
        super().__init__()
        self._thread = threading.get_ident()

    def append(self, statement: str) -> None:
        if threading.get_ident() == self._thread:
            super().append(statement)


def _read_on_another_thread(rig: Rig, times: int) -> None:
    def read() -> None:
        for _ in range(times):
            sql_rows(rig.db, "SELECT 1")

    other = threading.Thread(target=read)
    other.start()
    other.join()


@pytest.mark.parametrize(
    "edit",
    [{"genre": "Rock"}, {"album": "OKNOTOK"}, {"new_artist_name": "Zoot"}],
    ids=["field", "album", "merge"],
)
def test_the_checks_of_a_batch_read_its_tracks_in_one_go(
    app_client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, edit: Body
) -> None:
    rig = Rig(app_client, tmp_path)
    theirs = rig.add("Theirs", artist="Zoot", album="Zoot Allures")
    if "new_artist_name" in edit:
        edit = edit | {"expected_merge_artist_id": theirs.metadata.artist_id}
    statements = _StatementsOfThisThread()
    monkeypatch.setattr(
        "app.database.core.sqlite3.connect", trace_connections(sqlite3.connect, statements)
    )

    def before_the_first_write(artist: str, count: int) -> tuple[int, int]:
        """The statements of a plan, and of a save up to its first change."""
        tracks = [rig.add(f"{artist} {n}", artist=artist, album=artist) for n in range(count)]
        target = {"artist_id": tracks[0].metadata.artist_id} if "new_artist_name" in edit else {}
        request = TrackBatchEditRequest(**rig.body(tracks, **target, **edit))
        statements.clear()
        _read_on_another_thread(rig, count)
        assert len(rig.db.plan_batch_edit(request, owner_id=rig.owner)) == count
        plan = len(statements)
        statements.clear()
        _read_on_another_thread(rig, count)
        saved = rig.db.apply_batch_metadata_edit(request, owner_id=rig.owner, now=1)
        assert len(saved.tracks) == count
        return plan, len(list(takewhile(lambda s: not _changes_the_library(s), statements)))

    few, many = before_the_first_write("Radiohead", 2), before_the_first_write("Portishead", 9)

    assert few == many
    assert min(few) > 0
