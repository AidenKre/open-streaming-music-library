"""The schema allows exactly the storage ledger's purposes
(``app/core/storage_purposes.py``). ``init.sql`` is the schema's one
description (version 1), so the allowed list is read from its ``CHECK`` on
``storage_reservations.purpose``."""

import re
import sqlite3

import pytest

from app.core import storage_purposes
from tests.schema_fixtures import (
    INIT_SQL,
    schema_template,  # noqa: F401  (the fixture conn is built from)
)


@pytest.fixture
def conn(schema_conn: sqlite3.Connection) -> sqlite3.Connection:
    return schema_conn


def _module_purposes() -> set[str]:
    return set(storage_purposes.ALL_PURPOSES)


def _allowed_purposes() -> set[str]:
    sql = INIT_SQL.read_text()
    table = re.search(r"CREATE TABLE IF NOT EXISTS storage_reservations \((.*?)\n\);", sql, re.S)
    assert table is not None, "storage_reservations is not in init.sql"
    check = re.search(
        r"^\s*purpose\s+TEXT NOT NULL CHECK \(purpose IN \(([^)]*)\)", table.group(1), re.M
    )
    assert check is not None, "storage_reservations.purpose has no CHECK list"
    return set(re.findall(r"'([a-z_]+)'", check.group(1)))


def _reserve(conn: sqlite3.Connection, purpose: str) -> None:
    conn.execute(
        "INSERT INTO storage_reservations (owner_id, purpose, subject_ref, bytes, created_at)"
        " VALUES (1, ?, 's', 1, 1)",
        (purpose,),
    )


def test_the_module_names_the_purposes_it_should() -> None:
    assert {
        "conversion",
        "upload_receive",
        "upload_source",
        "upload_work_reserve",
        "upload_work",
        "upload_expand",
        "import_unpack",
        "tag_write",
    } <= _module_purposes()


def test_the_purposes_in_the_schema_are_the_ones_in_the_module() -> None:
    assert _allowed_purposes() == _module_purposes()


@pytest.mark.parametrize("purpose", sorted(_module_purposes()))
def test_each_module_purpose_is_stored(conn: sqlite3.Connection, purpose: str) -> None:
    _reserve(conn, purpose)

    [(stored,)] = conn.execute("SELECT purpose FROM storage_reservations")
    assert stored == purpose


@pytest.mark.parametrize("purpose", ["", "made_up", "UPLOAD_WORK"])
def test_any_other_purpose_is_refused(conn: sqlite3.Connection, purpose: str) -> None:
    with pytest.raises(sqlite3.IntegrityError):
        _reserve(conn, purpose)
