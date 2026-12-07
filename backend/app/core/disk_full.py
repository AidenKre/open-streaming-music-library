"""The one rule that says a disk is full. A tag edit, a conversion and a ZIP
upload's staging all ask it, so a full disk reads the same everywhere.

A leaf module: it imports nothing from the app."""

import errno
import sqlite3

DISK_FULL_CATEGORY = "disk full"
NO_SPACE_TEXT = "No space left on device"

_FULL_ERRNOS = (errno.ENOSPC, errno.EDQUOT)
_SQLITE_FULL_TEXT = "database or disk is full"


def _is_full_itself(exc: BaseException) -> bool:
    if isinstance(exc, OSError) and exc.errno in _FULL_ERRNOS:
        return True
    if isinstance(exc, sqlite3.OperationalError) and _SQLITE_FULL_TEXT in str(exc).lower():
        return True
    return getattr(exc, "category", None) == DISK_FULL_CATEGORY


def is_disk_full(exc: BaseException) -> bool:
    """True when ``exc`` is a full disk: an OSError with ENOSPC or EDQUOT, SQLite's
    "database or disk is full", or any error whose ``category`` is "disk full".
    A wrapper raised ``from`` such an error counts: its cause is read once."""
    if _is_full_itself(exc):
        return True
    cause = exc.__cause__
    return cause is not None and _is_full_itself(cause)


def output_says_disk_full(output: str | bytes) -> bool:
    """True when a tool's error output says the disk is full."""
    if isinstance(output, bytes):
        output = output.decode("utf-8", errors="replace")
    return NO_SPACE_TEXT in output
