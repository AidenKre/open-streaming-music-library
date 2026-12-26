"""The load probe: the machine's load average less the pool's own load and the
cores the pool never uses."""

import logging
import math
from pathlib import Path
from typing import NoReturn

import pytest

import app
from app.services.load_probe import LoadProbe, read_cpu_max
from app.services.work_budget import hard_maximum
from app.services.work_pool import TICK_S, Slot, WorkLevel, WorkPool
from tests.conftest import acquire_on_own_thread
from tests.rows import must


def _never() -> bool:
    return False


class _Recorder:
    """Passes every read to a real probe and keeps what it answered."""

    def __init__(self, probe: LoadProbe) -> None:
        self._probe = probe
        self.readings: list[float] = []

    @property
    def works(self) -> bool:
        return self._probe.works

    def other_load(self, own: float, hard_max: int) -> float:
        value = self._probe.other_load(own, hard_max)
        self.readings.append(value)
        return value


def _idle_machine_with_own_jobs(
    job_slots: list[int], hard_max: int
) -> tuple[WorkPool, _Recorder, list[Slot]]:
    """A pool holding one job of each width in `job_slots` on a machine where
    nothing else runs: the fake load average follows the same average the kernel
    keeps."""
    kernel = {"load": 0.0}
    probe = _Recorder(
        LoadProbe(loadavg=lambda: (kernel["load"], 0.0, 0.0), cpu_count=lambda: hard_max)
    )
    pool = WorkPool(hard_maximum=hard_max, base_budget=hard_max, load_probe=probe, adaptive=True)
    slots = []
    for width in job_slots:
        slot = acquire_on_own_thread(
            pool, WorkLevel.BULK, source="identity", should_stop=_never, slots=width
        )
        assert slot is not None
        slots.append(slot)
    held = sum(job_slots)
    decay = math.exp(-TICK_S / 60)
    for _ in range(40):
        kernel["load"] = kernel["load"] * decay + held * (1 - decay)
        pool.tick()
    return pool, probe, slots


def _release_all(pool: WorkPool, slots: list[Slot]) -> None:
    for slot in slots:
        slot.release()
    pool.close()


# k separate one-slot jobs need k slots: one at a hard maximum of 1, all at 12.
@pytest.mark.parametrize("hard_max, k", [(1, 1), (12, 1), (12, 2), (12, 3)])
def test_the_pools_own_one_slot_jobs_are_not_read_as_other_load(hard_max: int, k: int) -> None:
    pool, probe, slots = _idle_machine_with_own_jobs([1] * k, hard_max)
    try:
        assert probe.readings and max(probe.readings) < 0.01
        assert pool.budget == hard_max
    finally:
        _release_all(pool, slots)


# A two-slot job and a wide job (three slots) cannot be held at a hard maximum of 1.
def test_the_pools_own_two_slot_job_is_not_read_as_other_load() -> None:
    pool, probe, slots = _idle_machine_with_own_jobs([2], 12)
    try:
        assert probe.readings and max(probe.readings) < 0.01
        assert pool.budget == 12
    finally:
        _release_all(pool, slots)


def test_a_wide_job_counts_three_slots_of_the_pools_own_load() -> None:
    pool, probe, slots = _idle_machine_with_own_jobs([3], 12)
    try:
        assert probe.readings and max(probe.readings) < 0.01
        assert pool.budget == 12
    finally:
        _release_all(pool, slots)


def test_load_that_is_not_the_pools_is_read_as_other_load() -> None:
    probe = LoadProbe(loadavg=lambda: (3.0, 0.0, 0.0), cpu_count=lambda: 4)
    assert probe.other_load(1.0, 4) == 2.0
    assert probe.other_load(5.0, 4) == 0.0  # never below 0


def test_the_cores_the_pool_never_uses_are_not_read_as_other_load() -> None:
    load = {"value": 4.0}
    probe = LoadProbe(loadavg=lambda: (load["value"], 0.0, 0.0), cpu_count=lambda: 12)
    pool = WorkPool(hard_maximum=1, base_budget=1, load_probe=probe, adaptive=True)
    try:
        pool.tick()
        assert pool.budget == 1  # 4 less the 11 spare cores is 0

        load["value"] = 12.5
        pool.tick()
        assert pool.budget == 0  # 1.5 rounds to 2
    finally:
        pool.close()


def test_an_unknown_core_count_leaves_no_spare_cores() -> None:
    probe = LoadProbe(loadavg=lambda: (2.0, 0.0, 0.0), cpu_count=lambda: None)
    assert probe.other_load(0.0, 1) == 2.0


def test_a_failing_load_average_reads_zero_and_warns_once_an_hour(
    caplog: pytest.LogCaptureFixture,
) -> None:
    now = {"t": 1000.0}
    calls = {"fail": True}

    def loadavg() -> tuple[float, float, float]:
        if calls["fail"]:
            raise OSError("no load average")
        return (7.0, 0.0, 0.0)

    probe = LoadProbe(loadavg=loadavg, cpu_count=lambda: 4, clock=lambda: now["t"])
    text = "the load probe failed; the work pool follows playback only"
    with caplog.at_level(logging.WARNING, logger="uvicorn.error"):
        assert probe.other_load(0.0, 4) == 0.0
        assert probe.works is False
        now["t"] += 60
        assert probe.other_load(0.0, 4) == 0.0
        now["t"] += 3000
        assert probe.other_load(0.0, 4) == 0.0
        assert [r.getMessage() for r in caplog.records].count(text) == 1

        now["t"] += 600  # an hour since the first warning
        assert probe.other_load(0.0, 4) == 0.0
        assert [r.getMessage() for r in caplog.records].count(text) == 2

    calls["fail"] = False
    assert probe.other_load(0.0, 4) == 7.0  # tried again, and it works
    assert probe.works is True


def test_a_failing_read_warns_again_after_the_clock_stepped_back(
    caplog: pytest.LogCaptureFixture,
) -> None:
    now = {"t": 1000.0}

    def loadavg() -> NoReturn:
        raise OSError("no load average")

    probe = LoadProbe(loadavg=loadavg, cpu_count=lambda: 4, clock=lambda: now["t"])
    text = "the load probe failed; the work pool follows playback only"
    with caplog.at_level(logging.WARNING, logger="uvicorn.error"):
        assert probe.other_load(0.0, 4) == 0.0
        assert [r.getMessage() for r in caplog.records].count(text) == 1

        now["t"] = 500.0  # the clock stepped back
        assert probe.other_load(0.0, 4) == 0.0
        assert [r.getMessage() for r in caplog.records].count(text) == 2


def test_a_missing_load_average_reads_zero() -> None:
    def loadavg() -> NoReturn:
        raise OSError("no load average on this system")

    probe = LoadProbe(loadavg=loadavg, cpu_count=lambda: 4)
    assert probe.other_load(0.0, 4) == 0.0
    assert probe.works is False


def test_a_system_without_a_load_average_still_imports_and_reads_zero_with_one_warning(
    monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    import importlib.util
    import os

    monkeypatch.delattr(os, "getloadavg", raising=False)
    spec = must(
        importlib.util.spec_from_file_location(
            "load_probe_without_loadavg", app.services.load_probe.__file__
        )
    )
    module = importlib.util.module_from_spec(spec)
    must(spec.loader).exec_module(module)  # the import must not need os.getloadavg

    probe = module.LoadProbe(cpu_count=lambda: 4)
    text = "the load probe failed; the work pool follows playback only"
    with caplog.at_level(logging.WARNING, logger="uvicorn.error"):
        assert probe.other_load(0.0, 4) == 0.0
        assert probe.other_load(0.0, 4) == 0.0
    assert [r.getMessage() for r in caplog.records].count(text) == 1
    assert probe.works is False


def test_nothing_in_the_server_reads_the_kernels_pressure_files() -> None:
    needle = "/proc/" + "pressure"
    root = Path(app.__file__).parent
    offenders = [
        str(path.relative_to(root))
        for path in root.rglob("*.py")
        if needle in path.read_text(encoding="utf-8")
    ]
    assert offenders == []


def _cpu_max_file(tmp_path: Path, text: str) -> Path:
    path = tmp_path / "cpu.max"
    path.write_text(text, encoding="utf-8")
    return path


def test_a_container_quota_is_read_as_whole_cores_rounded_up(tmp_path: Path) -> None:
    assert read_cpu_max(_cpu_max_file(tmp_path, "200000 100000\n")) == 2
    assert read_cpu_max(_cpu_max_file(tmp_path, "150000 100000\n")) == 2


def test_no_quota_or_an_unreadable_or_malformed_file_reads_none(tmp_path: Path) -> None:
    assert read_cpu_max(_cpu_max_file(tmp_path, "max 100000\n")) is None
    assert read_cpu_max(tmp_path / "missing") is None
    assert read_cpu_max(_cpu_max_file(tmp_path, "garbage")) is None
    assert read_cpu_max(_cpu_max_file(tmp_path, "")) is None
    assert read_cpu_max(_cpu_max_file(tmp_path, "200000 0")) is None
    assert read_cpu_max(_cpu_max_file(tmp_path, "-5 100000")) is None


def test_the_hard_maximum_is_lowered_to_the_containers_quota() -> None:
    assert (
        hard_maximum(
            None,
            affinity=lambda: set(range(12)),
            cpu_count=lambda: 12,
            cpu_max=lambda: 2,
        )
        == 2
    )
