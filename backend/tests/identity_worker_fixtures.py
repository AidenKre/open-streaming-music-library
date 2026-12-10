"""Shared setup for the identity-worker tests.

Every test builds its own database under ``tmp_path`` (xdist-safe). Rows are
written and read with plain SQL so the expected state never comes from the
code under test.
"""

import sqlite3
import uuid as uuid_mod
from pathlib import Path
from typing import Any

from app.database.database import Database

# Re-exported for the tests that import ``make_db`` from here.
from tests.database_fixtures import make_db  # noqa: F401
from tests.identity_rows import _identity
from tests.owned_database import OwnedTestDatabase
from tests.sqlite_helpers import sql_dicts
from tests.track_paths import PATH_COLUMNS, PATH_MARKS, path_values

DIGEST_A = "aa" * 32
DIGEST_B = "bb" * 32


# Every test that imports ``sql`` from here gets the shared per-call helper (dict
# rows, commit on writes, close after each call).
sql = sql_dicts


def _insert_track(
    conn: sqlite3.Connection,
    owner_id: int,
    file_path: Path | str,
    *,
    codec: str | None = "flac",
    identity: dict[str, Any] | None = None,
) -> str:
    """The four writes of one track on ``conn`` (the caller commits): the
    ``tracks`` row, its metadata, its FTS row and its identity row.
    ``identity`` overrides the default pending row's columns;
    ``identity={"_none": True}`` leaves the track without a row."""
    uuid_id = str(uuid_mod.uuid4())
    track_id = conn.execute(
        f"INSERT INTO tracks (uuid_id, {PATH_COLUMNS}, owner_id) VALUES (?, {PATH_MARKS}, ?)",
        (uuid_id, *path_values(file_path), owner_id),
    ).lastrowid
    conn.execute(
        "INSERT INTO trackmetadata (track_id, uuid_id, codec, has_album_art) VALUES (?, ?, ?, 0)",
        (track_id, uuid_id, codec),
    )
    # The FTS row a real insert writes, so delete_track can remove it.
    conn.execute(
        "INSERT INTO fts_tracks (rowid, title, artist_name, album_name) VALUES (?, '', '', '')",
        (track_id,),
    )
    values = {
        "generation": 1,
        "exact_state": "pending",
        "fp_state": "unavailable",
        "match_state": "pending",
        "priority": 1,
    }
    values.update(identity or {})
    if not values.pop("_none", False):
        names = ["uuid_id", *values]
        conn.execute(
            f"INSERT INTO track_audio_identity ({', '.join(names)}) "
            f"VALUES ({', '.join('?' * len(names))})",
            (uuid_id, *values.values()),
        )
    return uuid_id


def add_track(
    # Reason: callers pass both database kinds; the body reads owner_id unguarded
    db,  # noqa: ANN001
    file_path: Path | str,
    *,
    codec: str | None = "flac",
    owner_id: int | None = None,
    identity: dict[str, Any] | None = None,
) -> str:
    """A track (tracks + trackmetadata) with an identity row. ``identity``
    overrides the default pending row's columns; ``identity={"_none": True}``
    leaves the track without a row."""
    owner = owner_id if owner_id is not None else db.owner_id
    conn = sqlite3.connect(db.context.database_path)
    try:
        uuid_id = _insert_track(conn, owner, file_path, codec=codec, identity=identity)
        conn.commit()
    finally:
        conn.close()
    return uuid_id


def identity(db: Database, uuid_id: str) -> dict | None:
    return _identity(db, uuid_id)


def set_identity(db: Database, uuid_id: str, **values: object) -> None:
    sets = ", ".join(f"{k} = ?" for k in values)
    sql(
        db, f"UPDATE track_audio_identity SET {sets} WHERE uuid_id = ?", (*values.values(), uuid_id)
    )


def add_journal(
    db: OwnedTestDatabase, uuid_id: str, intent: str = "inplace", owner_id: int | None = None
) -> int | None:
    conn = sqlite3.connect(db.context.database_path)
    try:
        jid = conn.execute(
            "INSERT INTO edit_journal (intent, uuid_id, created_at, owner_id) VALUES (?, ?, 0, ?)",
            (intent, uuid_id, owner_id if owner_id is not None else db.owner_id),
        ).lastrowid
        conn.commit()
        return jid
    finally:
        conn.close()


def delete_journal(db: Database, journal_id: int) -> None:
    sql(db, "DELETE FROM edit_journal WHERE id = ?", (journal_id,))
