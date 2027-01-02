"""One read of the changes is one moment of the library."""

import sqlite3
from collections.abc import Iterator
from contextlib import contextmanager
from pathlib import Path

import pytest

from tests.owned_database import OwnedTestDatabase
from tests.rows import track_of
from tests.track_removal import delete_track


def _delete_before_read(
    db: OwnedTestDatabase, monkeypatch: pytest.MonkeyPatch, read: int, uuid_id: str
) -> list[bool]:
    """Another connection deletes ``uuid_id`` just before the ``read``-th SELECT of
    the next connection ``db`` opens. The list takes what the deletion answered."""
    deleted: list[bool] = []
    real_connection = db._connection
    reads = 0

    def on_statement(statement: str) -> None:
        nonlocal reads
        if statement.startswith("SELECT"):
            reads += 1
            if reads == read:
                deleted.append(delete_track(db, uuid_id))

    @contextmanager
    def watched(*, timeout: float) -> Iterator[sqlite3.Connection]:
        monkeypatch.setattr(db, "_connection", real_connection)
        with real_connection(timeout=timeout) as conn:
            conn.set_trace_callback(on_statement)
            yield conn

    monkeypatch.setattr(db, "_connection", watched)
    return deleted


def _page(db: OwnedTestDatabase, after: int) -> tuple[list[tuple[str, str]], int, int | None]:
    changes, latest, next_cursor = db.get_changes(after_revision=after, limit=3)
    return [(c.type, c.uuid_id) for c in changes], latest, next_cursor


@pytest.mark.parametrize("read", [2, 3])
def test_a_deletion_between_the_steps_of_a_read_arrives_with_the_next_read(
    db: OwnedTestDatabase, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, read: int
) -> None:
    a, b, c, d = (track_of(tmp_path / f"{name}.flac", name) for name in "abcd")
    for track in (a, b, c, d):
        assert db.add_track(track)
    deleted = _delete_before_read(db, monkeypatch, read, b.uuid_id)

    first = _page(db, 0)

    assert deleted == [True]
    assert first == ([("upsert", a.uuid_id), ("upsert", b.uuid_id), ("upsert", c.uuid_id)], 4, 3)
    assert _page(db, 3) == ([("upsert", d.uuid_id), ("delete", b.uuid_id)], 5, None)
