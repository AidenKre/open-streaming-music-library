"""The one question whether a disk has room: for an existing directory, the
bytes needed and a floor, the answer is enough, not enough, or unknown.

Unknown (the free space cannot be read, the directory is gone) is its own
answer: never enough, and never 0 bytes free. The free bytes are carried only
when they were read. The boundary: free minus needed below the floor is not
enough; exactly at the floor is enough. A caller that also subtracts other
bytes (live reservations) adds them to what it asks for.

A leaf module: it imports nothing from the app."""

import os
import shutil
import stat
from collections.abc import Callable
from dataclasses import dataclass
from enum import StrEnum
from pathlib import Path
from typing import Any


class Room(StrEnum):
    ENOUGH = "enough"
    NOT_ENOUGH = "not_enough"
    UNKNOWN = "unknown"


@dataclass(frozen=True)
class RoomAnswer:
    answer: Room
    free: int | None = None  # None when the free space was not read
    error: OSError | None = None  # why it is unknown, when a read raised


def room_for(
    directory: str | os.PathLike[str],
    needed: int,
    floor: int,
    *,
    reader: Callable[[Path], Any] = shutil.disk_usage,
) -> RoomAnswer:
    """Whether ``directory``'s disk keeps ``floor`` bytes free after ``needed``."""
    try:
        mode = os.stat(directory).st_mode
    except OSError as exc:  # gone or out of reach: its own error, never one made up
        return RoomAnswer(Room.UNKNOWN, error=exc)
    if not stat.S_ISDIR(mode):
        return RoomAnswer(Room.UNKNOWN)  # a file: no error was raised, none is made up
    try:
        free = reader(Path(directory)).free
    except OSError as exc:
        return RoomAnswer(Room.UNKNOWN, error=exc)
    if free - needed < floor:
        return RoomAnswer(Room.NOT_ENOUGH, free=free)
    return RoomAnswer(Room.ENOUGH, free=free)
