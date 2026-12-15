import threading
import time
from collections.abc import Callable
from typing import NoReturn

import pytest

from app.services import work_pool, worker_thread
from app.services.work_pool import TICK_S, Slot, SourceLevel, WorkLevel, WorkPool
from app.services.worker_thread import PoolClock, PooledWorker, WorkerThread
from tests.manual_clock import ManualClock
from tests.rows import must


def _never() -> bool:
    return False


def _pool(budget: int = 1) -> WorkPool:
    return WorkPool(hard_maximum=4, base_budget=budget, stop_poll_s=0.01)


def _wait_until(predicate: Callable[[], bool], timeout_s: float = 5.0) -> None:
    deadline = time.monotonic() + timeout_s
    while not predicate():
        assert time.monotonic() < deadline, "condition not reached in time"
        threading.Event().wait(0.002)


def _waiting(pool: WorkPool) -> int:
    return sum(len(q) for queues in pool._queues.values() for q in queues.values())


class _Asker:
    """A thread that asks the pool for one slot and keeps what it got."""

    def __init__(
        self, pool: WorkPool, level: WorkLevel | Callable[[], WorkLevel | None], source: str
    ) -> None:
        self.slot: Slot | None = None
        self.answered = threading.Event()

        def run() -> None:
            self.slot = pool.acquire(level, source=source, should_stop=_never, timeout_s=5.0)
            self.answered.set()

        self._thread = threading.Thread(target=run, daemon=True)
        self._thread.start()

    def end(self) -> None:
        self.answered.wait(5.0)
        if self.slot is not None:
            self.slot.release()
        self._thread.join(5.0)


def test_tick_refreshes_every_registered_source_level_and_its_waiter_is_granted() -> None:
    pool = _pool(budget=1)
    holder = must(pool.acquire(WorkLevel.BULK, source="upload_import", should_stop=_never))
    answers = {"upload_check": WorkLevel.BULK, "warmup": WorkLevel.BULK}
    queried = []

    def query_of(source: str) -> Callable[[], WorkLevel]:
        def query() -> WorkLevel:
            queried.append(source)
            return answers[source]

        return query

    check = SourceLevel("upload_check", query_of("upload_check"), pool=pool, wake=lambda: None)
    other = SourceLevel("warmup", query_of("warmup"), pool=pool, wake=lambda: None)
    pool.register_source_level(check)
    pool.register_source_level(other)
    check.refresh()
    other.refresh()
    queried.clear()
    asker = _Asker(pool, check.current, "upload_check")
    try:
        _wait_until(lambda: _waiting(pool) == 1)
        answers["upload_check"] = WorkLevel.INTERACTIVE
        assert not asker.answered.is_set()
        pool.tick()
        assert sorted(queried) == ["upload_check", "warmup"]
        assert asker.answered.wait(5.0)
        assert asker.slot is not None
        assert asker.slot.level is WorkLevel.INTERACTIVE
    finally:
        asker.end()
        holder.release()
    assert pool.running == 0


def test_tick_evaluates_even_with_no_source_level_registered() -> None:
    pool = _pool(budget=1)
    holder = must(pool.acquire(WorkLevel.BULK, source="upload_import", should_stop=_never))
    level = {"value": WorkLevel.BULK}
    asker = _Asker(pool, lambda: level["value"], "upload_check")
    try:
        _wait_until(lambda: _waiting(pool) == 1)
        level["value"] = WorkLevel.INTERACTIVE
        assert not asker.answered.is_set()
        pool.tick()
        # Granted inside the tick's own evaluation, before any waiter polls again.
        assert pool.running == 2
        assert asker.answered.wait(5.0)
        assert must(asker.slot).level is WorkLevel.INTERACTIVE
    finally:
        asker.end()
        holder.release()


def test_tick_refreshes_a_source_level_without_holding_the_pool_lock() -> None:
    pool = _pool()
    lock_free = []

    def query() -> WorkLevel:
        got = pool._cond.acquire(blocking=False)
        if got:
            pool._cond.release()
        lock_free.append(got)
        return WorkLevel.BULK

    pool.register_source_level(SourceLevel("upload_check", query, pool=pool, wake=lambda: None))
    pool.tick()
    assert lock_free == [True]


class _CountingPool(WorkPool):
    def __init__(self) -> None:
        super().__init__(hard_maximum=1, base_budget=1)
        self.ticks = 0

    def tick(self) -> None:
        self.ticks += 1


def test_the_clock_is_a_worker_thread_with_the_tick_interval_by_default() -> None:
    assert TICK_S == 5
    clock = PoolClock(_CountingPool())
    assert isinstance(clock, WorkerThread)
    assert clock.run_step() == TICK_S


def test_a_clock_step_ticks_the_pool_once_and_returns_the_interval() -> None:
    pool = _CountingPool()
    clock = PoolClock(pool, interval_s=0.25)
    assert clock.run_step() == 0.25
    assert pool.ticks == 1
    assert clock.run_step() == 0.25
    assert pool.ticks == 2


def test_the_running_clock_ticks_each_interval_and_ends_on_request_stop() -> None:
    pool = _CountingPool()
    clock = PoolClock(pool, interval_s=0.01)
    clock.start()
    try:
        _wait_until(lambda: pool.ticks >= 3)
    finally:
        clock.request_stop()
    assert clock.join(5.0)
    assert clock.done.done()


class _TickedWorker(PooledWorker):
    thread_name = "ticked"

    def __init__(self, pool: WorkPool, lock_free: list[bool]) -> None:
        super().__init__(pool=pool, source="identity", instance=0)
        self._lock_free = lock_free
        self.woken = 0

    def wake(self) -> None:
        got = must(self.pool)._cond.acquire(blocking=False)
        if got:
            must(self.pool)._cond.release()
        self._lock_free.append(got)
        self.woken += 1


def test_tick_wakes_every_registered_worker_without_holding_the_pool_lock() -> None:
    pool = _pool()
    lock_free = []
    workers = [_TickedWorker(pool, lock_free) for _ in range(2)]

    pool.tick()

    assert [w.woken for w in workers] == [1, 1]
    assert lock_free == [True, True]


class _FailingTickWorker(_TickedWorker):
    thread_name = "failing"

    def on_tick(self) -> NoReturn:
        raise RuntimeError("the wake broke")


@pytest.mark.parametrize("hard_max", [1, 12])
def test_a_raising_on_tick_leaves_the_tick_going_and_its_grant_made(
    caplog: pytest.LogCaptureFixture, hard_max: int
) -> None:
    pool = WorkPool(hard_maximum=hard_max, base_budget=1, stop_poll_s=0.01)
    lock_free = []
    failing = _FailingTickWorker(pool, lock_free)
    second = _TickedWorker(pool, lock_free)
    holder = must(pool.acquire(WorkLevel.BULK, source="upload_import", should_stop=_never))
    level = {"value": WorkLevel.BULK}
    asker = _Asker(pool, lambda: level["value"], "upload_check")
    try:
        _wait_until(lambda: _waiting(pool) == 1)
        level["value"] = WorkLevel.INTERACTIVE
        assert not asker.answered.is_set()
        with caplog.at_level("ERROR", logger=work_pool.__name__):
            pool.tick()
        assert second.woken == 1
        # Granted by that tick's own evaluation.
        assert pool.running == 2
        assert asker.answered.wait(5.0)
        assert must(asker.slot).level is WorkLevel.INTERACTIVE
    finally:
        asker.end()
        holder.release()
    assert [r.getMessage() for r in caplog.records if r.levelname == "ERROR"] == [
        f"work pool: on_tick of {failing.thread_name} failed (RuntimeError); the clock goes on"
    ]


def test_the_clock_class_lives_in_worker_thread_and_no_trace_stays_in_work_pool() -> None:
    for name in ("PoolClock", "_pool_clock_class", "_pool_clock_lock"):
        assert not hasattr(work_pool, name)
    assert issubclass(worker_thread.PoolClock, WorkerThread)
    assert worker_thread.PoolClock.__module__ == worker_thread.__name__


class _RaisingOncePool(_CountingPool):
    def tick(self) -> None:
        super().tick()
        if self.ticks == 1:
            raise RuntimeError("the tick broke")


def test_a_tick_that_raises_does_not_end_the_clock(caplog: pytest.LogCaptureFixture) -> None:
    pool = _RaisingOncePool()
    clock = PoolClock(pool, interval_s=0.25)
    with caplog.at_level("ERROR", logger=work_pool.__name__):
        assert clock.run_step() == 0.25
        assert clock.run_step() == 0.25
    assert pool.ticks == 2
    assert [r.getMessage() for r in caplog.records if r.levelname == "ERROR"] == [
        "work pool: tick failed (RuntimeError); the clock goes on"
    ]


class _SteppingCondition(threading.Condition):
    """Instead of waiting, keeps each wait's timeout and moves the pool's clock on by it."""

    def __init__(self, clock: ManualClock) -> None:
        super().__init__(threading.Lock())
        self._clock = clock
        self.timeouts = []

    def wait(self, timeout: float | None = None) -> bool:
        self.timeouts.append(timeout)
        self._clock.advance(must(timeout))
        return False


def test_a_wait_with_a_deadline_shorter_than_the_poll_returns_at_the_deadline() -> None:
    clock = ManualClock(now=0.0)
    # A budget of 0: the request waits until its deadline.
    pool = WorkPool(hard_maximum=4, base_budget=0, clock=clock, stop_poll_s=1.0)
    pool._cond = _SteppingCondition(clock)
    slot = pool.acquire(WorkLevel.BULK, source="upload_check", should_stop=_never, timeout_s=0.25)
    assert slot is None
    assert pool._cond.timeouts == [0.25]
    assert clock.now == 0.25


class _AlwaysRaisingPool(_CountingPool):
    def tick(self) -> NoReturn:
        super().tick()
        raise RuntimeError("the tick broke")


def test_a_repeating_tick_failure_is_logged_once_an_hour(caplog: pytest.LogCaptureFixture) -> None:
    pool = _AlwaysRaisingPool()
    stepping = ManualClock(now=0.0)
    clock = PoolClock(pool, interval_s=TICK_S, clock=stepping)

    def errors() -> list[str]:
        return [r.getMessage() for r in caplog.records if r.levelname == "ERROR"]

    with caplog.at_level("ERROR", logger=work_pool.__name__):
        for _ in range(5):
            assert clock.run_step() == TICK_S
            stepping.advance(TICK_S)
        assert pool.ticks == 5
        assert errors() == ["work pool: tick failed (RuntimeError); the clock goes on"]

        stepping.advance(3600)
        clock.run_step()
    assert pool.ticks == 6
    assert errors() == ["work pool: tick failed (RuntimeError); the clock goes on"] * 2
