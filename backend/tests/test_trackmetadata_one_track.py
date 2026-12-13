"""A track's metadata row names ONE track: its track id and its uuid must be
those of the same row of tracks, or reads by id and reads by uuid would
disagree without any error."""

from __future__ import annotations

import sqlite3
from pathlib import Path

import pytest

from app.database.core import open_connection
from app.database.database import DatabaseContext
from app.models.track import Track
from app.models.track_meta_data import TrackMetaData
from tests.owned_database import OwnedTestDatabase


def _setup(tmp_path: Path) -> tuple[sqlite3.Connection, list[tuple[int, str]]]:
    db = OwnedTestDatabase(
        context=DatabaseContext(
            database_path=tmp_path / "database.db",
            init_sql_path=Path(__file__).parent.parent / "app" / "database" / "init.sql",
        )
    )
    db.initialize()
    tracks = []
    for name in ("a", "b"):
        track = Track(
            file_path=tmp_path / f"{name}.mp3",
            metadata=TrackMetaData(
                title=name, artist="Artist", codec="mp3", duration=1.0, has_album_art=False
            ),
        )
        track.file_path.write_bytes(b"audio")
        assert db.add_track(track)
        tracks.append(track)
    conn = open_connection(db.context.database_path)
    ids = {row["uuid_id"]: row["id"] for row in conn.execute("SELECT id, uuid_id FROM tracks")}
    return conn, [(ids[t.uuid_id], t.uuid_id) for t in tracks]


def _bare_track(conn: sqlite3.Connection, owner_id: int, name: str) -> tuple[int, str]:
    cursor = conn.execute(
        "INSERT INTO tracks (uuid_id, file_path, file_path_fold, file_folder_fold, owner_id) "
        "VALUES (?, ?, ?, ?, ?)",
        (f"uuid-{name}", f"/x/{name}.mp3", f"/x/{name}.mp3", "/x", owner_id),
    )
    assert cursor.lastrowid is not None
    return cursor.lastrowid, f"uuid-{name}"


def _insert_meta(conn: sqlite3.Connection, track_id: int, uuid_id: str) -> None:
    conn.execute(
        "INSERT INTO trackmetadata (track_id, uuid_id, has_album_art) VALUES (?, ?, 0)",
        (track_id, uuid_id),
    )


def test_a_row_with_one_tracks_id_and_another_tracks_uuid_is_refused_on_insert(
    tmp_path: Path,
) -> None:
    conn, _ = _setup(tmp_path)
    try:
        owner = conn.execute("SELECT owner_id FROM tracks LIMIT 1").fetchone()[0]
        c_id, _ = _bare_track(conn, owner, "c")
        _, d_uuid = _bare_track(conn, owner, "d")
        with pytest.raises(sqlite3.IntegrityError):
            _insert_meta(conn, c_id, d_uuid)
    finally:
        conn.close()


def test_a_row_naming_one_track_twice_is_accepted(tmp_path: Path) -> None:
    conn, _ = _setup(tmp_path)
    try:
        owner = conn.execute("SELECT owner_id FROM tracks LIMIT 1").fetchone()[0]
        c_id, c_uuid = _bare_track(conn, owner, "c")
        _insert_meta(conn, c_id, c_uuid)
        assert (
            conn.execute(
                "SELECT uuid_id FROM trackmetadata WHERE track_id = ?", (c_id,)
            ).fetchone()[0]
            == c_uuid
        )
    finally:
        conn.close()


def test_moving_a_row_to_another_tracks_uuid_is_refused_on_update(tmp_path: Path) -> None:
    conn, [(a_id, _), (_, b_uuid)] = _setup(tmp_path)
    try:
        conn.execute("DELETE FROM trackmetadata WHERE track_id <> ?", (a_id,))
        with pytest.raises(sqlite3.IntegrityError):
            conn.execute("UPDATE trackmetadata SET uuid_id = ? WHERE track_id = ?", (b_uuid, a_id))
    finally:
        conn.close()


def test_deleting_a_track_that_still_has_metadata_is_refused_as_before(tmp_path: Path) -> None:
    conn, [(a_id, a_uuid), _] = _setup(tmp_path)
    try:
        with pytest.raises(sqlite3.IntegrityError):
            conn.execute("DELETE FROM tracks WHERE id = ?", (a_id,))
        conn.rollback()
        conn.execute("DELETE FROM trackmetadata WHERE uuid_id = ?", (a_uuid,))
        conn.execute("DELETE FROM tracks WHERE uuid_id = ?", (a_uuid,))
        assert conn.execute("SELECT COUNT(*) FROM tracks WHERE id = ?", (a_id,)).fetchone()[0] == 0
    finally:
        conn.close()
