"""What happened to one file offered to the import pipeline.

The one place that says which failures belong to the file itself, which come
from the environment, and which of them the watcher tries again by itself.
"""

import contextvars
import logging
import os
import stat
import threading
from collections import OrderedDict
from dataclasses import dataclass, field
from enum import Enum
from io import BufferedReader
from pathlib import Path
from typing import TYPE_CHECKING, NamedTuple

from app.core.operator_log import operator_logger

if TYPE_CHECKING:
    from app.services.waiting_work import RoomNeeded


class ImportOutcome(Enum):
    IMPORTED = "imported"
    # The file's own reasons: retrying the same bytes cannot succeed.
    DUPLICATE = "duplicate"
    # An archive member whose library file under its name holds the very same
    # bytes (an earlier, interrupted import of the same archive put it in): the
    # track is in. A loose file meets it as DUPLICATE.
    ALREADY_IN = "already_in"
    NOT_AUDIO = "not_audio"
    FAILS_CHECK = "fails_check"
    # Environmental: the same bytes may import on a later attempt.
    TOOL_UNAVAILABLE = "tool_unavailable"
    DATABASE_ERROR = "database_error"
    MOVE_FAILED = "move_failed"
    # An archive not unpacked now: no space for it, or writing an entry failed.
    NO_SPACE = "no_space"
    UNPACK_FAILED = "unpack_failed"
    # Neither: the attempt was abandoned and must be redone.
    CHANGED = "changed"
    # An archive whose end-of-archive marker is missing (still being copied).
    INCOMPLETE = "incomplete"
    # A loose song that fails its check so soon after its last change that its copy
    # may only be pausing.
    STILL_ARRIVING = "still_arriving"
    STOPPED = "stopped"
    # Neither: an archive refused by the shared checks, or one kept earlier
    # because it could not be set aside. It stays where it is (not set aside,
    # not imported from) until the file or the limits change.
    REFUSED = "refused"

    @property
    def belongs_to_file(self) -> bool:
        return self in _FILES_OWN

    @property
    def is_final(self) -> bool:
        """Whether the song needs no further attempt: it is in, or its own bytes refuse it."""
        return self is ImportOutcome.IMPORTED or self.belongs_to_file

    @property
    def is_tried_again(self) -> bool:
        """Whether the same, unchanged file may be imported at a later attempt."""
        return self in _TRIED_AGAIN


_FILES_OWN = frozenset(
    {
        ImportOutcome.DUPLICATE,
        ImportOutcome.ALREADY_IN,
        ImportOutcome.NOT_AUDIO,
        ImportOutcome.FAILS_CHECK,
    }
)

_TRIED_AGAIN = frozenset(
    {
        ImportOutcome.TOOL_UNAVAILABLE,
        ImportOutcome.DATABASE_ERROR,
        ImportOutcome.MOVE_FAILED,
        ImportOutcome.NO_SPACE,
        ImportOutcome.UNPACK_FAILED,
        ImportOutcome.CHANGED,
        ImportOutcome.STILL_ARRIVING,
    }
)


class FileSignature(NamedTuple):
    size: int
    mtime_ns: int


class FileIdentity(NamedTuple):
    device: int
    inode: int
    size: int
    mtime_ns: int


class EntryKey(NamedTuple):
    device: int
    inode: int
    kind: int  # the ``S_IFMT`` bits of the mode


def file_signature(path: Path) -> FileSignature | None:
    """The size and mtime of ``path``, or None when it cannot be read. Compared
    before and after an attempt to tell whether the file changed under it."""
    try:
        st = os.stat(path)
    except OSError:
        return None
    return FileSignature(st.st_size, st.st_mtime_ns)


def is_replaced(path: Path, before: FileSignature | None) -> bool:
    """Whether another file than ``before`` describes is at ``path``. A file that
    cannot be read counts as not replaced."""
    now = file_signature(path)
    return now is not None and now != before


# A song that fails its check is judged broken only once it has not changed for this long.
_STILL_ARRIVING_S = 60


def outcome_of_refused_song(path: Path, now: float) -> ImportOutcome:
    """The outcome of a loose song whose content was refused at ``now`` (wall seconds): one
    that changed just now may be a copy that pauses. Its date may also lie a little ahead,
    when the computer that writes it has another clock."""
    signature = file_signature(path)
    if signature is not None and abs(now - signature.mtime_ns / 1e9) < _STILL_ARRIVING_S:
        return ImportOutcome.STILL_ARRIVING
    return ImportOutcome.FAILS_CHECK


def file_identity(path: str | Path, *, dir_fd: int | None = None) -> FileIdentity | None:
    """The identity of ``path`` itself (a symlink is not followed; relative to
    the opened folder ``dir_fd`` if given), or None when it cannot be read or
    is not a regular file. Two equal identities mean the same, unchanged file."""
    try:
        st = os.stat(path, dir_fd=dir_fd, follow_symlinks=False)
    except OSError:
        return None
    if not stat.S_ISREG(st.st_mode):
        return None
    return FileIdentity(st.st_dev, st.st_ino, st.st_size, st.st_mtime_ns)


def entry_key(path: Path) -> EntryKey | None:
    """The key of the entry at ``path`` itself (a link is not followed), or
    None when it cannot be looked at. Writes to the entry (a FIFO's times move
    with each) leave it unchanged; a new entry at the name changes it."""
    try:
        st = os.lstat(path)
    except OSError:
        return None
    return EntryKey(st.st_dev, st.st_ino, stat.S_IFMT(st.st_mode))


def is_no_regular_file(path: Path) -> bool:
    """Whether something is at ``path`` itself (a symbolic link is not
    followed) that is not a regular file. A missing path is False: the
    import's own checks answer for it."""
    try:
        return not stat.S_ISREG(os.lstat(path).st_mode)
    except OSError:
        return False


_ENTRY_KINDS = (
    (stat.S_ISFIFO, "a named pipe"),
    (stat.S_ISLNK, "a symbolic link"),
    (stat.S_ISSOCK, "a socket"),
    (stat.S_ISCHR, "a device"),
    (stat.S_ISBLK, "a device"),
    (stat.S_ISDIR, "a folder"),
)


def kind_of_entry(mode: int) -> str:
    """What an entry that is no regular file is, in plain words."""
    return next((words for test, words in _ENTRY_KINDS if test(mode)), "a special file")


# The most entries that are no regular file one memory keeps (read when it is built).
SKIPPED_ENTRIES_REMEMBERED = 1024


class EntryMemory:
    """Entries that are no regular file, by path, with their ``entry_key``:
    the latest ``SKIPPED_ENTRIES_REMEMBERED`` only, the oldest dropped first
    (one may then be named or tried again). Safe across worker threads."""

    def __init__(self) -> None:
        self._bound = SKIPPED_ENTRIES_REMEMBERED
        self._keys: OrderedDict[Path, EntryKey] = OrderedDict()
        self._lock = threading.Lock()

    def __contains__(self, path: object) -> bool:
        with self._lock:
            return path in self._keys

    def __len__(self) -> int:
        with self._lock:
            return len(self._keys)

    def knows(self, path: Path, key: EntryKey | None) -> bool:
        """Whether ``path`` is remembered with this very ``key``."""
        with self._lock:
            return key is not None and self._keys.get(path) == key

    def remember(self, path: Path, key: EntryKey) -> None:
        with self._lock:
            self._keys[path] = key
            self._keys.move_to_end(path)
            while len(self._keys) > self._bound:
                self._keys.popitem(last=False)

    def forget(self, path: Path) -> None:
        with self._lock:
            self._keys.pop(path, None)


# Set by the watcher, around handing over an entry that is no regular file, to
# the ``entry_key`` it saw: if another entry (a regular file) lies there by the
# time the ingest looks, that is a new file, not imported without its wait.
expected_special_entry: contextvars.ContextVar = contextvars.ContextVar(
    "expected_special_entry", default=None
)


@dataclass(eq=False)
class AttemptNote:
    """What one attempt of an import-folder watcher learns beside its outcome (the
    outcome's other callers see nothing of it): the operator lines of an outcome
    the same file may meet again, which the watcher writes once while the file
    waits; for a lack of room, the question a later look asks first; ``retry``
    False for a refusal only the operator can clear. ``promises`` are the sentences among ``lines``
    that say the file is tried again later: the watcher writes them only where it registered the
    wait that keeps the promise. ``logged_lines`` are ``(logger, line)`` pairs written on their own
    logger, not the operator's: once per version of a file that waits, at once where it does not."""

    lines: list = field(default_factory=list)
    room: "RoomNeeded | None" = None
    retry: bool = True
    promises: list = field(default_factory=list)
    logged_lines: list = field(default_factory=list)

    def is_tried_again(self, outcome: ImportOutcome | None) -> bool:
        """Whether the attempt's file, unchanged, is tried again after ``outcome``."""
        return outcome is not None and outcome.is_tried_again and self.retry

    def promise(self, line: str) -> None:
        """One of ``lines`` that promises a later try."""
        self.lines.append(line)
        self.promises.append(line)

    def kept_lines(self) -> list:
        """The lines that promise nothing: true whether or not a wait was registered."""
        return [line for line in self.lines if line not in self.promises]


# Set by the watcher around one attempt; None for every other caller.
attempt_note: contextvars.ContextVar = contextvars.ContextVar("attempt_note", default=None)

# True while an archive's members are imported. Their bytes were forced to disk as
# they were unpacked: the archive, their only other copy, may be deleted afterwards.
importing_archive_members: contextvars.ContextVar = contextvars.ContextVar(
    "importing_archive_members", default=False
)


def tell_operator(
    fmt: str, *args: object, promise: bool = False, own_logger: logging.Logger | None = None
) -> None:
    """An operator line of an outcome the same file may meet at its next attempt:
    kept in the attempt's note when the watcher set one, written now otherwise.
    ``promise``: the line says the file is tried again later. ``own_logger``: the
    line is written on that logger instead (kept in the note's ``logged_lines``)."""
    note = attempt_note.get()
    if note is None:
        (own_logger or operator_logger).warning(fmt, *args)
    elif own_logger is not None:
        note.logged_lines.append((own_logger, fmt % args))
    elif promise:
        note.promise(fmt % args)
    else:
        note.lines.append(fmt % args)


class NotARegularFile(OSError):
    """The path is not a regular file, or something else was at it once opened."""


def open_no_follow(path: str | os.PathLike[str], flags: int) -> int:
    """An ``opener`` for ``open()``: never through a link at the name, and
    never waiting (a FIFO opened for reading waits until a writer appears)."""
    return os.open(path, flags | os.O_NOFOLLOW | os.O_NONBLOCK)


def open_regular_file(path: Path) -> BufferedReader:
    """``path`` opened for binary reading, only if it is a regular file both
    when looked at and once opened (something may be swapped in between).
    Nothing else is ever opened: a FIFO would block the caller until a writer
    appears, and a device, a socket, a link or a folder is not a file to read.
    Raises ``OSError`` (``NotARegularFile`` for the wrong kind of file)."""
    if not stat.S_ISREG(os.lstat(path).st_mode):
        raise NotARegularFile("not a regular file")
    # Reason: The open file is returned to the caller, which closes it.
    f = open(path, "rb", opener=open_no_follow)  # noqa: SIM115
    try:
        if not stat.S_ISREG(os.fstat(f.fileno()).st_mode):
            raise NotARegularFile("not a regular file")
    except BaseException:
        f.close()
        raise
    return f
