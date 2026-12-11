"""The connection the duplicate finder's tests read the test database with."""

import sqlite3
from collections.abc import Iterator

import pytest

from app.database.database import Database
from tests.schema_fixtures import connect
from tests.sqlite_helpers import database_path


@pytest.fixture
def conn(db: Database) -> Iterator[sqlite3.Connection]:
    """A connection to the test database, owner foreign keys on; closed after the test."""
    connection = connect(database_path(db))
    try:
        yield connection
    finally:
        connection.close()
