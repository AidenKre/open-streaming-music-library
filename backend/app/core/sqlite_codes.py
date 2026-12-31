"""The primary result code of a SQLite error.

A leaf module: it imports nothing from the app."""


def primary_result_code(exc: BaseException) -> int:
    """The lowest byte of the extended code. 0 for an error without one: an
    error the ``sqlite3`` module raises itself, or one that is not SQLite's."""
    return getattr(exc, "sqlite_errorcode", 0) & 0xFF
