from __future__ import annotations

import contextlib
import os
import signal
import subprocess
import threading
import time
from collections.abc import Callable, Hashable
from pathlib import Path
from types import SimpleNamespace
from typing import NoReturn
from unittest.mock import MagicMock, patch

import pytest

from app.services import ffmpeg_runner
from app.services.ffmpeg_runner import (
    FfmpegError,
    FfmpegProcessRegistry,
    ToolLane,
    ToolNotHeld,
    ToolOptions,
    close_startup_lane,
    kill_orphaned_ffmpeg,
    require_held,
    run_capture,
    run_ffmpeg,
    scaled_timeout,
)
from app.services.work_pool import Slot
from tests import conftest as _conftest
from tests.conversion_fixtures import _a_slot
from tests.process_state import ReadinessClock, ScriptedTools, pid_alive


class TestRunFfmpeg:
    def test_run_ffmpeg_starts_with_devnull_stdin(
        self, tmp_path: Path, scripted_tools: ScriptedTools
    ) -> None:
        # A server started from a terminal: a typed key must not reach ffmpeg,
        # whose "q" ends the encode.
        output = scripted_tools.output = tmp_path / "out.m4a"
        run_ffmpeg(["ffmpeg", "-i", "src"], output, timeout=5)
        [kwargs] = scripted_tools.popen_options
        assert kwargs.get("stdin") is subprocess.DEVNULL

    def test_run_ffmpeg__success__writes_output_no_error(
        self, tmp_path: Path, scripted_tools: ScriptedTools
    ) -> None:
        output = scripted_tools.output = tmp_path / "out.m4a"
        run_ffmpeg(["ffmpeg", "-i", "src"], output, timeout=5)
        assert output.exists()

    def test_run_ffmpeg__nonzero_exit__raises_and_cleans_up_output(
        self, tmp_path: Path, scripted_tools: ScriptedTools
    ) -> None:
        output = scripted_tools.output = tmp_path / "out.m4a"
        scripted_tools.returncode, scripted_tools.errors = 1, b"boom"
        with pytest.raises(FfmpegError) as exc_info:
            run_ffmpeg(["ffmpeg", "-i", "src"], output, timeout=5)
        assert "boom" in exc_info.value.stderr
        assert not output.exists()

    def test_run_ffmpeg__missing_binary__raises_ffmpeg_error(self, tmp_path: Path) -> None:
        output = tmp_path / "out.m4a"
        with (
            patch("app.services.ffmpeg_runner.subprocess.Popen", side_effect=FileNotFoundError),
            pytest.raises(FfmpegError),
        ):
            run_ffmpeg(["ffmpeg", "-i", "src"], output, timeout=5)

    def test_run_ffmpeg__empty_output__raises_ffmpeg_error(
        self, tmp_path: Path, scripted_tools: ScriptedTools
    ) -> None:
        # returncode 0 but nothing was actually written to output.
        with pytest.raises(FfmpegError):
            run_ffmpeg(["ffmpeg", "-i", "src"], tmp_path / "out.m4a", timeout=5)
        assert len(scripted_tools.children) == 1

    def test_run_ffmpeg__timeout__kills_process_group_reaps_and_raises(
        self, tmp_path: Path, expired_capture: SimpleNamespace
    ) -> None:
        # The whole group (pgid == pid) is killed, not the leader only.
        output = tmp_path / "out.m4a"
        output.write_bytes(b"partial")  # simulate a partial write mid-encode
        with pytest.raises(FfmpegError):
            run_ffmpeg(["ffmpeg", "-i", "src"], output, timeout=5)
        (child,) = expired_capture.children
        assert expired_capture.killed == [(child.pid, signal.SIGKILL)]
        assert child.waits == [None]  # reaped, and only after the kill
        assert not output.exists()

    def test_run_ffmpeg__registry_and_job_id__registered_during_run_discarded_after(
        self, tmp_path: Path, scripted_tools: ScriptedTools, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        output = scripted_tools.output = tmp_path / "out.m4a"
        registry = FfmpegProcessRegistry()
        at_the_end = []
        discard = registry.discard

        def recording(job_id: Hashable) -> None:
            at_the_end.append((registry._procs.get(job_id), scripted_tools.all_ended()))
            discard(job_id)

        monkeypatch.setattr(registry, "discard", recording)
        run_ffmpeg(
            ["ffmpeg", "-i", "src"],
            output,
            timeout=5,
            options=ToolOptions(registry=registry, job_id="job-1"),
        )

        # Still registered when the process had ended.
        assert at_the_end == [(scripted_tools.children[0], True)]
        assert "job-1" not in registry._procs

    def test_run_ffmpeg__low_priority__is_honoured_not_refused(
        self, tmp_path: Path, scripted_tools: ScriptedTools
    ) -> None:
        out = scripted_tools.output = tmp_path / "out"
        with (
            patch(
                "app.services.ffmpeg_runner._low_priority_prefix", return_value=["nice", "-n", "10"]
            ),
            patch("app.services.ffmpeg_runner.shutil.which", return_value="/usr/bin/ffmpeg"),
        ):
            run_ffmpeg(["ffmpeg"], out, timeout=5, options=ToolOptions(low_priority=True))
        assert scripted_tools.commands == [["nice", "-n", "10", "ffmpeg"]]

    def test_run_ffmpeg__no_registry_or_job_id__behaves_as_before(
        self, tmp_path: Path, scripted_tools: ScriptedTools
    ) -> None:
        output = scripted_tools.output = tmp_path / "out.m4a"
        run_ffmpeg(["ffmpeg", "-i", "src"], output, timeout=5)
        assert output.exists()


class TestFfmpegProcessRegistry:
    def test_kill__process_registered__calls_os_killpg(self) -> None:
        registry = FfmpegProcessRegistry()
        fake_proc = MagicMock(pid=555)
        fake_proc.poll.return_value = None  # still running
        registry.register("job-1", fake_proc)

        with patch("app.services.ffmpeg_runner.os.killpg") as killpg:
            assert registry.kill("job-1") is True

        # pgid == pid (start_new_session=True): no getpgid round-trip.
        killpg.assert_called_once_with(555, signal.SIGKILL)

    def test_kill__nothing_registered__returns_false(self) -> None:
        registry = FfmpegProcessRegistry()
        assert registry.kill("missing") is False

    def test_kill__leader_exited_but_still_registered__group_is_signalled(self) -> None:
        registry = FfmpegProcessRegistry()
        fake_proc = MagicMock(pid=555)
        fake_proc.poll.return_value = 0  # the leader exited; a child may still hold the group
        registry.register("job-1", fake_proc)

        with patch("app.services.ffmpeg_runner.os.killpg") as killpg:
            assert registry.kill("job-1") is True

        killpg.assert_called_once_with(555, signal.SIGKILL)

    def test_kill__process_group_gone__returns_false(self) -> None:
        registry = FfmpegProcessRegistry()
        fake_proc = MagicMock(pid=555)
        fake_proc.poll.return_value = None
        registry.register("job-1", fake_proc)

        with patch("app.services.ffmpeg_runner.os.killpg", side_effect=ProcessLookupError):
            assert registry.kill("job-1") is False

    def test_discard__removes_entry(self) -> None:
        registry = FfmpegProcessRegistry()
        fake_proc = MagicMock(pid=555)
        fake_proc.poll.return_value = None  # still running: a kill would signal it
        registry.register("job-1", fake_proc)

        registry.discard("job-1")

        with patch("app.services.ffmpeg_runner.os.killpg") as killpg:
            assert registry.kill("job-1") is False
        killpg.assert_not_called()

    def test_kill_before_register__later_register_kills_on_arrival(self) -> None:
        registry = FfmpegProcessRegistry()
        assert registry.kill("job-1") is False  # nothing running yet

        fake_proc = MagicMock(pid=777)
        fake_proc.poll.return_value = None
        with patch("app.services.ffmpeg_runner.os.killpg") as killpg:
            registry.register("job-1", fake_proc)

        killpg.assert_called_once_with(777, signal.SIGKILL)

    def test_kill_flag__survives_discard__cleared_by_forget(self) -> None:
        registry = FfmpegProcessRegistry()
        registry.kill("job-1")
        registry.discard("job-1")  # end of one ffmpeg step: flag must persist

        with patch("app.services.ffmpeg_runner.os.killpg") as killpg:
            proc = MagicMock(pid=1)
            proc.poll.return_value = None
            registry.register("job-1", proc)
            assert killpg.call_count == 1

            registry.forget("job-1")
            proc2 = MagicMock(pid=2)
            proc2.poll.return_value = None
            registry.register("job-1", proc2)
            assert killpg.call_count == 1  # flag gone: not killed

    def test_kill_flag__is_per_job(self) -> None:
        registry = FfmpegProcessRegistry()
        registry.kill("job-1")

        with patch("app.services.ffmpeg_runner.os.killpg") as killpg:
            proc = MagicMock(pid=3)
            proc.poll.return_value = None
            registry.register("job-2", proc)

        killpg.assert_not_called()


def _wait_for(predicate: Callable[[], bool], timeout: float = 5.0) -> bool:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if predicate():
            return True
        time.sleep(0.01)
    return False


_SLEEP = ["sleep", "30"]
_real_popen: Callable[..., subprocess.Popen[bytes]] = subprocess.Popen


def _record_starts(monkeypatch: pytest.MonkeyPatch) -> list[subprocess.Popen[bytes]]:
    """The processes the runner starts from now on, each a real one."""
    spawned: list[subprocess.Popen[bytes]] = []

    def popen(argv: list[str], **kwargs: object) -> subprocess.Popen[bytes]:
        proc = _real_popen(argv, **kwargs)
        spawned.append(proc)
        return proc

    monkeypatch.setattr(ffmpeg_runner.subprocess, "Popen", popen)
    return spawned


@pytest.mark.integration
class TestFfmpegProcessRegistryRealProcesses:
    """Real child processes (``sleep``/``sh``) through run_ffmpeg: the
    command is never inspected, only run, validated and registered."""

    def test_kill__running_process__dies_and_run_ffmpeg_raises(self, tmp_path: Path) -> None:
        registry = FfmpegProcessRegistry()
        output = tmp_path / "out.bin"
        outcome = {}

        def run() -> None:
            try:
                run_ffmpeg(
                    _SLEEP,
                    output,
                    timeout=60,
                    options=ToolOptions(registry=registry, job_id="job-1"),
                )
                outcome["result"] = "returned"
            except BaseException as e:  # noqa: BLE001 - recorded for the assert
                outcome["result"] = e

        worker = threading.Thread(target=run)
        started = time.monotonic()
        worker.start()
        assert _wait_for(lambda: "job-1" in registry._procs)
        proc = registry._procs["job-1"]

        assert registry.kill("job-1") is True
        worker.join(timeout=10)

        assert not worker.is_alive()
        assert time.monotonic() - started < 10
        assert isinstance(outcome["result"], FfmpegError)
        assert proc.poll() == -signal.SIGKILL
        assert "job-1" not in registry._procs
        assert not output.exists()

    def test_kill_before_register__run_ffmpeg_killed_immediately(self, tmp_path: Path) -> None:
        registry = FfmpegProcessRegistry()
        registry.kill("job-1")
        started = time.monotonic()

        with pytest.raises(FfmpegError):
            run_ffmpeg(
                _SLEEP,
                tmp_path / "out.bin",
                timeout=60,
                options=ToolOptions(registry=registry, job_id="job-1"),
            )

        assert time.monotonic() - started < 5
        assert "job-1" not in registry._procs

    def test_forget__clears_flag__next_run_succeeds(self, tmp_path: Path) -> None:
        registry = FfmpegProcessRegistry()
        registry.kill("job-1")
        registry.forget("job-1")
        output = tmp_path / "out.bin"

        run_ffmpeg(
            ["sh", "-c", f"printf data > '{output}'"],
            output,
            timeout=10,
            options=ToolOptions(registry=registry, job_id="job-1"),
        )

        assert output.read_bytes() == b"data"

    @pytest.mark.parametrize("exc_type", [RuntimeError, KeyboardInterrupt])
    def test_non_timeout_exception_while_reading__child_killed_and_reaped(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, exc_type: type[BaseException]
    ) -> None:
        registry = FfmpegProcessRegistry()
        output = tmp_path / "out.bin"
        output.write_bytes(b"partial")
        spawned = _record_starts(monkeypatch)
        clock = ReadinessClock(tmp_path, exc_type("interrupted while reading"))  # ready at once
        monkeypatch.setattr(ffmpeg_runner, "time", clock)

        with pytest.raises(exc_type):
            run_ffmpeg(
                _SLEEP,
                output,
                timeout=60,
                options=ToolOptions(registry=registry, job_id="job-1"),
            )

        (proc,) = spawned
        assert proc.returncode is not None  # reaped, not leaked
        assert proc.returncode == -signal.SIGKILL
        assert "job-1" not in registry._procs
        assert not output.exists()


# ── every way run_ffmpeg ends a process ends its group ──


def _wait_gone(pid: int, deadline_s: float = 5.0) -> bool:
    """True once ``pid`` no longer runs: gone, or a zombie nobody reaps (an
    orphan is reaped by init asynchronously where there is one, so this
    observes with a deadline; it asserts no timing)."""
    return _wait_for(lambda: not pid_alive(pid), deadline_s)


class _ToolWithChild:
    """A fake tool: ``sh`` starts a child (``sleep``) in its own process group,
    writes the child's pid to a file, says so on stderr (which wakes the runner),
    then sleeps itself. ``child_keeps_stderr`` leaves the child holding the stderr
    pipe run_ffmpeg reads."""

    def __init__(self, tmp_path: Path, *, child_keeps_stderr: bool = False) -> None:
        self.pid_file = tmp_path / "child.pid"
        redirect = "</dev/null >/dev/null" + ("" if child_keeps_stderr else " 2>/dev/null")
        script = tmp_path / "tool.sh"
        script.write_text(
            f'sleep 300 {redirect} &\necho $! > "$1.part" && mv "$1.part" "$1"\n'
            "echo ready >&2\nexec sleep 300\n"
        )
        self.cmd = ["sh", str(script), str(self.pid_file)]

    def ready(self) -> bool:
        return self.pid_file.exists()

    def child_pid(self) -> int:
        return int(self.pid_file.read_text())

    def cleanup(self, *, seen_gone: bool = False) -> None:
        # A pid already seen gone may belong to another process by now: never signal it.
        if self.pid_file.exists() and not seen_gone:
            with contextlib.suppress(ProcessLookupError):
                os.kill(self.child_pid(), signal.SIGKILL)


@pytest.mark.integration
class TestRunFfmpegEndsTheWholeGroup:
    def _run(
        self, tmp_path: Path, tool: _ToolWithChild, error: BaseException | None = None
    ) -> tuple[object, list[int | None], bool, bool]:
        """One run that passes its time limit, or fails with ``error`` while the
        output is read, once the tool's child exists."""
        output = tmp_path / "out.bin"
        outcome = {}
        patches = pytest.MonkeyPatch()
        spawned = _record_starts(patches)
        patches.setattr(ffmpeg_runner, "time", ReadinessClock(tool.pid_file, error))

        def run() -> None:
            try:
                run_ffmpeg(tool.cmd, output, timeout=60)
                outcome["result"] = "returned"
            except BaseException as e:  # noqa: BLE001 - recorded for the assert
                outcome["result"] = e

        worker = threading.Thread(target=run, daemon=True)
        worker.start()
        child_gone = False
        try:
            worker.join(timeout=10)
            returned = not worker.is_alive()
            child = tool.child_pid() if tool.ready() else None
            child_gone = child is not None and _wait_gone(child)
        finally:
            # What run_ffmpeg left, read before the clean-up below reaps anything.
            exit_codes = [proc.returncode for proc in spawned]
            tool.cleanup(seen_gone=child_gone)
            for proc in spawned:  # a tool run_ffmpeg failed to end
                if proc.poll() is None:
                    proc.kill()
                    proc.wait(5)
            worker.join(timeout=10)
            patches.undo()
        return outcome.get("result"), exit_codes, returned, child_gone

    def test_a_time_out_kills_the_tool_and_the_child_it_started(self, tmp_path: Path) -> None:
        tool = _ToolWithChild(tmp_path)

        result, [exit_code], returned, child_gone = self._run(tmp_path, tool)

        assert returned
        assert isinstance(result, FfmpegError)
        assert exit_code == -signal.SIGKILL
        assert child_gone, "the tool's child outlived the time-out"

    def test_a_time_out_returns_even_when_the_child_holds_the_output_pipe(
        self, tmp_path: Path
    ) -> None:
        tool = _ToolWithChild(tmp_path, child_keeps_stderr=True)

        result, [_exit_code], returned, child_gone = self._run(tmp_path, tool)

        assert returned, "run_ffmpeg waited on the child after the time-out"
        assert isinstance(result, FfmpegError)
        assert child_gone

    @pytest.mark.parametrize("exc_type", [RuntimeError, KeyboardInterrupt])
    def test_a_failure_while_reading_the_output_kills_the_child_too(
        self, tmp_path: Path, exc_type: type[BaseException]
    ) -> None:
        tool = _ToolWithChild(tmp_path)

        result, [exit_code], returned, child_gone = self._run(
            tmp_path, tool, exc_type("interrupted")
        )

        assert returned
        assert isinstance(result, exc_type)
        assert exit_code == -signal.SIGKILL
        assert child_gone, "the tool's child outlived the failure"

    def test_a_stop_through_the_registry_kills_the_child_too(self, tmp_path: Path) -> None:
        """The registry kills the group."""
        tool = _ToolWithChild(tmp_path)
        registry = FfmpegProcessRegistry()
        outcome = {}

        def run() -> None:
            try:
                run_ffmpeg(
                    tool.cmd,
                    tmp_path / "out.bin",
                    timeout=60,
                    options=ToolOptions(registry=registry, job_id="job-1"),
                )
            except BaseException as e:  # noqa: BLE001 - recorded for the assert
                outcome["result"] = e

        worker = threading.Thread(target=run, daemon=True)
        worker.start()
        child_gone = False
        try:
            assert _wait_for(tool.ready)
            assert registry.kill("job-1") is True
            worker.join(timeout=10)
            assert not worker.is_alive()
            assert isinstance(outcome["result"], FfmpegError)
            child_gone = _wait_gone(tool.child_pid())
            assert child_gone
        finally:
            tool.cleanup(seen_gone=child_gone)


class TestScaledTimeout:
    def test_scaled_timeout__missing_file__returns_floor(self, tmp_path: Path) -> None:
        assert scaled_timeout(tmp_path / "nope.flac") == 30

    def test_scaled_timeout__large_file__capped(self) -> None:
        big = MagicMock()
        big.stat.return_value.st_size = 700 * 1024 * 1024
        assert scaled_timeout(big) == 600


# ── kill_orphaned_ffmpeg (real processes) ───────────────────────────────────


def _spawn_fake(binary: Path, target: Path) -> subprocess.Popen:
    """A long-lived process whose argv[0] is ``binary`` and whose command line
    names ``target`` -- like an orphaned conversion ffmpeg. ``binary`` is a
    symlink to /bin/sh; the trailing ``; :`` stops sh from exec-ing sleep
    (which would replace the matching command line)."""
    return subprocess.Popen(
        [str(binary), "-c", "sleep 30; :", str(target)],
        start_new_session=True,
    )


def _wait_listed(procs: list[subprocess.Popen], timeout: float = 5.0) -> bool:
    """Wait until every process is listed with its full command line (the
    spawned shell has exec'd), instead of sleeping a fixed time."""
    from app.services import ffmpeg_runner

    want = {p.pid: p.args[-1] for p in procs}
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        listed = {pid: cmd for pid, _, cmd in ffmpeg_runner._list_processes()}
        if all(target in listed.get(pid, "") for pid, target in want.items()):
            return True
        time.sleep(0.01)
    return False


def _wait_dead(proc: subprocess.Popen, timeout: float = 5.0) -> bool:
    try:
        proc.wait(timeout=timeout)
        return True
    except subprocess.TimeoutExpired:
        return False


@pytest.mark.integration
class TestKillOrphanedFfmpeg:
    @pytest.fixture
    def fake_ffmpeg(self, tmp_path: Path) -> Path:
        binary = tmp_path / "bin" / "ffmpeg"
        binary.parent.mkdir()
        binary.symlink_to("/bin/sh")
        return binary

    def test_kills_ffmpeg_writing_into_work_dir(self, tmp_path: Path, fake_ffmpeg: Path) -> None:
        staging = tmp_path / "music dir" / ".staging"  # space: real libraries have them
        staging.mkdir(parents=True)
        proc = _spawn_fake(fake_ffmpeg, staging / "u.1.convert.m4a.partial")
        try:
            assert _wait_listed([proc])
            killed = kill_orphaned_ffmpeg(staging)
            assert proc.pid in killed
            assert _wait_dead(proc)
            assert proc.returncode == -signal.SIGKILL
        finally:
            proc.kill()
            proc.wait()

    def test_leaves_unrelated_processes_alone(self, tmp_path: Path, fake_ffmpeg: Path) -> None:
        staging = tmp_path / ".staging"
        staging.mkdir()
        elsewhere = tmp_path / "workspace" / "x.m4a"  # an ffmpeg, but not ours
        not_ffmpeg = tmp_path / "bin" / "sh-alias"  # names staging, but not ffmpeg
        not_ffmpeg.symlink_to("/bin/sh")
        procs = [
            _spawn_fake(fake_ffmpeg, elsewhere),
            _spawn_fake(not_ffmpeg, staging / "u.1.convert.m4a"),
            # A sibling directory that merely shares the prefix.
            _spawn_fake(fake_ffmpeg, tmp_path / ".staging-old" / "u.1.convert.m4a"),
        ]
        ours = _spawn_fake(fake_ffmpeg, staging / "u.2.convert.m4a")  # the control: matched
        try:
            assert _wait_listed([*procs, ours])
            assert kill_orphaned_ffmpeg(staging) == [ours.pid]
            assert all(p.poll() is None for p in procs)
        finally:
            for p in [*procs, ours]:
                p.kill()
                p.wait()


# ── match the dir only as a path argument, never a substring ──


class TestKillOrphanedFfmpegMatching:
    """Stubbed process list: the matcher must name a pid only when an argument
    *starts* with the work dir's absolute path, so another server's library
    whose path merely ends the same way is never touched."""

    def _killed(
        self, monkeypatch: pytest.MonkeyPatch, work_dir: Path, cmdlines: list[str]
    ) -> tuple[list[int], list[int]]:
        return self._killed_in(monkeypatch, [work_dir], cmdlines)

    def _killed_in(
        self, monkeypatch: pytest.MonkeyPatch, work_dirs: list[Path], cmdlines: list[str]
    ) -> tuple[list[int], list[int]]:
        import app.services.ffmpeg_runner as runner

        procs = [(800000 + i, "/usr/bin/ffmpeg", c) for i, c in enumerate(cmdlines)]
        sent = []
        monkeypatch.setattr(runner, "_list_processes", lambda: procs)
        monkeypatch.setattr(runner.os, "getpgid", lambda pid: pid)
        monkeypatch.setattr(runner.os, "killpg", lambda pid, sig: sent.append(pid))
        monkeypatch.setattr(runner.os, "kill", lambda pid, sig: sent.append(pid))
        return runner.kill_orphaned_ffmpeg(*work_dirs), sent

    def test_several_work_dirs_are_swept_with_one_listing(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        import app.services.ffmpeg_runner as runner

        staging, uploads = tmp_path / "music" / ".staging", tmp_path / "music" / ".uploads"
        procs = [
            (800000, "/usr/bin/ffmpeg", f"ffmpeg -i x -y {staging}/u.1.convert.m4a"),
            (800001, "/usr/bin/ffmpeg", f"ffmpeg -i x -y {uploads}/b/work.flac"),
            (800002, "/usr/bin/ffmpeg", f"ffmpeg -i x -y {tmp_path}/music/admin/song.flac"),
        ]
        listings, sent = [], []
        monkeypatch.setattr(runner, "_list_processes", lambda: listings.append(1) or procs)
        monkeypatch.setattr(runner.os, "getpgid", lambda pid: pid)
        monkeypatch.setattr(runner.os, "killpg", lambda pid, sig: sent.append(pid))

        assert runner.kill_orphaned_ffmpeg(staging, uploads) == [800000, 800001]
        assert sent == [800000, 800001] and listings == [1]

    def test_no_work_dir_kills_nothing(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """With no folder to look in, no ffmpeg is "writing into one of them":
        an empty list of folders must never read as "every ffmpeg"."""
        killed, sent = self._killed_in(
            monkeypatch, [], ["ffmpeg -i x -y /srv/music/.staging/a.m4a"]
        )

        assert killed == [] and sent == []

    def test_a_relative_work_dir_never_matches_another_library(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.chdir(tmp_path)
        (tmp_path / "music" / ".uploads").mkdir(parents=True)
        ours = tmp_path / "music" / ".uploads" / "b" / "work.flac"

        killed, sent = self._killed(
            monkeypatch,
            Path("music/.uploads"),
            [
                "ffmpeg -i x -y /srv/other/music/.uploads/a.flac",
                f"ffmpeg -i x -y {ours}",
            ],
        )

        assert killed == [800001] and sent == [800001]

    def test_an_absolute_work_dir_never_matches_a_longer_path(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        uploads = tmp_path / "music dir" / ".uploads"  # space: real libraries have them
        uploads.mkdir(parents=True)

        killed, _ = self._killed(
            monkeypatch,
            uploads,
            [
                f"ffmpeg -i x -y /srv{uploads}/a.flac",  # another root ending the same way
                f"ffmpeg -i x -y {uploads}-old/a.flac",  # sibling sharing the prefix
                f"ffmpeg -i {uploads}/in.flac -y out.flac",  # ours (input side)
                f"ffmpeg -i x -f flac file:{uploads}/o.flac",  # ours (protocol prefix)
            ],
        )

        assert killed == [800002, 800003]


def _given_back() -> Slot:
    slot = _a_slot()
    slot.released = True
    return slot


class TestToolsRefuseAStartWithoutASlotOrLane:
    def _calls(
        self, tmp_path: Path, options: ToolOptions
    ) -> tuple[list[list[str]], list[Exception | None]]:
        """Run both runners with a recording Popen; return the starts made."""
        starts = []

        class RecordingPopen:
            def __init__(self, cmd: list[str], **kwargs: object) -> None:
                starts.append(cmd)
                raise OSError("recorded, not started")

        outcomes = []
        with patch("app.services.ffmpeg_runner.subprocess.Popen", RecordingPopen):
            for run in (
                lambda: run_ffmpeg(["ffmpeg"], tmp_path / "out", 5, options=options),
                lambda: run_capture(["ffprobe"], timeout_s=5, max_stdout_bytes=10, options=options),
            ):
                try:
                    run()
                    outcomes.append(None)
                except Exception as e:  # noqa: BLE001
                    outcomes.append(e)
        return starts, outcomes

    @pytest.mark.parametrize(
        "held",
        [None, _given_back(), ToolLane.STARTUP],
        ids=["no held", "released slot", "closed startup lane"],
    )
    def test_both_runners__switch_on_and_no_live_hold__refuse_before_any_process(
        self, tmp_path: Path, held: Slot | ToolLane | None
    ) -> None:
        require_held(True)
        close_startup_lane()
        starts, outcomes = self._calls(tmp_path, ToolOptions(held=held))
        assert starts == []
        assert [type(o) for o in outcomes] == [ToolNotHeld, ToolNotHeld]
        assert isinstance(outcomes[0], ValueError)
        assert str(outcomes[0]) == "tool started without a slot or lane"

    def test_both_runners__switch_on_and_a_live_slot_or_lane__start_the_process(
        self, tmp_path: Path
    ) -> None:
        require_held(True)
        close_startup_lane()
        for held in (_a_slot(), ToolLane.PLAYBACK):
            starts, outcomes = self._calls(tmp_path, ToolOptions(held=held))
            assert len(starts) == 2
            assert not any(isinstance(o, ToolNotHeld) for o in outcomes)

    def test_both_runners__switch_off__start_as_before(self, tmp_path: Path) -> None:
        close_startup_lane()
        for held in (None, _given_back(), ToolLane.STARTUP):
            starts, outcomes = self._calls(tmp_path, ToolOptions(held=held))
            assert len(starts) == 2
            assert not any(isinstance(o, ToolNotHeld) for o in outcomes)

    def test_the_reset_fixture__after_a_test_left_the_switch_on_and_the_lane_closed__puts_both_back(
        self, tmp_path: Path
    ) -> None:
        require_held(True)
        close_startup_lane()
        refused_starts, refused = self._calls(tmp_path, ToolOptions(held=ToolLane.STARTUP))
        assert refused_starts == []
        assert [type(o) for o in refused] == [ToolNotHeld, ToolNotHeld]

        # Run the autouse fixture's own teardown: the generator up to its yield,
        # then the rest of it.
        generator = _conftest._tool_rule_off.__wrapped__()
        next(generator)
        with pytest.raises(StopIteration):
            next(generator)

        starts, outcomes = self._calls(tmp_path, ToolOptions(held=ToolLane.STARTUP))
        assert len(starts) == 2
        assert not any(isinstance(o, ToolNotHeld) for o in outcomes)


# ── the start-up tool calls that run through the runner ─────────────────────


class TestStartupToolCalls:
    def test_the_process_listing_runs_ps_through_run_capture_under_the_startup_lane(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setattr(ffmpeg_runner, "_PROC_ROOT", tmp_path / "no-proc")
        calls = []

        def fake_capture(cmd: list[str], **kwargs: object) -> ffmpeg_runner.CaptureResult:
            calls.append((cmd, kwargs))
            return ffmpeg_runner.CaptureResult(
                returncode=0, stdout=b"  12 /usr/bin/ffmpeg -i /m/a.flac\n  13 sleep 5\n", stderr=""
            )

        monkeypatch.setattr(ffmpeg_runner, "run_capture", fake_capture)

        listed = ffmpeg_runner._list_processes()

        assert listed == [
            (12, "/usr/bin/ffmpeg", "/usr/bin/ffmpeg -i /m/a.flac"),
            (13, "sleep", "sleep 5"),
        ]
        [(cmd, kwargs)] = calls
        assert cmd[0] == "ps"
        assert kwargs["options"].held is ToolLane.STARTUP
        assert kwargs["timeout_s"] == 10 and kwargs["max_stdout_bytes"] == 8 * 1024 * 1024

    @pytest.mark.parametrize(
        "failure",
        [
            FfmpegError("ps not found"),
            OSError("no ps"),
        ],
    )
    def test_a_process_listing_that_fails_answers_nothing(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, failure: Exception
    ) -> None:
        monkeypatch.setattr(ffmpeg_runner, "_PROC_ROOT", tmp_path / "no-proc")

        def failing(cmd: list[str], **kwargs: object) -> NoReturn:
            raise failure

        monkeypatch.setattr(ffmpeg_runner, "run_capture", failing)

        assert ffmpeg_runner._list_processes() == []

    def test_a_process_listing_the_rule_refuses_is_not_hidden(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setattr(ffmpeg_runner, "_PROC_ROOT", tmp_path / "no-proc")
        require_held(True)
        close_startup_lane()

        with pytest.raises(ToolNotHeld):
            ffmpeg_runner._list_processes()
