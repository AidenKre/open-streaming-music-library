"""Judgements about a track's master file and its place in the deletion
quarantine, shared by the deletion worker, deletion recovery, the deletion
preview and the duplicates page: is a stored master path a real file inside
its owner's library, is a file the one a journal row names, what is at a
quarantine path. Only ``put_back_file`` changes anything: it returns a
quarantined file to its original path without replacing anything.

``deletion_worker.py`` also exports the judgements and ``put_back_file``.
"""

import contextlib
import os
import stat
from collections.abc import Callable
from dataclasses import dataclass, replace
from enum import StrEnum
from pathlib import Path

from app.core.durable_fs import fsync_dir
from app.core.internal_dirs import DELETING
from app.core.permission_refusal import ENTER_FOLDER, READ_DETAILS
from app.core.sqlite_limits import SQLITE_INTEGER_MAX, SQLITE_INTEGER_MIN
from app.library import library_root
from app.services import file_ops
from app.services.path_sanitize import PathEscapesRoot, assert_within


def quarantine_base(music_library_dir: str | Path) -> Path:
    """The folder that holds every user's deletion quarantine: ``.deleting``
    under the music folder."""
    return Path(music_library_dir) / DELETING


def quarantine_dir(music_library_dir: str | Path, owner: int) -> Path:
    """One user's deletion quarantine, ``.deleting/<owner id>``: a deletion
    moves a master to ``<operation uuid>/<track uuid><ext>`` below it."""
    return quarantine_base(music_library_dir) / str(owner)


class MasterState(StrEnum):
    OK = "ok"
    MISSING = "missing"
    REJECTED = "rejected"


@dataclass(frozen=True)
class MasterVerdict:
    """A judgement of a stored master path. ``st`` is the file's lstat (OK only).
    ``refusal`` is (path, attempt, the PermissionError) when the look that rejected
    it was refused by permission (REJECTED only). ``root`` is the owner's library
    root the judgement used (``check_master_path`` only; None when none could be
    made)."""

    state: MasterState
    st: os.stat_result | None = None
    refusal: tuple[Path, str, PermissionError] | None = None
    root: Path | None = None

    @property
    def exists(self) -> bool | None:
        """True when present, False when missing, None when the server refused
        to judge it: unknown is never "missing"."""
        if self.state is MasterState.OK:
            return True
        if self.state is MasterState.MISSING:
            return False
        return None


_REJECTED = MasterVerdict(MasterState.REJECTED)


def check_master_path(
    music_library_dir: str | Path, user: dict | None, file_path: str | Path
) -> MasterVerdict:
    """Judge a stored master path without touching anything. A symlink or
    non-regular file on the way is rejected; an unknown error is never "missing"."""
    if user is None:
        return _REJECTED
    try:
        root = library_root(music_library_dir, user)
    except (PathEscapesRoot, OSError):
        return _REJECTED
    return replace(check_master_in_root(root, file_path), root=root)


def check_master_in_root(root: str | Path | None, file_path: str | Path) -> MasterVerdict:
    """The one master-present judgement (worker, recovery, preview, duplicates)
    against the owner's library root; same answers as ``check_master_path``. A
    rejection by permission names the look that was refused, taken from that
    look and not from a second walk."""
    if root is None:
        return _REJECTED
    root = Path(root)
    try:
        root_stat = os.lstat(root)
    except PermissionError as exc:
        return MasterVerdict(MasterState.REJECTED, refusal=(root, ENTER_FOLDER, exc))
    except OSError:
        return _REJECTED
    if not stat.S_ISDIR(root_stat.st_mode):
        return _REJECTED
    path = Path(file_path)
    parts = None
    for base in (root, Path(os.path.realpath(root))):
        if path.is_relative_to(base):
            parts = path.relative_to(base).parts
            break
    if not parts or any(part in ("", ".", "..") for part in parts):
        return _REJECTED
    current = root
    st = None
    for index, part in enumerate(parts):
        current = current / part
        try:
            st = os.lstat(current)
        except FileNotFoundError:
            return MasterVerdict(MasterState.MISSING)
        except PermissionError as exc:
            refused = (root, ENTER_FOLDER, exc) if index == 0 else (current, READ_DETAILS, exc)
            return MasterVerdict(MasterState.REJECTED, refusal=refused)
        except OSError:
            return _REJECTED
        if stat.S_ISLNK(st.st_mode):
            return _REJECTED
        last = index == len(parts) - 1
        if not (stat.S_ISREG(st.st_mode) if last else stat.S_ISDIR(st.st_mode)):
            return _REJECTED
    try:
        assert_within(file_path, root)
    except PathEscapesRoot:
        return _REJECTED
    return MasterVerdict(MasterState.OK, st)


@dataclass(frozen=True)
class JournaledFile:
    """What a journal row knows a master by: a rename and a hard link keep both,
    and so does a disk that is mounted again."""

    size: int
    mtime_ns: int

    @classmethod
    def of(cls, st: os.stat_result) -> "JournaledFile":
        # A clock gone wrong can date a file beyond what the database can hold.
        changed = min(max(st.st_mtime_ns, SQLITE_INTEGER_MIN), SQLITE_INTEGER_MAX)
        return cls(st.st_size, changed)

    @classmethod
    def in_row(cls, row: dict) -> "JournaledFile":
        """The file a journal row with a master names."""
        return cls(row["src_size"], row["src_mtime_ns"])

    def matches(self, st: os.stat_result) -> bool:
        """Whether ``st``, an lstat, is of this file: never of a link or a folder."""
        return stat.S_ISREG(st.st_mode) and JournaledFile.of(st) == self


def is_journaled_file(path: str | Path, identity: JournaledFile) -> bool:
    """True only when ``path`` is, by lstat, the regular file the journal
    names. Any error is "not the same": unknown is never proof."""
    try:
        st = os.lstat(path)
    except OSError:
        return False
    return identity.matches(st)


def quarantine_state(quarantine: str | Path, identity: JournaledFile) -> str:
    """ "free", "ours", "other" (proven a different file) or "unknown"."""
    try:
        st = os.lstat(quarantine)
    except FileNotFoundError:
        return "free"
    except OSError:
        return "unknown"
    return "ours" if identity.matches(st) else "other"


def put_back_file(
    original: Path,
    quarantine: Path,
    *,
    prove_identity: JournaledFile | None,
    in_use: Callable[[Path], bool] | None = None,
) -> bool:
    """Put the quarantined file back at ``original`` without replacing anything:
    a hard link (then the quarantine name is removed), or, on a filesystem that
    refuses hard links, a rename (never a copy: a quarantine on another
    filesystem raises EXDEV).

    True: the file is back at ``original`` and the quarantine name is gone.
    False: not put back or not proven, so the caller must keep the journal.
    Note that a False after a successful link leaves both names on one inode,
    and after a rename the file is at ``original`` only. Exceptions propagate.
    When ``prove_identity`` is given, both the quarantined file and the restored
    one must be that journaled file; a rename is also proven by the
    quarantine's own identity taken just before it."""
    if prove_identity is not None and not is_journaled_file(quarantine, prove_identity):
        return False
    if os.path.lexists(original):
        return False
    before_rename = []

    def remember_quarantine(
        _mode: str,
    ) -> None:  # rename only: allow_copy=False raises before a copy
        before_rename.append(os.lstat(quarantine))

    # The original is our own track's master, so no other track check applies;
    # existence is refused by the primitive itself, under the directory lock.
    placed = file_ops.place_no_replace(
        quarantine,
        original,
        in_use=in_use or (lambda _path: False),
        allow_copy=False,
        before_fallback=remember_quarantine,
    )
    if placed == "moved":
        try:
            st = os.lstat(original)
        except OSError:
            return False  # unknown is never proof
        q = before_rename[0]
        if (
            not stat.S_ISREG(st.st_mode)
            or (st.st_dev, st.st_ino) != (q.st_dev, q.st_ino)
            or (prove_identity is not None and not is_journaled_file(original, prove_identity))
        ):
            return False  # unproven: nothing removed, the journal stays
        fsync_dir(quarantine.parent)  # the primitive flushed the original's folder
    elif placed == "linked":
        if not file_ops.is_own_hard_link(quarantine, original) or (
            prove_identity is not None and not is_journaled_file(original, prove_identity)
        ):
            return False
        fsync_dir(original.parent)  # the new name is on disk before the old one goes
        os.unlink(quarantine)  # proof: O is now the same inode as Q
        fsync_dir(quarantine.parent)
    else:
        return False
    with contextlib.suppress(OSError):
        os.rmdir(quarantine.parent)
    return True
