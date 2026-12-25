"""The one rule that says whether a database error
means "the database was busy" (SQLite's busy/locked answers). The identity
worker and the deletion worker share it."""

import sqlite3

import pytest

from app.core.sqlite_busy import is_sqlite_busy
from app.services import deletion_worker, identity_worker
from tests.sqlite_helpers import sqlite_error


@pytest.mark.parametrize(
    "error",
    [
        sqlite_error("database is locked"),
        sqlite_error("database table is locked"),
        sqlite_error("database is busy"),
        sqlite_error("Database Is Locked", code=sqlite3.SQLITE_BUSY),
    ],
)
def test_busy_and_locked_are_busy(error: Exception) -> None:
    assert is_sqlite_busy(error) is True


@pytest.mark.parametrize(
    "error",
    [
        sqlite_error("disk I/O error", code=sqlite3.SQLITE_IOERR),
        sqlite_error("database or disk is full"),
        sqlite3.DatabaseError("database disk image is malformed"),
        sqlite3.IntegrityError("UNIQUE constraint failed: tracks.uuid_id"),
        OSError(5, "I/O error"),
        RuntimeError("database is locked"),  # not a SQLite error
    ],
)
def test_any_other_error_is_not_busy(error: Exception) -> None:
    assert is_sqlite_busy(error) is False


@pytest.mark.parametrize(
    "code",
    [
        sqlite3.SQLITE_BUSY,
        sqlite3.SQLITE_LOCKED,
        sqlite3.SQLITE_BUSY_SNAPSHOT,
        sqlite3.SQLITE_LOCKED_SHAREDCACHE,
    ],
    ids=["busy", "locked", "busy_snapshot", "locked_shared_cache"],
)
def test_sqlites_result_code_says_busy_whatever_the_sentence(code: int) -> None:
    assert is_sqlite_busy(sqlite_error("another sentence", code=code))
    assert not is_sqlite_busy(sqlite_error("no such table: locked"))


def test_both_workers_use_the_shared_rule() -> None:
    assert identity_worker.is_sqlite_busy is is_sqlite_busy
    assert deletion_worker.is_sqlite_busy is is_sqlite_busy
