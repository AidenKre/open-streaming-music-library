"""check.py's run: its exit codes, its deadline, and the tools it starts and stops."""

from __future__ import annotations

import os
import re
import shutil
import signal
import subprocess
import sys
import time
from collections.abc import Sequence
from contextlib import suppress
from pathlib import Path
from types import FrameType

OK = 0
PROBLEMS = 2
USAGE = 64
MISSING = 69
OUT_OF_TIME = 75
MAX_LINES = 30
OUT_OF_TIME_LINE = "check: out of time"
# Git sets these while a hook runs; in a child they point its own git calls at the
# wrong repository.
GIT_HOOK_VARIABLES = ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE")
# `uv run` exits 2 with this line when its environment lacks the tool.
UV_NOT_FOUND = re.compile(r"^error: Failed to spawn: `([^`]+)`")
_children: list[subprocess.Popen[bytes]] = []


class Stop(Exception):
    """Ends the run at once with this exit status and line."""

    def __init__(self, code: int, line: str) -> None:
        super().__init__(line)
        self.code = code
        self.line = line


class Session:
    """One run: where the checkout is, what was found, and the run deadline."""

    def __init__(self, root: Path) -> None:
        self.root = root
        self.front = root / "frontend"
        self.failed = False
        self.missing: list[str] = []
        # part of the change was left to CI, so the run is not recorded as a pass
        self.skipped = False
        self.deadline: float | None = None

    def say(self, line: str) -> None:
        sys.stdout.write(line + "\n")
        sys.stdout.flush()

    def problem(self, label: str, lines: Sequence[str] = (), tail: bool = False) -> None:
        """Reports a problem under a heading, at most MAX_LINES lines of it: the first
        ones, or with tail the last, where a test run puts its summary."""
        self.failed = True
        shown = list(lines)
        if len(shown) > MAX_LINES:
            cut = f"... {len(shown) - MAX_LINES} more lines"
            shown = [cut, *shown[-MAX_LINES:]] if tail else [*shown[:MAX_LINES], cut]
        self.say("\n".join([f"check: {label}", *shown]))

    def lacks(self, tool: str) -> None:
        if tool not in self.missing:
            self.missing.append(tool)

    def have(self, tool: str) -> bool:
        if shutil.which(tool):
            return True
        self.lacks(tool)
        return False

    def run(
        self,
        label: str,
        argv: list[str],
        cwd: Path,
        ok: Sequence[int] = (0,),
        *,
        tail: bool = False,
        notes: bool = False,
        hook_env: bool = False,
    ) -> bool:
        """Runs one tool and reports its output if it fails, or with notes also when
        it passes. hook_env leaves git's hook variables in the tool's environment.
        Raises Stop when the run deadline passes."""
        timeout = None
        if self.deadline is not None:
            timeout = self.deadline - time.time()
            if timeout <= 0:
                raise Stop(OUT_OF_TIME, OUT_OF_TIME_LINE)
        proc = subprocess.Popen(
            argv,
            cwd=cwd,
            env=None if hook_env else child_env(),
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            # its own process group, so stopping it stops everything it started
            start_new_session=True,
        )
        _children.append(proc)
        try:
            out, _ = proc.communicate(timeout=timeout)
        except subprocess.TimeoutExpired:
            # whoever set the deadline may be close to a limit of their own
            _stop(proc, wait=2.0)
            raise Stop(OUT_OF_TIME, OUT_OF_TIME_LINE) from None
        except SystemExit:
            # _forward has passed the signal on; wait for the tool to go
            _stop(proc)
            raise
        finally:
            _children.remove(proc)
        lines = out.decode(errors="replace").splitlines()
        if proc.returncode in ok:
            if notes and lines:
                self.say("\n".join(lines[:MAX_LINES]))
            return True
        absent = [found.group(1) for found in map(UV_NOT_FOUND.match, lines) if found]
        if absent:
            self.lacks(absent[0])
        else:
            self.problem(f"{label} failed:", lines, tail)
        return False

    def passed(self) -> bool:
        return not (self.failed or self.missing or self.skipped)

    def finish(self) -> int:
        if self.failed:
            for tool in self.missing:
                self.say(f"check: {tool} is not installed, so the checks that need it did not run")
            return PROBLEMS
        for tool in self.missing:
            self.say(f"check: missing tool: {tool}")
        return MISSING if self.missing else OK


def _seconds(name: str) -> float | None:
    value = os.environ.get(name)
    if not value:
        return None
    try:
        return float(value)
    except ValueError:
        raise Stop(USAGE, f"check: {name} must be a number of seconds, not {value!r}") from None


def _signal(proc: subprocess.Popen[bytes], signum: int) -> None:
    # macOS answers "not permitted" for a group whose members have all exited
    with suppress(ProcessLookupError, PermissionError):
        os.killpg(proc.pid, signum)


def _stop(proc: subprocess.Popen[bytes], wait: float = 10.0) -> None:
    """Stops the tool's process group: SIGTERM, then SIGKILL after wait seconds."""
    for signum in (signal.SIGTERM, signal.SIGKILL):
        _signal(proc, signum)
        try:
            proc.communicate(timeout=wait)
            return
        except subprocess.TimeoutExpired:
            continue


def _forward(signum: int, _frame: FrameType | None) -> None:
    for proc in _children:
        _signal(proc, signum)
    raise SystemExit(128 + signum)


def child_env() -> dict[str, str]:
    """This process's environment without the variables git sets for its hooks."""
    return {k: v for k, v in os.environ.items() if k not in GIT_HOOK_VARIABLES}
