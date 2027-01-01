"""A track marked "cover art unusable" never also has cover art: the mark changes
nothing for a track with art, the schema refuses the pair, and gaining art
clears the mark. A failure while a track is given its cover is a failure, never
the answer for a track that has one."""

from __future__ import annotations

import sqlite3
from io import BytesIO
from pathlib import Path
from typing import NoReturn

import pytest
from PIL import Image

from app.core.invariant import not_none
from app.database.database import DatabaseContext
from app.models.track import Track
from app.models.track_meta_data import TrackMetaData
from tests.cover_art_manager_fixtures import (
    create_manager,
    files_under,
    journal_naming,
    stored_paths,
)
from tests.owned_database import OwnedTestDatabase, add_test_user
from tests.rows import must
from tests.sqlite_helpers import sql_exec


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


_ASSIGNMENT_FAILS = (
    "CREATE TRIGGER assignment_fails BEFORE UPDATE OF revision ON tracks"
    " BEGIN SELECT RAISE(ABORT, 'forced failure'); END"
)


def test_a_failed_assignment_raises_and_a_track_with_art_keeps_it(tmp_path: Path) -> None:
    db, track = _setup(tmp_path)
    first = _art_row(db)
    other = db.insert_cover_art("b" * 64, "1" * 16, "1111", "y.jpg")
    sql_exec(db, _ASSIGNMENT_FAILS)

    with pytest.raises(sqlite3.IntegrityError, match="forced failure"):
        db.update_track_cover_art_id(track.uuid_id, first, owner_id=db.owner_id)
    assert _state(db, track.uuid_id) == (None, 0)

    sql_exec(db, "DROP TRIGGER assignment_fails")
    assert db.update_track_cover_art_id(track.uuid_id, first, owner_id=db.owner_id) is True
    assert db.update_track_cover_art_id(track.uuid_id, other, owner_id=db.owner_id) is False
    assert _state(db, track.uuid_id) == (first, 0)


def _embedded_picture(monkeypatch: pytest.MonkeyPatch) -> bytes:
    """The picture every track's file holds."""
    buffer = BytesIO()
    Image.new("RGB", (32, 32), (200, 10, 10)).save(buffer, format="PNG")
    monkeypatch.setattr(
        "app.services.cover_art_manager.extract_cover_art_bytes", lambda path: buffer.getvalue()
    )
    return buffer.getvalue()


@pytest.mark.parametrize("in_use", ["by nobody", "stored before", "by an import"])
def test_a_failed_assignment_releases_only_a_new_unused_picture_and_the_next_pass_assigns_it(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture, in_use: str
) -> None:
    db, track = _setup(tmp_path)
    manager = create_manager(tmp_path, database=db)
    picture = _embedded_picture(monkeypatch)
    alex = add_test_user(db, "alex")
    if in_use == "stored before":
        manager.add_album_art(picture, owner_id=alex)
    sql_exec(db, _ASSIGNMENT_FAILS)
    real_update = db.update_track_cover_art_id

    def fails(uuid_id: str, cover_art_id: int, *, owner_id: int) -> bool:
        if in_use == "by an import":
            journal_naming(db, tmp_path, alex, cover_art_id)
        return real_update(uuid_id, cover_art_id, owner_id=owner_id)

    with monkeypatch.context() as failing, caplog.at_level("WARNING", logger="uvicorn.error"):
        failing.setattr(db, "update_track_cover_art_id", fails)
        manager.backfill_cover_art()

    assert [r.getMessage() for r in caplog.records] == [
        f'  [1/1] Cover art of "a.mp3" of user {db.owner_id} was not stored (IntegrityError); '
        "it is tried again at the next start"
    ]
    left = [] if in_use == "by nobody" else [picture]
    assert len(stored_paths(db)) == len(left)
    assert [path.read_bytes() for path in files_under(tmp_path / "cover_art")] == left

    sql_exec(db, "DROP TRIGGER assignment_fails")
    manager.backfill_cover_art()

    art_id, _mark = must(_state(db, track.uuid_id))
    assert isinstance(art_id, int)
    assert must(manager.get_album_art(art_id)).read_bytes() == picture


def test_a_release_that_fails_after_a_failed_assignment_hides_neither_failure(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    db, _track = _setup(tmp_path)
    manager = create_manager(tmp_path, database=db)
    _embedded_picture(monkeypatch)
    sql_exec(db, _ASSIGNMENT_FAILS)

    def broken(*args: object, **kwargs: object) -> NoReturn:
        raise sqlite3.DatabaseError("database disk image is malformed")

    monkeypatch.setattr(db, "delete_cover_art", broken)
    with caplog.at_level("WARNING", logger="uvicorn.error"):
        manager.backfill_cover_art()

    track_name = f'"a.mp3" of user {db.owner_id}'
    assert [r.getMessage() for r in caplog.records] == [
        f"  [1/1] Cover art stored for {track_name} could not be removed after it was "
        "not assigned (DatabaseError)",
        f"  [1/1] Cover art of {track_name} was not stored (IntegrityError); "
        "it is tried again at the next start",
    ]
