"""The one rule that says a disk is full. A tag edit, a conversion and a ZIP
upload's staging all ask it, so a full disk reads the same everywhere.

A leaf module: it imports nothing from the app."""

import errno
import os
import sqlite3

DISK_FULL_CATEGORY = "disk full"

_FULL_ERRNOS = (errno.ENOSPC, errno.EDQUOT)


def is_disk_full(exc: BaseException) -> bool:
    """True when ``exc`` is a full disk: an OSError with ENOSPC or EDQUOT, SQLite's
    result code for one, or any error whose ``category`` is "disk full"."""
    if isinstance(exc, OSError) and exc.errno in _FULL_ERRNOS:
        return True
    if getattr(exc, "sqlite_errorcode", None) == sqlite3.SQLITE_FULL:
        return True
    return getattr(exc, "category", None) == DISK_FULL_CATEGORY


def output_says_disk_full(output: str | bytes) -> bool:
    """True when a tool's error output says the disk is full."""
    if isinstance(output, bytes):
        output = output.decode("utf-8", errors="replace")
    return any(os.strerror(code) in output for code in _FULL_ERRNOS)
