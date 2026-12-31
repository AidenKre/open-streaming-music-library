"""Proof that the music disk is the one the server knows.

One random value is kept in a mark file in the music folder, in a mark file in
the user import folder and in the settings. No account's files are removed
unless all three agree.
"""

import os
import secrets
from pathlib import Path

from app.core.durable_fs import fsync_dir, fsync_file
from app.core.operator_log import operator_logger
from app.database import DatabaseError
from app.database.database import Database
from app.services.import_outcome import open_regular_file

# Stored on users' disks: never rename it. Its name must stay one the import
# watchers ignore (no audio or archive suffix).
MARK_FILE = ".server-mark"
MARK_KEY = "disk_mark"


def _folders(music_library_dir: Path, user_import_dir: Path) -> tuple[tuple[str, Path], ...]:
    # Setting names, not paths: these texts go to the server log.
    return (
        ("music folder (MUSIC_LIBRARY_DIR)", music_library_dir),
        ("user import folder (USER_IMPORT_DIR)", user_import_dir),
    )


def _write_file(path: Path, value: str) -> None:
    flags = os.O_WRONLY | os.O_CREAT | os.O_TRUNC | os.O_NOFOLLOW | os.O_NONBLOCK
    with os.fdopen(os.open(path, flags, 0o644), "wb") as handle:
        handle.write(value.encode())
    fsync_file(path)
    fsync_dir(path.parent)


def overwrite_disk_marks(db: Database, music_library_dir: Path, user_import_dir: Path) -> None:
    """Replace any marks with a new value, whatever disk is there. The import
    folder goes first: when it cannot be marked, the next start still finds the
    old mark in the music folder. Creates no folder."""
    value = secrets.token_hex(16)
    _write_file(user_import_dir / MARK_FILE, value)
    mark_music_folder(db, music_library_dir, value)


def mark_music_folder(db: Database, music_library_dir: Path, value: str) -> None:
    _write_file(music_library_dir / MARK_FILE, value)
    db.set_setting(MARK_KEY, value)


def create_disk_marks_if_none(db: Database, music_library_dir: Path, user_import_dir: Path) -> None:
    """Make the first marks; does nothing once a value is stored. A file that
    cannot be written never stops the start-up."""
    # read_setting raises: a failed read must never count as "not stored".
    if db.read_setting(MARK_KEY) is not None:
        return
    try:
        overwrite_disk_marks(db, music_library_dir, user_import_dir)
    except OSError as exc:
        operator_logger.error(
            "The disk marks could not be written (%s).", exc.strerror or type(exc).__name__
        )


def _file_problem(path: Path, value: bytes) -> str | None:
    try:
        with open_regular_file(path) as handle:
            found = handle.read(len(value) + 1)
    except (FileNotFoundError, NotADirectoryError):
        return "is missing"
    except OSError as exc:
        return f"could not be read ({exc.strerror or type(exc).__name__})"
    return None if found == value else "is different"


def disk_mark_problem(db: Database, music_library_dir: Path, user_import_dir: Path) -> str | None:
    """None when both mark files hold exactly the stored value; otherwise
    what is wrong, for the log."""
    try:
        value = db.read_setting(MARK_KEY)
    except (DatabaseError, OSError) as exc:
        return f"the stored disk mark could not be read ({exc})"
    if not value:
        return "no disk mark is stored in the settings"
    problems = [
        f"the mark file {MARK_FILE} in the {name} {problem}"
        for name, folder in _folders(music_library_dir, user_import_dir)
        if (problem := _file_problem(folder / MARK_FILE, value.encode()))
    ]
    return "; ".join(problems) or None
