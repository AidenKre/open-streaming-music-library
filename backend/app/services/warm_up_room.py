"""Whether the disk has room for tracks that are prepared before anyone asks for them."""

import shutil
from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path


@dataclass
class WarmUpRoom:
    """The free space a warm-up leaves, and the one line that says it stopped."""

    floor_bytes: int = 0
    disk_usage: Callable[[Path], object] = shutil.disk_usage

    def enough(self, directory: Path) -> bool:
        """Whether ``directory``'s disk has at least the floor free; unknown is no."""
        raise NotImplementedError

    def enough_to_warm(self, directory: Path, generation: int) -> bool:
        """``enough``, with a line for the operator at the first no of each generation."""
        raise NotImplementedError
