"""The admin tool's ``library check``: one user's library folder against their
tracks. A report: it writes no library file and no database row, walks into no
symbolic link and opens no library file; it runs beside the server. A track
path that runs through a link is resolved (``realpath``), so a file any
user's track reaches, directly or through links, is never unused, nor a file
that is a live track's file under a second name (the same ``st_dev`` and
``st_ino``: a hard link, a bind mount). Findings are written as they are found,
never collected."""

import os
import stat
import time
from collections.abc import Iterable
from pathlib import Path
from typing import NamedTuple, Protocol

from app.config import Settings
from app.core.log_text import escape_unprintable
from app.database import is_being_deleted
from app.database.core import _fold_path
from app.database.database import Database
from app.services.file_ops import is_temp_name


class ReportNotWritten(Exception):
    """The report could not be written; ``error`` is the ``OSError``. Not an
    ``OSError`` itself, so the walk never takes it for an unreadable folder."""

    def __init__(self, error: OSError) -> None:
        super().__init__(error)
        self.error = error


class TrackReach(NamedTuple):
    """What any user's live track reaches: the folds of resolved files inside a
    listable user's real folder and the ``(st_dev, st_ino)`` of every live
    track's file. ``listable``: the ids of the checked users who may get an
    unused list."""

    files: set
    listable: frozenset[int]


class TextOut(Protocol):
    def write(self, text: str, /) -> int: ...

    def flush(self) -> object: ...


class ReportOutput:
    """``out`` whose failed write or flush raises ``ReportNotWritten``."""

    def __init__(self, out: TextOut) -> None:
        self._out = out

    def write(self, text: str) -> int:
        try:
            return self._out.write(text)
        except OSError as exc:
            raise ReportNotWritten(exc) from exc

    def flush(self) -> None:
        try:
            self._out.flush()
        except OSError as exc:
            raise ReportNotWritten(exc) from exc


def files_tracks_reach(
    db: Database, settings: Settings, everyone: Iterable[dict], checked: Iterable[dict]
) -> TrackReach | None:
    """Once per run, before any walk: every user's live track that may reach
    a file through a link (stored behind one, outside its owner's folder, or
    under an owner's folder that is itself a link), resolved; the same file
    under a second name is never unused. None when a track's path cannot be
    followed (a loop, a folder that cannot be searched): what it reaches is
    unknown, so no user's unused list may be made. When no checked user can
    have an unused list (each one being deleted, or with a folder that is a
    link, cannot be computed or cannot be listed), nothing is read and no
    user is listable."""
    from app.library import library_root  # deferred: app.library imports the services
    from app.services.path_sanitize import PathEscapesRoot

    real_roots = {}  # checked user's id -> the fold of their real folder + "/"
    for user in checked:
        if is_being_deleted(user):
            continue  # not checked
        try:
            root = library_root(settings.music_library_dir, user)
        except (PathEscapesRoot, RuntimeError, OSError):
            continue  # not checked
        if os.path.islink(root):
            continue  # not checked
        try:
            with os.scandir(root):
                pass
        except FileNotFoundError:
            pass  # no folder yet: it is checked (and has nothing to list)
        except OSError:
            continue  # not checked: its folder cannot be listed
        real_roots[user["id"]] = _fold_path(os.path.realpath(root)) + "/"
    reach = TrackReach(set(), frozenset(real_roots))
    if not real_roots:
        return reach  # no unused list can be made: nothing to protect or say
    files = reach.files
    folders = {}  # folder -> _folder_state, one lstat each for the whole run
    for owner in everyone:
        try:
            root = library_root(settings.music_library_dir, owner)
        except (PathEscapesRoot, RuntimeError, OSError):
            root = None
        every_track = root is None or os.path.islink(root)
        in_root = None if every_track else _fold_path(str(root)) + "/"
        for stored in db.live_track_paths(owner_id=owner["id"]):
            if root is not None and in_root is not None and _fold_path(stored).startswith(in_root):
                state = _path_state(stored, len(root.parts), folders, files)
                if state == "unreadable":
                    return None
                if state != "link":
                    continue  # no link on the way: it reaches its own spelling
            try:
                real = os.path.realpath(stored, strict=True)  # opens no file
                status = os.stat(real)  # follows no link: real has none
            except (FileNotFoundError, NotADirectoryError):
                continue  # it reaches no file: nothing to keep
            except (OSError, RuntimeError):  # a loop, or a folder not searchable
                return None
            files.add((status.st_dev, status.st_ino))
            fold = _fold_path(real)
            if any(fold.startswith(prefix) for prefix in real_roots.values()):
                files.add(fold)  # a real path: the same file, whoever walks it
    return reach


def _path_state(stored: str, depth: int, folders: dict, files: set) -> str:
    """A track's path below its owner's folder (``depth`` parts), top down:
    ``link`` when a folder on it or the file is a link, ``unreadable`` when a
    folder on it cannot be searched, ``missing``, else ``dir``. The file's
    ``(st_dev, st_ino)`` goes into ``files`` when it is no link."""
    parts = Path(stored).parts
    for end in range(depth + 1, len(parts)):  # the owner's folder excluded
        folder = Path(*parts[:end])
        state = folders.get(folder) or folders.setdefault(folder, _folder_state(folder))
        if state != "dir":
            return state
    try:
        status = os.lstat(stored)
    except (FileNotFoundError, NotADirectoryError):
        return "missing"
    except OSError:
        return "unreadable"
    if stat.S_ISLNK(status.st_mode):
        return "link"
    files.add((status.st_dev, status.st_ino))
    return "dir"


RECENT_CHANGE_SECONDS = 60  # a file changed since then may still be being imported


def check_library(
    db: Database,
    settings: Settings,
    user: dict,
    out: TextOut,
    reach: TrackReach | None,
    now: float | None = None,
) -> bool:
    """Writes ``{name}\\t{unused|missing|link|unreadable}\\t{path}`` per finding, then
    the user's summary line. Paths are relative to the user's library folder.
    ``reach`` is ``files_tracks_reach``'s result: a file any user's track
    resolves to is never unused, and with None no unused list is made.
    Returns whether the user was checked in full: False when they were not
    checked at all, when anything could not be read or when the unused list
    could not be made, or when a file changed in the last minute was left out of
    the unused list (a file whose change time is within RECENT_CHANGE_SECONDS of
    ``now``, read once, is counted, not listed)."""
    if now is None:
        now = time.time()
    out = ReportOutput(out)  # a failed write is never an unreadable folder
    name, owner_id = user["username"], user["id"]
    root = _open_library(settings, user, out)
    if root is None:
        return False
    findings = _Findings(out, name, root)
    behind, outside, unresolved = _scan_tracks(db, root, owner_id, findings)
    make_unused = outside == behind == unresolved == 0 and reach is not None
    # A user missing from the reach (their folder could not be listed when it was
    # made): what other tracks reach through links is unknown, not nothing.
    unknown_reach = make_unused and reach is not None and owner_id not in reach.listable
    if unknown_reach:
        make_unused = False
    theirs = reach.files if make_unused and reach is not None else set()
    _walk(db, root, owner_id, findings, make_unused, theirs, now)
    out.write(_summary(name, findings.counts, make_unused, behind, outside))
    counts = findings.counts
    clean = counts["unreadable"] == counts["link"] == counts["recent"] == behind == outside == 0
    return clean and reach is not None and not unknown_reach


class _Findings:
    """The user's finding lines, written as they are found, and their counts;
    each unreadable folder is reported once."""

    def __init__(self, out: TextOut, name: str, root: Path) -> None:
        self._out = out
        self._name = name
        self._root = root
        self.counts = {"unused": 0, "missing": 0, "link": 0, "unreadable": 0, "recent": 0}
        self._unreadable = set()

    def add(self, kind: str, path: str | Path) -> None:
        self.counts[kind] += 1
        self._out.write(
            f"{self._name}\t{kind}\t{escape_unprintable(_relative(path, self._root))}\n"
        )

    def unreadable(self, folder: Path) -> None:
        if folder not in self._unreadable:
            self._unreadable.add(folder)
            self.add("unreadable", folder)


def _open_library(settings: Settings, user: dict, out: TextOut) -> Path | None:
    """The user's library folder; None, with the "not checked" line written,
    when it cannot be checked."""
    from app.library import library_root  # deferred: app.library imports the services
    from app.services.path_sanitize import PathEscapesRoot

    name = user["username"]
    if is_being_deleted(user):
        out.write(f"{name}: not checked: the user is being deleted\n")
        return None
    try:
        root = library_root(settings.music_library_dir, user)
    except (PathEscapesRoot, RuntimeError):  # RuntimeError: a link loop
        root = None
    except OSError as exc:
        out.write(
            f"{name}: not checked: the library folder could not be read "
            f"({exc.strerror or type(exc).__name__})\n"
        )
        return None
    if root is None or os.path.islink(root):  # never pass through a link
        out.write(
            f"{name}: not checked: the library folder is a symbolic link "
            "or not a folder inside the music folder\n"
        )
        return None
    # Nothing is reported for a folder never listed.
    try:
        with os.scandir(root):
            pass
    except FileNotFoundError:
        pass  # a user who has no music yet has no folder yet
    except OSError as exc:  # nothing was looked at: no count may read as none
        out.write(
            f"{name}: not checked: the library folder could not be read "
            f"({exc.strerror or type(exc).__name__})\n"
        )
        return None
    return root


def _scan_tracks(
    db: Database, root: Path, owner_id: int, findings: _Findings
) -> tuple[int, int, int]:
    """The tracks, before any file is called unused: a track reached another
    way (through a link, or outside the folder's spelling) may name any file.
    Returns how many are behind a link, outside the folder and unresolved
    (counts only: what these reach is not checked)."""
    behind = outside = unresolved = 0
    folders = {}  # folder -> "dir" | "link" | "missing" | "unreadable" (one lstat each)
    in_root = _fold_path(str(root)) + "/"
    for stored in db.live_track_paths(owner_id=owner_id):
        if not _fold_path(stored).startswith(in_root):
            outside += 1
            continue
        parts = Path(stored).parts
        state = "dir"
        for depth in range(len(root.parts) + 1, len(parts)):  # top down, root excluded
            folder = Path(*parts[:depth])
            state = folders.get(folder) or folders.setdefault(folder, _folder_state(folder))
            if state == "unreadable":  # the folder above it cannot be searched
                findings.unreadable(folder.parent)
            if state != "dir":
                break
        if state == "dir":
            try:
                status = os.lstat(stored)
            except (FileNotFoundError, NotADirectoryError):
                state = "missing"
            except OSError:
                findings.unreadable(Path(stored).parent)
                state = "unreadable"
            else:
                state = "link" if stat.S_ISLNK(status.st_mode) else "dir"
        if state == "link":
            behind += 1
        elif state == "missing":
            findings.add("missing", stored)
        elif state == "unreadable":  # may run through a link the check cannot see
            unresolved += 1  # no line: its folder is reported unreadable
    return behind, outside, unresolved


def _walk(
    db: Database,
    root: Path,
    owner_id: int,
    findings: _Findings,
    make_unused: bool,
    theirs: set,
    now: float,
) -> None:
    """Links listed, never walked; unused files only when no track can reach a
    file another way."""
    real_root = Path(os.path.realpath(root))
    stack = [root]
    while stack:
        directory = stack.pop()
        try:
            listing = os.scandir(directory)
        except FileNotFoundError:
            if directory != root:
                findings.unreadable(directory)
            continue
        except OSError:
            findings.unreadable(directory)
            continue
        try:
            with listing as entries:
                named = _named(db, directory, owner_id) if make_unused else set()
                # The walk reaches this folder through no link: real_root
                # spells it like root.
                real = real_root / directory.relative_to(root)
                for entry in entries:
                    if is_temp_name(entry.name):
                        continue
                    path = directory / entry.name
                    try:
                        if entry.is_symlink():  # to a file, a folder, nothing or back in
                            findings.add("link", path)
                            continue
                        is_dir = entry.is_dir(follow_symlinks=False)
                    except OSError:
                        findings.unreadable(path)
                        continue
                    if is_dir:
                        stack.append(path)
                    elif (
                        make_unused
                        and _fold_path(str(path)) not in named
                        and _fold_path(str(real / entry.name)) not in theirs
                    ):
                        _unused_or_recent(entry, path, theirs, now, findings)
        except OSError:  # the listing broke off part way
            findings.unreadable(directory)


def _unused_or_recent(
    entry: os.DirEntry[str],
    path: Path,
    theirs: set[tuple[int, int] | str],
    now: float,
    findings: _Findings,
) -> None:
    try:  # one lstat, only for a file about to be listed
        status = entry.stat(follow_symlinks=False)
    except FileNotFoundError:
        return  # deleted since the listing: it is gone
    except OSError:
        findings.unreadable(path)
        return
    if (status.st_dev, status.st_ino) not in theirs:
        if status.st_ctime > now - RECENT_CHANGE_SECONDS:
            findings.counts["recent"] += 1  # maybe being imported: not listed
        else:
            findings.add("unused", path)


def _summary(
    name: str, counts: dict[str, int], make_unused: bool, behind: int, outside: int
) -> str:
    return (
        f"{name}: files no track uses: "
        f"{counts['unused'] if make_unused else 'not checked'}; "
        + (
            f"files changed in the last minute, not checked: {counts['recent']}; "
            if make_unused
            else ""
        )
        + f"tracks whose file is missing: {counts['missing']}; "
        f"symbolic links, not followed: {counts['link']}; "
        f"tracks stored behind a symbolic link, not checked: {behind}; "
        f"tracks stored outside the library folder, not checked: {outside}; "
        f"folders or files that could not be read: {counts['unreadable']}"
        + (
            "; not everything could be read, so these counts are lower bounds"
            if counts["unreadable"]
            else ""
        )
        + "\n"
    )


def _folder_state(folder: Path) -> str:
    """One folder on a track's path, by ``lstat``: ``dir``, ``link``,
    ``missing`` (not there, or not a folder) or ``unreadable`` (the folder
    above it cannot be searched)."""
    try:
        status = os.lstat(folder)
    except (FileNotFoundError, NotADirectoryError):
        return "missing"
    except OSError:
        return "unreadable"
    if stat.S_ISLNK(status.st_mode):
        return "link"
    return "dir" if stat.S_ISDIR(status.st_mode) else "missing"


def _named(db: Database, directory: Path, owner_id: int) -> set[str]:
    """The folded paths of the tracks in ``directory``."""
    try:
        rows = db.track_identities_in_folder(str(directory), owner_id=owner_id)
    except UnicodeEncodeError:  # a name not valid UTF-8 is no track's folder
        return set()
    return {_fold_path(row["file_path"]) for row in rows}


def _relative(path: str | Path, root: Path) -> str:
    """POSIX form relative to ``root`` (``.`` for the root); a path not under
    it as given."""
    try:
        return Path(path).relative_to(root).as_posix()
    except ValueError:
        return str(path)
