"""The ledger's admission reads nothing about a user's library when the user has no limit:
the sums over the user's tracks and announced items would be thrown away, and they run
under the database's write lock."""

import os
import re
import sqlite3
from collections.abc import Iterable
from pathlib import Path
from typing import Unpack

import pytest

from app.database import core
from app.library import Library
from app.services.storage_ledger import UPLOAD_RECEIVE, StorageLedger
from tests.conftest import _OpenOptions
from tests.database_fixtures import OwnedTestDatabase
from tests.generated_rows import fill_user
from tests.owned_database import add_test_user
from tests.rows import set_storage_limit
from tests.test_storage_limit_allocation import _allocate, _request

LIMIT = 1_000_000
_TRACK_READ = re.compile(r"\bFROM\s+tracks\b", re.IGNORECASE)
_ANNOUNCED_READ = re.compile(r"SUM\(expected_bytes\)", re.IGNORECASE)


@pytest.fixture
def library(db: OwnedTestDatabase) -> Library:
    return Library(db, add_test_user(db, "sam"))


@pytest.fixture
def statements(monkeypatch: pytest.MonkeyPatch) -> list[str]:
    """Every statement run on a connection the database opens from now on."""
    seen: list[str] = []
    real_open = core.open_connection

    def open_traced(
        path: str | os.PathLike[str], **kwargs: Unpack[_OpenOptions]
    ) -> sqlite3.Connection:
        conn = real_open(path, **kwargs)
        conn.set_trace_callback(seen.append)
        return conn

    monkeypatch.setattr(core, "open_connection", open_traced)
    return seen


def _reads_of_the_library(statements: Iterable[str]) -> list[str]:
    return [s for s in statements if _TRACK_READ.search(s) or _ANNOUNCED_READ.search(s)]


def test_a_receive_for_a_user_without_a_limit_reads_no_track_sizes(
    db: OwnedTestDatabase, library: Library, tmp_path: Path, statements: list[str]
) -> None:
    set_storage_limit(db, library.owner_id, "none")
    fill_user(db, owner_id=library.owner_id, tracks=10, size=1000)
    ledger = StorageLedger(
        db,
        path=tmp_path,
        floor_bytes=0,
        boot_id="boot",
        default_limit_bytes=LIMIT,
        disk_usage=lambda path: type("Usage", (), {"total": 10**12, "used": 0, "free": 10**12})(),
    )
    statements.clear()

    ledger.reserve(owner_id=library.owner_id, purpose=UPLOAD_RECEIVE, nbytes=500, counts=500)

    assert statements, "the reservation ran no statement at all"
    assert _reads_of_the_library(statements) == []


def test_an_allocation_for_a_user_without_a_limit_reads_no_track_sizes_or_announced_bytes(
    db: OwnedTestDatabase, library: Library, statements: list[str]
) -> None:
    set_storage_limit(db, library.owner_id, "none")
    fill_user(db, owner_id=library.owner_id, tracks=10, size=1000)
    statements.clear()

    created, _ = _allocate(library, _request("d4", [10 * LIMIT]))

    assert created is True
    assert statements, "the allocation ran no statement at all"
    assert _reads_of_the_library(statements) == []


def test_a_user_with_a_limit_still_has_the_library_read_at_admission(
    db: OwnedTestDatabase, library: Library, statements: list[str]
) -> None:
    set_storage_limit(db, library.owner_id, 10 * LIMIT)
    fill_user(db, owner_id=library.owner_id, tracks=10, size=1000)
    statements.clear()

    _allocate(library, _request("d4", [1]))

    assert any(_TRACK_READ.search(s) for s in statements)
    assert any(_ANNOUNCED_READ.search(s) for s in statements)
