"""The operator's lines of both journal recoveries. A file is named as it lies
inside the music folder."""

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
        path = current or entry["old_path"] or entry["new_path"]
        name = journal_file_name(path, music_library_dir)
        person = escape_unprintable(not_none(database.get_user(owner), "the user")["username"])
    # Reason: A line that cannot name its file must still be written.
    except Exception:  # noqa: BLE001
        return "its file and user could not be read"
    subject = f'"{name}" of user "{person}"'
    if current is None:
        return f"no track has the file {subject} now"
    return f"{subject} cannot be edited, converted or deleted until a later start settles it"


def tell_left(entry: dict, name: str) -> None:
    _tell_file(entry, "a file nothing could read was left in place", name)


def tell_unreadable(entry: dict, name: str) -> None:
    _tell_file(entry, "an unreadable leftover file was removed", name)


def _tell_file(entry: dict, what: str, name: str) -> None:
    operator_logger.warning(
        'journal entry %s for track %s: %s: "%s"', entry["id"], entry["uuid_id"], what, name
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
