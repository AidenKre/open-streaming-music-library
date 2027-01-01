"""Starting ffmpeg and its sister tools: one place for timeout, output bounds and cleanup.

``run_capture`` runs a tool: bounded output, a hard timeout, and a process
group that ends with the run. ``run_ffmpeg`` is the same run for a command that
writes a file, and adds what the file needs.

Runs via ``Popen`` (not the simpler blocking ``subprocess.run``) so a caller
whose ``ToolOptions`` name a ``registry`` and a ``job_id`` can cancel a running
invocation from another thread — this is what conversion cancellation is
built on.

The per-run options travel as one frozen ``ToolOptions`` value, from the code
that starts the work down to the runner: never as loose keywords.
"""

import functools
import logging
import os
import re
import selectors
import shutil
import signal
import subprocess
import sys
import threading
import time
from collections.abc import Hashable
from dataclasses import dataclass
from enum import Enum
from pathlib import Path
from typing import Any

from app.core.disk_full import DISK_FULL_CATEGORY, output_says_disk_full
from app.core.invariant import not_none
from app.services.work_pool import Slot, WorkLevel

logger = logging.getLogger(__name__)

# Exit codes `nice` returns when it cannot exec the tool: 126 not executable, 127 not found.
TOOL_CANNOT_RUN_EXITS = frozenset({126, 127})


class FfmpegError(Exception):
    """ffmpeg failed: missing binary, non-zero exit, timeout, or empty output.
    ``stderr`` carries the captured diagnostics (may be empty). The message
    and ``stderr`` can name files and tags: they are for the caller, never
    for a log line. ``category`` says what happened without either, for logs:
    "not found", "could not start", "timed out", "killed", "exit <code>",
    "no output", "too much output", "disk full" (None when the raiser gave none)."""

    category: str | None = None

    def __init__(self, message: str, stderr: str = "", *, category: str | None = None) -> None:
        self.stderr = stderr
        if category is not None:
            self.category = category
        super().__init__(message)


NOT_FOUND = "not found"
COULD_NOT_START = "could not start"
TIMED_OUT = "timed out"
KILLED = "killed"
NO_OUTPUT = "no output"
TOO_MUCH_OUTPUT = "too much output"


def exit_category(returncode: int) -> str:
    return KILLED if returncode < 0 else f"exit {returncode}"


# The failures that can come from the content of the file given to ffmpeg: 183 is "invalid
# data", 234 "invalid argument" (the format takes no such header). Older versions exit 1 for
# every error, so 1 says it only when the files are in reach. A drive that has gone and a
# stopped server have exits of their own.
CONTENT_FAILURES = frozenset({"exit 1", "exit 183", "exit 234", NO_OUTPUT})


def describe_tool_error(error: BaseException) -> str:
    """For a log line: the error's type, with the runner's category when it
    has one (``"FfmpegError (exit 1)"``). Never a path or tool output."""
    category = getattr(error, "category", None) if isinstance(error, FfmpegError) else None
    name = type(error).__name__
    return f"{name} ({category})" if category else name


def _kill_group(proc: subprocess.Popen) -> bool:
    """SIGKILL the process group: the tool and any process it started. Signalled
    even when the leader has exited: a child that outlived it may still hold the
    pipe, and the group id cannot be reused while a member exists. Returns
    whether the signal was sent."""
    # pgid == pid: the child is started with start_new_session=True.
    try:
        os.killpg(proc.pid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        # PermissionError: on macOS a group whose only member is an unreaped
        # zombie refuses the signal.
        return False
    return True


class FfmpegProcessRegistry:
    """``job_id -> Popen`` so a running ffmpeg subprocess can be killed from
    another thread. Unlike ``KeyedLocks``' never-delete pattern, entries here
    ARE removed once the process finishes — job ids are unbounded over time,
    unlike the bounded uuid/quality key space ``KeyedLocks`` was designed for.
    """

    def __init__(self) -> None:
        self._procs: dict[Any, subprocess.Popen] = {}
        # Jobs killed while no process was registered (between two ffmpeg
        # steps, or before the first one started): any process registered
        # for them later is killed on arrival. Cleared via forget().
        self._killed: set[Any] = set()
        self._guard = threading.Lock()
        self._closed = False

    @property
    def closed(self) -> bool:
        return self._closed

    def register(self, job_id: Hashable, proc: subprocess.Popen) -> None:
        with self._guard:
            self._procs[job_id] = proc
            if self._closed or job_id in self._killed:
                self._kill_locked(proc)

    def discard(self, job_id: Hashable) -> None:
        with self._guard:
            self._procs.pop(job_id, None)

    def forget(self, job_id: Hashable) -> None:
        """Drop all state for a finished job (its kill flag included)."""
        with self._guard:
            self._procs.pop(job_id, None)
            self._killed.discard(job_id)

    def kill(self, job_id: Hashable) -> bool:
        """Kill ``job_id``'s running ffmpeg process group, and any it starts
        later until ``forget(job_id)``. Returns whether a live process was
        killed right now."""
        with self._guard:
            self._killed.add(job_id)
            proc = self._procs.get(job_id)
            if proc is None:
                return False
            return self._kill_locked(proc)

    def close(self) -> None:
        """Kill everything registered and any process registered afterwards."""
        with self._guard:
            self._closed = True
            self._kill_all_locked()

    def _kill_all_locked(self) -> None:
        for job_id, proc in self._procs.items():
            self._killed.add(job_id)
            self._kill_locked(proc)

    @staticmethod
    def _kill_locked(proc: subprocess.Popen) -> bool:
        return _kill_group(proc)


class ToolLane(Enum):
    PLAYBACK = "playback"
    STARTUP = "startup"


@dataclass(frozen=True)
class ToolOptions:
    """The per-run options of a tool run, passed as one value from the code
    that starts the work down to the runner (no loose keywords).

    The runners read ``registry`` and ``job_id`` (both given: the process is
    registered so ``registry.kill(job_id)`` ends it) and ``at_low_priority``.
    The command builders read ``input_format`` (the
    demuxer forced for staged upload bytes: ``media_input.ffmpeg_input_args``
    and ``fpcalc_input_args``); the runners never add it to a command.

    ``held`` is what the start runs under. With the switch on
    (``require_held``) a start without one is refused. ``low_priority`` asks for
    low priority where ``held`` does not give it.
    """

    registry: FfmpegProcessRegistry | None = None
    job_id: Any | None = None
    low_priority: bool = False
    input_format: str | None = None
    held: Slot | ToolLane | None = None

    @property
    def at_low_priority(self) -> bool:
        """Whether the tool gives way to playback: asked for, or its slot is a background one."""
        return self.low_priority or (
            isinstance(self.held, Slot) and self.held.level is not WorkLevel.INTERACTIVE
        )


NO_OPTIONS = ToolOptions()


class ToolNotHeld(ValueError):
    """A tool start was refused: no slot or lane, with the switch on."""


_REQUIRE_HELD = False
_STARTUP_LANE_OPEN = True


def require_held(on: bool) -> None:
    """Switch the rule on or off, process-wide: with it on, a tool starts only
    under a live slot or an open lane."""
    # Reason: The rule is one process-wide switch, kept in this module by design.
    global _REQUIRE_HELD  # noqa: PLW0603
    _REQUIRE_HELD = bool(on)


def close_startup_lane() -> None:
    # Reason: The start-up lane is one process-wide switch, kept in this module.
    global _STARTUP_LANE_OPEN  # noqa: PLW0603
    _STARTUP_LANE_OPEN = False


def open_startup_lane() -> None:
    # Reason: The start-up lane is one process-wide switch, kept in this module.
    global _STARTUP_LANE_OPEN  # noqa: PLW0603
    _STARTUP_LANE_OPEN = True


def _check_held(options: ToolOptions) -> None:
    """Refuse a start without a live slot or an open lane when the switch is on."""
    held = options.held
    if isinstance(held, Slot):
        live = not held.released
    else:
        live = held is ToolLane.PLAYBACK or (held is ToolLane.STARTUP and _STARTUP_LANE_OPEN)
    if _REQUIRE_HELD and not live:
        raise ToolNotHeld("tool started without a slot or lane")


def thread_args(options: ToolOptions) -> list[str]:
    """``-threads 1`` for an ffmpeg command run under a pool slot, else nothing
    (a lane, or no ``held``). Every ffmpeg command builder with an input puts it
    before each ``-i`` and before the output path; ffprobe and fpcalc never get it."""
    held = options.held
    if held is None or isinstance(held, ToolLane):
        return []
    return ["-threads", "1"]


def kill_orphaned_ffmpeg(*work_dirs: Path) -> list[int]:
    """Startup: SIGKILL any ffmpeg still writing into one of ``work_dirs``;
    returns the pids killed. The processes are listed once, however many
    folders are given.

    ``run_ffmpeg`` starts each ffmpeg in its own session so a cancel can kill
    its process group -- which also means a hard-killed server (SIGKILL, OOM
    kill) leaves them running, burning CPU on temps the startup sweep is
    about to delete. A process matches only if its binary is ffmpeg AND its
    command line names a path inside one of ``work_dirs``, so nothing else is
    touched. Must run before this server starts any ffmpeg of its own there.
    Best-effort: returns [] where processes can't be listed.
    """
    # Absolute prefixes only, and only at the start of the command line or an
    # argument (after whitespace, "=" or a "file:"-style colon), so another
    # server's path that merely contains ours never matches.
    prefixes = {
        str(path) + os.sep
        for work_dir in work_dirs
        for path in (work_dir.absolute(), work_dir.resolve())
    }
    if not prefixes:
        return []
    matcher = re.compile(r"(?:^|(?<=[\s=:]))(?:" + "|".join(re.escape(p) for p in prefixes) + ")")
    killed = []
    for pid, argv0, cmdline in _list_processes():
        if pid == os.getpid() or not os.path.basename(argv0).startswith("ffmpeg"):
            continue
        if not matcher.search(cmdline):
            continue
        try:
            # Our ffmpegs lead their own process group (start_new_session).
            if os.getpgid(pid) == pid:
                os.killpg(pid, signal.SIGKILL)
            else:
                os.kill(pid, signal.SIGKILL)
        except (ProcessLookupError, PermissionError):
            continue
        killed.append(pid)
    return killed


# Where Linux keeps its processes; a test points it elsewhere to take the ``ps`` branch.
_PROC_ROOT = Path("/proc")
_PS_TIMEOUT_S = 10
_PS_MAX_STDOUT_BYTES = 8 * 1024 * 1024


def _list_processes() -> list[tuple[int, str, str]]:
    """``(pid, argv[0], full command line)`` for every visible process. Runs at
    start-up only, so ``ps`` runs under the start-up lane."""
    proc_root = _PROC_ROOT
    if proc_root.is_dir():  # Linux: no external tools needed (slim images lack ps)
        procs = []
        for entry in proc_root.iterdir():
            if not entry.name.isdigit():
                continue
            try:
                raw = (entry / "cmdline").read_bytes()
            except OSError:
                continue
            args = [a.decode("utf-8", errors="replace") for a in raw.split(b"\0") if a]
            if args:
                procs.append((int(entry.name), args[0], " ".join(args)))
        return procs
    try:
        result = run_capture(
            ["ps", "-axww", "-o", "pid=,args="],
            timeout_s=_PS_TIMEOUT_S,
            max_stdout_bytes=_PS_MAX_STDOUT_BYTES,
            options=ToolOptions(held=ToolLane.STARTUP),
        )
    except (FfmpegError, OSError):
        return []
    procs = []
    for line in result.stdout.decode("utf-8", errors="replace").splitlines():
        pid_str, _, cmdline = line.strip().partition(" ")
        cmdline = cmdline.strip()
        if pid_str.isdigit() and cmdline:
            # ps joins argv with spaces, so argv[0] is only recoverable up to
            # its first space -- fine for an ffmpeg binary path.
            procs.append((int(pid_str), cmdline.split(" ", 1)[0], cmdline))
    return procs


def scaled_timeout(source: Path, floor_s: int = 30, cap_s: int = 600) -> int:
    """~1s per MB of ``source`` on top of a floor, capped: large lossless files
    don't trip a fixed timeout, and a hang can't wedge a request forever."""
    try:
        size_mb = source.stat().st_size / (1024 * 1024)
    except OSError:
        size_mb = 0
    return min(cap_s, floor_s + int(size_mb))


# A command that writes a file has nothing to say on stdout.
_FILE_WRITER_MAX_STDOUT_BYTES = 64 * 1024


def run_ffmpeg(
    cmd: list[str],
    output_path: Path,
    timeout: float,
    *,
    options: ToolOptions = NO_OPTIONS,
) -> None:
    """Run an ffmpeg command that produces ``output_path``, as ``run_capture`` runs it.

    Validates the run (zero exit, output exists and is non-empty); on ANY
    failure the partial output is removed and ``FfmpegError`` is raised with
    stderr attached. The caller owns semantic verification (e.g. re-probing).
    A process killed through ``options.registry`` is a failed run like any other.
    """
    try:
        result = run_capture(
            cmd, timeout_s=timeout, max_stdout_bytes=_FILE_WRITER_MAX_STDOUT_BYTES, options=options
        )
        if result.returncode == 0 and output_path.exists() and output_path.stat().st_size > 0:
            return
        stderr = result.stderr.strip()
        if output_says_disk_full(stderr):
            category = DISK_FULL_CATEGORY
        else:
            category = exit_category(result.returncode) if result.returncode != 0 else NO_OUTPUT
        raise FfmpegError(f"ffmpeg exited {result.returncode}: {stderr}", stderr, category=category)
    except BaseException:
        output_path.unlink(missing_ok=True)
        raise


@dataclass(frozen=True)
class CaptureResult:
    """A finished ``run_capture`` process: exit status (negative = killed by
    that signal), captured stdout bytes and (bounded) stderr text."""

    returncode: int
    stdout: bytes
    stderr: str


class CaptureTimeout(FfmpegError):
    """``run_capture``: the process outlived ``timeout_s`` and was killed."""

    category = TIMED_OUT


class CaptureOverflow(FfmpegError):
    """``run_capture``: stdout exceeded ``max_stdout_bytes``; the process was killed."""

    category = TOO_MUCH_OUTPUT


_STDERR_KEEP_BYTES = 64 * 1024
_READ_CHUNK = 64 * 1024


def _ionice_usable(ionice: str) -> bool:
    """Whether ``ionice -c3`` can start a command here: where the system refuses
    the I/O priority (some containers) it exits 1 without starting the command,
    which a caller would read as the tool failing. Checked by starting a
    do-nothing Python through it. Not ``ionice -t``, which not every ionice
    accepts."""
    try:
        # Reason: A fixed argv that probes ionice with this interpreter, with no shell.
        subprocess.run(  # noqa: S603
            [ionice, "-c3", sys.executable, "-I", "-S", "-c", ""],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=10,
            check=True,
        )
    except (OSError, subprocess.SubprocessError):
        logger.warning(
            "ionice could not start a command at low disk priority; tools run without it"
        )
        return False
    return True


@functools.cache
def _low_priority_prefix() -> tuple[str, ...]:
    """``nice -n 10`` (plus ``ionice -c3`` on Linux where it can set the
    priority) for whichever tools exist, found out once for each run of the
    server. A command prefix, never ``preexec_fn`` (unsafe in a multithreaded
    server)."""
    prefix: list[str] = []
    nice = shutil.which("nice")
    if nice:
        prefix += [nice, "-n", "10"]
    if sys.platform.startswith("linux"):
        ionice = shutil.which("ionice")
        if ionice and _ionice_usable(ionice):
            prefix += [ionice, "-c3"]
    return tuple(prefix)


def _prioritised_argv(cmd: list[str], options: ToolOptions) -> list[str]:
    """``cmd`` behind the low-priority prefix when ``options`` put it at low
    priority and a prefix exists. The tool is resolved first, so a missing tool
    reads "not found" and not as ``nice`` exiting 127."""
    if not options.at_low_priority:
        return cmd
    prefix = _low_priority_prefix()
    if not prefix:
        return cmd
    if shutil.which(cmd[0]) is None:
        raise FfmpegError(f"{os.path.basename(cmd[0])} not found", category=NOT_FOUND)
    return [*prefix, *cmd]


def run_capture(
    cmd: list[str],
    *,
    timeout_s: float,
    max_stdout_bytes: int,
    options: ToolOptions = NO_OPTIONS,
) -> CaptureResult:
    """Run ``cmd`` and capture its stdout (bounded) and stderr (last 64 KiB).

    stdout and stderr are drained concurrently on one thread, so a child that
    floods either pipe cannot deadlock. Raises ``CaptureOverflow`` if stdout
    exceeds ``max_stdout_bytes`` and ``CaptureTimeout`` if the process outlives
    ``timeout_s``; in both cases (and on any other exception) the process
    group is SIGKILLed and reaped and both pipes are closed. A non-zero or
    signal exit is RETURNED in ``CaptureResult.returncode``, not raised.

    When ``options`` name both a ``registry`` and a ``job_id``, the process is
    registered for the duration of the call: ``registry.kill`` from another
    thread kills the group and the run returns with ``-SIGKILL``.

    A tool at low priority (``options.at_low_priority``) runs behind ``nice -n
    10`` (and ``ionice -c3`` on Linux where it can set the priority) when those
    tools exist. The target tool is resolved first, so a missing tool is
    reported as "not found" rather than as ``nice`` exiting 127.
    """
    _check_held(options)
    registry, job_id = options.registry, options.job_id
    argv = _prioritised_argv(cmd, options)
    try:
        # Reason: The argv list is built by the server for its own tools, with no shell.
        proc = subprocess.Popen(  # noqa: S603
            argv,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            start_new_session=True,  # its own group, so a kill reaches its helpers too
        )
    except FileNotFoundError as e:
        raise FfmpegError(f"{os.path.basename(cmd[0])} not found", category=NOT_FOUND) from e
    except OSError as e:
        raise FfmpegError(
            f"{os.path.basename(cmd[0])} failed to start: {e.strerror or type(e).__name__}",
            category=COULD_NOT_START,
        ) from e

    deadline = time.monotonic() + timeout_s
    registered = registry if job_id is not None else None
    out_chunks: list[bytes] = []
    out_total = 0
    err_tail = bytearray()
    sel: selectors.BaseSelector | None = None
    finished = False
    try:
        # Made inside the try: at descriptor exhaustion it can raise, and the
        # started child must still be killed and reaped by the finally.
        sel = selectors.DefaultSelector()
        if registered is not None:
            registered.register(job_id, proc)
        for stream in (proc.stdout, proc.stderr):
            pipe = not_none(stream, "a piped stream")
            os.set_blocking(pipe.fileno(), False)
            sel.register(pipe, selectors.EVENT_READ)
        while sel.get_map():
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise CaptureTimeout(f"{os.path.basename(cmd[0])} timed out after {timeout_s}s")
            for key, _ in sel.select(remaining):
                try:
                    data = os.read(key.fd, _READ_CHUNK)
                except BlockingIOError:
                    continue
                if not data:
                    sel.unregister(key.fileobj)
                    continue
                if key.fileobj is proc.stdout:
                    out_total += len(data)
                    if out_total > max_stdout_bytes:
                        raise CaptureOverflow(
                            f"{os.path.basename(cmd[0])} stdout exceeded {max_stdout_bytes} bytes"
                        )
                    out_chunks.append(data)
                else:
                    err_tail += data
                    del err_tail[:-_STDERR_KEEP_BYTES]
        try:
            proc.wait(timeout=max(0.0, deadline - time.monotonic()))
        except subprocess.TimeoutExpired as e:
            raise CaptureTimeout(f"{os.path.basename(cmd[0])} timed out after {timeout_s}s") from e
        finished = True
        return CaptureResult(
            returncode=proc.returncode,
            stdout=b"".join(out_chunks),
            stderr=err_tail.decode("utf-8", errors="replace"),
        )
    finally:
        try:
            if not finished:
                # Abnormal exit: also kill any grandchild still holding the group.
                _kill_group(proc)
            if proc.poll() is None:
                _kill_group(proc)
            proc.wait()
        finally:
            if sel is not None:
                sel.close()
            for pipe in (proc.stdout, proc.stderr):
                if pipe is not None:
                    pipe.close()
            if registered is not None:
                registered.discard(job_id)
