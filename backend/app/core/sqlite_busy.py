"""The one rule that says whether a database error means "the database was
busy": SQLite's busy/locked answers."""

import sqlite3

from app.core.sqlite_codes import primary_result_code


def is_sqlite_busy(exc: BaseException | None) -> bool:
    """True only for a SQLite ``OperationalError`` whose result code says the
    database (or a table) is locked or busy; any other error is not busy."""
    if not isinstance(exc, sqlite3.OperationalError):
        return False
    code = primary_result_code(exc)
    return code in (sqlite3.SQLITE_BUSY, sqlite3.SQLITE_LOCKED)
