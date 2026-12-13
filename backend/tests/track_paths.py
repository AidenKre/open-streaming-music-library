"""A track's stored path and the folded forms stored with it, for tests that
write ``tracks`` rows with plain SQL.

The product writes ``file_path``, ``file_path_fold`` and ``file_folder_fold``
in one statement (``app.database.core.track_path_values``); a test that
writes a row by hand does the same through these helpers, so its database is
one the product could have made. ``stale_path_rows`` is the check over a whole
database: every row's stored folds are the folds of its path.
"""

import sqlite3
from collections.abc import Mapping
from os import PathLike

from app.database.core import track_path_values
from tests.sqlite_helpers import DatabaseTarget, database_path

# The columns every write of a track's path sets together, in the order of
# ``path_values``; for a hand-written INSERT or UPDATE.
PATH_COLUMNS = "file_path, file_path_fold, file_folder_fold"
PATH_MARKS = "?, ?, ?"
SET_PATH = "file_path = ?, file_path_fold = ?, file_folder_fold = ?"

UNIQUE_PATH_INDEX = "idx_tracks_file_path_fold"


def path_values(path: str | PathLike[str]) -> tuple[str, str, str]:
    """The values of ``PATH_COLUMNS`` for ``path``."""
    return track_path_values(path)


def set_track_path(target: DatabaseTarget, uuid_id: str, path: str | PathLike[str]) -> None:
    """Point a track's row at ``path`` with plain SQL, on its own connection."""
    conn = sqlite3.connect(database_path(target))
    try:
        conn.execute(
            f"UPDATE tracks SET {SET_PATH} WHERE uuid_id = ?", (*path_values(path), uuid_id)
        )
        conn.commit()
    finally:
        conn.close()


def set_track_paths(
    target: DatabaseTarget, paths_by_uuid: Mapping[str, str | PathLike[str]]
) -> None:
    """Point several tracks' rows at their paths (``{uuid_id: path}``) with plain
    SQL, in one statement run per row and one commit, on its own connection."""
    conn = sqlite3.connect(database_path(target))
    try:
        conn.executemany(
            f"UPDATE tracks SET {SET_PATH} WHERE uuid_id = ?",
            [(*path_values(path), uuid_id) for uuid_id, path in paths_by_uuid.items()],
        )
        conn.commit()
    finally:
        conn.close()


def allow_two_tracks_on_one_path(target: DatabaseTarget) -> None:
    """Drop the unique index on the folded path, so a test can plant the state
    the database refuses (two rows naming one file) and show what the code
    that meets it does."""
    conn = sqlite3.connect(database_path(target))
    try:
        conn.execute(f"DROP INDEX {UNIQUE_PATH_INDEX}")
        conn.commit()
    finally:
        conn.close()


def stale_path_rows(target: DatabaseTarget) -> list[tuple]:
    """Every track whose stored folded forms are not the ones of its path, as
    (uuid_id, file_path, stored columns...). Empty for a consistent database."""
    conn = sqlite3.connect(database_path(target))
    try:
        rows = conn.execute(f"SELECT uuid_id, {PATH_COLUMNS} FROM tracks").fetchall()
    finally:
        conn.close()
    return [row for row in rows if tuple(row[1:]) != path_values(row[1])]
