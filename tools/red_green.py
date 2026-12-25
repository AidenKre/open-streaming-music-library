"""Runs the new and changed tests of a pull request on the code before it and on the
code with it, and writes both answers on one page.

  red_green.py plan --base REF --head SHA --number N --pulls FILE --output FILE --page FILE
  red_green.py run  --base REF --head SHA --start JSON --work DIR --page FILE

plan finds the code before the change. FILE of --pulls holds a line `NUMBER SHA` for
each open pull request with the same base branch. --output gets the GitHub outputs
run=true|false, one true|false for each suite, and start=JSON for the run command.
run works in the checkout of --head, puts the old code in DIR, and exits 1 when a new
or changed test does not pass on the new code. --page is appended to, in Markdown.
"""

from __future__ import annotations

import sys
from collections.abc import Callable, Sequence
from datetime import datetime
from pathlib import Path
from typing import NamedTuple


class Pull(NamedTuple):
    number: int
    sha: str


class Start(NamedTuple):
    """Where the pull request's own change begins: at the newest commits of the pull
    requests directly below, or at the merge base when there are none."""

    below: tuple[Pull, ...]
    merge_base: str
    newer: tuple[int, ...]  # below too, but with a commit this branch does not have


class Machine(NamedTuple):
    """What a run needs from the computer. run gives the exit code of a command in a
    folder, or None when it had to be stopped at the time limit."""

    run: Callable[[Sequence[str], Path], int | None]
    now: Callable[[], datetime]


def find_start(root: Path, base: str, head: str, number: int, pulls: Sequence[Pull]) -> Start:
    raise NotImplementedError


def main(argv: Sequence[str], machine: Machine | None = None) -> int:
    raise NotImplementedError


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
