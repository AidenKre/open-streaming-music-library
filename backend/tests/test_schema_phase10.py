"""The newer server schema objects, read from a fresh database.

Every object is read through ``PRAGMA`` and ``sqlite_master``, not by running
the pieces that use it.
"""

import sqlite3
from pathlib import Path
from typing import Any

import pytest

from app.database.database import Database, DatabaseContext
from tests.schema_fixtures import INIT_SQL, schema_connection

_Conn = sqlite3.Connection


@pytest.fixture
def conn(schema_conn: sqlite3.Connection) -> sqlite3.Connection:
    return schema_conn


def _columns(conn: sqlite3.Connection, table: str) -> dict[str, tuple[Any, ...]]:
    return {row[1]: row for row in conn.execute(f"PRAGMA table_info({table})")}


def _index_columns(conn: sqlite3.Connection, index: str) -> list[Any]:
    return [row[2] for row in conn.execute(f"PRAGMA index_info({index})")]


def _index_sql(conn: sqlite3.Connection, index: str) -> str:
    row = conn.execute(
        "SELECT sql FROM sqlite_master WHERE type = 'index' AND name = ?", (index,)
    ).fetchone()
    assert row is not None, f"index {index} is missing"
    return " ".join(row[0].split())


def _table_sql(conn: sqlite3.Connection, table: str) -> str:
    sql = conn.execute("SELECT sql FROM sqlite_master WHERE name = ?", (table,)).fetchone()[0]
    return " ".join(sql.replace('"', "").split())


def _is_unique(conn: sqlite3.Connection, table: str, index: str) -> bool:
    return any(row[1] == index and row[2] for row in conn.execute(f"PRAGMA index_list({table})"))


def test_every_phase10_object_is_in_a_fresh_database(conn: _Conn, tmp_path: Path) -> None:
    # 1: track sizes
    size = _columns(conn, "tracks")["file_size"]
    assert size[2] == "INTEGER" and size[3] == 0 and size[4] is None
    assert "file_size IS NULL OR file_size >= 0" in _table_sql(conn, "tracks")
    assert _index_columns(conn, "idx_tracks_owner_size") == ["owner_id", "file_size"]

    # 2, 3: the fast-upload flag on the batch and on the item
    for table in ("upload_batches", "upload_items"):
        flag = _columns(conn, table)["auto_import"]
        assert (flag[2], flag[3], flag[4]) == ("INTEGER", 1, "0")
        assert "auto_import IN (0,1)" in _table_sql(conn, table)

    # 4: why an item is held
    hold = _columns(conn, "upload_items")["hold_reason"]
    assert (hold[2], hold[3], hold[4]) == ("TEXT", 0, None)
    assert (
        "hold_reason IS NULL OR hold_reason IN ('needs_tags','check_incomplete',"
        "'import_failed','same_audio_other_tags')"
    ) in _table_sql(conn, "upload_items")
    assert "CHECK (hold_reason IS NULL OR state = 'review_ready')" in _table_sql(
        conn, "upload_items"
    )
    assert "CHECK (conflict_track_uuids IS NULL OR state = 'duplicate_conflict')" in _table_sql(
        conn, "upload_items"
    )

    # 5: who made a commit
    decided = _columns(conn, "upload_commit_journal")["decided_by"]
    assert (decided[2], decided[3], decided[4]) == ("TEXT", 1, "'user'")
    assert "decided_by IN ('user','server')" in _table_sql(conn, "upload_commit_journal")

    # 6: known files
    known = _columns(conn, "uploaded_files")
    assert list(known) == ["owner_id", "sha256", "byte_length", "track_uuid", "recorded_at"]
    assert all(row[3] == 1 for row in known.values())
    assert [row[5] for row in known.values()] == [1, 2, 3, 0, 0]  # primary key positions
    foreign_keys = {
        (row[2], row[3], row[4], row[6])
        for row in conn.execute("PRAGMA foreign_key_list(uploaded_files)")
    }
    assert ("users", "owner_id", "id", "NO ACTION") in foreign_keys
    assert ("tracks", "track_uuid", "uuid_id", "CASCADE") in foreign_keys
    assert ("tracks", "owner_id", "owner_id", "CASCADE") in foreign_keys
    assert _index_columns(conn, "idx_uploaded_files_track") == ["owner_id", "track_uuid"]

    # 7: names of deleted tracks
    for name in ("title", "artist", "album"):
        column = _columns(conn, "deletion_job_items")[name]
        assert (column[2], column[3]) == ("TEXT", 0)

    # 8-13: the new lookups, with the partial ones' conditions
    assert _index_columns(conn, "idx_upload_items_check_queue") == [
        "owner_id",
        "auto_import",
        "progress_at",
        "member_order_key",
        "item_uuid",
    ]
    assert _index_sql(conn, "idx_upload_items_check_queue").endswith(
        "WHERE state = 'validating' AND source_path IS NOT NULL"
    )
    assert _index_columns(conn, "idx_upload_journal_queue") == [
        "owner_id",
        "decided_by",
        "created_at",
        "operation_uuid",
    ]
    assert _index_sql(conn, "idx_upload_journal_queue").endswith("WHERE state = 'committing'")
    assert _index_columns(conn, "idx_upload_identity_exact") == [
        "owner_id",
        "exact_kind",
        "exact_digest",
    ]
    assert _index_sql(conn, "idx_upload_identity_exact").endswith("WHERE exact_digest IS NOT NULL")
    assert _index_columns(conn, "idx_conversion_jobs_queue") == ["owner_id", "id"]
    assert _index_sql(conn, "idx_conversion_jobs_queue").endswith("WHERE status = 'queued'")
    assert _index_columns(conn, "idx_upload_items_owner_state") == [
        "owner_id",
        "state",
        "auto_import",
    ]
    assert _index_columns(conn, "idx_upload_items_digest") == ["owner_id", "expected_sha256"]
    assert _index_sql(conn, "idx_upload_items_digest").endswith("WHERE expected_sha256 IS NOT NULL")
    assert _index_columns(conn, "idx_deletion_jobs_unfinished") == [
        "owner_id",
        "created_at",
        "operation_uuid",
    ]
    assert _index_sql(conn, "idx_deletion_jobs_unfinished").endswith("WHERE status = 'accepted'")

    # 14: reservation sums; one owner index, redefined
    assert _index_columns(conn, "idx_storage_reservations_purpose") == ["purpose", "bytes"]
    assert _index_columns(conn, "idx_storage_reservations_owner") == [
        "owner_id",
        "purpose",
        "subject_ref",
        "bytes",
    ]
    reservation_indexes = {
        row[1]
        for row in conn.execute("PRAGMA index_list(storage_reservations)")
        if not row[1].startswith("sqlite_autoindex")
    }
    assert reservation_indexes == {
        "idx_storage_reservations_owner",
        "idx_storage_reservations_purpose",
    }

    # 15: a cover that cannot be used
    cover = _columns(conn, "trackmetadata")["cover_art_unusable"]
    assert (cover[2], cover[3], cover[4]) == ("INTEGER", 1, "0")
    assert "cover_art_unusable IN (0,1)" in _table_sql(conn, "trackmetadata")

    # 16: the journal's intents and the conversion jobs' constraints
    assert "intent IN ('relocate','inplace','convert')" in _table_sql(conn, "edit_journal")
    assert "status IN ('queued','running','done','failed','cancelled')" in _table_sql(
        conn, "conversion_jobs"
    )
    assert _is_unique(conn, "conversion_jobs", "idx_conversion_jobs_one_active")
    assert _index_columns(conn, "idx_conversion_jobs_one_active") == ["uuid_id"]

    # A second initialisation of the same file changes nothing.
    context = DatabaseContext(database_path=tmp_path / "db.sqlite", init_sql_path=INIT_SQL)
    assert Database(context).initialize()
    objects = _schema_objects(tmp_path / "db.sqlite")
    assert Database(context).initialize()
    assert _schema_objects(tmp_path / "db.sqlite") == objects


def test_the_copied_schema_holds_the_same_objects_as_a_freshly_initialised_one(
    conn: sqlite3.Connection,
) -> None:
    fresh = sqlite3.connect(":memory:")
    try:
        fresh.executescript(INIT_SQL.read_text())
        query = "SELECT type, name, tbl_name, sql FROM sqlite_master ORDER BY type, name"
        assert conn.execute(query).fetchall() == fresh.execute(query).fetchall()
        assert (
            conn.execute("PRAGMA user_version").fetchone()
            == fresh.execute("PRAGMA user_version").fetchone()
        )
    finally:
        fresh.close()


def test_a_copy_enforces_foreign_keys_and_isolation_only_when_asked(
    schema_template: sqlite3.Connection,
) -> None:
    child = "INSERT INTO user_settings (user_id, key, value) VALUES (99, 'k', 'v')"
    with schema_connection(schema_template) as plain:
        assert plain.execute("PRAGMA foreign_keys").fetchone() == (0,)
        plain.execute(child)
        assert plain.in_transaction
    with schema_connection(schema_template, foreign_keys=True, isolation_level=None) as strict:
        assert strict.execute("PRAGMA foreign_keys").fetchone() == (1,)
        with pytest.raises(sqlite3.IntegrityError):
            strict.execute(child)
        strict.execute(
            "INSERT INTO users (username, username_key, password_hash, library_folder, created_at) "
            "VALUES ('Bo', 'bo', 'h', 'bo', 0)"
        )
        assert not strict.in_transaction


def _schema_objects(path: Path) -> list[Any]:
    connection = sqlite3.connect(path)
    try:
        return connection.execute(
            "SELECT type, name, tbl_name, sql FROM sqlite_master ORDER BY type, name"
        ).fetchall()
    finally:
        connection.close()


@pytest.mark.parametrize("intent", ["x", "", "Relocate", "recovery"])
def test_the_journal_refuses_an_intent_nothing_writes(
    conn: sqlite3.Connection, intent: str
) -> None:
    with pytest.raises(sqlite3.IntegrityError):
        conn.execute(
            "INSERT INTO edit_journal (intent, uuid_id, created_at, owner_id) "
            "VALUES (?, 'u', 0, 1)",
            (intent,),
        )


@pytest.mark.parametrize("intent", ["relocate", "inplace", "convert"])
def test_the_journal_takes_the_three_intents_that_are_written(
    conn: sqlite3.Connection, intent: str
) -> None:
    conn.execute(
        "INSERT INTO edit_journal (intent, uuid_id, created_at, owner_id) VALUES (?, 'u', 0, 1)",
        (intent,),
    )


def test_the_users_table_stores_the_storage_limit_as_two_typed_columns(
    conn: sqlite3.Connection,
) -> None:
    kind = _columns(conn, "users")["storage_limit_kind"]
    assert (kind[2], kind[3], kind[4]) == ("TEXT", 1, "'default'")
    nbytes = _columns(conn, "users")["storage_limit_bytes"]
    assert (nbytes[2], nbytes[3], nbytes[4]) == ("INTEGER", 0, None)
    table = _table_sql(conn, "users")
    assert "storage_limit_kind IN ('default','none','bytes')" in table
    assert "storage_limit_bytes IS NULL OR storage_limit_bytes >= 1" in table
    assert "CHECK ((storage_limit_kind = 'bytes') = (storage_limit_bytes IS NOT NULL))" in table


DROPPED_METADATA_INDEXES = (
    "idx_title",
    "idx_artist",
    "idx_album",
    "idx_album_artist",
    "idx_year",
    "idx_date",
    "idx_genre",
    "idx_track_number",
    "idx_disc_number",
    "idx_codec",
    "idx_duration",
    "idx_bitrate_kbps",
    "idx_sample_rate_hz",
    "idx_channels",
    "idx_has_album_art",
)


def test_trackmetadata_keeps_three_indexes_and_the_art_backfills_partial_one(
    conn: sqlite3.Connection,
) -> None:
    names = {row[0] for row in conn.execute("SELECT name FROM sqlite_master WHERE type = 'index'")}
    assert not names.intersection(DROPPED_METADATA_INDEXES)
    for kept in ("idx_tm_artist_id", "idx_tm_album_id", "idx_tm_cover_art_id"):
        assert kept in names
    assert _index_columns(conn, "idx_tm_art_missing") == [
        "has_album_art",
        "cover_art_unusable",
        "cover_art_id",
    ]
    assert _index_sql(conn, "idx_tm_art_missing").endswith(
        "WHERE has_album_art = 1 AND cover_art_id IS NULL AND cover_art_unusable = 0"
    )
