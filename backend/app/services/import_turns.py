"""The threads of an import folder's watcher, handed to the folders inside it in turn."""

from collections.abc import Callable
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from typing import NamedTuple


class Turn(NamedTuple):
    """The line a job waits in. ``folder``: None for work that is not the import of a file."""

    folder: str | None = None
    archive: bool = False


def file_turn(path: Path, people: Path | None) -> Turn:
    """The turn of the import of ``path``. ``people``: the folder whose first level is one folder
    for each person (compared as the dispatcher does, without case); None when all files share
    one line."""
    raise NotImplementedError


class TurnExecutor(ThreadPoolExecutor):
    """Hands each free thread to the folder whose last job started longest ago."""

    def __init__(self, threads: int, turn_of: Callable[..., Turn]) -> None:
        """``turn_of`` is asked with what ``submit`` was given."""
        super().__init__(max_workers=threads)
        raise NotImplementedError
