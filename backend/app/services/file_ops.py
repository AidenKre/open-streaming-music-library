"""File placement helpers shared by the import organizer, the tag editor,
conversion, uploads and deletion: move a file without replacing anything, put
one at a library name (hard link first, then a move or a copy through a
temporary name), prove a name is our own hard link, flush a move to disk, and
remove folders a track left empty. They take a per-folder lock so a move into
a folder and the removal of that folder never interleave.

Some of the public names are also importable from ``organizer.py``.
"""

import contextvars
import errno
import hashlib
import logging
import os
import re
import shutil
import stat
from collections.abc import Callable, Sequence
from dataclasses import dataclass
from pathlib import Path

from app.core.disk_room import Room, room_for
from app.core.durable_fs import fsync_dir, fsync_file
from app.core.internal_dirs import is_internal_path
from app.core.invariant import not_none
from app.core.operator_log import operator_logger
from app.database.core import _fold_path
from app.services.keyed_locks import KeyedLocks

# The lines these helpers log keep the logger name they had in organizer.py.
logger = logging.getLogger("app.services.organizer")

# Per-directory mutual exclusion for move_file/prune_empty_dirs: without it,
# one track's prune of a now-empty shared album directory can race another
# track's move into that same directory (removing it out from under a
# concurrent mkdir+replace), and two concurrent moves to the same destination
# can race the exists()-then-replace() check-then-act into a silent clobber.
# Mirrors TrackLocks' "never delete the entry" KeyedLocks pattern.
_directory_locks = KeyedLocks[Path]()

Hook = Callable[[str], object]


def directory_lock_key(path: str | Path) -> Path:
    """The ``_directory_locks`` key of a folder: its resolved path in folded
    form, so spellings a case-insensitive disk treats as one folder
    ("ABBA/Gold", "Abba/Gold") share one lock."""
    return Path(_fold_path(str(Path(path).resolve())))


def _rename_unless_arrived(
    rename: Callable[[], object],
    moving: os.stat_result,
    destination: str | Path,
    *,
    dir_fd: int | None = None,
) -> None:
    """Run ``rename``. Its error is none when the file ``moving`` is at
    ``destination`` all the same: a network drive can lose the answer of a rename
    it made."""
    try:
        rename()
    except OSError:
        try:
            there = os.stat(destination, dir_fd=dir_fd, follow_symlinks=False)
        except OSError:
            there = None
        if there is None or not os.path.samestat(moving, there):
            raise


def rename_into(
    name: str | Path, new_name: str, *, folder: int, from_folder: int | None = None
) -> None:
    """``os.rename`` of ``name`` to ``new_name`` in the opened ``folder``; like
    every move here, no error when the file arrived."""
    _rename_unless_arrived(
        lambda: os.rename(name, new_name, src_dir_fd=from_folder, dst_dir_fd=folder),
        os.stat(name, dir_fd=from_folder, follow_symlinks=False),
        new_name,
        dir_fd=folder,
    )


def move_back(destination_path: Path, file_path: Path) -> bool:
    """Undo a ``move_file``: put the file at ``destination_path`` back at
    ``file_path``. False when it could not be moved back."""
    try:
        _rename_unless_arrived(
            lambda: destination_path.replace(file_path), os.lstat(destination_path), file_path
        )
        return True
    except OSError as e:
        logger.warning("could not move a file back: %s", e.strerror or type(e).__name__)
        return False


def flush_move(placed: Path, came_from: Path, root: Path | None = None) -> None:
    """``flush_moves`` for one file."""
    flush_moves([(placed, came_from)], root)


def flush_moves(moves: Sequence[tuple[Path, Path]], root: Path | None = None) -> None:
    """Force renames to disk, best effort (see fsync_dir), each folder once.
    ``moves`` holds where each file is now and where it came from: the folders that
    now name the files are flushed and, when ``root`` is given, every folder above
    them up to and including ``root`` (move_file may have created them), then the
    folders the files came from."""
    folders: list[Path] = []
    for placed, _ in moves:
        folder = placed.parent
        folders.append(folder)
        if root is not None:
            while folder != root and root in folder.parents:
                folder = folder.parent
                folders.append(folder)
    folders += [came_from.parent for _, came_from in moves]
    for folder in dict.fromkeys(folders):
        fsync_dir(folder)


def is_occupied(destination: Path) -> bool:
    """Whether something a new file may not replace lies at ``destination``, a dangling
    symbolic link included, or a file lies where one of the folders above it has to be."""
    try:
        os.lstat(destination)
    except NotADirectoryError:
        return True
    except OSError:
        return False
    return True


def is_another_spelling_of(path: Path, other: Path) -> bool:
    """Whether ``path`` is a different spelling (case/Unicode form) of ``other``."""
    if str(path) == str(other) or _fold_path(str(path)) != _fold_path(str(other)):
        return False
    try:
        return os.path.samefile(path, other)
    except OSError:
        return False


def _is_regular_file(path: Path) -> bool:
    """Whether ``path`` itself, never followed, is a regular file; any error is no."""
    try:
        return stat.S_ISREG(os.lstat(path).st_mode)
    except OSError:
        return False


@dataclass(frozen=True)
class MoveResult:
    """move_file's answer. ``refusal`` is the system's error when it refused the
    move by permission (never with ``moved``), for a caller that tells a person;
    every other failure carries none."""

    moved: bool
    refusal: PermissionError | None = None


_MOVED = MoveResult(moved=True)
_NOT_MOVED = MoveResult(moved=False)


@dataclass(frozen=True)
class OpenedSource:
    """A loose import file's own folder, opened from the import folder one
    folder at a time without following a link, and the file's identity there
    when it was checked. The file is looked at and moved through ``folder``:
    a folder on the way swapped for a link later cannot hand over another file."""

    path: Path
    folder: int
    name: str
    identity: tuple


# Set by the ingest around the organizer's import of a loose file; None for every other caller.
opened_source: contextvars.ContextVar = contextvars.ContextVar("opened_source", default=None)


def left_its_path(path: Path, source: OpenedSource | None = None) -> bool:
    """True when ``path`` no longer leads to the file being imported: nothing can
    be looked at there (the file, or a folder above it, was moved away or
    removed), or, with ``source``, another file lies there. A probe that failed
    on such a path says nothing about the file's content."""
    try:
        st = os.stat(path)
    except OSError:
        return True
    return source is not None and (st.st_dev, st.st_ino) != tuple(source.identity[:2])


def move_file(
    file_path: Path, destination_path: Path, *, source: OpenedSource | None = None
) -> MoveResult:
    """Move ``file_path`` to ``destination_path`` without replacing anything.
    A refusal by permission is carried in the answer and not logged here: the
    caller names the refused path once. With ``source`` the file is taken by
    its name in that opened folder, never through the path."""
    try:
        moving = (
            os.lstat(file_path)
            if source is None
            else os.stat(source.name, dir_fd=source.folder, follow_symlinks=False)
        )
    except PermissionError as e:
        return MoveResult(moved=False, refusal=e)
    except OSError:
        return _NOT_MOVED
    if not stat.S_ISREG(moving.st_mode):
        return _NOT_MOVED
    parent = destination_path.parent

    # Held for the whole exists-check + mkdir + replace sequence so a
    # concurrent move_file to the same destination, or a concurrent
    # prune_empty_dirs on this same directory, can't interleave with it.
    with _directory_locks.lock(directory_lock_key(parent)):
        try:
            blocked = parent.exists() and not parent.is_dir()
        except PermissionError as e:
            return MoveResult(moved=False, refusal=e)
        if blocked:
            logger.warning("could not move a file: the destination's parent is not a directory")
            return _NOT_MOVED
        # Never replaces anything, not even a dangling symbolic link.
        if os.path.lexists(destination_path):
            logger.warning("could not move a file: the destination already exists")
            return _NOT_MOVED
        try:
            parent.mkdir(parents=True, exist_ok=True)
            # Fails if moving to a different filesystem, since it is an atomic move
            _rename_unless_arrived(
                lambda: (
                    file_path.replace(destination_path)
                    if source is None
                    else os.rename(source.name, destination_path, src_dir_fd=source.folder)
                ),
                moving,
                destination_path,
            )
        except PermissionError as e:
            return MoveResult(moved=False, refusal=e)
        except (FileExistsError, OSError) as e:
            logger.warning("could not move a file: %s", e.strerror or type(e).__name__)
            return _NOT_MOVED
        # A link swapped in between the look above and the rename: put it back.
        if not _is_regular_file(destination_path):
            logger.warning("could not move a file: it is not a regular file")
            if source is None:
                move_back(destination_path, file_path)
            else:
                try:
                    rename_into(destination_path, source.name, folder=source.folder)
                except OSError as e:
                    logger.warning("could not move a file back: %s", e.strerror or type(e).__name__)
            return _NOT_MOVED
        return _MOVED


class LinkUnknown(OSError):
    """The name could not be examined: neither proven ours nor proven not ours."""


def is_own_hard_link(a: str | Path, b: str | Path, *, strict: bool = False) -> bool:
    """True only when ``a`` and ``b`` are both regular files (never followed
    symbolic links) that are the same file: the proof a name is our own link.
    A name proven absent (missing, a parent that is not a directory, or too long for
    the filesystem to hold) is False in both modes.
    Any other OSError (a name that cannot be examined) is also False by default;
    with ``strict`` it is raised as ``LinkUnknown`` (chained from the original error),
    so the caller can tell "unknown" from "not ours"."""
    try:
        sa, sb = os.lstat(a), os.lstat(b)
    except (FileNotFoundError, NotADirectoryError):
        return False
    except OSError as e:
        if e.errno == errno.ENAMETOOLONG:  # a name the filesystem cannot hold cannot exist
            return False
        if strict:
            raise LinkUnknown(e.errno, e.strerror) from e
        return False
    return (
        stat.S_ISREG(sa.st_mode)
        and stat.S_ISREG(sb.st_mode)
        and sa.st_dev == sb.st_dev
        and sa.st_ino == sb.st_ino
    )


class HardLinkError(OSError):
    """``os.link`` itself failed (not making the folders): the cause of "hard links
    are not supported here" is told apart from a folder that cannot be made."""


# ``os.link`` refusals that mean "this filesystem will not hard-link here".
FALLBACK_ERRNOS = (errno.EXDEV, errno.EPERM, errno.ENOTSUP, errno.EOPNOTSUPP, errno.EMLINK)
COPY_BLOCK_BYTES = 1024 * 1024


def read_to_end(path: Path, *, opener: Callable[[str, int], int] | None = None) -> None:
    """Read the whole file and keep nothing. Raises ``OSError`` where the reading breaks off:
    a media tool takes such a place for the end of the file, and can end well."""
    with open(path, "rb", opener=opener) as f:
        while f.read(COPY_BLOCK_BYTES):
            pass


def reads_to_end(path: Path) -> bool:
    try:
        read_to_end(path)
    except OSError:
        return False
    return True


def same_bytes(a: Path, b: Path) -> bool:
    """True when both files hold the same bytes (size first, then SHA-256);
    False when either is gone. Any other read error (``OSError``) propagates."""
    try:
        if os.path.getsize(a) != os.path.getsize(b):
            return False
        return _sha256(a) == _sha256(b)
    except FileNotFoundError:
        return False


def same_file(a: Path, b: Path) -> bool:
    """True when ``a`` and ``b`` name one existing file; False when either cannot be examined."""
    try:
        return os.path.samefile(a, b)
    except OSError:
        return False


def _sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with open(path, "rb") as f:
        while block := f.read(COPY_BLOCK_BYTES):
            digest.update(block)
    return digest.hexdigest()


def temp_name_for(destination: Path) -> Path:
    """The hidden name next to ``destination`` a copy is written under: derived
    from the final name, a fixed 43 bytes, so it fits wherever the final does."""
    digest = hashlib.sha256(destination.name.encode("utf-8", "surrogateescape")).hexdigest()
    return destination.parent / f".{digest[:32]}.osml-part"


_TEMP_NAME = re.compile(r"\.[0-9a-f]{32}\.osml-part")


def is_temp_name(name: str) -> bool:
    """True for a name ``temp_name_for`` makes."""
    return _TEMP_NAME.fullmatch(name) is not None


def place_no_replace(
    source: Path,
    destination: Path,
    *,
    in_use: Callable[[Path], bool],
    before_fallback: Hook | None = None,
    allow_copy: bool = True,
    copy_floor_bytes: int | None = None,
    seam: Hook | None = None,
    before_temp: Callable[[], object] | None = None,
    made: list[Path] | None = None,
    root: Path | None = None,
) -> str | None:
    """Put ``source`` at ``destination`` under the destination directory lock
    without ever replacing anything: ``"linked"`` (hard link, or our own earlier
    link), ``"moved"``, ``"copied"``, or None when the name is taken, is a
    track's master (``in_use(destination)``), or its parent is unusable. On a
    failure the folders this call made are removed again (one at a time under
    their own locks, deepest first, never one that is not empty) and the error
    propagates; a refused link with an errno outside ``FALLBACK_ERRNOS`` is
    raised as ``HardLinkError``. A link refused with one of
    ``FALLBACK_ERRNOS`` falls back: ``"rename"`` calls ``before_fallback("rename")``
    then moves the source (same filesystem); ``"copy"`` (EXDEV; a plain EXDEV
    OSError when not ``allow_copy``) answers None for a taken name, refuses with
    ENOSPC when the copy would leave less than ``copy_floor_bytes`` free, calls
    ``before_temp()`` (the slow work that must not happen while a temp exists
    unrecorded), creates ``temp_name_for(destination)`` with O_EXCL (a file
    already there raises ``FileExistsError`` before the hook), calls
    ``before_fallback("copy")``, then copies through the temp and leaves the
    source alone. The measure and the copy run outside the directory lock;
    the temp is created, and linked or renamed to ``destination``, under it.
    A fallback failure removes this call's temp and folders and propagates
    unchanged. A placed file adds the folders this call made, deepest first,
    to ``made`` when given; our own earlier link found again adds the
    destination's folders up to ``root`` (when given), since an earlier attempt
    may have made them and not synced them. ``seam(name)`` is a test hook."""
    parent = destination.parent
    created = []  # the directories this call makes, deepest first
    copy = False
    failure: Exception | None = None
    with _directory_locks.lock(directory_lock_key(parent)):
        if parent.exists() and not parent.is_dir():
            return None
        if in_use(destination):
            return None
        ancestor = parent
        while not ancestor.exists():
            created.append(ancestor)
            ancestor = ancestor.parent
        try:
            _make_folders(parent)
            try:
                os.link(source, destination)
            except FileExistsError:
                # Our own earlier link (a crash before the journal moved) is not a collision.
                if not is_own_hard_link(source, destination):
                    return None
                if made is not None and root is not None:
                    folder = parent
                    while folder != root and root in folder.parents:
                        made.append(folder)
                        folder = folder.parent
                return "linked"
            except OSError as e:
                if e.errno not in FALLBACK_ERRNOS:
                    failure = HardLinkError(e.errno, e.strerror)
                    failure.__cause__ = e
                elif e.errno == errno.EXDEV and not allow_copy:
                    failure = OSError(errno.EXDEV, os.strerror(errno.EXDEV))
                elif e.errno == errno.EXDEV:
                    copy = True
                else:
                    try:
                        return _made(
                            _rename_fallback(source, destination, before_fallback), created, made
                        )
                    # Reason: Any fallback failure, not the refused link, is the reason the move
                    # failed.
                    except Exception as fallback_error:  # noqa: BLE001
                        # The refused link is not why the move failed.
                        fallback_error.__context__ = None
                        failure = fallback_error
            else:
                return _made("linked", created, made)
        except OSError as e:
            failure = e
    if copy:
        try:
            return _made(
                _copy_through_temp(
                    source, destination, before_fallback, copy_floor_bytes, seam, before_temp
                ),
                created,
                made,
            )
        # Reason: Never BaseException, so a kill keeps the temp; any copy error is the failure.
        except Exception as copy_error:  # noqa: BLE001
            failure = copy_error
    for directory in created:  # after the parent's lock: an ancestor may be in use
        with _directory_locks.lock(directory_lock_key(directory)):
            try:
                directory.rmdir()
            except OSError:
                break  # not empty or gone: stop, never rmtree
    raise not_none(failure, "the move's failure")


_MKDIR_ATTEMPTS = 3


def _make_folders(parent: Path) -> None:
    """``parent`` and its missing ancestors. Another placement's prune may
    remove an empty ancestor (it locks only that folder) between its creation
    and the creation of the folder below it; the folders are then made again,
    a bounded number of times."""
    for attempt in range(_MKDIR_ATTEMPTS):
        try:
            parent.mkdir(parents=True, exist_ok=True)
            return
        except FileNotFoundError:
            if attempt == _MKDIR_ATTEMPTS - 1:
                raise


def _made(result: str | None, created: list[Path], made: list[Path] | None) -> str | None:
    if result is not None and made is not None:
        made.extend(created)
    return result


def _rename_fallback(source: Path, destination: Path, before_fallback: Hook | None) -> str | None:
    """Under the directory lock: the source renamed to a free ``destination``."""
    if before_fallback is not None:
        before_fallback("rename")
    if not _is_absent(destination):
        return None
    _rename_unless_arrived(lambda: os.rename(source, destination), os.lstat(source), destination)
    fsync_dir(destination.parent)
    return "moved"


def _is_absent(path: Path) -> bool:
    """True only when ``path`` is proven not to exist; other errors propagate."""
    try:
        os.lstat(path)
    except FileNotFoundError:
        return True
    return False


def _copy_through_temp(
    source: Path,
    destination: Path,
    before_fallback: Hook | None,
    copy_floor_bytes: int | None,
    seam: Hook | None,
    before_temp: Callable[[], object] | None = None,
) -> str | None:
    """The EXDEV fallback: copy ``source`` into a fresh temp beside ``destination``
    (O_EXCL), fsync it, then link it to ``destination`` (rename where links are
    refused), so a taken name is never replaced and no partial file ever has the
    final name. Returns ``"copied"``, or None when the name is taken. Holds the
    directory lock only to look at names and to create and place the temp, so
    other moves into the folder do not wait for the measure and the copy."""
    parent = destination.parent
    with _directory_locks.lock(directory_lock_key(parent)):
        if not _is_absent(destination):
            return None  # a taken name is a collision, even on a nearly full disk
        if copy_floor_bytes is not None:
            _refuse_below_floor(source, parent, copy_floor_bytes)
    if before_temp is not None:  # no temp exists yet: a failure here leaves only the folders
        before_temp()
    created = _create_temp(destination)
    if created is None:
        return None
    temp, fd = created
    try:
        _fill_temp(fd, temp, source, before_fallback, seam)
        placed = _place_temp(temp, destination)
    except Exception:
        _remove_temp(temp)
        raise
    if placed is None:
        return None
    if seam is not None:
        seam("after_temp_placed")
    if placed == "linked":
        _remove_temp(temp)  # best effort: the destination is already in place
    fsync_dir(parent)
    return "copied"


def _refuse_below_floor(source: Path, parent: Path, floor: int) -> None:
    """ENOSPC when a copy of ``source`` would leave ``parent``'s disk less than
    ``floor`` bytes free; unreadable free space raises its own error."""
    # Read before the source is looked at: when both fail, this error is the one raised.
    usage = shutil.disk_usage(parent)
    room = room_for(parent, os.stat(source).st_size, floor, reader=lambda _directory: usage)
    if room.answer is Room.NOT_ENOUGH:
        raise OSError(errno.ENOSPC, "copy would go below the free-space floor")


def _create_temp(destination: Path) -> tuple[Path, int] | None:
    """Under the directory lock: the temp of a still free ``destination``, created
    with O_EXCL (never someone else's file), and its descriptor. None when the
    name is taken."""
    temp = temp_name_for(destination)
    parent = destination.parent
    with _directory_locks.lock(directory_lock_key(parent)):
        _make_folders(parent)  # another placement's prune may have taken them while unlocked
        if not _is_absent(destination):
            return None
        return temp, os.open(temp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o666)


def _fill_temp(
    fd: int, temp: Path, source: Path, before_fallback: Hook | None, seam: Hook | None
) -> None:
    """Copy ``source`` into the temp and fsync it. ``before_fallback("copy")``
    runs first: only now is the temp provably this call's."""
    with open(fd, "wb") as out:  # owns the descriptor: closed on every way out
        if before_fallback is not None:
            before_fallback("copy")
        with open(source, "rb") as src:
            first = True
            while block := src.read(COPY_BLOCK_BYTES):
                out.write(block)
                if first and seam is not None:
                    seam("mid_copy")
                first = False
        out.flush()
    fsync_file(temp)
    if seam is not None:
        seam("after_copy")


def _place_temp(temp: Path, destination: Path) -> str | None:
    """Under the directory lock: give the filled temp the final name. ``"linked"``
    (the temp name remains, still ours), ``"renamed"`` where links are refused
    (the temp name is not ours any more), or None when the name was taken (the
    temp is removed)."""
    with _directory_locks.lock(directory_lock_key(destination.parent)):
        try:
            os.link(temp, destination)
            return "linked"
        except FileExistsError:
            _remove_temp(temp)
            return None
        except OSError as e:
            if e.errno not in FALLBACK_ERRNOS:
                raise
            if not _is_absent(destination):
                _remove_temp(temp)
                return None
            _rename_unless_arrived(
                lambda: os.rename(temp, destination), os.lstat(temp), destination
            )
            return "renamed"


def _remove_temp(temp: Path) -> None:
    try:
        os.unlink(temp)
    except FileNotFoundError:
        pass
    except OSError as e:
        logger.warning("could not remove a copy's temporary file: %s", type(e).__name__)


def prune_empty_dirs(directory: Path, root: Path) -> None:
    """Best-effort cleanup after a track leaves ``directory``: remove it and
    walk upward removing now-empty ancestors, never touching ``root`` itself
    or anything outside it. A directory holding even a hidden/junk file stops
    the walk — mirrors this codebase's policy of never destroying data the
    app didn't put there itself."""
    if is_internal_path(directory, root):
        return  # internal dirs (and their stages) are never pruned
    root = root.resolve()
    current = directory.resolve()
    while current != root and current.is_relative_to(root):
        # One directory's lock at a time (acquired, used, released before
        # moving to the parent) so this can never race move_file's own
        # per-directory lock into a deadlock.
        with _directory_locks.lock(directory_lock_key(current)):
            try:
                current.rmdir()
            except OSError:
                return  # not empty, already gone, or a permissions error — stop
        current = current.parent


def _name_taken_in(source: OpenedSource) -> bool:
    """Whether ``source.name`` names anything (never followed) in its opened folder."""
    try:
        os.stat(source.name, dir_fd=source.folder, follow_symlinks=False)
        return True
    except OSError:
        return False


def rollback_move(
    destination_path: Path, original_path: Path, *, source: OpenedSource | None = None
) -> bool:
    """Undo an import's move. With ``source`` the file goes back by its name
    into that opened folder, never through the path."""
    if not destination_path.exists():
        return False
    if original_path.exists() if source is None else _name_taken_in(source):
        operator_logger.warning(
            "Cannot roll back move because the original name is taken: %s",
            original_path.name,
        )
        return False
    try:
        if source is None:
            original_path.parent.mkdir(parents=True, exist_ok=True)
            _rename_unless_arrived(
                lambda: destination_path.replace(original_path),
                os.lstat(destination_path),
                original_path,
            )
        else:
            rename_into(destination_path, source.name, folder=source.folder)
        return True
    except (PermissionError, FileExistsError, OSError) as e:
        operator_logger.warning(
            "Could not roll back the move of %s: %s",
            destination_path.name,
            getattr(e, "strerror", None) or type(e).__name__,
        )
        return False
