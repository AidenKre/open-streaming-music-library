"""Shared pieces of the queue tests: scratch job tables for the durable job runtime and
the recorder of which user a queue served.

A scratch job table is a test table with the composite key (owner_id, job_uuid) that
``app.core.job_runtime`` claims from. Only a table name a test module registered through
``register_scratch_job_table`` is created, written or read here.
"""

import sqlite3
from collections.abc import Iterable
from pathlib import Path

from app.core.job_runtime import register_job_table

_SCRATCH_TABLES: set[str] = set()


def register_scratch_job_table(table: str) -> None:
    """Register ``table`` with the job runtime (composite key, ``done``, ``failed`` and
    ``cancelled`` terminal) and allow this module to create and write it."""
    register_job_table(
        table,
        key_columns=("owner_id", "job_uuid"),
        state_column="state",
        terminal_states=("done", "failed", "cancelled"),
    )
    _SCRATCH_TABLES.add(table)


def _scratch(table: str) -> str:
    if table not in _SCRATCH_TABLES:
        raise ValueError("not a scratch job table of a test module")
    return table


def connect_job_table(path: Path) -> sqlite3.Connection:
    """A new connection with the five-second lock wait; every caller owns its own."""
    return sqlite3.connect(path, timeout=5)


def create_job_table(path: Path, table: str) -> None:
    table = _scratch(table)
    conn = sqlite3.connect(path)
    try:
        conn.execute(
            f"CREATE TABLE {table} ("
            " owner_id INTEGER NOT NULL, job_uuid TEXT NOT NULL,"
            " state TEXT NOT NULL, lease_boot_id TEXT,"
            " cancel_requested INTEGER NOT NULL DEFAULT 0,"
            " PRIMARY KEY (owner_id, job_uuid))"
        )
        conn.commit()
    finally:
        conn.close()


def insert_job(
    path: Path, table: str, owner: int, job: str, state: str = "pending", lease: str | None = None
) -> None:
    table = _scratch(table)
    conn = connect_job_table(path)
    try:
        conn.execute(
            f"INSERT INTO {table} (owner_id, job_uuid, state, lease_boot_id) VALUES (?, ?, ?, ?)",
            (owner, job, state, lease),
        )
        conn.commit()
    finally:
        conn.close()


def job_row(path: Path, table: str, owner: int, job: str) -> dict | None:
    table = _scratch(table)
    conn = connect_job_table(path)
    conn.row_factory = sqlite3.Row
    try:
        found = conn.execute(
            f"SELECT * FROM {table} WHERE owner_id = ? AND job_uuid = ?", (owner, job)
        ).fetchone()
        return dict(found) if found is not None else None
    finally:
        conn.close()


class Turns:
    """Least recently served first, never served first in ID order (as ``UserTurns``).
    ``calls`` is the log of the owners ``served`` was told about; each test makes its own."""

    def __init__(self) -> None:
        self.last: dict[int, int] = {}
        self.calls: list[int] = []
        self._tick = 0

    def order(self, ids: Iterable[int]) -> list[int]:
        return sorted(ids, key=lambda i: (i in self.last, self.last.get(i, 0), i))

    def served(self, owner: int) -> None:
        self._tick += 1
        self.last[owner] = self._tick
        self.calls.append(owner)
