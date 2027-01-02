import logging
import sqlite3
import threading
import time
from collections.abc import Callable, Hashable, Iterable
from pathlib import Path
from typing import NoReturn, NotRequired, TypedDict, Unpack

import pytest

from app.services.waiting_work import LOOK_INTERVAL_S, RoomNeeded, WaitingWork
from app.services.work_pool import (
    BUSY_RETRY_S,
    Slot,
    SourceLevel,
    TickedWorker,
    WorkLevel,
    WorkPool,
)
from app.services.worker_thread import (
    GIVE_BACK_TRIES,
    PollingWorkerThread,
    PooledPollingWorker,
    PooledWorker,
)
from tests.conftest import ConfigureApp
from tests.rows import must
from tests.sqlite_helpers import sqlite_error

WAIT_S = 5.0

type _Claim = str | tuple[str, str]


class _PooledArgs(TypedDict):
    pool: WorkPool | None
    source: str
    instance: int


class _AcquireArgs(TypedDict):
    source: str
    should_stop: Callable[[], bool]
    slots: NotRequired[int]
    timeout_s: NotRequired[float | None]


class _FakeKillRegistry:
    """Records kills; a running tool ends once its own job id is killed."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self.kills: list[Hashable] = []
        self._ended: dict[Hashable, threading.Event] = {}

    def ended(self, job_id: Hashable) -> threading.Event:
        with self._lock:
            return self._ended.setdefault(job_id, threading.Event())

    def kill(self, job_id: Hashable, /) -> None:
        with self._lock:
            self.kills.append(job_id)
        self.ended(job_id).set()


class _ToolWorker(PooledWorker, PollingWorkerThread):
    """Runs one tool per step under the base's job id, until it is killed."""

    thread_name = "fake-tool-worker"
    job_kind = "fake-tool"

    def __init__(self, *, registry: _FakeKillRegistry, **kw: Unpack[_PooledArgs]) -> None:
        super().__init__(idle_poll_s=0.01, kill_registry=registry, **kw)
        self._registry = registry
        self.job_ids: list[tuple[str, int, int]] = []
        self.in_tool = threading.Event()

    def _tool(self, *, job_id: Hashable) -> str:
        self.in_tool.set()
        self._registry.ended(job_id).wait(WAIT_S)
        return "done"

    def process_one(self) -> str:
        job_id = self.job_id(len(self.job_ids) + 1)
        self.job_ids.append(job_id)
        return self._process_step(self._tool, job_id=job_id)


class _WaitingWorker(PooledWorker, PollingWorkerThread):
    thread_name = "fake-waiting-worker"
    job_kind = "fake-waiting"

    def __init__(self, **kw: Unpack[_PooledArgs]) -> None:
        super().__init__(idle_poll_s=WAIT_S, **kw)
        self.steps = 0
        self.second_step = threading.Event()

    def process_one(self) -> str:
        self.steps += 1
        if self.steps >= 2:
            self.second_step.set()
        return "idle"


def _pool(hard_maximum: int = 2) -> WorkPool:
    return WorkPool(hard_maximum=hard_maximum, base_budget=hard_maximum)


def test_instances_sharing_a_kill_registry_never_share_a_job_id() -> None:
    registry = _FakeKillRegistry()
    first = _ToolWorker(registry=registry, pool=None, source="upload_check", instance=0)
    second = _ToolWorker(registry=registry, pool=None, source="upload_check", instance=1)
    ids_first = {first.job_id(n) for n in range(1, 50)}
    ids_second = {second.job_id(n) for n in range(1, 50)}
    assert ids_first.isdisjoint(ids_second)
    assert first.job_id(3) == ("fake-tool", 0, 3)
    assert second.job_id(3) == ("fake-tool", 1, 3)


def test_the_thread_name_carries_the_instance_number() -> None:
    first = _WaitingWorker(pool=None, source="upload_check", instance=0)
    second = _WaitingWorker(pool=None, source="upload_check", instance=1)
    assert first.thread_name != second.thread_name
    assert first.thread_name.startswith("fake-waiting-worker")
    assert second.thread_name.endswith("1")


def test_a_stop_kills_only_the_tool_of_its_own_instance() -> None:
    registry = _FakeKillRegistry()
    first = _ToolWorker(registry=registry, pool=None, source="upload_check", instance=0)
    second = _ToolWorker(registry=registry, pool=None, source="upload_check", instance=1)
    first.start()
    second.start()
    try:
        assert first.in_tool.wait(WAIT_S)
        assert second.in_tool.wait(WAIT_S)
        first.request_stop()
        assert first.join(WAIT_S)
        assert registry.kills == [first.job_ids[0]]
        assert second.is_alive()
    finally:
        assert second.stop(WAIT_S)
        first.stop(WAIT_S)
    assert second.job_ids[0] in registry.kills
    assert first.job_ids[0] != second.job_ids[0]


def test_on_tick_ends_the_wait_of_a_worker() -> None:
    worker = _WaitingWorker(pool=None, source="identity", instance=0)
    worker.start()
    try:
        # The first step is idle, so the worker waits its whole poll unless woken.
        worker.on_tick()
        assert worker.second_step.wait(WAIT_S / 2)
    finally:
        assert worker.stop(WAIT_S)


def test_a_worker_built_with_a_pool_registers_once() -> None:
    pool = _pool()
    calls: list[TickedWorker] = []
    real_register = pool.register_worker

    def counting_register(worker: TickedWorker) -> None:
        calls.append(worker)
        real_register(worker)

    pool.register_worker = counting_register
    worker = _WaitingWorker(pool=pool, source="identity", instance=0)
    assert calls == [worker]
    assert pool._workers == [worker]
    assert worker.pool is pool
    assert worker.source == "identity"
    assert worker.instance == 0
    assert worker.slot is None


def test_a_worker_built_without_a_pool_registers_nowhere() -> None:
    pool = _pool()
    worker = _WaitingWorker(pool=None, source="identity", instance=0)
    assert worker.pool is None
    assert pool._workers == []


def test_register_worker_keeps_every_worker_in_order() -> None:
    pool = _pool()
    first = _WaitingWorker(pool=pool, source="identity", instance=0)
    second = _WaitingWorker(pool=pool, source="identity", instance=1)
    assert pool._workers == [first, second]


def _until(condition: Callable[[], object], timeout: float = WAIT_S) -> object:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if condition():
            return True
        time.sleep(0.005)
    return condition()


class _Items:
    """Claimable items by level; ``take(None)`` takes the best level."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._items: dict[WorkLevel, list[_Claim]] = {level: [] for level in WorkLevel}

    def add(self, level: WorkLevel, item: _Claim) -> None:
        with self._lock:
            self._items[level].append(item)

    def best(self) -> WorkLevel | None:
        with self._lock:
            return next((level for level in WorkLevel if self._items[level]), None)

    def take(self, level: WorkLevel | None) -> _Claim | None:
        with self._lock:
            for at in WorkLevel if level is None else (level,):
                if self._items[at]:
                    return self._items[at].pop(0)
            return None


class _ShapeArgs(TypedDict):
    pool: WorkPool | None
    level: WorkLevel | SourceLevel
    instance: NotRequired[int]
    run: NotRequired[Callable[[_Claim, Slot | None], object]]


class _CheckerShape(PooledPollingWorker):
    """A fake of the upload checker's shape: claim, run, give back, fail."""

    thread_name = "fake-checker"
    job_kind = "fake-checker"

    def __init__(
        self,
        items: _Items,
        *,
        pool: WorkPool | None,
        level: WorkLevel | SourceLevel,
        instance: int = 0,
        source: str = "upload_check",
        run: Callable[[_Claim, Slot | None], object] | None = None,
    ) -> None:
        super().__init__(
            pool=pool, source=source, instance=instance, level=level, idle_poll_s=WAIT_S
        )
        self.items = items
        self._run = run
        self.claims: list[tuple[WorkLevel | None, Slot | None]] = []  # (level asked, slot held)
        self.runs: list[tuple[_Claim, Slot | None]] = []  # (claim, slot)
        self.failed: list[tuple[_Claim, BaseException]] = []
        self.given_back: list[_Claim] = []
        self.idle_waits: list[float | None] = []
        self.waiting = threading.Event()

    def claim(self, level: WorkLevel | None) -> _Claim | None:
        self.claims.append((level, self.slot))
        return self.items.take(level)

    def run(self, claim: _Claim, slot: Slot | None) -> object:
        self.runs.append((claim, slot))
        if self._run is not None:
            return self._run(claim, slot)
        return "done"

    def give_back(self, claim: _Claim) -> None:
        self.given_back.append(claim)

    def fail(self, claim: _Claim, error: BaseException) -> None:
        self.failed.append((claim, error))

    def _wait(self, timeout: float | None) -> None:
        self.idle_waits.append(timeout)
        self.waiting.set()
        super()._wait(timeout)


def _source_level(
    items: _Items,
    pool: WorkPool,
    workers: list[_CheckerShape],
    query: Callable[[], WorkLevel | None] | None = None,
) -> SourceLevel:
    return SourceLevel(
        "upload_check", query or items.best, pool=pool, wake=lambda: [w.wake() for w in workers]
    )


@pytest.mark.parametrize("hard_maximum", [1, 12])
def test_the_slot_is_taken_before_the_claim(hard_maximum: int) -> None:
    pool = _pool(hard_maximum)
    items = _Items()
    items.add(WorkLevel.BULK, "a")
    workers = []
    level = _source_level(items, pool, workers)
    worker = _CheckerShape(items, pool=pool, level=level)
    workers.append(worker)
    level.refresh()
    worker.start()
    try:
        assert _until(lambda: worker.runs)
        asked, held = worker.claims[0]
        assert held is not None
        assert asked is held.level is WorkLevel.BULK
        assert worker.runs[0][1] is held
    finally:
        assert worker.stop(WAIT_S)


@pytest.mark.parametrize("hard_maximum", [1, 12])
def test_an_empty_interactive_claim_releases_refreshes_and_asks_again(hard_maximum: int) -> None:
    pool = _pool(hard_maximum)
    items = _Items()
    items.add(WorkLevel.BULK, "bulk item")
    answers = [WorkLevel.INTERACTIVE]  # the first answer is out of date

    def query() -> WorkLevel | None:
        return answers.pop(0) if answers else items.best()

    workers = []
    level = _source_level(items, pool, workers, query=query)
    worker = _CheckerShape(items, pool=pool, level=level)
    workers.append(worker)
    level.refresh()
    worker.start()
    try:
        assert _until(lambda: worker.runs)
        (first_asked, first_slot), (second_asked, second_slot) = worker.claims[:2]
        assert first_asked is must(first_slot).level is WorkLevel.INTERACTIVE
        assert must(first_slot).released
        assert second_asked is must(second_slot).level is WorkLevel.BULK
        assert second_slot is not first_slot
        # The interactive slot never claimed a bulk item.
        assert all(asked is must(slot).level for asked, slot in worker.claims)
        assert worker.runs == [("bulk item", second_slot)]
    finally:
        assert worker.stop(WAIT_S)


@pytest.mark.parametrize("hard_maximum", [1, 12])
def test_a_raising_run_frees_the_slot_and_fails_the_claim(hard_maximum: int) -> None:
    pool = _pool(hard_maximum)
    items = _Items()
    items.add(WorkLevel.BULK, "a")
    error = RuntimeError("the step broke")

    def run(claim: _Claim, slot: Slot | None) -> NoReturn:
        raise error

    worker = _CheckerShape(items, pool=pool, level=WorkLevel.BULK, run=run)
    worker.run_step()
    _claimed, slot = worker.runs[0]
    assert worker.failed == [("a", error)]
    assert must(slot).released
    assert pool.running == 0
    assert pool._finished["upload_check"] == 1
    assert worker.slot is None


class _StopOnGrant(WorkPool):
    """A pool whose grant is followed at once by a stop of the worker."""

    def __init__(self, pool: WorkPool) -> None:
        self.pool = pool
        self.worker: _CheckerShape | None = None
        self.slots: list[Slot | None] = []

    def register_worker(self, worker: TickedWorker) -> None:
        self.pool.register_worker(worker)

    def acquire(
        self, level: WorkLevel | Callable[[], WorkLevel | None], **kw: Unpack[_AcquireArgs]
    ) -> Slot | None:
        slot = self.pool.acquire(level, **kw)
        self.slots.append(slot)
        must(self.worker).request_stop()
        return slot


@pytest.mark.parametrize("hard_maximum", [1, 12])
def test_a_stop_between_grant_and_claim_claims_nothing_and_releases(hard_maximum: int) -> None:
    pool = _pool(hard_maximum)
    stopping = _StopOnGrant(pool)
    items = _Items()
    items.add(WorkLevel.BULK, "a")
    worker = _CheckerShape(items, pool=stopping, level=WorkLevel.BULK)
    stopping.worker = worker
    worker.run_step()
    assert stopping.slots[0] is not None
    assert stopping.slots[0].released
    assert worker.claims == []
    assert pool.running == 0
    assert pool._finished["upload_check"] == 0


@pytest.mark.parametrize("hard_maximum", [1, 12])
def test_after_a_stop_nothing_is_claimed(hard_maximum: int) -> None:
    pool = _pool(hard_maximum)
    items = _Items()
    items.add(WorkLevel.BULK, "a")
    worker = _CheckerShape(items, pool=pool, level=WorkLevel.BULK)
    worker.request_stop()
    worker.run_step()
    assert worker.claims == []
    assert pool.running == 0
    worker.start()
    assert worker.join(WAIT_S)
    assert worker.claims == []
    assert items.take(None) == "a"


@pytest.mark.parametrize("hard_maximum", [1, 12])
def test_a_withdrawal_waits_with_no_poll_until_a_refresh_wakes_it(hard_maximum: int) -> None:
    pool = _pool(hard_maximum)
    items = _Items()
    workers = []
    level = _source_level(items, pool, workers)
    level.refresh()  # no work: the level answers None
    worker = _CheckerShape(items, pool=pool, level=level)
    workers.append(worker)
    worker.start()
    try:
        assert worker.waiting.wait(WAIT_S)
        assert worker.idle_waits == [None]
        assert worker.claims == []
        assert pool.running == 0
        items.add(WorkLevel.INTERACTIVE, "a")
        level.refresh()
        assert _until(lambda: worker.runs)
        assert worker.claims[0][0] is WorkLevel.INTERACTIVE
    finally:
        assert worker.stop(WAIT_S)


@pytest.mark.parametrize("hard_maximum", [1, 12])
def test_only_a_job_that_ended_counts_as_finished(hard_maximum: int) -> None:
    pool = _pool(hard_maximum)
    items = _Items()
    worker = _CheckerShape(items, pool=pool, level=WorkLevel.BULK)
    worker.start()
    try:
        assert worker.waiting.wait(WAIT_S)
        assert worker.claims and must(worker.claims[0][1]).released
        assert worker.idle_waits == [None]
        assert pool._finished["upload_check"] == 0
        items.add(WorkLevel.BULK, "a")
        worker.on_tick()
        assert _until(lambda: pool._finished["upload_check"] == 1)
        assert worker.runs[0][0] == "a"
    finally:
        assert worker.stop(WAIT_S)


class _ImporterShape(_CheckerShape):
    """A fake of the importer's shape: with unrecorded work and nothing
    claimable, its claim is the retry of that work."""

    thread_name = "fake-importer"
    job_kind = "fake-importer"

    def __init__(self, items: _Items, **kw: Unpack[_ShapeArgs]) -> None:
        super().__init__(items, source="upload_import", **kw)
        self.unrecorded: list[str] = []

    def claim(self, level: WorkLevel | None) -> _Claim | None:
        claimed = super().claim(level)
        if claimed is None and level in (None, WorkLevel.BULK) and self.unrecorded:
            return ("retry", self.unrecorded.pop(0))
        return claimed


@pytest.mark.parametrize("hard_maximum", [1, 12])
def test_the_importer_shape_retries_unrecorded_work_in_one_bulk_slot(hard_maximum: int) -> None:
    pool = _pool(hard_maximum)
    items = _Items()
    workers = []

    def query() -> WorkLevel | None:
        if any(w.unrecorded for w in workers):
            return items.best() or WorkLevel.BULK
        return items.best()

    level = SourceLevel("upload_import", query, pool=pool, wake=lambda: [w.wake() for w in workers])
    worker = _ImporterShape(items, pool=pool, level=level)
    workers.append(worker)
    level.refresh()
    worker.start()
    try:
        assert worker.waiting.wait(WAIT_S)
        assert worker.claims == []  # no work and nothing unrecorded: no slot
        worker.unrecorded.append("operation")
        level.refresh()
        assert _until(lambda: worker.runs)
        claimed, slot = worker.runs[0]
        assert claimed == ("retry", "operation")
        assert must(slot).level is WorkLevel.BULK and must(slot).count == 1
        assert _until(lambda: pool._finished["upload_import"] == 1)
    finally:
        assert worker.stop(WAIT_S)


def test_at_a_hard_maximum_of_one_an_interactive_claim_runs_beside_a_long_bulk_step() -> None:
    pool = WorkPool(hard_maximum=1, base_budget=1)
    items = _Items()
    items.add(WorkLevel.BULK, "long bulk")
    in_bulk = threading.Event()
    bulk_may_end = threading.Event()

    def run(claim: _Claim, slot: Slot | None) -> str:
        if claim == "long bulk":
            in_bulk.set()
            bulk_may_end.wait(WAIT_S)
        return "done"

    workers = []
    level = _source_level(items, pool, workers)
    first = _CheckerShape(items, pool=pool, level=level, instance=0, run=run)
    second = _CheckerShape(items, pool=pool, level=level, instance=1, run=run)
    workers.extend([first, second])
    level.refresh()
    first.start()
    try:
        assert in_bulk.wait(WAIT_S)
        second.start()
        items.add(WorkLevel.INTERACTIVE, "interactive")
        level.refresh()
        assert _until(lambda: second.runs)
        claimed, slot = second.runs[0]
        assert claimed == "interactive"
        assert must(slot).level is WorkLevel.INTERACTIVE
        assert not bulk_may_end.is_set() and first.runs[0][0] == "long bulk"
        assert not must(first.runs[0][1]).released
    finally:
        bulk_may_end.set()
        first.request_stop()
        second.request_stop()
        assert first.join(WAIT_S)
        assert second.join(WAIT_S)


def _busy() -> sqlite3.OperationalError:
    return sqlite_error("database is locked")


class _BusyShape(_CheckerShape):
    """The checker's shape with hooks that can meet a busy database. Its wait
    only records the timeout (and runs ``on_wait``), so no test waits for real."""

    def __init__(
        self,
        items: _Items,
        *,
        claim_errors: Iterable[BaseException] = (),
        give_back_errors: Iterable[BaseException] = (),
        fail_errors: Iterable[BaseException] = (),
        on_wait: Callable[["_BusyShape"], None] | None = None,
        **kw: Unpack[_ShapeArgs],
    ) -> None:
        super().__init__(items, **kw)
        self._claim_errors = list(claim_errors)
        self._give_back_errors = list(give_back_errors)
        self._fail_errors = list(fail_errors)
        self._on_wait = on_wait
        self.give_back_tries = 0

    def claim(self, level: WorkLevel | None) -> _Claim | None:
        if self._claim_errors:
            self.claims.append((level, self.slot))
            raise self._claim_errors.pop(0)
        return super().claim(level)

    def give_back(self, claim: _Claim) -> None:
        self.give_back_tries += 1
        if self._give_back_errors:
            raise self._give_back_errors.pop(0)
        super().give_back(claim)

    def fail(self, claim: _Claim, error: BaseException) -> None:
        if self._fail_errors:
            raise self._fail_errors.pop(0)
        super().fail(claim, error)

    def _wait(self, timeout: float | None) -> None:
        self.idle_waits.append(timeout)
        if self._on_wait is not None:
            self._on_wait(self)


def _raise_busy(claim: _Claim, slot: Slot | None) -> NoReturn:
    raise _busy()


@pytest.mark.parametrize("hard_maximum", [1, 12])
def test_a_busy_run_gives_the_claim_back_instead_of_failing_it(hard_maximum: int) -> None:
    pool = _pool(hard_maximum)
    items = _Items()
    items.add(WorkLevel.BULK, "a")
    worker = _BusyShape(items, pool=pool, level=WorkLevel.BULK, run=_raise_busy)
    worker.run_step()
    assert worker.failed == []
    assert worker.given_back == ["a"]
    assert worker.idle_waits == [BUSY_RETRY_S]
    _claimed, slot = worker.runs[0]
    assert must(slot).released
    assert pool.running == 0
    assert pool._finished["upload_check"] == 0  # a give-back is not a job that ended
    assert worker.slot is None


@pytest.mark.parametrize("hard_maximum", [1, 12])
def test_a_busy_claim_gives_nothing_back_and_waits_before_asking_again(hard_maximum: int) -> None:
    pool = _pool(hard_maximum)
    items = _Items()
    items.add(WorkLevel.BULK, "a")
    worker = _BusyShape(items, pool=pool, level=WorkLevel.BULK, claim_errors=[_busy()])
    worker.run_step()
    assert worker.failed == []
    assert worker.given_back == []
    assert worker.give_back_tries == 0
    assert worker.runs == []
    assert worker.idle_waits == [BUSY_RETRY_S]
    assert must(worker.claims[0][1]).released
    assert pool.running == 0
    worker.run_step()
    assert worker.runs[0][0] == "a"


@pytest.mark.parametrize("hard_maximum", [1, 12])
def test_a_busy_give_back_is_tried_again_until_it_lands(hard_maximum: int) -> None:
    pool = _pool(hard_maximum)
    items = _Items()
    items.add(WorkLevel.BULK, "a")
    worker = _BusyShape(
        items, pool=pool, level=WorkLevel.BULK, run=_raise_busy, give_back_errors=[_busy(), _busy()]
    )
    worker.run_step()
    assert worker.give_back_tries == 3
    assert worker.given_back == ["a"]
    assert worker.failed == []
    assert worker.idle_waits == [BUSY_RETRY_S, BUSY_RETRY_S, BUSY_RETRY_S]
    assert pool.running == 0


@pytest.mark.parametrize("hard_maximum", [1, 12])
def test_a_level_that_stays_while_the_claim_finds_nothing_waits_once_per_step(
    hard_maximum: int,
) -> None:
    pool = _pool(hard_maximum)
    items = _Items()  # nothing claimable, yet the query keeps answering a level
    workers = []
    level = _source_level(items, pool, workers, query=lambda: WorkLevel.BULK)
    worker = _BusyShape(items, pool=pool, level=level)
    workers.append(worker)
    level.refresh()
    for _ in range(3):
        worker.run_step()
    assert worker.idle_waits == [WAIT_S, WAIT_S, WAIT_S]
    assert len(worker.claims) == 3
    assert pool.running == 0


@pytest.mark.parametrize("hard_maximum", [1, 12])
def test_a_level_that_goes_away_after_an_empty_claim_adds_no_idle_wait(hard_maximum: int) -> None:
    pool = _pool(hard_maximum)
    items = _Items()
    answers = [WorkLevel.BULK]  # then None: the refresh after the empty claim withdraws

    def query() -> WorkLevel | None:
        return answers.pop(0) if answers else None

    workers = []
    level = _source_level(items, pool, workers, query=query)
    worker = _BusyShape(items, pool=pool, level=level)
    workers.append(worker)
    level.refresh()
    worker.run_step()
    assert len(worker.claims) == 1
    assert level.current() is None
    assert worker.idle_waits == []
    assert pool.running == 0


@pytest.mark.parametrize("hard_maximum", [1, 12])
def test_a_workers_own_refresh_does_not_end_its_idle_wait(hard_maximum: int) -> None:
    pool = _pool(hard_maximum)
    items = _Items()  # nothing claimable, yet the level stays bulk
    workers = []
    level = _source_level(items, pool, workers, query=lambda: WorkLevel.BULK)
    level.refresh()
    worker = _CheckerShape(items, pool=pool, level=level)
    workers.append(worker)  # from now on the source's refresh wakes it, as the app's sources do
    wake_set_at_wait = []

    def wait(
        timeout: float | None,
    ) -> None:  # what the real wait would see at its start; then taken out, as it does
        wake_set_at_wait.append(worker._wake.is_set())
        worker._wake.clear()

    worker._wait = wait
    for _ in range(2):
        worker.run_step()
    assert wake_set_at_wait == [False, False]
    assert len(worker.claims) == 2
    assert pool.running == 0
    level.refresh()  # a refresh from anywhere else still wakes it
    assert worker._wake.is_set()


@pytest.mark.parametrize("hard_maximum", [1, 12])
def test_an_empty_claim_at_a_level_that_stays_does_not_wake_the_other_workers(
    hard_maximum: int,
) -> None:
    pool = _pool(hard_maximum)
    items = _Items()  # nothing claimable, yet the level stays bulk
    answer = [WorkLevel.BULK]
    workers = []
    level = _source_level(items, pool, workers, query=lambda: answer[0])
    level.refresh()
    first = _CheckerShape(items, pool=pool, level=level)
    second = _CheckerShape(items, pool=pool, level=level, instance=1)
    workers.extend([first, second])  # from now on the source's refresh wakes both
    first._wait = lambda timeout: first._wake.clear()  # taken out at once, as the real wait does

    first.run_step()

    assert len(first.claims) == 1
    assert not second._wake.is_set()
    answer[0] = WorkLevel.INTERACTIVE  # the next own refresh finds another level

    first.run_step()

    assert len(first.claims) == 2
    assert second._wake.is_set()
    assert pool.running == 0


@pytest.mark.parametrize("hard_maximum", [1, 12])
def test_a_busy_wait_holds_no_slot(hard_maximum: int) -> None:
    pool = WorkPool(hard_maximum=hard_maximum, base_budget=hard_maximum)
    items = _Items()
    items.add(WorkLevel.BULK, "a")
    in_first_wait = threading.Event()
    may_go_on = threading.Event()
    at_waits = []  # (timeout, give_back tries, slots running, run's slot released)

    def on_wait(worker: _BusyShape) -> None:
        at_waits.append(
            (
                worker.idle_waits[-1],
                worker.give_back_tries,
                pool.running,
                must(worker.runs[0][1]).released,
            )
        )
        if len(at_waits) == 1:
            in_first_wait.set()
            may_go_on.wait(WAIT_S)
        if worker.idle_waits[-1] is None:
            worker.request_stop()

    worker = _BusyShape(
        items,
        pool=pool,
        level=WorkLevel.BULK,
        run=_raise_busy,
        give_back_errors=[_busy(), _busy()],
        on_wait=on_wait,
    )
    worker.start()
    try:
        assert in_first_wait.wait(WAIT_S)
        assert pool.running == 0
        if hard_maximum == 1:
            interactive = pool.acquire(
                WorkLevel.INTERACTIVE,
                source="upload_check",
                should_stop=lambda: False,
                timeout_s=0.0,
            )
            assert interactive is not None
            interactive.release()
    finally:
        may_go_on.set()
        assert worker.join(WAIT_S)
    # Released, then the give-back and its retries, then the wait before the next step.
    assert at_waits == [
        (BUSY_RETRY_S, 1, 0, True),
        (BUSY_RETRY_S, 2, 0, True),
        (BUSY_RETRY_S, 3, 0, True),
        (None, 3, 0, True),
    ]
    assert worker.given_back == ["a"]
    assert worker.failed == []
    assert pool._finished["upload_check"] == 0


@pytest.mark.parametrize("hard_maximum", [1, 12])
def test_a_stop_during_the_give_back_retries_ends_the_loop(hard_maximum: int) -> None:
    pool = _pool(hard_maximum)
    items = _Items()
    items.add(WorkLevel.BULK, "a")
    worker = _BusyShape(
        items,
        pool=pool,
        level=WorkLevel.BULK,
        run=_raise_busy,
        give_back_errors=[_busy() for _ in range(100)],
        on_wait=lambda w: w.request_stop(),
    )
    worker.start()
    assert worker.join(WAIT_S)
    assert worker.give_back_tries == 1
    assert worker.idle_waits == [BUSY_RETRY_S]
    assert worker.given_back == []
    assert worker.failed == []
    assert pool.running == 0
    assert pool._finished["upload_check"] == 0


@pytest.mark.parametrize("hard_maximum", [1, 12])
def test_an_operational_error_that_is_not_busy_fails_the_claim(hard_maximum: int) -> None:
    pool = _pool(hard_maximum)
    items = _Items()
    items.add(WorkLevel.BULK, "a")
    error = sqlite3.OperationalError("no such table: upload_items")

    def run(claim: _Claim, slot: Slot | None) -> NoReturn:
        raise error

    worker = _BusyShape(items, pool=pool, level=WorkLevel.BULK, run=run)
    worker.run_step()
    assert worker.failed == [("a", error)]
    assert worker.given_back == []
    assert BUSY_RETRY_S not in worker.idle_waits
    assert pool._finished["upload_check"] == 1


def _disk_error() -> sqlite3.OperationalError:
    return sqlite3.OperationalError("disk I/O error")


CLAIM_FAILED_LINE = (
    "fake-checker-0: claim failed (OperationalError); the worker goes on"
    " (repeats are logged once an hour)"
)


@pytest.mark.parametrize("hard_maximum", [1, 12])
def test_a_claim_error_is_logged_and_the_worker_goes_on(
    hard_maximum: int, caplog: pytest.LogCaptureFixture
) -> None:
    pool = WorkPool(hard_maximum=hard_maximum, base_budget=hard_maximum)
    items = _Items()
    items.add(WorkLevel.BULK, "a")
    alive_at_wait = []

    def on_wait(worker: _BusyShape) -> None:
        alive_at_wait.append(worker.is_alive())
        if worker.runs:
            worker.request_stop()

    worker = _BusyShape(
        items,
        pool=pool,
        level=WorkLevel.BULK,
        claim_errors=[_disk_error(), _disk_error()],
        on_wait=on_wait,
    )
    with caplog.at_level(logging.WARNING, logger="app.services.worker_thread"):
        assert worker.process_one(level=WorkLevel.BULK) == "error"
        worker.start()
        assert worker.join(WAIT_S)
    assert worker.failed == [] and worker.given_back == []
    # The loop's claim failed too: it waited its idle wait and claimed again.
    assert worker.idle_waits[0] == WAIT_S
    assert alive_at_wait[0] is True
    claimed, slot = worker.runs[0]
    assert claimed == "a" and must(slot).released
    assert pool.running == 0
    lines = [r.getMessage() for r in caplog.records]
    assert lines.count(CLAIM_FAILED_LINE) == 1
    assert not any("stopped unexpectedly" in line for line in lines)


@pytest.mark.parametrize("hard_maximum", [1, 12])
def test_a_claim_error_that_repeats_every_step_is_logged_once(
    hard_maximum: int, caplog: pytest.LogCaptureFixture
) -> None:
    pool = WorkPool(hard_maximum=hard_maximum, base_budget=hard_maximum)
    steps = 50

    def on_wait(worker: _BusyShape) -> None:
        if len(worker.idle_waits) >= steps:
            worker.request_stop()

    worker = _BusyShape(
        _Items(),
        pool=pool,
        level=WorkLevel.BULK,
        claim_errors=[_disk_error() for _ in range(steps)],
        on_wait=on_wait,
    )
    with caplog.at_level(logging.WARNING, logger="app.services.worker_thread"):
        worker.start()
        assert worker.join(WAIT_S)
    assert len(worker.idle_waits) >= steps
    lines = [r.getMessage() for r in caplog.records]
    assert lines.count(CLAIM_FAILED_LINE) == 1


def test_a_repeating_claim_error_is_logged_again_after_an_hour_and_after_a_claim_that_returned(
    caplog: pytest.LogCaptureFixture,
) -> None:
    now = {"t": 1000.0}
    items = _Items()
    worker = _BusyShape(
        items, pool=_pool(1), level=WorkLevel.BULK, claim_errors=[_disk_error() for _ in range(3)]
    )
    worker.hook_clock = lambda: now["t"]
    with caplog.at_level(logging.WARNING, logger="app.services.worker_thread"):
        for t in (1000.0, 1010.0, 4601.0):
            now["t"] = t
            assert worker.process_one(level=WorkLevel.BULK) == "error"
        lines = [r.getMessage() for r in caplog.records]
        assert lines.count(CLAIM_FAILED_LINE) == 2

        # A claim that returned ends the run of failures: the next one is logged at once.
        assert worker.process_one(level=WorkLevel.BULK) == "idle"
        worker._claim_errors.append(_disk_error())
        now["t"] = 4602.0
        assert worker.process_one(level=WorkLevel.BULK) == "error"
        lines = [r.getMessage() for r in caplog.records]
        assert lines.count(CLAIM_FAILED_LINE) == 3


@pytest.mark.parametrize("hard_maximum", [1, 12])
def test_a_failed_fail_gives_the_item_back_and_the_worker_goes_on(
    hard_maximum: int, caplog: pytest.LogCaptureFixture
) -> None:
    pool = WorkPool(hard_maximum=hard_maximum, base_budget=hard_maximum)
    items = _Items()
    items.add(WorkLevel.BULK, "a")

    def run(claim: _Claim, slot: Slot | None) -> str:
        if claim == "a":
            raise RuntimeError("the step broke")
        return "done"

    worker = _BusyShape(
        items, pool=pool, level=WorkLevel.BULK, run=run, fail_errors=[_disk_error()]
    )
    with caplog.at_level(logging.WARNING, logger="app.services.worker_thread"):
        worker.run_step()
    assert worker.given_back == ["a"]
    assert worker.failed == []
    assert pool.running == 0
    assert worker.slot is None
    assert (
        "fake-checker-0: fail failed (OperationalError); the worker goes on"
        " (repeats are logged once an hour)" in [r.getMessage() for r in caplog.records]
    )
    items.add(WorkLevel.BULK, "b")
    worker.run_step()
    assert worker.runs[-1][0] == "b"
    assert pool.running == 0


@pytest.mark.parametrize("hard_maximum", [1, 12])
def test_a_give_back_error_that_is_not_busy_is_logged_once_and_tried_again_until_it_lands(
    hard_maximum: int, caplog: pytest.LogCaptureFixture
) -> None:
    pool = WorkPool(hard_maximum=hard_maximum, base_budget=hard_maximum)
    items = _Items()
    items.add(WorkLevel.BULK, "a")

    def run(claim: _Claim, slot: Slot | None) -> str:
        if claim == "a":
            raise _busy()
        return "done"

    worker = _BusyShape(
        items,
        pool=pool,
        level=WorkLevel.BULK,
        run=run,
        give_back_errors=[_disk_error(), _disk_error()],
    )
    with caplog.at_level(logging.WARNING, logger="app.services.worker_thread"):
        assert worker.process_one(level=WorkLevel.BULK) == "busy"
    assert worker.give_back_tries == 3
    # Given back, so no claim of this boot is kept from the item until a restart.
    assert worker.given_back == ["a"] and worker.failed == []
    assert worker.idle_waits == [BUSY_RETRY_S, BUSY_RETRY_S]
    assert [r.getMessage() for r in caplog.records].count(
        "fake-checker-0: give_back failed (OperationalError); the worker goes on"
    ) == 1
    items.add(WorkLevel.BULK, "b")
    worker.run_step()
    assert worker.runs[-1][0] == "b"
    assert pool.running == 0


@pytest.mark.parametrize("hard_maximum", [1, 12])
def test_a_give_back_that_keeps_failing_waits_on_the_list_after_a_bound_with_one_warning(
    hard_maximum: int, caplog: pytest.LogCaptureFixture
) -> None:
    pool = WorkPool(hard_maximum=hard_maximum, base_budget=hard_maximum)
    items = _Items()
    items.add(WorkLevel.BULK, "a")

    def run(claim: _Claim, slot: Slot | None) -> str:
        if claim == "a":
            raise _busy()
        return "done"

    tries = GIVE_BACK_TRIES + 10
    worker = _BusyShape(
        items,
        pool=pool,
        level=WorkLevel.BULK,
        run=run,
        give_back_errors=[_disk_error() for _ in range(tries)],
    )
    now = [0.0]
    worker.waiting_work = WaitingWork(clock=lambda: now[0])
    with caplog.at_level(logging.WARNING, logger="app.services.worker_thread"):
        assert worker.process_one(level=WorkLevel.BULK) == "busy"
    assert worker.give_back_tries == GIVE_BACK_TRIES
    assert worker.given_back == []
    assert worker.idle_waits == [BUSY_RETRY_S] * (GIVE_BACK_TRIES - 1)
    messages = [r.getMessage() for r in caplog.records]
    assert not [m for m in messages if "started again" in m]
    given_up = [m for m in messages if "tried again by itself" in m]
    assert len(given_up) == 1
    assert "OperationalError" in given_up[0]
    assert "locked" not in given_up[0]
    # The worker is back to claiming.
    items.add(WorkLevel.BULK, "b")
    worker.run_step()
    assert worker.runs[-1][0] == "b"
    assert pool.running == 0
    # Handed back by the list: the give-back is tried again, and lands.
    del worker._give_back_errors[:]
    now[0] = LOOK_INTERVAL_S
    worker.waiting_work.pass_due(now[0])
    worker.run_step()
    assert worker.given_back == ["a"]
    assert worker.give_back_tries == GIVE_BACK_TRIES + 1


def test_without_the_list_a_give_back_that_keeps_failing_is_given_up_with_one_warning(
    caplog: pytest.LogCaptureFixture,
) -> None:
    worker = _BusyShape(
        _Items(),
        pool=_pool(1),
        level=WorkLevel.BULK,
        run=_raise_busy,
        give_back_errors=[_disk_error() for _ in range(GIVE_BACK_TRIES)],
    )
    with caplog.at_level(logging.WARNING, logger="app.services.worker_thread"):
        worker._give_back_until_done("a")
    assert worker.given_back == []
    assert len([r for r in caplog.records if "started again" in r.getMessage()]) == 1


@pytest.mark.parametrize("hard_maximum", [1, 12])
def test_a_busy_give_back_is_tried_again_beyond_the_bound(hard_maximum: int) -> None:
    pool = WorkPool(hard_maximum=hard_maximum, base_budget=hard_maximum)
    items = _Items()
    items.add(WorkLevel.BULK, "a")
    worker = _BusyShape(
        items,
        pool=pool,
        level=WorkLevel.BULK,
        run=_raise_busy,
        give_back_errors=[_busy() for _ in range(GIVE_BACK_TRIES + 10)],
    )
    assert worker.process_one(level=WorkLevel.BULK) == "busy"
    assert worker.give_back_tries == GIVE_BACK_TRIES + 11
    assert worker.given_back == ["a"]


@pytest.mark.parametrize("hard_maximum", [1, 12])
def test_a_give_back_in_the_loop_that_is_not_busy_is_tried_again_after_the_slot_is_released(
    hard_maximum: int,
) -> None:
    pool = _pool(hard_maximum)
    items = _Items()
    items.add(WorkLevel.BULK, "a")
    worker = _BusyShape(
        items, pool=pool, level=WorkLevel.BULK, run=_raise_busy, give_back_errors=[_disk_error()]
    )
    worker.run_step()
    assert worker.give_back_tries == 2
    assert worker.given_back == ["a"]
    assert worker.failed == []
    assert worker.idle_waits == [BUSY_RETRY_S, BUSY_RETRY_S]  # one retry, then the busy wait
    assert pool.running == 0


@pytest.mark.parametrize("hard_maximum", [1, 12])
def test_a_claimed_step_that_ends_in_error_waits_before_the_next_claim(hard_maximum: int) -> None:
    pool = _pool(hard_maximum)
    items = _Items()
    items.add(WorkLevel.BULK, "a")
    worker = None

    def run(claim: _Claim, slot: Slot | None) -> str:
        if claim == "a" and not must(worker).given_back:
            # Its result could not be written: given back once the slot is released.
            must(worker)._give_back_later = claim
            return "error"
        return "done"

    worker = _BusyShape(items, pool=pool, level=WorkLevel.BULK, run=run)
    worker.give_back = lambda claim: (
        worker.given_back.append(claim),
        items.add(WorkLevel.BULK, claim),
    )

    worker.run_step()

    assert worker.given_back == ["a"]
    assert worker.idle_waits == [WAIT_S]  # waited before the item is claimed again
    assert pool.running == 0

    worker.run_step()

    assert [claim for claim, _ in worker.runs] == ["a", "a"]
    assert worker.idle_waits == [WAIT_S]  # no wait after a step that succeeded
    assert pool.running == 0


def _queue_statements(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, *, users: int
) -> tuple[dict[str, tuple[int, object]], int]:
    """The statements each claim and each level read of the check queue and the import
    queue runs, with ``users`` users of whom only the last has work."""
    from app.database import core
    from app.database.database import Database, DatabaseContext
    from tests.sqlite_helpers import trace_connections
    from tests.test_import_queue import commit
    from tests.test_upload_queue import item, user

    init_sql = Path(__file__).parent.parent / "app" / "database" / "init.sql"
    db = Database(
        DatabaseContext(database_path=tmp_path / f"users-{users}.sqlite", init_sql_path=init_sql)
    )
    assert db.initialize()
    owners = [user(db, f"u{n:02d}") for n in range(users)]
    item(db, owners[-1], auto_import=0, uuid="reviewed")
    commit(db, owners[-1], decided_by="user")

    statements: list[str] = []
    real_open = core.open_connection
    monkeypatch.setattr(core, "open_connection", trace_connections(real_open, statements))
    calls = {
        "check level": lambda: db.check_queue_level(boot_id="this-boot"),
        "check empty claim": lambda: db.claim_upload_validation(boot_id="this-boot", level="bulk"),
        "check claim": lambda: db.claim_upload_validation(boot_id="this-boot", level="interactive"),
        "import level": lambda: db.import_queue_level(boot_id="this-boot"),
        "import empty claim": lambda: db.claim_upload_commit(boot_id="this-boot", level="bulk"),
        "import claim": lambda: db.claim_upload_commit(boot_id="this-boot", level="interactive"),
    }
    counts: dict[str, tuple[int, object]] = {}
    for name, call in calls.items():
        statements.clear()
        got = call()
        counts[name] = (
            len(statements),
            got if isinstance(got, (str, type(None))) else got["owner_id"],
        )
    monkeypatch.setattr(core, "open_connection", real_open)
    return counts, owners[-1]


def test_a_claim_and_a_level_read_run_as_many_statements_with_fifty_users_as_with_one(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    one, one_owner = _queue_statements(tmp_path, monkeypatch, users=1)
    fifty, fifty_owner = _queue_statements(tmp_path, monkeypatch, users=50)

    assert all(n > 0 for n, _ in one.values()), one  # the trace saw each call's statements

    expected = {
        "check level": "interactive",
        "check empty claim": None,
        "check claim": one_owner,
        "import level": "interactive",
        "import empty claim": None,
        "import claim": one_owner,
    }
    assert {name: got for name, (_, got) in one.items()} == expected
    assert {name: got for name, (_, got) in fifty.items()} == {
        **expected,
        "check claim": fifty_owner,
        "import claim": fifty_owner,
    }
    assert {name: n for name, (n, _) in fifty.items()} == {name: n for name, (n, _) in one.items()}


def test_process_one_with_no_arguments_claims_at_any_level_without_a_slot() -> None:
    items = _Items()
    items.add(WorkLevel.MAINTENANCE, "m")
    items.add(WorkLevel.INTERACTIVE, "i")
    worker = _CheckerShape(items, pool=None, level=WorkLevel.BULK)
    assert worker.process_one() == "done"
    assert worker.claims == [(None, None)]
    assert worker.runs == [("i", None)]
    assert worker.slot is None
    assert worker.process_one() == "done"
    assert worker.runs[1] == ("m", None)
    assert worker.process_one() == "idle"


def test_a_worker_without_a_pool_never_starts_a_loop() -> None:
    items = _Items()
    items.add(WorkLevel.BULK, "a")
    worker = _CheckerShape(items, pool=None, level=WorkLevel.BULK)
    try:
        worker.start()
    except RuntimeError:
        pass
    else:
        worker.stop(WAIT_S)
        raise AssertionError("a worker without a pool started a loop")
    assert not worker.is_alive()
    assert worker.claims == []
    assert worker.join(WAIT_S)
    assert worker.process_one() == "done"


def test_a_teardown_ends_workers_waiting_for_a_slot_within_the_one_deadline(
    configure_app: ConfigureApp, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The shutdown half of the crash case: workers blocked in ``acquire`` end
    when the teardown closes the pool, within the one join deadline, and none
    of them holds or leaves a leased item."""
    from types import SimpleNamespace

    main = configure_app()
    monkeypatch.setattr(main, "IDENTITY_JOIN_TIMEOUT_S", 3.0)
    # A budget of 0 grants no bulk request, and the poll is long, so only the
    # pool's close can end the wait in time.
    pool = WorkPool(hard_maximum=2, base_budget=0, stop_poll_s=60.0)
    items = _Items()
    items.add(WorkLevel.BULK, "leased-if-claimed")
    workers = [_CheckerShape(items, pool=pool, level=WorkLevel.BULK, instance=n) for n in range(2)]
    for worker in workers:
        worker.start()
    # Both are waiting in the pool's queue; nothing is granted at budget 0.
    assert _until(lambda: sum(len(q) for qs in pool._queues.values() for q in qs.values()) == 2)

    state = SimpleNamespace(upload_validation_worker=workers, work_pool=pool)
    started = time.monotonic()
    main._teardown(state)
    elapsed = time.monotonic() - started

    assert elapsed < main.IDENTITY_JOIN_TIMEOUT_S
    assert not any(w.is_alive() for w in workers)
    assert all(w.claims == [] for w in workers)
    assert items.best() is WorkLevel.BULK  # the item was never taken
    assert pool.running == 0


@pytest.mark.parametrize("hard_maximum", [1, 12])
def test_a_late_give_back_that_fails_again_waits_on_the_list_again(hard_maximum: int) -> None:
    worker = _BusyShape(
        _Items(),
        pool=_pool(hard_maximum),
        level=WorkLevel.BULK,
        run=_raise_busy,
        give_back_errors=[_disk_error() for _ in range(GIVE_BACK_TRIES + 1)],
    )
    now = [0.0]
    worker.waiting_work = WaitingWork(clock=lambda: now[0])
    worker._give_back_until_done("a")
    assert worker.give_back_tries == GIVE_BACK_TRIES

    for look in (1, 2):
        now[0] = look * LOOK_INTERVAL_S
        worker.waiting_work.pass_due(now[0])
        worker.run_step()

    # The first late give-back failed and waited again; the next one landed.
    assert worker.give_back_tries == GIVE_BACK_TRIES + 2
    assert worker.given_back == ["a"]


class _OrderedPool(WorkPool):
    """A pool that records each request in ``order``; ``during`` runs while a
    request waits (before its grant)."""

    def __init__(
        self, pool: WorkPool, order: list[str], during: Callable[[], object] | None = None
    ) -> None:
        self.pool, self.order, self.during = pool, order, during

    def register_worker(self, worker: TickedWorker) -> None:
        self.pool.register_worker(worker)

    def acquire(
        self, level: WorkLevel | Callable[[], WorkLevel | None], **kw: Unpack[_AcquireArgs]
    ) -> Slot | None:
        self.order.append("acquire")
        if self.during is not None:
            self.during()
        return self.pool.acquire(level, **kw)


def _owed_work(worker: _CheckerShape, order: list[str], now: list[float]) -> None:
    """One owed write waiting on the worker's list, due at the next look."""
    worker.waiting_work = WaitingWork(clock=lambda: now[0])
    worker._wait_on_list(("owed",), (), lambda: order.append("owed"))
    now[0] = LOOK_INTERVAL_S


@pytest.mark.parametrize("hard_maximum", [1, 12])
def test_owed_work_handed_back_runs_before_a_slot_is_asked_for(hard_maximum: int) -> None:
    order, now = [], [0.0]
    pool = _pool(hard_maximum)
    items = _Items()
    items.add(WorkLevel.BULK, "a")
    worker = _CheckerShape(items, pool=_OrderedPool(pool, order), level=WorkLevel.BULK)
    _owed_work(worker, order, now)
    must(worker.waiting_work).pass_due(now[0])

    worker.run_step()

    assert order == ["owed"]
    assert worker.claims == []


@pytest.mark.parametrize("hard_maximum", [1, 12])
def test_owed_work_handed_back_while_a_slot_is_awaited_runs_before_a_new_check(
    hard_maximum: int,
) -> None:
    order, now = [], [0.0]
    pool = _pool(hard_maximum)
    items = _Items()
    items.add(WorkLevel.BULK, "a")
    holder = []
    worker = _CheckerShape(
        items,
        pool=_OrderedPool(pool, order, during=lambda: holder[0].pass_due(now[0])),
        level=WorkLevel.BULK,
    )
    _owed_work(worker, order, now)
    holder.append(worker.waiting_work)

    worker.run_step()

    # The slot went back unused (no job done) and the owed write ran; no check started.
    assert order == ["acquire", "owed"]
    assert worker.claims == []
    assert pool.running == 0
    assert pool._finished["upload_check"] == 0
    # The next step checks the item.
    holder[0] = WaitingWork(clock=lambda: now[0])
    worker.run_step()
    assert worker.runs[0][0] == "a"


@pytest.mark.parametrize("hard_maximum", [1, 12])
def test_owed_work_handed_back_while_a_slot_is_awaited_runs_holding_no_slot(
    hard_maximum: int,
) -> None:
    order, now = [], [0.0]
    pool = _pool(hard_maximum)
    items = _Items()
    items.add(WorkLevel.BULK, "a")
    holder = []
    worker = _CheckerShape(
        items,
        pool=_OrderedPool(pool, order, during=lambda: holder[0].pass_due(now[0])),
        level=WorkLevel.BULK,
    )
    seen = []
    worker.waiting_work = WaitingWork(clock=lambda: now[0])
    worker._wait_on_list(
        ("owed",), (), lambda: seen.append((pool.running, pool._finished["upload_check"]))
    )
    now[0] = LOOK_INTERVAL_S
    holder.append(worker.waiting_work)

    worker.run_step()

    # The owed write ran once, while no slot was held and no job had finished.
    assert seen == [(0, 0)]


class _RecordingList(WaitingWork):
    """A fake waiting list that records the keys it is asked to wait on."""

    def __init__(self) -> None:
        self.waits: list[Hashable] = []

    def wait(
        self,
        key: Hashable,
        version: Hashable,
        reason: str | Iterable[str] | None,
        hand_back: Callable[[], object],
        room: RoomNeeded | None = None,
        own: str | tuple[str, ...] | None = None,
    ) -> None:
        self.waits.append(key)


def test_a_failed_handed_back_retry_waits_again_and_the_next_one_still_runs(
    caplog: pytest.LogCaptureFixture,
) -> None:
    worker = _CheckerShape(_Items(), pool=_pool(1), level=WorkLevel.BULK)
    worker.waiting_work = _RecordingList()
    ran = []

    def failing() -> NoReturn:
        raise RuntimeError("the late write failed")

    worker._handed_back = {("first",): failing, ("second",): lambda: ran.append("second")}

    with caplog.at_level(logging.WARNING):
        worker.run_step()

    assert ran == ["second"]
    assert must(worker.waiting_work).waits == [("first",)]
    assert f"{worker.thread_name}: a handed-back retry failed (RuntimeError); it waits again" in [
        r.getMessage() for r in caplog.records if r.levelno == logging.WARNING
    ]
