"""The one rule that says whether a database error means "the database was
busy": SQLite's busy/locked answers."""

import sqlite3


def is_sqlite_busy(exc: BaseException | None) -> bool:
    """True only for a SQLite ``OperationalError`` whose result code says the
    database (or a table) is locked or busy; any other error is not busy."""
    if not isinstance(exc, sqlite3.OperationalError):
        return False
    # An extended code has the plain one in its lowest byte. An error the ``sqlite3``
    # module raises itself has none.
    code = getattr(exc, "sqlite_errorcode", 0) & 0xFF
    return code in (sqlite3.SQLITE_BUSY, sqlite3.SQLITE_LOCKED)
