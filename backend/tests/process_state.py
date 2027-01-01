"""Is a process still running? For the tests that check a killed process group
is gone.

``os.kill(pid, 0)`` succeeds on a zombie: a process that has exited but that
its parent has not reaped yet. A child orphaned by a group kill is re-parented
to PID 1; where PID 1 does not reap (a container started without an init),
the zombie stays for good. A zombie runs nothing, so it counts as gone here.

Three fixtures for the runner, with no process started: ``expired_capture`` is a
run whose deadline passes while it waits on the tool, ``scripted_tools`` are tools
that wrote what a test gives them, and ``fresh_low_priority`` forgets what is known
of the low disk priority.
"""

import os
import selectors
import signal
import subprocess
import sys
import time
import types
from collections.abc import Hashable, Iterator
from pathlib import Path
from types import SimpleNamespace
from typing import NoReturn

import pytest

from app.services import ffmpeg_runner
from app.services.ffmpeg_runner import FfmpegProcessRegistry
from tests.manual_clock import ManualClock


def process_state(pid: int) -> str | None:
    """The process's state letter(s), or None when there is no such process."""
    if sys.platform.startswith("linux"):
        try:
            with open(f"/proc/{pid}/stat", "rb") as stat:
                text = stat.read().decode("ascii", "replace")
        except (FileNotFoundError, ProcessLookupError):  # it can end between open and read
            return None
        # "pid (comm) S ...": comm may hold spaces or parentheses.
        return text[text.rindex(")") + 2 :].split(" ", 1)[0]
    result = subprocess.run(
        ["ps", "-o", "stat=", "-p", str(pid)], capture_output=True, text=True, check=False
    )
    state = result.stdout.strip()
    return state or None


def pid_alive(pid: int) -> bool:
    """True while ``pid`` exists and is not a zombie."""
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        pass  # it exists, owned by someone else
    state = process_state(pid)
    return state is not None and not state.startswith("Z")


class ReadinessClock:
    """Stands in for ``ffmpeg_runner.time``: ``monotonic`` stands still until
    ``ready`` exists, then moves an hour ahead on every read. A timeout
    therefore fires only after the child has written its pid file, however
    slowly the machine starts it, and the next read is past any deadline,
    even one the parent took after the child was ready; nothing waits on
    wall-clock time. With an ``error`` a read after ``ready`` raises it
    instead; the first read, which takes the deadline, never does."""

    def __init__(self, ready: Path, error: BaseException | None = None) -> None:
        self._ready = ready
        self._error = error
        self._reads = 0
        self._now = time.monotonic()

    def monotonic(self) -> float:
        self._reads += 1
        if self._ready.exists():
            if self._error is not None and self._reads > 1:
                raise self._error
            self._now += 3600.0
        return self._now

    def __getattr__(self, name: str) -> object:
        return getattr(time, name)


class _ScriptedPipe:
    def __init__(self, fd: int) -> None:
        self.fd = fd
        self.closed = False

    def fileno(self) -> int:
        return self.fd

    def close(self) -> None:
        self.closed = True


class _ScriptedChild:
    """A started tool that never writes and never exits by itself: only the
    group kill ends it, and each wait on it is recorded."""

    pid = 4247

    def __init__(self, killed: list[tuple[int, int]]) -> None:
        self._killed = killed
        self.stdout = _ScriptedPipe(901)
        self.stderr = _ScriptedPipe(902)
        self.returncode = None
        self.waits = []

    def poll(self) -> int | None:
        return -signal.SIGKILL if self._killed else None

    def wait(self, timeout: float | None = None) -> int:
        self.waits.append(timeout)
        if not self._killed:
            raise AssertionError("the tool was waited on before it was killed")
        self.returncode = -signal.SIGKILL
        return self.returncode


class _OverdueSelector:
    """Moves the clock past any deadline once both pipes are registered; a
    select after that fails at once, before anything later could hide it."""

    def __init__(self, clock: ManualClock) -> None:
        self._clock = clock
        self.registered: list[_ScriptedPipe] = []
        self.selects: list[float | None] = []
        self.closed = False

    def register(self, fileobj: _ScriptedPipe, events: int) -> None:
        self.registered.append(fileobj)
        if len(self.registered) == 2:
            self._clock.advance(3600.0)

    def unregister(self, fileobj: _ScriptedPipe) -> None:
        self.registered.remove(fileobj)

    def get_map(self) -> dict[int, _ScriptedPipe]:
        return {pipe.fileno(): pipe for pipe in self.registered}

    def select(self, timeout: float | None = None) -> NoReturn:
        self.selects.append(timeout)
        raise AssertionError("the selector was asked to wait after the deadline")

    def close(self) -> None:
        self.closed = True


class _RecordingRegistry(FfmpegProcessRegistry):
    def __init__(self) -> None:
        super().__init__()
        self.discarded: list[Hashable] = []

    def discard(self, job_id: Hashable) -> None:
        self.discarded.append(job_id)
        super().discard(job_id)


@pytest.fixture
def expired_capture(monkeypatch: pytest.MonkeyPatch) -> SimpleNamespace:
    """``run_capture`` with a scripted tool, its two pipes, a selector and the
    runner's monotonic clock: the run starts before its deadline, which passes
    once both pipes are registered. Records the started commands, the group
    kills, the child's waits, the selector and the pipes, and (through
    ``registry``) each discard. Every boundary is restored after the case."""
    clock = ManualClock()
    killed = []
    rig = types.SimpleNamespace(
        clock=clock,
        started=[],
        killed=killed,
        children=[],
        selectors=[],
        nonblocking=[],
        registry=_RecordingRegistry(),
    )

    def popen(argv: list[str], **kwargs: object) -> _ScriptedChild:
        rig.started.append((list(argv), kwargs))
        child = _ScriptedChild(killed)
        rig.children.append(child)
        return child

    def selector() -> _OverdueSelector:
        made = _OverdueSelector(clock)
        rig.selectors.append(made)
        return made

    def killpg(pid: int, sig: int) -> None:
        killed.append((pid, sig))

    def set_blocking(fd: int, blocking: bool) -> None:
        rig.nonblocking.append((fd, blocking))

    monkeypatch.setattr(ffmpeg_runner.subprocess, "Popen", popen)
    monkeypatch.setattr(ffmpeg_runner.selectors, "DefaultSelector", selector)
    monkeypatch.setattr(ffmpeg_runner.os, "set_blocking", set_blocking)
    monkeypatch.setattr(ffmpeg_runner.os, "killpg", killpg)
    monkeypatch.setattr(ffmpeg_runner, "time", types.SimpleNamespace(monotonic=clock.monotonic))
    return rig


class _ToolChild:
    """A started tool. What it wrote lies ready in two files; it has ended with
    ``returncode``, or runs until its group is killed when that is None."""

    def __init__(self, pid: int, wrote: tuple[Path, Path], returncode: int | None) -> None:
        self.pid = pid
        self.stdout, self.stderr = (path.open("rb") for path in wrote)
        self.returncode = returncode
        self.reaped = False

    def poll(self) -> int | None:
        return self.returncode

    def wait(self, timeout: float | None = None) -> int:
        if self.returncode is None:
            raise AssertionError("the tool was waited on while it runs")
        self.reaped = True
        return self.returncode


class ScriptedTools:
    """The tools a test starts: each writes ``errors``, and the file ``output`` when
    one is given, and ends with ``returncode`` (None: it runs until it is killed),
    or fails to start with ``cannot_start``."""

    def __init__(self, folder: Path) -> None:
        self.errors = b""
        self.returncode: int | None = 0
        self.cannot_start: OSError | None = None
        self.output: Path | None = None
        self.commands: list[list[str]] = []
        self.popen_options: list[dict[str, object]] = []
        self.children: list[_ToolChild] = []
        self._wrote = (folder / "tool.stdout", folder / "tool.stderr")

    def popen(self, argv: list[str], **kwargs: object) -> _ToolChild:
        self.commands.append(list(argv))
        self.popen_options.append(kwargs)
        if self.cannot_start is not None:
            raise self.cannot_start
        for path, content in zip(self._wrote, (b"", self.errors), strict=True):
            path.write_bytes(content)
        if self.output is not None:
            self.output.write_bytes(b"encoded-bytes")
        child = _ToolChild(5000 + len(self.children), self._wrote, self.returncode)
        self.children.append(child)
        return child

    def killpg(self, pid: int, sig: int) -> None:
        for child in self.children:
            if child.pid == pid and child.returncode is None:
                child.returncode = -sig

    def all_ended(self) -> bool:
        """Whether every started tool is reaped and its pipes are closed."""
        return all(c.reaped and c.stdout.closed and c.stderr.closed for c in self.children)


@pytest.fixture
def scripted_tools(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> ScriptedTools:
    tools = ScriptedTools(tmp_path)
    monkeypatch.setattr(ffmpeg_runner.subprocess, "Popen", tools.popen)
    monkeypatch.setattr(ffmpeg_runner.os, "killpg", tools.killpg)
    # Unlike epoll, ``select`` takes the plain files that stand in for the pipes.
    monkeypatch.setattr(ffmpeg_runner.selectors, "DefaultSelector", selectors.SelectSelector)
    return tools


@pytest.fixture
def fresh_low_priority() -> Iterator[None]:
    """Nothing is known of the low disk priority before the test, nor after it."""
    ffmpeg_runner._low_priority_prefix.cache_clear()
    yield
    ffmpeg_runner._low_priority_prefix.cache_clear()
