"""The connection the duplicate finder's tests read the test database with."""

import pytest

from tests.schema_fixtures import connect
from tests.sqlite_helpers import database_path


@pytest.fixture
def conn(db):
    """A connection to the test database, owner foreign keys on; closed after the test."""
    connection = connect(database_path(db))
    try:
        yield connection
    finally:
        connection.close()
