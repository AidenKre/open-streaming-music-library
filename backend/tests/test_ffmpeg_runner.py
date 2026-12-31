from __future__ import annotations

import contextlib
import os
import signal
import subprocess
import threading
import time
from collections.abc import Callable
from pathlib import Path
from typing import NoReturn
from unittest.mock import MagicMock, patch

import pytest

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
from tests import conftest as _conftest
from tests.process_state import pid_alive


def _fake_popen_factory(
    *,
    returncode: int = 0,
    stderr: bytes = b"",
    write_output: Path | None = None,
    write_bytes: bytes = b"encoded-bytes",
    communicate_effect: BaseException | None = None,
    pid: int = 4242,
) -> type:
    """Builds a fake Popen class mirroring the real one's shape (returncode,
    communicate(), kill(), pid) closely enough for run_ffmpeg's own logic."""

    class FakePopen:
        def __init__(self, cmd: list[str], **kwargs: object) -> None:
            self.pid = pid
            self.returncode = returncode
            self.killed = False
            self._communicate_effect = communicate_effect

        def communicate(self, timeout: float | None = None) -> tuple[bytes, bytes]:
            if self._communicate_effect is not None:
                effect = self._communicate_effect
                self._communicate_effect = None
                raise effect
            if write_output is not None:
                write_output.write_bytes(write_bytes)
            return (b"", stderr)

        def kill(self) -> None:
            self.killed = True

    return FakePopen


class TestRunFfmpeg:
    def test_run_ffmpeg_starts_with_devnull_stdin(self, tmp_path: Path) -> None:
        # A server started from a terminal: a typed key must not reach ffmpeg,
        # whose "q" ends the encode.
        output = tmp_path / "out.m4a"
        starts = []

        class RecordingPopen(_fake_popen_factory(write_output=output)):
            def __init__(self, cmd: list[str], **kwargs: object) -> None:
                starts.append(kwargs)
                super().__init__(cmd, **kwargs)

        with patch("app.services.ffmpeg_runner.subprocess.Popen", RecordingPopen):
            run_ffmpeg(["ffmpeg", "-i", "src"], output, timeout=5)
        assert len(starts) == 1
        assert starts[0].get("stdin") is subprocess.DEVNULL

    def test_run_ffmpeg__success__writes_output_no_error(self, tmp_path: Path) -> None:
        output = tmp_path / "out.m4a"
        fake = _fake_popen_factory(write_output=output)
        with patch("app.services.ffmpeg_runner.subprocess.Popen", fake):
            run_ffmpeg(["ffmpeg", "-i", "src"], output, timeout=5)
        assert output.exists()

    def test_run_ffmpeg__nonzero_exit__raises_and_cleans_up_output(self, tmp_path: Path) -> None:
        output = tmp_path / "out.m4a"
        fake = _fake_popen_factory(returncode=1, stderr=b"boom", write_output=output)
        with (
            patch("app.services.ffmpeg_runner.subprocess.Popen", fake),
            pytest.raises(FfmpegError) as exc_info,
        ):
            run_ffmpeg(["ffmpeg", "-i", "src"], output, timeout=5)
        assert "boom" in exc_info.value.stderr
        assert not output.exists()

    @pytest.mark.parametrize("code", [0, 251])
    def test_run_ffmpeg__failure__carries_the_exit_of_the_tool(
        self, tmp_path: Path, code: int
    ) -> None:
        fake = _fake_popen_factory(returncode=code)
        with (
            patch("app.services.ffmpeg_runner.subprocess.Popen", fake),
            pytest.raises(FfmpegError) as failure,
        ):
            run_ffmpeg(["ffmpeg", "-i", "src"], tmp_path / "out.m4a", timeout=5)
        assert failure.value.returncode == code

    def test_run_ffmpeg__missing_binary__raises_ffmpeg_error(self, tmp_path: Path) -> None:
        output = tmp_path / "out.m4a"
        with (
            patch("app.services.ffmpeg_runner.subprocess.Popen", side_effect=FileNotFoundError),
            pytest.raises(FfmpegError),
        ):
            run_ffmpeg(["ffmpeg", "-i", "src"], output, timeout=5)

    def test_run_ffmpeg__empty_output__raises_ffmpeg_error(self, tmp_path: Path) -> None:
        output = tmp_path / "out.m4a"
        # returncode 0 but nothing was actually written to output.
        fake = _fake_popen_factory(returncode=0)
        with patch("app.services.ffmpeg_runner.subprocess.Popen", fake), pytest.raises(FfmpegError):
            run_ffmpeg(["ffmpeg", "-i", "src"], output, timeout=5)

    def test_run_ffmpeg__timeout__kills_process_group_reaps_and_raises(
        self, tmp_path: Path
    ) -> None:
        # The whole group (pgid == pid) is killed, not the leader only.
        output = tmp_path / "out.m4a"
        output.write_bytes(b"partial")  # simulate a partial write mid-encode
        fake = _fake_popen_factory(
            communicate_effect=subprocess.TimeoutExpired(cmd="ffmpeg", timeout=5)
        )
        reaped = {}

        class ReapTrackingFakePopen(fake):
            def communicate(self, timeout: float | None = None) -> tuple[bytes, bytes]:
                result = super().communicate(timeout=timeout)
                reaped["after_kill"] = killpg.call_count == 1
                return result

        with (
            patch("app.services.ffmpeg_runner.os.killpg") as killpg,
            patch("app.services.ffmpeg_runner.subprocess.Popen", ReapTrackingFakePopen),
            pytest.raises(FfmpegError),
        ):
            run_ffmpeg(["ffmpeg", "-i", "src"], output, timeout=5)
        killpg.assert_called_once_with(4242, signal.SIGKILL)
        assert reaped["after_kill"] is True
        assert not output.exists()

    def test_run_ffmpeg__registry_and_job_id__registered_during_run_discarded_after(
        self, tmp_path: Path
    ) -> None:
        output = tmp_path / "out.m4a"
        registry = FfmpegProcessRegistry()
        seen_during_run = {}

        fake = _fake_popen_factory(write_output=output)

        class TrackingFakePopen(fake):
            def communicate(self, timeout: float | None = None) -> tuple[bytes, bytes]:
                # At this point run_ffmpeg must have already registered us.
                seen_during_run["registered"] = registry._procs.get("job-1") is self
                return super().communicate(timeout=timeout)

        with patch("app.services.ffmpeg_runner.subprocess.Popen", TrackingFakePopen):
            run_ffmpeg(
                ["ffmpeg", "-i", "src"],
                output,
                timeout=5,
                options=ToolOptions(registry=registry, job_id="job-1"),
            )

        assert seen_during_run["registered"] is True
        assert "job-1" not in registry._procs

    def test_run_ffmpeg__low_priority__is_honoured_not_refused(self, tmp_path: Path) -> None:
        out = tmp_path / "out"
        popen = _fake_popen_factory(write_output=out)
        calls = []

        def recording(cmd: list[str], **kwargs: object) -> object:
            calls.append(list(cmd))
            return popen(cmd, **kwargs)

        with (
            patch("app.services.ffmpeg_runner.subprocess.Popen", recording),
            patch(
                "app.services.ffmpeg_runner._low_priority_prefix", return_value=["nice", "-n", "10"]
            ),
            patch("app.services.ffmpeg_runner.shutil.which", return_value="/usr/bin/ffmpeg"),
        ):
            run_ffmpeg(["ffmpeg"], out, timeout=5, options=ToolOptions(low_priority=True))
        assert calls == [["nice", "-n", "10", "ffmpeg"]]

    def test_run_ffmpeg__no_registry_or_job_id__behaves_as_before(self, tmp_path: Path) -> None:
        output = tmp_path / "out.m4a"
        fake = _fake_popen_factory(write_output=output)
        with patch("app.services.ffmpeg_runner.subprocess.Popen", fake):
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
    def test_non_timeout_exception_in_communicate__child_killed_and_reaped(
        self, tmp_path: Path, exc_type: type[BaseException]
    ) -> None:
        registry = FfmpegProcessRegistry()
        output = tmp_path / "out.bin"
        output.write_bytes(b"partial")
        spawned = []

        class RaisingPopen(subprocess.Popen):
            raised = False

            # Reason: forwards run_ffmpeg's arguments into Popen's own overloaded signature
            def __init__(self, *args, **kwargs) -> None:  # noqa: ANN002, ANN003
                super().__init__(*args, **kwargs)
                spawned.append(self)

            def communicate(
                self, input: bytes | None = None, timeout: float | None = None
            ) -> tuple[bytes, bytes]:
                if not RaisingPopen.raised:
                    RaisingPopen.raised = True
                    raise exc_type("interrupted mid-communicate")
                return super().communicate(input, timeout)

        with (
            patch("app.services.ffmpeg_runner.subprocess.Popen", RaisingPopen),
            pytest.raises(exc_type),
        ):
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
    writes the child's pid to a file, then sleeps itself. ``child_keeps_stderr``
    leaves the child holding the stderr pipe run_ffmpeg reads."""

    def __init__(self, tmp_path: Path, *, child_keeps_stderr: bool = False) -> None:
        self.pid_file = tmp_path / "child.pid"
        redirect = "</dev/null >/dev/null" + ("" if child_keeps_stderr else " 2>/dev/null")
        script = tmp_path / "tool.sh"
        script.write_text(
            f'sleep 300 {redirect} &\necho $! > "$1.part" && mv "$1.part" "$1"\nexec sleep 300\n'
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


def _popen_failing_once_ready(
    tool: _ToolWithChild, error: BaseException, spawned: list[subprocess.Popen[bytes]]
) -> type[subprocess.Popen[bytes]]:
    """A real Popen whose first bounded ``communicate`` raises ``error`` once
    the tool's child exists: a time-out (or another failure while reading the
    output) at a known moment, without waiting on the clock."""

    class FailingOnce(subprocess.Popen):
        failed = False

        # Reason: forwards run_ffmpeg's arguments into Popen's own overloaded signature
        def __init__(self, *args, **kwargs) -> None:  # noqa: ANN002, ANN003
            super().__init__(*args, **kwargs)
            spawned.append(self)

        def communicate(
            self, input: bytes | None = None, timeout: float | None = None
        ) -> tuple[bytes, bytes]:
            if not FailingOnce.failed:
                FailingOnce.failed = True
                assert _wait_for(tool.ready), "the fake tool never started its child"
                raise error
            return super().communicate(input, timeout)

    return FailingOnce


@pytest.mark.integration
class TestRunFfmpegEndsTheWholeGroup:
    def _run(
        self, tmp_path: Path, tool: _ToolWithChild, error: BaseException
    ) -> tuple[object, list[int | None], bool, bool]:
        spawned: list[subprocess.Popen[bytes]] = []
        output = tmp_path / "out.bin"
        outcome = {}

        def run() -> None:
            try:
                with patch(
                    "app.services.ffmpeg_runner.subprocess.Popen",
                    _popen_failing_once_ready(tool, error, spawned),
                ):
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
        return outcome.get("result"), exit_codes, returned, child_gone

    def test_a_time_out_kills_the_tool_and_the_child_it_started(self, tmp_path: Path) -> None:
        tool = _ToolWithChild(tmp_path)

        result, [exit_code], returned, child_gone = self._run(
            tmp_path, tool, subprocess.TimeoutExpired(cmd="tool", timeout=60)
        )

        assert returned
        assert isinstance(result, FfmpegError)
        assert exit_code == -signal.SIGKILL
        assert child_gone, "the tool's child outlived the time-out"

    def test_a_time_out_returns_even_when_the_child_holds_the_output_pipe(
        self, tmp_path: Path
    ) -> None:
        tool = _ToolWithChild(tmp_path, child_keeps_stderr=True)

        result, [_exit_code], returned, child_gone = self._run(
            tmp_path, tool, subprocess.TimeoutExpired(cmd="tool", timeout=60)
        )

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


class _Slot:
    def __init__(self, released: bool = False) -> None:
        self.released = released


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
        [None, _Slot(released=True), ToolLane.STARTUP],
        ids=["no held", "released slot", "closed startup lane"],
    )
    def test_both_runners__switch_on_and_no_live_hold__refuse_before_any_process(
        self, tmp_path: Path, held: _Slot | ToolLane | None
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
        for held in (_Slot(), ToolLane.PLAYBACK):
            starts, outcomes = self._calls(tmp_path, ToolOptions(held=held))
            assert len(starts) == 2
            assert not any(isinstance(o, ToolNotHeld) for o in outcomes)

    def test_both_runners__switch_off__start_as_before(self, tmp_path: Path) -> None:
        close_startup_lane()
        for held in (None, _Slot(released=True), ToolLane.STARTUP):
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
        from app.services import ffmpeg_runner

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
        from app.services import ffmpeg_runner

        monkeypatch.setattr(ffmpeg_runner, "_PROC_ROOT", tmp_path / "no-proc")

        def failing(cmd: list[str], **kwargs: object) -> NoReturn:
            raise failure

        monkeypatch.setattr(ffmpeg_runner, "run_capture", failing)

        assert ffmpeg_runner._list_processes() == []

    def test_a_process_listing_the_rule_refuses_is_not_hidden(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        from app.services import ffmpeg_runner

        monkeypatch.setattr(ffmpeg_runner, "_PROC_ROOT", tmp_path / "no-proc")
        require_held(True)
        close_startup_lane()

        with pytest.raises(ToolNotHeld):
            ffmpeg_runner._list_processes()
