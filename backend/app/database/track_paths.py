"""The stored forms of a track's path and the refusal of a taken one.

A leaf module: the core and the parts import it, and it imports no database module.
"""

import os
import sqlite3
import unicodedata
from pathlib import Path
from typing import overload


@overload
def _fold_path(p: str) -> str: ...
@overload
def _fold_path(p: None) -> None: ...
def _fold_path(p: str | None) -> str | None:
    if p is None:
        return None
    nfd = unicodedata.normalize
    return nfd("NFD", nfd("NFD", p).casefold())


class TrackPathTaken(Exception):
    """Another track's row already names this file: the unique index on
    ``tracks.file_path_fold`` refused the write, and the transaction it was in
    wrote nothing. The writers' own checks (``track_path_in_use``, the
    organizer's name choice) come first; this is what is left when two writers
    pass their checks for one path. ``uuid_id`` is the track whose write it was."""

    def __init__(self, uuid_id: str) -> None:
        super().__init__(uuid_id)
        self.uuid_id = uuid_id


def track_path_values(path: str | os.PathLike[str]) -> tuple[str, str, str]:
    """What every write of a track's path stores, in the order (``file_path``,
    ``file_path_fold``, ``file_folder_fold``): the path as given, its canonical
    caseless form, and that form of the folder it lies in. The one place the
    stored folds are computed, so no row's folds can differ from the folds of
    its path."""
    path = str(path)
    return path, _fold_path(path), _fold_path(str(Path(path).parent))


def _is_taken_path(error: sqlite3.IntegrityError) -> bool:
    """Whether ``error`` is the unique index on the folded path refusing a row."""
    return str(error) == "UNIQUE constraint failed: tracks.file_path_fold"
