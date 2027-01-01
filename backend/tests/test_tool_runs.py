"""The two functions that start a tool follow the same rules: what runs at low priority,
what is refused, and how a run that fails ends. No process is started."""

import errno
import subprocess
from collections.abc import Callable, Hashable
from pathlib import Path
from types import SimpleNamespace
from typing import NoReturn, cast

import pytest

from app.services import ffmpeg_runner
from app.services.ffmpeg_runner import (
    FfmpegError,
    FfmpegProcessRegistry,
    ToolLane,
    ToolNotHeld,
    ToolOptions,
    require_held,
    run_capture,
    run_ffmpeg,
)
from app.services.work_pool import Slot, WorkLevel, WorkPool, WorkSource, acquire_for
from tests.manual_clock import ManualClock
from tests.process_state import ScriptedTools
from tests.rows import must

NICE = ["/usr/bin/nice", "-n", "10"]
PLAIN = ["ffmpeg", "-i", "a.flac"]


def _capture(options: ToolOptions) -> ffmpeg_runner.CaptureResult:
    return run_capture(PLAIN, timeout_s=5, max_stdout_bytes=64, options=options)


def _half_written(tmp_path: Path) -> Path:
    output = tmp_path / "out.m4a"
    output.write_bytes(b"half")
    return output


def _slot(kind: WorkSource, level: WorkLevel | None = None) -> Slot:
    pool = WorkPool(hard_maximum=1, base_budget=1, clock=ManualClock())
    return must(acquire_for(pool, kind, level=level, should_stop=lambda: False))


def _prefix_is_nice(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(ffmpeg_runner, "_low_priority_prefix", lambda: list(NICE))
    monkeypatch.setattr(ffmpeg_runner.shutil, "which", lambda name: f"/usr/bin/{name}")


def test_a_tool_in_a_background_place_runs_at_low_priority_and_any_other_does_not(
    scripted_tools: ScriptedTools, monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    _prefix_is_nice(monkeypatch)
    conversion = _slot(WorkSource.CONVERSION)
    low = {
        "an edit of many tags": ToolOptions(held=_slot(WorkSource.BATCH_EDIT)),
        "a check of stored files": ToolOptions(held=_slot(WorkSource.SETTLE_CHECK)),
        "the cover pass": ToolOptions(held=_slot(WorkSource.COVER_ART)),
        "an import the server decided": ToolOptions(
            held=_slot(WorkSource.UPLOAD_IMPORT, WorkLevel.BULK)
        ),
        "asked for in an interactive place": ToolOptions(held=conversion, low_priority=True),
    }
    normal = {
        "a stream": ToolOptions(held=ToolLane.PLAYBACK),
        "the start of the server": ToolOptions(held=ToolLane.STARTUP),
        "a person's own upload": ToolOptions(
            held=_slot(WorkSource.UPLOAD_IMPORT, WorkLevel.INTERACTIVE)
        ),
        "the cover of an upload": ToolOptions(held=_slot(WorkSource.UPLOAD_COVER)),
        "a conversion": ToolOptions(held=conversion),
    }

    started: dict[str, list[list[str]]] = {}
    for name, options in (low | normal).items():
        scripted_tools.commands.clear()
        _capture(options)
        run_ffmpeg(PLAIN, _half_written(tmp_path), 5, options=options)
        started[name] = list(scripted_tools.commands)

    assert started == {
        **{name: [NICE + PLAIN] * 2 for name in low},
        **{name: [PLAIN] * 2 for name in normal},
    }


def test_a_place_that_was_given_back_or_is_no_place_of_the_pool_starts_nothing(
    scripted_tools: ScriptedTools, monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    _prefix_is_nice(monkeypatch)
    require_held(True)
    slot = _slot(WorkSource.BATCH_EDIT)
    _capture(ToolOptions(held=slot))
    slot.release()

    for held in (slot, cast("Slot", SimpleNamespace(released=False, level=WorkLevel.BULK))):
        with pytest.raises(ToolNotHeld):
            _capture(ToolOptions(held=held))
        with pytest.raises(ToolNotHeld):
            run_ffmpeg(PLAIN, tmp_path / "out.m4a", 5, options=ToolOptions(held=held))

    assert scripted_tools.commands == [NICE + PLAIN]


def test_a_time_out_ends_the_tool_the_same_way_through_both_functions(
    expired_capture: SimpleNamespace, tmp_path: Path
) -> None:
    output = _half_written(tmp_path)
    options = ToolOptions(registry=expired_capture.registry, job_id="j")

    with pytest.raises(FfmpegError) as written:
        run_ffmpeg(PLAIN, output, 5, options=options)
    with pytest.raises(FfmpegError) as captured:
        _capture(options)

    assert (written.value.category, captured.value.category) == ("timed out", "timed out")
    assert not output.exists()
    first, second = expired_capture.children
    assert len(expired_capture.killed) == 2
    for child in (first, second):
        assert child.waits == [None]
        assert child.stdout.closed and child.stderr.closed
    assert expired_capture.registry.discarded == ["j", "j"]


class _StopsWhatItIsGiven(FfmpegProcessRegistry):
    """A stop from another thread that comes as soon as the tool runs."""

    def register(self, job_id: Hashable, proc: subprocess.Popen) -> None:
        super().register(job_id, proc)
        assert self.kill(job_id)


def test_a_stop_from_outside_ends_the_tool_the_same_way_through_both_functions(
    scripted_tools: ScriptedTools, tmp_path: Path
) -> None:
    scripted_tools.returncode = None
    output = _half_written(tmp_path)
    options = ToolOptions(registry=_StopsWhatItIsGiven(), job_id="j")

    with pytest.raises(FfmpegError) as written:
        run_ffmpeg(PLAIN, output, 5, options=options)
    captured = _capture(options)

    assert written.value.category == "killed"
    assert captured.returncode == -9
    assert not output.exists()
    assert len(scripted_tools.children) == 2 and scripted_tools.all_ended()


def test_a_tool_that_does_not_start_gives_the_same_error_through_both_functions(
    scripted_tools: ScriptedTools, tmp_path: Path
) -> None:
    def through_both(why: OSError) -> list[tuple[str, str | None]]:
        scripted_tools.cannot_start = why
        output = _half_written(tmp_path)
        runs: tuple[Callable[[], object], ...] = (
            lambda: run_ffmpeg(PLAIN, output, 5),
            lambda: _capture(ToolOptions()),
        )
        errors = []
        for run in runs:
            with pytest.raises(FfmpegError) as caught:
                run()
            errors.append((str(caught.value), caught.value.category))
        assert not output.exists()
        return errors

    missing = through_both(FileNotFoundError(errno.ENOENT, "No such file or directory"))
    refused = through_both(PermissionError(errno.EACCES, "Permission denied"))

    assert missing == [("ffmpeg not found", "not found")] * 2
    assert refused == [("ffmpeg failed to start: Permission denied", "could not start")] * 2


def test_the_end_of_a_megabyte_of_errors_is_in_the_report_of_both_functions(
    scripted_tools: ScriptedTools, tmp_path: Path
) -> None:
    last = b"out.m4a: No space left on device"
    scripted_tools.errors = b"the first line\n" + b"." * 1024 * 1024 + b"\n" + last
    scripted_tools.returncode = 1
    output = _half_written(tmp_path)
    # 64 KiB are kept: the last line, the line end before it, and dots.
    kept = "." * (65536 - 33) + "\n" + "out.m4a: No space left on device"

    assert _capture(ToolOptions()).stderr == kept
    with pytest.raises(FfmpegError) as written:
        run_ffmpeg(PLAIN, output, 5)

    assert written.value.stderr == kept
    assert written.value.category == "disk full"
    assert not output.exists()


@pytest.mark.parametrize(
    "failure",
    [
        subprocess.TimeoutExpired(["ionice"], 10),
        OSError(errno.EAGAIN, "Resource temporarily unavailable"),
    ],
    ids=["no answer in time", "no process to spare"],
)
def test_the_low_disk_priority_is_tried_once_and_left_out_when_the_try_fails(
    scripted_tools: ScriptedTools,
    fresh_low_priority: None,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    failure: Exception,
) -> None:
    tries: list[list[str]] = []

    def run(argv: list[str], **kwargs: object) -> NoReturn:
        tries.append(argv)
        raise failure

    monkeypatch.setattr(ffmpeg_runner.subprocess, "run", run)
    monkeypatch.setattr(ffmpeg_runner.sys, "platform", "linux")
    monkeypatch.setattr(ffmpeg_runner.shutil, "which", lambda name: f"/usr/bin/{name}")

    for _ in range(3):
        _capture(ToolOptions(low_priority=True))

    assert [argv[:2] for argv in tries] == [["/usr/bin/ionice", "-c3"]]
    assert scripted_tools.commands == [NICE + PLAIN] * 3
    [line] = [r for r in caplog.records if r.name == ffmpeg_runner.__name__]
    assert line.levelname == "WARNING" and "ionice" in line.getMessage()
