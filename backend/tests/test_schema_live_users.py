"""The ``live_users`` view: every account that is not being deleted."""

import sqlite3
from pathlib import Path

from tests.schema_fixtures import connect, open_database


def _columns(conn: sqlite3.Connection, name: str) -> list[str]:
    return [column[0] for column in conn.execute(f"SELECT * FROM {name} LIMIT 0").description]


def test_live_users_leaves_out_only_the_accounts_being_deleted(tmp_path: Path) -> None:
    path = tmp_path / "database.db"
    open_database(path)
    conn = connect(path)
    conn.execute("DELETE FROM users")
    conn.executemany(
        "INSERT INTO users (username, username_key, password_hash, library_folder, created_at,"
        " disabled_at, deleting_at) VALUES (?1, ?1, 'h', ?1, 0, ?2, ?3)",
        [("sam", None, None), ("off", 1, None), ("gone", None, 1), ("both", 1, 1)],
    )

    names = [row[0] for row in conn.execute("SELECT username FROM live_users ORDER BY id")]

    assert names == ["sam", "off"]
    assert _columns(conn, "live_users") == _columns(conn, "users")
    conn.close()
