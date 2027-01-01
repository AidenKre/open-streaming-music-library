"""Plain-SQL reads and writes for tests, on their own connection, so an expected
value never comes from the code under test.

Each variant is named for what it returns; ``target`` is a started
``TestClient`` (its app's database), a database object (its context's path) or
a path. Every call opens one connection, runs one statement, commits and closes.
"""

import sqlite3
from collections.abc import Callable, Mapping, Sequence
from os import PathLike
from pathlib import Path
from typing import Any
from unittest.mock import patch

import pytest
from fastapi.testclient import TestClient

from app.database.core import DatabaseCore

# The result code behind each sentence of SQLite the tests raise.
_CODES = {
    "database is locked": sqlite3.SQLITE_BUSY,
    "database is busy": sqlite3.SQLITE_BUSY,
    "database table is locked": sqlite3.SQLITE_LOCKED,
    "database or disk is full": sqlite3.SQLITE_FULL,
}


def sqlite_error(sentence: str, *, code: int | None = None) -> sqlite3.OperationalError:
    """The error ``sqlite3`` raises with this sentence, its result code included.
    ``code`` when the sentence does not say it."""
    error = sqlite3.OperationalError(sentence)
    error.sqlite_errorcode = _CODES.get(sentence, sqlite3.SQLITE_ERROR) if code is None else code
    return error


def script_writes(
    db: object, monkeypatch: pytest.MonkeyPatch, **scripts: list[str | bool | None]
) -> None:
    """Each named database write follows its script, one entry per call:
    ``"full"`` or ``"busy"`` raises SQLite's answer, ``False`` answers that
    nothing was written, ``None`` (or an empty script) is the real write."""
    errors = {"full": "database or disk is full", "busy": "database is locked"}
    for name, script in scripts.items():
        real = getattr(db, name)

        def scripted(
            *args: object,
            _real: Callable[..., object] = real,
            _script: list[str | bool | None] = script,
            **kwargs: object,
        ) -> object:
            step = _script.pop(0) if _script else None
            if step in errors:
                raise sqlite_error(errors[step])
            if step is False:
                return False
            return _real(*args, **kwargs)

        monkeypatch.setattr(db, name, scripted)


type DatabaseTarget = TestClient | DatabaseCore | str | PathLike[str]
type SqlParams = Sequence[object] | Mapping[str, object]


# Reason: dispatches with hasattr, which pyright cannot narrow on a typed union
def database_path(target) -> Path:  # noqa: ANN001
    if hasattr(target, "app"):
        return Path(target.app.state.database.context.database_path)
    if hasattr(target, "context"):
        return Path(target.context.database_path)
    return Path(target)


def sql_rows(target: DatabaseTarget, statement: str, params: SqlParams = ()) -> list[tuple]:
    """Every row as a tuple."""
    conn = sqlite3.connect(database_path(target))
    try:
        rows = conn.execute(statement, params).fetchall()
        conn.commit()
        return rows
    finally:
        conn.close()


def sql_dicts(
    target: DatabaseTarget, statement: str, params: SqlParams = ()
) -> list[dict[str, Any]]:
    """Every row as a dict of column name to value."""
    conn = sqlite3.connect(database_path(target))
    conn.row_factory = sqlite3.Row
    try:
        rows = [dict(r) for r in conn.execute(statement, params)]
        conn.commit()
        return rows
    finally:
        conn.close()


def sql_exec(target: DatabaseTarget, statement: str, params: SqlParams = ()) -> None:
    """Run one statement that returns nothing a test reads."""
    conn = sqlite3.connect(database_path(target))
    try:
        conn.execute(statement, params)
        conn.commit()
    finally:
        conn.close()


def table_count(target: DatabaseTarget, table: str) -> int:
    """The number of rows in ``table`` (a name the test itself writes)."""
    return sql_rows(target, f"SELECT count(*) FROM {table}")[0][0]


def trace_connections(connect: Callable, statements: list[str]) -> Callable:
    """A connector that opens through ``connect``, records every statement the
    connection runs into ``statements`` and returns that same connection, which
    its caller closes as before."""

    def traced_connect(*args: object, **kwargs: object) -> sqlite3.Connection:
        conn = connect(*args, **kwargs)
        conn.set_trace_callback(statements.append)
        return conn

    return traced_connect


def count_steps[T](call: Callable[[], T]) -> tuple[int, T]:
    """The SQLite steps ``call`` takes (in units of ten instructions), across every
    connection the database opens for it, and its answer."""
    steps = [0]
    connect: Callable[..., sqlite3.Connection] = sqlite3.connect

    def counting_connect(*args: object, **kwargs: object) -> sqlite3.Connection:
        conn = connect(*args, **kwargs)

        def tick() -> int:
            steps[0] += 1
            return 0

        conn.set_progress_handler(tick, 10)
        return conn

    with patch("app.database.core.sqlite3.connect", side_effect=counting_connect):
        answer = call()
    return steps[0], answer
