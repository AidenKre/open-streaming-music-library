"""Whether the disk with the music is there: the mark file at the top of the music
folder holds the value that the database knows."""

from pathlib import Path

from app.config import Settings
from app.core.durable_fs import fsync_file
from app.core.internal_dirs import (
    check_internal_dirs,
    ensure_internal_dirs,
    refuse_overlapping_dirs,
)
from app.core.operator_log import operator_logger
from app.database import Database
from app.services.disk_marks import MARK_FILE, MARK_KEY, write_disk_marks_once
from app.services.import_outcome import open_regular_file

MARK_LENGTH = 32


def _import_trees(settings: Settings) -> tuple[tuple[str, Path], ...]:
    return (("IMPORT_DIR", settings.import_dir), ("USER_IMPORT_DIR", settings.user_import_dir))


def check_folders(settings: Settings) -> None:
    """Refuse folders that overlap, before anything is written into the music folder."""
    settings.import_dir.mkdir(parents=True, exist_ok=True)
    # The watchers ingest anything dropped in import_dir / user_import_dir; edit
    # staging lives under music_library_dir. If any two of these trees
    # overlapped, a staged temp could be re-ingested as a new track. Fail fast
    # rather than corrupt the library.
    refuse_overlapping_dirs(
        settings.import_dir,
        settings.user_import_dir,
        settings.music_library_dir,
        settings.app_data_dir,
    )
    check_internal_dirs(settings.music_library_dir, import_trees=_import_trees(settings))


def prepare_music_folder(database: Database, settings: Settings) -> bool:
    """Make the server's own folders in the music folder; False, with nothing made,
    when the music disk is not there. The first start with a database takes the
    folder as it is and marks it."""
    folder = settings.music_library_dir
    mark = database.read_setting(MARK_KEY)
    if not _is_marked(folder, mark):
        operator_logger.error(
            "The music disk is not there: the folder in MUSIC_LIBRARY_DIR has no file %s with "
            "the text %s. Until the next start nothing is imported, edited, converted or deleted, "
            "and uploads are refused. Mount the disk and start the server again. If you emptied "
            "or replaced the folder on purpose, run this in it and start the server again: "
            "printf %%s %s > %s",
            MARK_FILE,
            mark,
            mark,
            MARK_FILE,
        )
        return False
    folder.mkdir(parents=True, exist_ok=True)
    ensure_internal_dirs(folder, import_trees=_import_trees(settings))
    write_disk_marks_once(database, folder, settings.user_import_dir)
    if database.read_setting(MARK_KEY) is None:
        _store_mark_of(folder, database)
    return True


def music_disk_there(database: Database, folder: Path) -> bool:
    """Whether the disk with the music is there now."""
    return _is_marked(folder, database.read_setting(MARK_KEY))


def _is_marked(folder: Path, mark: str | None) -> bool:
    """A database with no mark yet takes the folder as it is."""
    return mark is None or _has_mark(folder, mark)


def _store_mark_of(folder: Path, database: Database) -> None:
    """The import folder could not be marked. The mark in the music folder is enough
    to tell at the next start whether the music disk is there."""
    path = folder / MARK_FILE
    try:
        fsync_file(path)
        with open_regular_file(path) as handle:
            mark = handle.read(MARK_LENGTH + 1).decode("ascii", "replace")
    except OSError:
        return
    if len(mark) == MARK_LENGTH:
        database.set_setting(MARK_KEY, mark)


def _has_mark(folder: Path, mark: str) -> bool:
    try:
        with open_regular_file(folder / MARK_FILE) as handle:
            return handle.read(len(mark) + 1) == mark.encode()
    except OSError:
        return False
