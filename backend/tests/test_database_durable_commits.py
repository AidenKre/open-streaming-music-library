"""Every connection the server opens commits durably.

The server holds one idle connection open and flushes every commit (chosen after
measuring what a flush costs). Before, a commit only wrote to the write-ahead log
and asked the disk for nothing (``synchronous`` at SQLite's default for WAL
mode); the write reached the disk at a later checkpoint.

What these tests show: the two settings SQLite needs for a commit that is on
disk when it returns are in force on every connection the product opens, at
the moment a real product write commits, and on the durable point's own
connection:

- ``synchronous=FULL`` (2): the log is synced before the commit returns;
- ``fullfsync=ON`` (1): on macOS that sync is ``F_FULLFSYNC``, which flushes
  the drive's own cache (a plain ``fsync`` does not there). Linux has no such
  call: the flag is stored and changes nothing, and the sync is ``fsync``.

What they cannot show: that the drive kept the bytes through a power cut. No
test cuts the power, and SQLite's own sync calls are made in C, out of a
test's reach.

They carry ``real_sqlite_durability``: an ordinary test runs with
``synchronous=OFF`` (``tests/conftest.py``; pinned in
``tests/test_sqlite_test_durability.py``).
"""

import contextlib
import sqlite3
from collections.abc import Callable
from pathlib import Path
from typing import ClassVar

import pytest

from tests.database_fixtures import plain_database

FULL = 2
DURABLE = {"journal_mode": "wal", "synchronous": FULL, "fullfsync": 1}

# Every way the product asks for a connection (``DatabaseCore._connection``).
FORMS = {
    "a read": {},
    "a write": {"commit": True},
    "a write that takes the lock first": {"commit": True, "immediate": True},
    "the durable point's (no wait)": {"timeout": 0},
}


def _settings(execute: Callable[[str], sqlite3.Cursor]) -> dict[str, int | str]:
    return {name: execute(f"PRAGMA {name}").fetchone()[0] for name in DURABLE}


@pytest.mark.real_sqlite_durability
@pytest.mark.parametrize("form", list(FORMS))
def test_every_product_connection_flushes_its_commits_to_the_disk(
    tmp_path: Path, form: str
) -> None:
    db = plain_database(tmp_path)

    with db._connection(**FORMS[form]) as conn:
        assert _settings(conn.execute) == DURABLE


class _CommitRecorder(sqlite3.Connection):
    """Records the connection's own settings at the moment it commits."""

    seen: ClassVar[list] = []

    def commit(self) -> None:
        _CommitRecorder.seen.append(_settings(super().execute))
        return super().commit()


@pytest.mark.real_sqlite_durability
def test_a_product_write_commits_with_those_settings(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Through a public method, at the commit itself: nothing between the
    connection's set-up and its commit switched the settings back."""
    db = plain_database(tmp_path)
    real_connect: Callable[..., sqlite3.Connection] = sqlite3.connect
    _CommitRecorder.seen = []

    def connect(*args: object, **kwargs: object) -> sqlite3.Connection:
        kwargs.setdefault("factory", _CommitRecorder)
        return real_connect(*args, **kwargs)

    monkeypatch.setattr(sqlite3, "connect", connect)
    db.set_setting("durable-commit-probe", "1")

    assert _CommitRecorder.seen == [DURABLE]
    assert db.read_setting("durable-commit-probe") == "1"


def test_an_ordinary_test_runs_the_same_code_without_syncing(tmp_path: Path) -> None:
    """The other side: the test process's opt-out still wins over the product's
    own setting, so the suite does not sync to disk."""
    db = plain_database(tmp_path)

    with db._connection(commit=True, immediate=True) as conn:
        assert conn.execute("PRAGMA synchronous").fetchone()[0] == 0


# ── the connections the purge opens and closes inside one call ──────────────


class _CloseRecorder(sqlite3.Connection):
    """Records the connection's own settings when it is closed."""

    seen: ClassVar[list] = []

    def close(self) -> None:
        with contextlib.suppress(sqlite3.ProgrammingError):  # already closed
            _CloseRecorder.seen.append(_settings(super().execute))
        return super().close()


def _record_closes(monkeypatch: pytest.MonkeyPatch) -> list[dict[str, int | str]]:
    real_connect: Callable[..., sqlite3.Connection] = sqlite3.connect
    _CloseRecorder.seen = []

    def connect(*args: object, **kwargs: object) -> sqlite3.Connection:
        kwargs.setdefault("factory", _CloseRecorder)
        return real_connect(*args, **kwargs)

    monkeypatch.setattr(sqlite3, "connect", connect)
    return _CloseRecorder.seen


@pytest.mark.real_sqlite_durability
def test_the_lastfm_purge_deletes_and_compacts_on_durable_connections(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The purge deletes on one connection and compacts the files (``VACUUM``,
    then the log truncated) on a second one of its own."""
    db = plain_database(tmp_path)
    seen = _record_closes(monkeypatch)

    assert db.purge_lastfm_data() == (0, 0)

    assert seen == [DURABLE, DURABLE]


# ── the log is cut back after a checkpoint ──────────────────────────────────


def _log_limit_and_checkpoint_size(
    execute: Callable[[str], sqlite3.Cursor],
) -> tuple[int, int]:
    """The connection's ``journal_size_limit`` and the size of the log at which
    SQLite's automatic checkpoint runs (``wal_autocheckpoint`` pages)."""
    limit = execute("PRAGMA journal_size_limit").fetchone()[0]
    pages = execute("PRAGMA wal_autocheckpoint").fetchone()[0]
    page_size = execute("PRAGMA page_size").fetchone()[0]
    return limit, pages * page_size


@pytest.mark.parametrize("form", list(FORMS))
def test_every_product_connection_cuts_the_log_back_well_above_the_automatic_checkpoint(
    tmp_path: Path, form: str
) -> None:
    """While the server holds a connection open the log is never deleted, so
    without a limit it keeps its largest size until the server stops. The limit
    is set (not -1, "keep it") and lies comfortably above the size at which the
    automatic checkpoint runs, so an ordinary log is never cut and grown again."""
    db = plain_database(tmp_path)

    with db._connection(**FORMS[form]) as conn:
        limit, checkpoint_size = _log_limit_and_checkpoint_size(conn.execute)

    assert limit >= 2 * checkpoint_size > 0
