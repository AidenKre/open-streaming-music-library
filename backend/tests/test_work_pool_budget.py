"""The pool's adaptive budget: playback and the rest of the machine's load
lower it at once."""

import logging
import threading
import time
from collections.abc import Callable
from pathlib import Path
from typing import NoReturn

import pytest

from app.services.encoder_coordinator import EncoderCoordinator, SourceAudio, TranscodeFn
from app.services.ffmpeg_runner import ToolOptions
from app.services.load_probe import LoadProbe
from app.services.work_budget import base_budget, budget_from
from app.services.work_pool import Slot, WorkLevel, WorkPool
from tests.conftest import ConfigureApp, OpenAppClient
from tests.encoder_pool_fixtures import stop_every_encoder_pool  # noqa: F401  (autouse fixture)
from tests.rows import must
from tests.test_encoder_coordinator import ADMIN_OWNER, _make_coordinator
from tests.test_streaming_quality import _add_track_with_file, _install_fake_coordinator


class _SetProbe(LoadProbe):
    """A load probe whose reading the test sets; None is a load that cannot be read."""

    def __init__(self, load: float | None = 0.0) -> None:
        self.load = load

    def other_load(self, own: float, hard_max: int) -> float | None:
        return self.load


def _never() -> bool:
    return False


def _wait_until(predicate: Callable[[], bool], timeout_s: float = 5.0) -> None:
    deadline = time.monotonic() + timeout_s
    while not predicate():
        assert time.monotonic() < deadline, "the condition never held within the time-out"
        threading.Event().wait(0.002)


class _Probe(LoadProbe):
    """A load probe that reads no other load."""

    def other_load(self, own: float, hard_max: int) -> float:
        return 0.0


def _waiting_bulk(pool: WorkPool) -> int:
    return sum(n for (level, _), n in pool.snapshot().waiting.items() if level is WorkLevel.BULK)


def _bulk_waiter(pool: WorkPool, granted: list[Slot | None]) -> threading.Thread:
    def run() -> None:
        slot = pool.acquire(WorkLevel.BULK, source="identity", should_stop=_never)
        granted.append(slot)

    thread = threading.Thread(target=run)
    thread.start()
    return thread


@pytest.mark.parametrize("hard_maximum", [1, 12])
def test_playback_starting_sets_the_budget_to_zero_at_once_and_ending_does_not_raise_it(
    hard_maximum: int,
) -> None:
    pool = WorkPool(hard_maximum=hard_maximum, base_budget=1, load_probe=_Probe(), adaptive=True)
    holder = must(pool.acquire(WorkLevel.BULK, source="warmup", should_stop=_never))
    granted = []
    waiter = _bulk_waiter(pool, granted)
    try:
        _wait_until(lambda: _waiting_bulk(pool) == 1)
        assert pool.budget == 1

        pool.playback_started()
        assert pool.playback == 1
        assert pool.budget == 0

        holder.release()  # a free slot, but the budget is 0
        assert granted == []
        assert _waiting_bulk(pool) == 1

        pool.playback_ended()
        assert pool.playback == 0
        assert pool.budget == 0  # a rise waits for two ticks
        assert granted == []
    finally:
        pool.set_budget(1)
        waiter.join(timeout=5)
        pool.close()
    assert len(granted) == 1 and granted[0] is not None


@pytest.mark.parametrize("hard_maximum", [1, 12])
def test_playback_leaves_a_fixed_budget_alone(hard_maximum: int) -> None:
    base = min(2, hard_maximum)
    pool = WorkPool(hard_maximum=hard_maximum, base_budget=base)
    assert pool.snapshot().adaptive is False
    pool.playback_started()
    assert (pool.playback, pool.budget) == (1, base)
    pool.playback_ended()
    assert (pool.playback, pool.budget) == (0, base)
    pool.close()


@pytest.mark.parametrize(
    ("base", "playback", "other_load", "hard_max", "expected"),
    [
        (11, 0, 0.0, 12, 11),
        (11, 1, 0.0, 12, 10),
        (11, 0, 2.5, 12, 8),  # rounded half up: 2.5 is 3, not 2
        (11, 0, 2.4, 12, 9),
        (11, 0, 3.5, 12, 7),  # not the nearest even number
        (11, 3, 20.0, 12, 0),
        (12, 0, 0.0, 12, 12),
        (20, 0, 0.0, 12, 12),  # never above the hard maximum
        (1, 0, 0.0, 1, 1),
        (1, 0, 0.4, 1, 1),
        (1, 0, 0.5, 1, 0),
        (1, 1, 0.0, 1, 0),
        (1, 2, 0.0, 1, 0),
    ],
)
def test_budget_from_is_the_base_less_playback_and_the_rounded_load(
    base: int, playback: int, other_load: float, hard_max: int, expected: int
) -> None:
    assert budget_from(base, playback, other_load, hard_max) == expected


def _adaptive_pool(hard_maximum: int, base: int, probe: _SetProbe) -> WorkPool:
    return WorkPool(hard_maximum=hard_maximum, base_budget=base, load_probe=probe, adaptive=True)


def test_the_snapshot_reports_the_other_load_unknown_until_a_probe_has_read_it() -> None:
    pool = _adaptive_pool(4, 3, _SetProbe(1.5))
    try:
        assert pool.snapshot().other_load is None  # before any tick: not measured

        pool.tick()
        pool.playback_started()
        snapshot = pool.snapshot()
        assert snapshot.other_load == 1.5
        assert snapshot.playback == 1
    finally:
        pool.close()


def test_the_snapshot_reports_the_other_load_unknown_when_the_probe_cannot_read_it() -> None:
    pool = _adaptive_pool(4, 3, _SetProbe(None))
    try:
        pool.tick()
        assert pool.snapshot().other_load is None
    finally:
        pool.close()


def test_the_snapshot_reports_unknown_again_when_a_working_probe_starts_failing() -> None:
    probe = _SetProbe(1.5)
    pool = _adaptive_pool(4, 3, probe)
    try:
        pool.tick()
        assert pool.snapshot().other_load == 1.5

        probe.load = None
        pool.tick()
        assert pool.snapshot().other_load is None
    finally:
        pool.close()


def test_the_snapshot_reports_the_other_load_unknown_for_an_adaptive_pool_without_a_probe() -> None:
    pool = WorkPool(hard_maximum=4, base_budget=3, adaptive=True)
    try:
        pool.tick()
        assert pool.snapshot().other_load is None
    finally:
        pool.close()


def test_a_fixed_pool_reports_no_other_load() -> None:
    pool = WorkPool(hard_maximum=4, base_budget=3, load_probe=_SetProbe(1.5), adaptive=False)
    try:
        pool.tick()
        assert pool.snapshot().other_load is None
    finally:
        pool.close()


def test_a_load_that_cannot_be_read_lowers_the_budget_by_nothing() -> None:
    probe = _SetProbe(2.0)
    pool = _adaptive_pool(4, 3, probe)
    try:
        pool.tick()
        assert (pool.budget, pool.snapshot().other_load) == (1, 2.0)

        probe.load = None
        pool.tick()
        assert (pool.budget, pool.snapshot().other_load) == (1, None)  # a rise waits
        pool.tick()
        assert pool.budget == 3

        pool.playback_started()
        assert pool.budget == 2
    finally:
        pool.close()


def test_the_snapshot_follows_every_read_through_failures_and_recoveries() -> None:
    probe = _SetProbe(None)
    pool = _adaptive_pool(4, 3, probe)
    shown = []
    try:
        for reading in [None, 2.0, None, None, 0.0, None, 1.5]:
            probe.load = reading
            pool.tick()
            shown.append(pool.snapshot().other_load)
    finally:
        pool.close()
    assert shown == [None, 2.0, None, None, 0.0, None, 1.5]


@pytest.mark.parametrize("hard_maximum", [1, 12])
def test_a_lower_budget_applies_at_once_and_a_higher_one_after_two_ticks(hard_maximum: int) -> None:
    base = base_budget(None, hard_maximum) if hard_maximum > 1 else 1
    probe = _SetProbe(1.0)
    pool = _adaptive_pool(hard_maximum, base, probe)
    try:
        pool.tick()
        assert pool.budget == max(0, base - 1)  # lower: at once

        probe.load = 0.0
        if pool.budget < base:
            pool.tick()
            assert pool.budget == max(0, base - 1)  # one tick at the higher value
            pool.tick()
            assert pool.budget == base  # two consecutive ticks
    finally:
        pool.close()


def test_a_lower_computation_between_restarts_the_count_of_the_rise() -> None:
    probe = _SetProbe(3.0)
    pool = _adaptive_pool(12, 8, probe)
    try:
        pool.tick()
        assert pool.budget == 5

        probe.load = 0.0
        pool.tick()  # computes 8: the first tick at it
        assert pool.budget == 5

        probe.load = 3.0
        pool.tick()  # computes 5: the count restarts
        assert pool.budget == 5

        probe.load = 0.0
        pool.tick()  # the first tick at 8 again
        assert pool.budget == 5
        pool.tick()
        assert pool.budget == 8
    finally:
        pool.close()


def test_a_rise_applies_the_value_both_ticks_were_at_or_above() -> None:
    probe = _SetProbe(5.0)
    pool = _adaptive_pool(12, 8, probe)
    try:
        pool.tick()
        assert pool.budget == 3

        probe.load = 1.0  # computes 7
        pool.tick()
        probe.load = 0.0  # computes 8
        pool.tick()
        assert pool.budget == 7  # 8 was reached at one tick only
        pool.tick()
        assert pool.budget == 8
    finally:
        pool.close()


@pytest.mark.parametrize("hard_maximum", [1, 12])
def test_a_budget_after_playback_ends_comes_back_two_ticks_later(hard_maximum: int) -> None:
    base = 1 if hard_maximum == 1 else 3
    pool = _adaptive_pool(hard_maximum, base, _SetProbe(0.0))
    try:
        pool.playback_started()
        assert pool.budget == base - 1
        pool.playback_ended()
        assert pool.budget == base - 1  # not at once
        pool.tick()
        assert pool.budget == base - 1
        pool.tick()
        assert pool.budget == base
    finally:
        pool.close()


@pytest.mark.parametrize("hard_maximum", [1, 12])
def test_a_fixed_pool_keeps_its_base_whatever_the_playback_and_the_probe(hard_maximum: int) -> None:
    pool = WorkPool(
        hard_maximum=hard_maximum, base_budget=1, load_probe=_SetProbe(9.0), adaptive=False
    )
    try:
        pool.playback_started()
        pool.tick()
        pool.tick()
        assert pool.budget == 1
        pool.playback_ended()
        pool.tick()
        assert pool.budget == 1
    finally:
        pool.close()


def test_at_one_core_the_budget_is_one_or_zero_and_a_configured_eight_gives_one() -> None:
    base = base_budget(8, 1)
    assert base == 1
    probe = _SetProbe(0.4)
    pool = _adaptive_pool(1, base, probe)
    try:
        pool.tick()
        assert pool.budget == 1  # 0.4 rounds to 0

        probe.load = 0.5
        pool.tick()
        assert pool.budget == 0  # 0.5 rounds to 1

        probe.load = 0.0
        pool.tick()
        pool.tick()
        assert pool.budget == 1

        pool.playback_started()
        assert pool.budget == 0  # one transcode takes the only slot
        pool.playback_ended()
        pool.tick()
        pool.tick()
        assert pool.budget == 1
    finally:
        pool.close()


def test_a_started_server_builds_an_adaptive_pool_with_a_load_probe_for_its_encoder(
    open_app_client: OpenAppClient,
) -> None:
    with open_app_client() as client:
        pool = client.app.state.work_pool
        assert pool.snapshot().adaptive is True
        assert isinstance(pool._load_probe, LoadProbe)
        assert client.app.state.encoder_coordinator.pool is pool


def test_the_adaptive_setting_off_builds_a_fixed_pool(open_app_client: OpenAppClient) -> None:
    with open_app_client(env={"WORK_POOL_ADAPTIVE": "false"}) as client:
        assert client.app.state.work_pool.snapshot().adaptive is False


def _recording_transcode(pool: WorkPool, seen: list[tuple[int, int]]) -> TranscodeFn:
    """A transcode that notes what the pool says while it runs."""

    def transcode(src: Path, dst: Path, bitrate: int, options: ToolOptions | None = None) -> bool:
        seen.append((pool.playback, pool.budget))
        dst.parent.mkdir(parents=True, exist_ok=True)
        dst.write_bytes(b"ENCODED" * 10)
        return True

    return transcode


def test_a_stream_at_budget_zero_still_gets_its_audio(
    open_app_client: OpenAppClient, tmp_path: Path
) -> None:
    with open_app_client() as client:
        pool = client.app.state.work_pool
        track = _add_track_with_file(client, tmp_path)
        coordinator = _install_fake_coordinator(
            client, payload_for_quality=lambda bitrate: b"ENCODED" * 10
        )
        coordinator.pool = pool  # the server's coordinator holds this same pool
        seen = []
        coordinator.transcode_fn = _recording_transcode(pool, seen)
        pool.set_budget(0)
        assert pool.budget == 0

        with client.stream("GET", f"/tracks/{track.uuid_id}/stream?quality=128") as response:
            assert response.status_code == 200, response.text
            body = b"".join(response.iter_bytes())

        assert body == b"ENCODED" * 10
        assert seen == [(1, 0)]  # counted while it ran
        assert pool.playback == 0  # uncounted after


def test_a_stream_is_counted_as_playback_while_its_encode_runs(
    open_app_client: OpenAppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    with open_app_client() as client:
        pool = client.app.state.work_pool
        monkeypatch.setattr(pool, "_load_probe", _Probe())
        track = _add_track_with_file(client, tmp_path)
        coordinator = _install_fake_coordinator(
            client, payload_for_quality=lambda bitrate: b"ENCODED" * 10
        )
        coordinator.pool = pool
        seen = []
        coordinator.transcode_fn = _recording_transcode(pool, seen)
        before = pool.budget
        assert before >= 1

        with client.stream("GET", f"/tracks/{track.uuid_id}/stream?quality=128") as response:
            assert response.status_code == 200, response.text
            b"".join(response.iter_bytes())

        assert seen == [(1, before - 1)]
        assert pool.playback == 0


def _pool_and_coordinator(
    tmp_path: Path, seen: list[tuple[int, int]], hard_maximum: int
) -> tuple[WorkPool, EncoderCoordinator]:
    pool = _adaptive_pool(hard_maximum, hard_maximum, _SetProbe(0.0))
    coordinator = _make_coordinator(tmp_path, transcode_fn=_recording_transcode(pool, seen))
    coordinator.pool = pool
    coordinator.owner_lookup = lambda uuid_id: ADMIN_OWNER
    coordinator.stored_audio_lookup = lambda uuid_id: SourceAudio(None, 1000)
    return pool, coordinator


@pytest.mark.parametrize("hard_maximum", [1, 12])
def test_a_warm_up_is_not_counted_as_playback_while_it_runs(
    tmp_path: Path, hard_maximum: int
) -> None:
    seen = []
    pool, coordinator = _pool_and_coordinator(tmp_path, seen, hard_maximum)
    try:
        _, _, generation = coordinator._snapshot_default_state()
        with must(
            pool.acquire(WorkLevel.MAINTENANCE, source="warmup", should_stop=lambda: False)
        ) as slot:
            coordinator._warm_one(slot, "warm-uuid", "192", generation)
        assert seen == [(0, hard_maximum)]  # the budget was not held down
        assert pool.playback == 0
    finally:
        coordinator.drain()
        pool.close()


@pytest.mark.parametrize("hard_maximum", [1, 12])
def test_a_prefetch_is_counted_as_playback_while_it_runs(tmp_path: Path, hard_maximum: int) -> None:
    seen = []
    pool, coordinator = _pool_and_coordinator(tmp_path, seen, hard_maximum)
    try:
        coordinator._prefetch_one("prefetch-uuid", "320")
        assert seen == [(1, hard_maximum - 1)]
        assert pool.playback == 0
    finally:
        coordinator.drain()
        pool.close()


def _work_pool_lines(caplog: pytest.LogCaptureFixture) -> list[str]:
    return [r.getMessage() for r in caplog.records if r.getMessage().startswith("Work pool:")]


def _failing_load_average() -> NoReturn:
    raise OSError("no load average")


def test_a_server_with_a_working_probe_logs_that_it_adapts_to_playback_and_load(
    open_app_client: OpenAppClient, caplog: pytest.LogCaptureFixture
) -> None:
    with caplog.at_level(logging.INFO), open_app_client(env={"WORK_POOL_MAX_SLOTS": "1"}) as client:
        main = client.app.state
        assert main.work_pool.snapshot().base_budget == 1
        if not main.work_pool._load_probe.check():
            pytest.skip("this system has no load average")
    assert _work_pool_lines(caplog) == [
        "Work pool: 1 slots at most, 1 by default; adapts to playback and load"
    ]


def test_a_server_with_a_failing_probe_logs_that_it_adapts_to_playback_only(
    configure_app: ConfigureApp, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    from fastapi.testclient import TestClient

    main = configure_app(env={"WORK_POOL_MAX_SLOTS": "1"})
    monkeypatch.setattr(main, "LoadProbe", lambda: LoadProbe(loadavg=_failing_load_average))
    with caplog.at_level(logging.INFO), TestClient(main.app):
        pass
    assert _work_pool_lines(caplog) == [
        "Work pool: 1 slots at most, 1 by default; "
        "adapts to playback only (the load probe is not available)"
    ]


def test_a_failing_probe_at_start_logs_the_one_info_line_and_the_next_failing_read_the_warning(
    configure_app: ConfigureApp, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    from fastapi.testclient import TestClient

    main = configure_app(env={"WORK_POOL_MAX_SLOTS": "1"})
    probes: list[LoadProbe] = []

    def make_probe() -> LoadProbe:
        probes.append(LoadProbe(loadavg=_failing_load_average))
        return probes[0]

    monkeypatch.setattr(main, "LoadProbe", make_probe)
    text = "the load probe failed; the work pool follows playback only"
    with caplog.at_level(logging.INFO), TestClient(main.app):
        messages = [r.getMessage() for r in caplog.records]
        assert len(_work_pool_lines(caplog)) == 1
        assert text not in messages
        assert probes[0].other_load(0.0, 1) is None
        messages = [r.getMessage() for r in caplog.records]
        assert messages.count(text) == 1


def test_a_server_with_the_setting_off_logs_that_the_pool_is_fixed(
    open_app_client: OpenAppClient, caplog: pytest.LogCaptureFixture
) -> None:
    with (
        caplog.at_level(logging.INFO),
        open_app_client(env={"WORK_POOL_MAX_SLOTS": "1", "WORK_POOL_ADAPTIVE": "false"}),
    ):
        pass
    assert _work_pool_lines(caplog) == [
        "Work pool: 1 slots at most, 1 by default; fixed (WORK_POOL_ADAPTIVE=false)"
    ]
