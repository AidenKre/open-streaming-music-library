"""A user's storage limit: two typed columns on ``users``, the kind type and the writer."""

import re
import sqlite3
from collections.abc import Iterator
from pathlib import Path
from typing import Any

import pytest

from app.core.storage_limit import StorageLimitKind, effective_limit_bytes
from tests.app_source import clear_source_cache, source_and_tree
from tests.database_fixtures import OwnedTestDatabase
from tests.schema_fixtures import INIT_SQL, schema_connection


@pytest.fixture
def conn(schema_template: sqlite3.Connection) -> Iterator[sqlite3.Connection]:
    # The Ann row is planted on the copy and left uncommitted.
    with schema_connection(schema_template, [("Ann", "ann", "h", "ann", 0)]) as connection:
        yield connection


def _limit(conn: sqlite3.Connection, user_id: int = 1) -> tuple[str, int | None]:
    return conn.execute(
        "SELECT storage_limit_kind, storage_limit_bytes FROM users WHERE id = ?", (user_id,)
    ).fetchone()


def test_a_new_user_has_the_servers_default_limit(conn: sqlite3.Connection) -> None:
    assert _limit(conn) == ("default", None)


@pytest.mark.parametrize("kind, nbytes", [("none", None), ("bytes", 1)])
def test_the_schema_takes_the_valid_limits(
    conn: sqlite3.Connection, kind: str, nbytes: int | None
) -> None:
    conn.execute("UPDATE users SET storage_limit_kind = ?, storage_limit_bytes = ?", (kind, nbytes))
    assert _limit(conn) == (kind, nbytes)


@pytest.mark.parametrize(
    "kind, nbytes",
    [
        ("bytes", None),
        ("bytes", 0),
        ("bytes", -5),
        ("none", 7),
        ("default", 7),
        ("unlimited", None),
    ],
)
def test_the_schema_refuses_every_other_limit(
    conn: sqlite3.Connection, kind: str, nbytes: int | None
) -> None:
    with pytest.raises(sqlite3.IntegrityError):
        conn.execute(
            "UPDATE users SET storage_limit_kind = ?, storage_limit_bytes = ?", (kind, nbytes)
        )
    assert _limit(conn) == ("default", None)


def _allowed_kinds() -> set[str]:
    sql = INIT_SQL.read_text()
    table = re.search(r"CREATE TABLE IF NOT EXISTS users \((.*?)\n\);", sql, re.S)
    assert table is not None, "users is not in init.sql"
    check = re.search(
        r"^\s*\"?storage_limit_kind\"?\s+TEXT NOT NULL DEFAULT 'default' "
        r"CHECK \(storage_limit_kind IN \(([^)]*)\)\)",
        table.group(1),
        re.M,
    )
    assert check is not None, "users.storage_limit_kind has no CHECK list"
    return set(re.findall(r"'([a-z_]+)'", check.group(1)))


def test_the_kinds_are_exactly_the_schemas_allowed_values() -> None:
    assert {kind.value for kind in StorageLimitKind} == _allowed_kinds()


@pytest.mark.parametrize("default", [7, None])
def test_the_default_kind_gives_the_servers_default(default: int | None) -> None:
    assert effective_limit_bytes(StorageLimitKind.DEFAULT, None, default) == default


@pytest.mark.parametrize("default", [7, None])
def test_the_none_kind_is_no_limit_whatever_the_default(default: int | None) -> None:
    assert effective_limit_bytes(StorageLimitKind.NONE, None, default) is None


@pytest.mark.parametrize("default", [7, None])
def test_the_bytes_kind_is_the_stored_bytes_whatever_the_default(default: int | None) -> None:
    assert effective_limit_bytes(StorageLimitKind.BYTES, 1000, default) == 1000


def _second_user(db: OwnedTestDatabase) -> int:
    with db._connection(commit=True) as c:
        c.execute(
            "INSERT INTO users (username, username_key, password_hash, library_folder, created_at) "
            "VALUES ('Bob', 'bob', 'h', 'bob', 0)"
        )
        return c.execute("SELECT id FROM users WHERE username_key = 'bob'").fetchone()[0]


def _stored(db: OwnedTestDatabase, user_id: int) -> tuple[Any, ...]:
    with db._connection() as c:
        return tuple(
            c.execute(
                "SELECT storage_limit_kind, storage_limit_bytes FROM users WHERE id = ?", (user_id,)
            ).fetchone()
        )


def test_set_storage_limit_stores_bytes(db: OwnedTestDatabase) -> None:
    other = _second_user(db)
    assert db.set_storage_limit(StorageLimitKind.BYTES, 1000, owner_id=db.owner_id) is True
    assert _stored(db, db.owner_id) == ("bytes", 1000)
    assert _stored(db, other) == ("default", None)


@pytest.mark.parametrize("kind", [StorageLimitKind.NONE, StorageLimitKind.DEFAULT])
def test_set_storage_limit_stores_a_kind_without_bytes(
    db: OwnedTestDatabase, kind: StorageLimitKind
) -> None:
    db.set_storage_limit(StorageLimitKind.BYTES, 1000, owner_id=db.owner_id)
    assert db.set_storage_limit(kind, owner_id=db.owner_id) is True
    assert _stored(db, db.owner_id) == (kind.value, None)


@pytest.mark.parametrize(
    "kind, nbytes",
    [
        (StorageLimitKind.BYTES, None),
        (StorageLimitKind.BYTES, 0),
        (StorageLimitKind.NONE, 5),
    ],
)
def test_set_storage_limit_refuses_a_wrong_pair_and_stores_nothing(
    db: OwnedTestDatabase, kind: StorageLimitKind, nbytes: int | None
) -> None:
    with pytest.raises(ValueError):
        db.set_storage_limit(kind, nbytes, owner_id=db.owner_id)
    assert _stored(db, db.owner_id) == ("default", None)


def test_the_owners_usage_reads_a_bytes_limit_from_the_users_table(db: OwnedTestDatabase) -> None:
    db.set_storage_limit(StorageLimitKind.BYTES, 1234, owner_id=db.owner_id)
    usage = db.owner_usage(owner_id=db.owner_id, default_limit_bytes=99)
    assert (usage.limit_bytes, usage.limit_kind) == (1234, StorageLimitKind.BYTES)


def test_the_owners_usage_reads_no_limit_from_the_users_table(db: OwnedTestDatabase) -> None:
    db.set_storage_limit(StorageLimitKind.NONE, owner_id=db.owner_id)
    usage = db.owner_usage(owner_id=db.owner_id, default_limit_bytes=99)
    assert (usage.limit_bytes, usage.limit_kind) == (None, StorageLimitKind.NONE)


def test_the_owners_usage_gives_the_default_for_a_user_never_set(db: OwnedTestDatabase) -> None:
    usage = db.owner_usage(owner_id=db.owner_id, default_limit_bytes=99)
    assert (usage.limit_bytes, usage.limit_kind) == (99, StorageLimitKind.DEFAULT)


def test_the_owners_usage_gives_the_default_after_the_default_is_set_again(
    db: OwnedTestDatabase,
) -> None:
    db.set_storage_limit(StorageLimitKind.BYTES, 1234, owner_id=db.owner_id)
    db.set_storage_limit(StorageLimitKind.DEFAULT, owner_id=db.owner_id)
    usage = db.owner_usage(owner_id=db.owner_id, default_limit_bytes=99)
    assert (usage.limit_bytes, usage.limit_kind) == (99, StorageLimitKind.DEFAULT)


def test_the_owners_usage_ignores_a_limit_left_in_the_user_settings(db: OwnedTestDatabase) -> None:
    with db._connection(commit=True) as c:
        c.execute(
            "INSERT INTO user_settings (user_id, key, value) VALUES (?, "
            "'storage_limit_bytes', '5')",
            (db.owner_id,),
        )
    usage = db.owner_usage(owner_id=db.owner_id, default_limit_bytes=99)
    assert (usage.limit_bytes, usage.limit_kind) == (99, StorageLimitKind.DEFAULT)


_GONE = (
    "STORAGE_LIMIT_KEY",
    "stored_limit_bytes",
    "_stored_limit_readable",
    "_log_unreadable_limit_once",
    "cannot be read; the server default applies",
)


def _gone_words_in(app_dir: Path) -> list[tuple[str, str]]:
    return [
        (str(path.relative_to(app_dir)), word)
        for path in sorted(app_dir.rglob("*.py"))
        for word in _GONE
        if word in source_and_tree(path)[0]
    ]


def test_the_text_form_of_the_limit_and_its_unreadable_line_are_gone_from_the_app() -> None:
    app_dir = Path(__file__).resolve().parents[1] / "app"
    assert _gone_words_in(app_dir) == []


def test_a_removed_storage_key_planted_in_a_module_is_seen(tmp_path: Path) -> None:
    for name in ("ordinary.py", "planted.py"):
        clear_source_cache(tmp_path / name)
    (tmp_path / "ordinary.py").write_text("def fine():\n    return 1\n", encoding="utf-8")
    (tmp_path / "planted.py").write_text(f"KEY = {_GONE[0]!r}\n", encoding="utf-8")

    assert _gone_words_in(tmp_path) == [("planted.py", _GONE[0])]
    for name in ("ordinary.py", "planted.py"):
        clear_source_cache(tmp_path / name)
