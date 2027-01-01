"""The one sentence and the one operator line for a refusal of access by the
file system on a path inside a user's library.

A person reads the same sentence, whatever was refused, except of an upload the
server may not store (``upload_errors``), of an edit that may not write to a
folder and of a batch edit, which names the track (``track_edit_errors``). The
operator's line names exactly what failed: the user, the path inside the music
folder (never an absolute path), what the server tried and the system's own
words, once per path per server start."""

import os
import threading
from pathlib import PurePath

from fastapi import HTTPException

from app.core.api_errors import api_error
from app.core.invariant import not_none
from app.core.operator_log import operator_logger

PERMISSION_REFUSED_MESSAGE = (
    "The server doesn't have permission to read this music. The server's admin needs to fix it."
)

ENTER_FOLDER = "enter the folder"
READ_DETAILS = "read the file's details"
OPEN_FOR_READING = "open the file for reading"
OPEN_FOR_WRITING = "open the file for writing"
MAKE_FOLDER_IN_IT = "make a folder in it"
RENAME_FILE_IN_IT = "rename a file in it"

NAMED_PATHS_LIMIT = 1000

_CHAIN_LIMIT = 10


class NamedPaths:
    """The paths already named, at most ``limit`` of them."""

    def __init__(self, limit: int) -> None:
        self.limit = limit
        self._lock = threading.Lock()
        self._keys = set()
        self._full_told = False

    def admit(self, key: tuple[str, int, str]) -> str:
        with self._lock:
            if key in self._keys:
                return "skip"
            if len(self._keys) < self.limit:
                self._keys.add(key)
                return "name"
            if not self._full_told:
                self._full_told = True
                return "full"
            return "skip"


# Names already told, per server start.
_named = NamedPaths(NAMED_PATHS_LIMIT)


def permission_refusal(exc: BaseException) -> PermissionError | None:
    """``exc`` itself when it is a refusal of access, else the first one along
    its ``__cause__`` links, else along its ``__context__`` links."""
    if isinstance(exc, PermissionError):
        return exc
    for link in ("__cause__", "__context__"):
        seen = {id(exc)}
        current = getattr(exc, link)
        for _ in range(_CHAIN_LIMIT):
            if current is None or id(current) in seen:
                break
            if isinstance(current, PermissionError):
                return current
            seen.add(id(current))
            current = getattr(current, link)
    return None


def read_refusal(path: str | os.PathLike[str]) -> PermissionError | None:
    """The refusal an open for reading meets, as the tool about to start would meet it
    (the effective user, ACLs, a network mount); None on success or any other fault."""
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK | getattr(os, "O_CLOEXEC", 0))
    except PermissionError as exc:
        return exc
    except OSError:
        return None
    try:
        return None
    finally:
        os.close(fd)


def _named_in_music_folder(path: str | os.PathLike[str], root: str | os.PathLike[str]) -> str:
    """``path`` as it is named inside the music folder, worked out from the
    names alone, never from the disk. Not yet fit for a log line."""
    try:
        return PurePath(path).relative_to(PurePath(root).parent).as_posix()
    except ValueError:
        return "(a path outside the music folder)"


def _fit_for_a_line(name: str) -> str:
    return "".join("?" if ord(c) < 32 or ord(c) == 127 else c for c in name)


def report_permission_refusal(
    *,
    user_id: int,
    root: str | os.PathLike[str] | None,
    path: str | os.PathLike[str],
    attempt: str,
    exc: OSError,
) -> None:
    # Admitted by the name as it is: two paths that differ only by a control
    # character are two paths, though a line shows them alike.
    root = not_none(root, "the library folder")
    name = _named_in_music_folder(path, root)
    shown = _fit_for_a_line(name)
    named = _named
    admitted = named.admit((os.fspath(PurePath(root).parent), user_id, name))
    if admitted == "name":
        if exc.strerror:
            text = exc.strerror
        elif exc.errno:
            text = os.strerror(exc.errno)
        else:
            text = type(exc).__name__
        operator_logger.warning(
            'Permission refused for user %s on "%s" in the music folder: the server tried to %s,'
            ' and the system answered "%s".',
            user_id,
            shown,
            attempt,
            text,
        )
    elif admitted == "full":
        operator_logger.warning(
            "The server was refused permission on %d paths since it started; further refused"
            " paths are not named until the next start.",
            named.limit,
        )


def permission_refused_error(status: int, code: str) -> HTTPException:
    return api_error(status, code, PERMISSION_REFUSED_MESSAGE, retryable=False)
