"""How journal recovery names a file in an operator line (as it lies inside the
music folder) and a kept row, with start-up recovery's warnings about a file left,
an unreadable file removed and a row kept."""

import os
from pathlib import Path

from app.core.invariant import not_none
from app.core.log_text import escape_unprintable, name_in_music_folder
from app.core.operator_log import operator_logger
from app.database.database import Database


def journal_file_name(path: str | os.PathLike[str], music_library_dir: Path) -> str:
    return escape_unprintable(name_in_music_folder(path, music_library_dir))


def kept_row_subject(
    database: Database, entry: dict, music_library_dir: Path, *, track_file: str | None = None
) -> str:
    """The end of a line about a kept row: its file, its person and what waits.
    ``track_file`` is the track's file where the caller knows it; else it is read.
    Never raises: a row that cannot be read is often why the line is written."""
    try:
        owner = entry["owner_id"]
        current = track_file or database.get_track_file_path(entry["uuid_id"], owner_id=owner)
        of_row = [p for p in (entry["old_path"], entry["new_path"]) if p]
        path = current or next((p for p in of_row if os.path.lexists(p)), of_row[0])
        name = journal_file_name(path, music_library_dir)
        person = escape_unprintable(not_none(database.get_user(owner), "the user")["username"])
    # Reason: A line that cannot name its file must still be written.
    except Exception:  # noqa: BLE001
        return "its file and user could not be read"
    subject = f'"{name}" of user "{person}"'
    if current is None:
        return f"no track has the file {subject} now"
    return (
        f"{subject} cannot be edited, converted or deleted until "
        "its record is settled; every start tries again"
    )


def tell_left_in_place(entry: dict, path: Path, music_library_dir: Path) -> None:
    _tell_file(entry, "a file nothing could read was left in place", path, music_library_dir)


def tell_unreadable_removed(entry: dict, path: Path, music_library_dir: Path) -> None:
    _tell_file(entry, "an unreadable leftover file was removed", path, music_library_dir)


def _tell_file(entry: dict, what: str, path: Path, music_library_dir: Path) -> None:
    operator_logger.warning(
        'journal entry %s for track %s: %s: "%s"',
        entry["id"],
        entry["uuid_id"],
        what,
        journal_file_name(path, music_library_dir),
    )


def tell_kept(database: Database, entry: dict, music_library_dir: Path, reason: str) -> None:
    """The warning about a row that start-up recovery keeps."""
    operator_logger.warning(
        "journal entry %s for track %s kept: %s; %s",
        entry["id"],
        entry["uuid_id"],
        reason,
        kept_row_subject(database, entry, music_library_dir),
    )
