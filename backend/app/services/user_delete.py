"""Offline hard delete of one user (``users delete``).

Four idempotent steps; the ``users`` row goes last so a rerun always finds
the user. Only ever run with the server stopped. The disk marks
(``disk_marks``) are checked before every step, and a deletion stops while they
are not proven.
"""

import logging
import os
import shutil
import time
from collections.abc import Collection, Iterable
from dataclasses import dataclass
from pathlib import Path
from typing import Self

from app.config import Settings
from app.core.internal_dirs import DELETING, IMPORT_UNPACK_DIR, STAGING, UPLOADS
from app.core.operator_log import operator_logger
from app.database.database import Database
from app.database.table_registry import delete_order
from app.library import library_root
from app.library_folders import matching_import_dirs
from app.services.cover_art_thumbnails import remove_with_thumbnails
from app.services.disk_marks import disk_mark_problem
from app.services.encoded_cache import remove_encoded_files
from app.services.path_sanitize import PathEscapesRoot
from app.services.staged_files import staged_track_uuid

# Roots the server records at startup so `users delete` can refuse to run
# against a different tree.
RECORDED_ROOT_KEYS = ("music_library_dir", "import_dir", "user_import_dir")


class DeleteRefused(Exception):
    pass


class DiskNotProven(DeleteRefused):
    pass


@dataclass(frozen=True)
class DeletePaths:
    app_data_dir: Path
    import_dir: Path
    music_library_dir: Path
    user_import_dir: Path
    workspace_root: Path
    staging_dir: Path
    uploads_dir: Path
    deleting_dir: Path
    cache_dirs: tuple[Path, Path]
    cover_art_dir: Path

    @classmethod
    def from_settings(cls, settings: Settings) -> Self:
        data = Path(settings.app_data_dir)
        music = Path(settings.music_library_dir)
        return cls(
            app_data_dir=data,
            import_dir=Path(settings.import_dir),
            music_library_dir=music,
            user_import_dir=Path(settings.user_import_dir),
            workspace_root=music / IMPORT_UNPACK_DIR,
            staging_dir=music / STAGING,
            uploads_dir=music / UPLOADS,
            deleting_dir=music / DELETING,
            cache_dirs=(data / "encoded_cache", data / "default_cache"),
            cover_art_dir=data / "cover_art",
        )


def _import_root_names(folder: str, paths: DeletePaths, match_case: bool) -> list[tuple[Path, str]]:
    # Every on-disk spelling the matcher finds; the exact spelling when none
    # exists, so a misconfigured root is still refused.
    names = []
    if match_case:
        names = [e.name for e in matching_import_dirs(paths.user_import_dir, folder)]
    return [(paths.user_import_dir, name) for name in names or [folder]]


def _user_roots(user: dict, paths: DeletePaths, match_case: bool = True) -> list[tuple[Path, str]]:
    folder = user["library_folder"]
    return [
        (paths.music_library_dir, folder),
        *_import_root_names(folder, paths, match_case),
        (paths.workspace_root, f"u{user['id']}"),
        (paths.uploads_dir, str(user["id"])),  # the user's staged uploads
        (paths.deleting_dir, str(user["id"])),  # the user's deletion quarantine
    ]


def _configured_dirs(paths: DeletePaths) -> list[Path]:
    return [
        paths.app_data_dir,
        paths.import_dir,
        paths.music_library_dir,
        paths.user_import_dir,
        paths.workspace_root,
        paths.staging_dir,
        paths.uploads_dir,
        paths.deleting_dir,
        paths.cover_art_dir,
        *paths.cache_dirs,
    ]


def check_delete_guards(user: dict, paths: DeletePaths, others: Iterable[dict] = ()) -> None:
    try:
        library_root(paths.music_library_dir, user)
    except PathEscapesRoot as exc:
        raise DeleteRefused(str(exc)) from exc
    folder = user["library_folder"]
    if folder.startswith("."):
        raise DeleteRefused(f"library_folder {folder!r} is an internal directory name")
    for base, name in _user_roots(user, paths):
        root = base / name
        if os.path.islink(root):
            raise DeleteRefused(f"{root} is a symlink")
        if root.exists() and root.resolve() != base.resolve() / name:
            raise DeleteRefused(f"{root} does not resolve to {base.resolve() / name}")
    cover = paths.cover_art_dir
    if os.path.islink(cover) or (
        cover.exists() and cover.resolve() != paths.app_data_dir.resolve() / cover.name
    ):
        raise DeleteRefused(f"{cover} is not the cover_art directory under the data dir")
    roots = [(base / name).resolve() for base, name in _user_roots(user, paths)]
    protected = [d.resolve() for d in _configured_dirs(paths)]
    for other in others:
        protected += [
            (base / name).resolve() for base, name in _user_roots(other, paths, match_case=False)
        ]
    for root in roots:
        for other in protected:
            if other == root or other.is_relative_to(root):
                raise DeleteRefused(f"{root} is, or contains, {other}; refusing to delete it")


def require_disk_marks(db: Database, paths: DeletePaths) -> None:
    problem = disk_mark_problem(db, paths.music_library_dir, paths.user_import_dir)
    if problem:
        raise DiskNotProven(
            f"Account deletion is stopped: {problem}. Check that the music disk is mounted. If the "
            "music was moved on purpose, stop the server and run `library write-marks`."
        )


def mark(db: Database, user: dict, paths: DeletePaths) -> None:
    db.mark_user_deleting(user["id"], int(time.time()))


def _remove_staged_files(staging_dir: Path, uuids: Collection[str]) -> None:
    """Every file of these tracks, also one that is no known kind of staged file."""
    if not staging_dir.is_dir():
        return
    for entry in staging_dir.iterdir():
        if staged_track_uuid(entry.name) in uuids and (entry.is_symlink() or entry.is_file()):
            entry.unlink(missing_ok=True)


def remove_files(db: Database, user: dict, paths: DeletePaths) -> None:
    for base, name in _user_roots(user, paths):
        root = base / name
        if os.path.islink(root):
            raise DeleteRefused(f"{root} is a symlink")
        if root.is_dir():
            shutil.rmtree(root)
    uuids = db.list_user_track_uuids_for_delete(user["id"])
    _remove_staged_files(paths.staging_dir, uuids)
    for cache_dir in paths.cache_dirs:
        for uuid_id in uuids:
            remove_encoded_files(cache_dir, uuid_id)


def _remove_cover(cover: Path) -> None:
    if cover.is_symlink() or (cover.exists() and not cover.is_file()):
        operator_logger.warning("Cover art %s was not removed: it is not a file", cover.name)
        return
    remove_with_thumbnails(cover)


def delete_rows(db: Database, user: dict, paths: DeletePaths) -> None:
    """The user's rows, and the files of the covers no other user's track uses."""
    db.purge_user_rows(
        user["id"],
        delete_order(),
        remove_cover=lambda file_name: _remove_cover(paths.cover_art_dir / file_name),
    )


def delete_user_row(db: Database, user: dict, paths: DeletePaths) -> None:
    db.delete_user_row(user["id"])


STEPS = [mark, remove_files, delete_rows, delete_user_row]


def run_user_delete(db: Database, user_id: int, paths: DeletePaths) -> None:
    user = db.get_user(user_id)
    if user is None:
        return
    require_disk_marks(db, paths)
    others = [u for u in db.list_user_folders() if u["id"] != user_id]
    check_delete_guards(user, paths, others=others)
    for step in STEPS:
        # A disk that went away looks like folders already removed.
        require_disk_marks(db, paths)
        step(db, user, paths)


def resume_user_deletes(db: Database, paths: DeletePaths) -> None:
    """Finish every delete a crash interrupted. Never blocks the boot."""
    try:
        # Checked with no delete waiting too, so every start says so.
        require_disk_marks(db, paths)
        for user in db.list_user_folders():
            if user["deleting_at"] is None:
                continue
            try:
                run_user_delete(db, user["id"], paths)
            except DiskNotProven:  # the disk went away: stop, and say so once
                raise
            # Reason: One user's interrupted delete must never block the boot.
            except Exception as exc:  # noqa: BLE001
                logging.getLogger(__name__).error(
                    "Could not finish deleting user %s: %s", user["username"], exc
                )
    except DiskNotProven as exc:
        operator_logger.error("%s", exc)


def start_user_deletes(db: Database, settings: Settings) -> None:
    """At start-up, after the disk marks were made: record the roots ``users
    delete`` compares with, then finish interrupted deletes."""
    for key in RECORDED_ROOT_KEYS:
        db.set_setting(key, str(Path(getattr(settings, key)).resolve()))
    resume_user_deletes(db, DeletePaths.from_settings(settings))
