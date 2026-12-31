"""Internal directories under MUSIC_LIBRARY_DIR."""

import os
from collections.abc import Sequence
from pathlib import Path
from typing import Never

from app.core.operator_log import operator_logger

STAGING = ".staging"
UPLOADS = ".uploads"
DELETING = ".deleting"
# Import-folder archives unpack here, so their files reach the library by a rename.
IMPORT_UNPACK_DIR = ".import-unpack"
INTERNAL_DIRS: tuple[str, ...] = (STAGING, UPLOADS, DELETING, IMPORT_UNPACK_DIR)


class InternalDirRefused(RuntimeError):
    pass


def is_or_inside(a: Path, b: Path) -> bool:
    """True when ``a`` is ``b`` or inside it. Compares by filesystem identity
    (so case aliases on case-insensitive volumes match) where the paths exist,
    and by resolved path otherwise."""
    a, b = a.resolve(), b.resolve()
    if a == b or b in a.parents:
        return True
    if not b.exists():
        return False
    for ancestor in (a, *a.parents):
        try:
            if os.path.samefile(ancestor, b):
                return True
        except OSError:
            continue
    return False


def refuse_overlapping_dirs(
    import_dir: Path,
    user_import_dir: Path,
    library_dir: Path,
    app_data_dir: Path,
) -> None:
    """Fail startup if any two of import_dir, user_import_dir and
    music_library_dir are the same or one is nested in the other — otherwise
    edit staging (under the library) or another tree's files could be
    re-ingested by an import watcher — or if app_data_dir is, or is inside,
    one of them (its caches would be ingested, or adopted as a user folder).
    Other trees inside the data dir are allowed."""
    trees = [
        ("import_dir", import_dir),
        ("user_import_dir", user_import_dir),
        ("music_library_dir", library_dir),
    ]
    pairs = [
        (name_a, a, name_b, b)
        for i, (name_a, a) in enumerate(trees)
        for name_b, b in trees[i + 1 :]
        if is_or_inside(a, b) or is_or_inside(b, a)
    ]
    pairs += [
        ("app_data_dir", app_data_dir, name, tree)
        for name, tree in trees
        if is_or_inside(app_data_dir, tree)
    ]
    for name_a, a, name_b, b in pairs:
        raise RuntimeError(
            f"{name_a} ({a.resolve()}) and {name_b} ({b.resolve()}) must not overlap"
        )


def is_internal_path(path: str | os.PathLike[str], root: str | os.PathLike[str]) -> bool:
    """True when ``path`` is inside ``root`` and any component of its path
    relative to ``root`` names an internal dir. Components above ``root``
    never count."""
    path, root = Path(path).resolve(), Path(root).resolve()
    if not path.is_relative_to(root):
        return False
    return any(part in INTERNAL_DIRS for part in path.relative_to(root).parts)


def internal_dirs(music_library_dir: str | os.PathLike[str]) -> tuple[Path, ...]:
    return tuple(Path(music_library_dir) / name for name in INTERNAL_DIRS)


def filesystem_id(path: str | os.PathLike[str]) -> int:
    return os.stat(path).st_dev


def _refuse(message: str) -> Never:
    # Names and setting names only, never a path.
    operator_logger.error("Startup refused: %s", message)
    raise InternalDirRefused(message)


def check_internal_dirs(
    music_library_dir: str | os.PathLike[str],
    *,
    import_trees: Sequence[str | os.PathLike[str] | tuple[str, str | os.PathLike[str]]],
) -> None:
    """Validate every existing internal dir; writes nothing. Each import tree is a
    path or a (setting_name, path) pair; the setting name is what a refusal reports."""
    dirs = internal_dirs(music_library_dir)
    for name, path in zip(INTERNAL_DIRS, dirs, strict=False):
        if not os.path.lexists(path):
            continue
        if not path.is_dir():
            _refuse(f"{name} must be a directory")
        for entry in import_trees:
            setting, tree = entry if isinstance(entry, tuple) else (None, entry)
            tree = Path(tree)
            if is_or_inside(path, tree) or is_or_inside(tree, path):
                _refuse(
                    f"{name} must not overlap an import tree" + (f" ({setting})" if setting else "")
                )
        for other_name, other in zip(INTERNAL_DIRS, dirs, strict=False):
            if other_name != name and (is_or_inside(path, other) or is_or_inside(other, path)):
                _refuse(f"{name} must not overlap {other_name}")
        if filesystem_id(path) != filesystem_id(music_library_dir):
            _refuse(f"{name} must be on the same filesystem as music_library_dir")


def ensure_internal_dirs(
    music_library_dir: str | os.PathLike[str],
    *,
    import_trees: Sequence[str | os.PathLike[str] | tuple[str, str | os.PathLike[str]]],
) -> tuple[Path, ...]:
    """``check_internal_dirs``, then create the missing ones, so a refusal happens
    before any write."""
    check_internal_dirs(music_library_dir, import_trees=import_trees)
    dirs = internal_dirs(music_library_dir)
    for path in dirs:
        path.mkdir(exist_ok=True)
    return dirs
