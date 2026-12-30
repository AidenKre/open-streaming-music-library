"""Hard delete of one user.

Five idempotent steps; the ``users`` row goes last so a rerun always finds
the user. ``run_user_delete`` runs them with the server stopped or starting;
a running server's worker (``account_removal``) calls them one by one. The disk
marks (``disk_marks``) are checked before every step, and a deletion stops
while they are not proven.
"""

import logging
import os
import re
import shutil
import stat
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
from app.services.cover_art_manager import _FORMAT_TO_EXT
from app.services.disk_marks import create_disk_marks_if_none, disk_mark_problem
from app.services.encoded_cache import TrackCaches, evict_track_caches
from app.services.path_sanitize import PathEscapesRoot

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


def _user_roots(
    user: dict, paths: DeletePaths, match_case: bool = True, *, import_folder: bool = True
) -> list[tuple[Path, str]]:
    folder = user["library_folder"]
    return [
        (paths.music_library_dir, folder),
        *(_import_root_names(folder, paths, match_case) if import_folder else []),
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


def check_delete_guards(
    user: dict, paths: DeletePaths, others: Iterable[dict] = (), *, import_folder: bool = True
) -> None:
    """``import_folder`` is False once the account's import folder was emptied:
    it is left alone from then on, so whatever stands there is not examined."""
    try:
        library_root(paths.music_library_dir, user)
    except PathEscapesRoot as exc:
        raise DeleteRefused(str(exc)) from exc
    folder = user["library_folder"]
    if folder.startswith("."):
        raise DeleteRefused(f"library_folder {folder!r} is an internal directory name")
    for base, name in _user_roots(user, paths, import_folder=import_folder):
        root = base / name
        if os.path.islink(root):
            raise DeleteRefused(f"{root} is a symlink")
        if root.exists() and root.resolve() != base.resolve() / name:
            raise DeleteRefused(f"{root} does not resolve to {base.resolve() / name}")
    cover = paths.cover_art_dir
    if os.path.islink(cover) or (
        cover.exists() and cover.resolve() != paths.app_data_dir.resolve() / "cover_art"
    ):
        raise DeleteRefused(f"{cover} is not the cover_art directory under the data dir")
    own = _user_roots(user, paths, import_folder=import_folder)
    roots = [(base / name).resolve() for base, name in own]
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


def mark(db: Database, user: dict, paths: DeletePaths) -> int:
    db.mark_user_deleting(user["id"], int(time.time()))
    return 0


def _name_has_key(name: str, keys: Collection[str], separator: str, whole_name: bool) -> bool:
    """True when ``name`` is a key, or starts with a key followed by ``separator``."""
    if whole_name and name in keys:
        return True
    at = name.find(separator)
    while at != -1:
        if name[:at] in keys:
            return True
        at = name.find(separator, at + 1)
    return False


def _remove_matching(
    directory: Path, keys: Collection[str], separator: str, whole_name: bool = False
) -> int:
    if not directory.is_dir():
        return 0
    removed = 0
    for entry in directory.iterdir():
        if _name_has_key(entry.name, keys, separator, whole_name) and (
            entry.is_symlink() or entry.is_file()
        ):
            entry.unlink(missing_ok=True)
            removed += 1
    return removed


def _remove_tree(root: Path) -> int:
    """1 when a folder was there and is now gone. Only "not there" counts as
    nothing to do: a folder that cannot be looked at is an error."""
    try:
        mode = os.lstat(root).st_mode
    except (FileNotFoundError, NotADirectoryError):
        return 0
    if stat.S_ISLNK(mode):
        raise DeleteRefused(f"{root} is a symlink")
    if not stat.S_ISDIR(mode):
        return 0
    shutil.rmtree(root)
    return 1


def _remove_folders(db: Database, user: dict, paths: DeletePaths) -> int:
    roots = _user_roots(user, paths)
    removed = 0
    # Once only: files put there afterwards may be meant for the next person of that name.
    if not db.import_folder_removed(user["id"]):
        for base, name in roots:
            if base == paths.user_import_dir:
                removed += _remove_tree(base / name)
        # An absent folder proves nothing unless the disk is still there.
        require_disk_marks(db, paths)
        db.record_import_folder_removed(user["id"])
    for base, name in roots:
        if base != paths.user_import_dir:
            removed += _remove_tree(base / name)
    return removed


def remove_files(
    db: Database,
    user: dict,
    paths: DeletePaths,
    caches: tuple[TrackCaches, TrackCaches] | None = None,
) -> int:
    """``caches`` are a running server's two encoded caches. Without them the
    cache files are removed by name, which needs the server stopped."""
    removed = _remove_folders(db, user, paths)
    uuids = db.list_user_track_uuids_for_delete(user["id"])
    if not uuids:
        return removed
    removed += _remove_matching(paths.staging_dir, set(uuids), ".", whole_name=True)
    if caches is not None:
        for uuid_id in uuids:
            evict_track_caches(uuid_id, *caches)
        return removed
    cache_keys = {u.replace("/", "_") for u in uuids}
    for cache_dir in paths.cache_dirs:
        removed += _remove_matching(cache_dir, cache_keys, "__q")
    return removed


def delete_rows(db: Database, user: dict, paths: DeletePaths) -> int:
    return db.purge_user_rows(user["id"], delete_order())


_ART_NAME = re.compile(
    r"^[0-9a-f]{64}(" + "|".join(re.escape(e) for e in _FORMAT_TO_EXT.values()) + ")$"
)


def sweep_art_files(db: Database, user: dict, paths: DeletePaths) -> int:
    if not paths.cover_art_dir.is_dir():
        return 0
    removed = 0
    referenced = {Path(p).name for p in db.get_cover_art_file_paths()}
    for entry in paths.cover_art_dir.iterdir():
        if entry.is_symlink() or not entry.is_file():
            continue
        if _ART_NAME.match(entry.name) and entry.name not in referenced:
            entry.unlink(missing_ok=True)
            removed += 1
    return removed


def delete_user_row(db: Database, user: dict, paths: DeletePaths) -> int:
    return db.delete_user_row(user["id"])


STEPS = [mark, remove_files, delete_rows, sweep_art_files, delete_user_row]


def run_user_delete(db: Database, user_id: int, paths: DeletePaths) -> None:
    user = db.get_user(user_id)
    if user is None:
        return
    require_disk_marks(db, paths)
    others = [u for u in db.list_user_folders() if u["id"] != user_id]
    in_use = not db.import_folder_removed(user_id)
    check_delete_guards(user, paths, others=others, import_folder=in_use)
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
    """At start-up: record the roots ``users delete`` compares with, write the
    disk marks if none are stored, then finish interrupted deletes."""
    for key in RECORDED_ROOT_KEYS:
        db.set_setting(key, str(Path(getattr(settings, key)).resolve()))
    paths = DeletePaths.from_settings(settings)
    create_disk_marks_if_none(db, paths.music_library_dir, paths.user_import_dir)
    resume_user_deletes(db, paths)
