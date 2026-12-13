"""A track marked "cover art unusable" never also has cover art: the mark changes
nothing for a track with art, the schema refuses the pair, and gaining art
clears the mark."""

from __future__ import annotations

import sqlite3
from pathlib import Path

import pytest

from app.core.invariant import not_none
from app.database.database import DatabaseContext
from app.models.track import Track
from app.models.track_meta_data import TrackMetaData
from tests.owned_database import OwnedTestDatabase


def _setup(tmp_path: Path) -> tuple[OwnedTestDatabase, Track]:
    db = OwnedTestDatabase(
        context=DatabaseContext(
            database_path=tmp_path / "database.db",
            init_sql_path=Path(__file__).parent.parent / "app" / "database" / "init.sql",
        )
    )
    db.initialize()
    track = Track(
        file_path=tmp_path / "a.mp3",
        metadata=TrackMetaData(
            title="A", artist="Artist", codec="mp3", duration=1.0, has_album_art=True
        ),
    )
    track.file_path.write_bytes(b"audio")
    assert db.add_track(track)
    return db, track


def _art_row(db: OwnedTestDatabase) -> int:
    conn = sqlite3.connect(db.context.database_path)
    try:
        cursor = conn.execute(
            "INSERT INTO cover_arts (sha256, phash, phash_prefix, file_path) VALUES (?, ?, ?, ?)",
            ("a" * 64, "0" * 16, "0000", "x.jpg"),
        )
        conn.commit()
        return not_none(cursor.lastrowid, "the cover art's id")
    finally:
        conn.close()


def _state(db: OwnedTestDatabase, uuid_id: str) -> tuple[object, ...] | None:
    conn = sqlite3.connect(db.context.database_path)
    try:
        return conn.execute(
            "SELECT cover_art_id, cover_art_unusable FROM trackmetadata WHERE uuid_id = ?",
            (uuid_id,),
        ).fetchone()
    finally:
        conn.close()


def test_the_mark_changes_nothing_for_a_track_with_art(tmp_path: Path) -> None:
    db, track = _setup(tmp_path)
    art_id = _art_row(db)
    assert db.update_track_cover_art_id(track.uuid_id, art_id, owner_id=db.owner_id)

    assert db.mark_cover_art_unusable(track.uuid_id, owner_id=db.owner_id) is False
    assert _state(db, track.uuid_id) == (art_id, 0)


def test_the_schema_refuses_a_track_both_marked_and_with_art(tmp_path: Path) -> None:
    db, track = _setup(tmp_path)
    art_id = _art_row(db)
    conn = sqlite3.connect(db.context.database_path)
    try:
        with pytest.raises(sqlite3.IntegrityError):
            conn.execute(
                "UPDATE trackmetadata SET cover_art_id = ?, cover_art_unusable = "
                "1 WHERE uuid_id = ?",
                (art_id, track.uuid_id),
            )
    finally:
        conn.close()


def test_a_marked_track_that_gains_art_has_the_mark_cleared(tmp_path: Path) -> None:
    db, track = _setup(tmp_path)
    assert db.mark_cover_art_unusable(track.uuid_id, owner_id=db.owner_id) is True
    assert _state(db, track.uuid_id) == (None, 1)
    art_id = _art_row(db)

    assert db.update_track_cover_art_id(track.uuid_id, art_id, owner_id=db.owner_id)
    assert _state(db, track.uuid_id) == (art_id, 0)


_ART_LOOKUP_STATEMENTS = {
    "the delete that refuses on any journal row": (
        "DELETE FROM cover_arts WHERE id = ? AND NOT EXISTS "
        "(SELECT 1 FROM trackmetadata WHERE cover_art_id = ?) AND NOT EXISTS "
        "(SELECT 1 FROM upload_commit_journal WHERE cover_art_id = ?)",
        (1, 1, 1),
    ),
    "the delete that refuses on another commit's journal row": (
        "DELETE FROM cover_arts WHERE id = ? AND NOT EXISTS "
        "(SELECT 1 FROM trackmetadata WHERE cover_art_id = ?) AND NOT EXISTS "
        "(SELECT 1 FROM upload_commit_journal o WHERE o.cover_art_id = ?"
        " AND NOT (o.owner_id = ? AND o.operation_uuid = ?))",
        (1, 1, 1, 1, "00000000-0000-0000-0000-000000000000"),
    ),
}


@pytest.mark.parametrize("name", list(_ART_LOOKUP_STATEMENTS))
def test_an_art_lookup_in_the_commit_journal_uses_the_art_index(tmp_path: Path, name: str) -> None:
    db, _track = _setup(tmp_path)
    sql, params = _ART_LOOKUP_STATEMENTS[name]
    conn = sqlite3.connect(db.context.database_path)
    try:
        plan = [row[3] for row in conn.execute("EXPLAIN QUERY PLAN " + sql, params)]
    finally:
        conn.close()
    # The plan names the journal by the alias the statement gives it (j, o) or by its own name.
    journal_scans = [
        line
        for line in plan
        if line.startswith("SCAN ") and line.split()[1] in ("upload_commit_journal", "j", "o")
    ]
    assert not journal_scans, plan
    assert any("idx_upload_journal_art" in line for line in plan), plan
