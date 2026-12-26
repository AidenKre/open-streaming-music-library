"""Whether the disk has room for tracks that are prepared before anyone asks for them."""

import shutil
import threading
from collections.abc import Callable
from dataclasses import dataclass, field
from pathlib import Path

from app.core.byte_sizes import format_bytes
from app.core.disk_room import Room, room_for
from app.core.operator_log import operator_logger


@dataclass
class WarmUpRoom:
    """The free space a warm-up leaves, and the one line that says it stopped."""

    floor_bytes: int = 0
    disk_usage: Callable[[Path], object] = shutil.disk_usage
    _told_generation: int = field(init=False, default=-1)
    _told_lock: threading.Lock = field(init=False, default_factory=threading.Lock)

    def enough(self, directory: Path) -> bool:
        """Whether ``directory``'s disk has at least the floor free; unknown is no."""
        return self._room(directory) is Room.ENOUGH

    def enough_to_warm(
        self, directory: Path, generation: int, *, make_room: Callable[[], object]
    ) -> bool:
        """``enough``. The first no of each generation holds only if there is still no
        room after ``make_room``; the operator then gets a line."""
        if self.enough(directory):
            return True
        with self._told_lock:
            if generation <= self._told_generation:
                return False
            make_room()
            room = self._room(directory)
            if room is Room.ENOUGH:
                return True
            self._told_generation = generation
        operator_logger.warning(
            "Tracks are no longer pre-encoded: %s on the data folder's disk. "
            "Tracks imported once there is room are pre-encoded again.",
            "the free space could not be read"
            if room is Room.UNKNOWN
            else f"less than {format_bytes(self.floor_bytes)} is free",
        )
        return False

    def _room(self, directory: Path) -> Room:
        return room_for(directory, 0, self.floor_bytes, reader=self.disk_usage).answer
