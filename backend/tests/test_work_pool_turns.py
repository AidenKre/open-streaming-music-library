import dataclasses
import sys
import threading
from collections import deque
from collections.abc import Callable
from types import FrameType
from typing import TYPE_CHECKING, NoReturn, TypedDict, Unpack

import pytest

from app.services import work_pool
from app.services.work_pool import WIDE_DECODE_SLOTS, Slot, WorkLevel, WorkPool
from tests.conftest import acquire_on_own_thread
from tests.manual_clock import ManualClock
from tests.pool_rig import (
    Waiter,
    end_all,
    let_go,
    never,
    polling_pool,
    queue_waiter,
    wait_until,
    waiting_requests,
)
from tests.rows import must

if TYPE_CHECKING:
    from _typeshed import TraceFunction


def _enqueue(
    pool: WorkPool, level: WorkLevel, source: str, count: int
) -> deque[work_pool._Request]:
    """Put ``count`` waiting requests in a queue without a thread for each; the
    pool evaluates nothing until asked."""
    with pool._cond:
        queue = pool._queues[level][source]
        for _ in range(count):
            pool._seq += 1
            queue.append(work_pool._Request(level, None, source, 1, pool._seq))
    return queue


@pytest.mark.parametrize("hard_max", [1, 12])
def test_a_tag_edit_waits_for_at_most_one_of_twenty_conversions(hard_max: int) -> None:
    pool = polling_pool(hard_max, budget=0)
    try:
        conversions = _enqueue(pool, WorkLevel.INTERACTIVE, "conversion", 20)
        first = conversions[0]
        tag_edit = _enqueue(pool, WorkLevel.INTERACTIVE, "tag_edit", 1)[0]
        pool.evaluate()
        assert first.slot is not None
        assert tag_edit.slot is None
        assert len(conversions) == 19
        first.slot.release()
        assert tag_edit.slot is not None
        assert waiting_requests(pool) == 19
        pool.close()
        tag_edit.slot.release()
    finally:
        pool.close()
    assert pool.running == 0


@pytest.mark.parametrize("hard_max", [1, 12])
def test_identity_is_granted_second_behind_fifty_thousand_warmups(hard_max: int) -> None:
    pool = polling_pool(hard_max, budget=1)
    warmups = _enqueue(pool, WorkLevel.MAINTENANCE, "warmup", 50_000)
    first = warmups[0]
    identity = _enqueue(pool, WorkLevel.MAINTENANCE, "identity", 1)[0]
    pool.evaluate()
    assert first.slot is not None
    assert identity.slot is None
    first.slot.release()
    assert identity.slot is not None
    assert pool.running == 1
    assert len(warmups) == 49_999
    identity.slot.release()


@pytest.mark.parametrize("hard_max", [1, 12])
def test_among_sources_never_granted_the_longest_waiting_goes_first(hard_max: int) -> None:
    pool = polling_pool(hard_max, budget=1)
    holder = must(pool.acquire(WorkLevel.INTERACTIVE, source="conversion", should_stop=never))
    order, waiters = [], {}
    try:
        # Arrival order is the reverse of the order the sources are listed in.
        queue_waiter(pool, order, waiters, "W", WorkLevel.BULK, "warmup")
        queue_waiter(pool, order, waiters, "U", WorkLevel.BULK, "upload_check")
        holder.release()
        wait_until(lambda: order == ["W"])
        let_go(pool, waiters, "W")
        wait_until(lambda: order == ["W", "U"])
    finally:
        end_all(waiters)
        holder.release()
    assert pool.running == 0


@pytest.mark.parametrize("hard_max", [1, 12])
def test_the_source_granted_least_recently_goes_before_an_older_request(hard_max: int) -> None:
    pool = polling_pool(hard_max, budget=1)
    for source in ("upload_check", "import_folder"):
        must(pool.acquire(WorkLevel.BULK, source=source, should_stop=never)).release()
    holder = must(pool.acquire(WorkLevel.INTERACTIVE, source="conversion", should_stop=never))
    order, waiters = [], {}
    try:
        # import_folder was granted after upload_check, so the later U goes first.
        queue_waiter(pool, order, waiters, "F", WorkLevel.BULK, "import_folder")
        queue_waiter(pool, order, waiters, "U", WorkLevel.BULK, "upload_check")
        holder.release()
        wait_until(lambda: order == ["U"])
        let_go(pool, waiters, "U")
        wait_until(lambda: order == ["U", "F"])
    finally:
        end_all(waiters)
        holder.release()
    assert pool.running == 0


@pytest.mark.parametrize("hard_max", [1, 12])
def test_hand_walked_queue_two_with_sources_in_turn(hard_max: int) -> None:
    pool = polling_pool(hard_max, budget=0)
    try:
        v1, v2 = _enqueue(pool, WorkLevel.INTERACTIVE, "conversion", 2)
        t = _enqueue(pool, WorkLevel.INTERACTIVE, "tag_edit", 1)[0]
        a = _enqueue(pool, WorkLevel.BULK, "upload_check", 1)[0]
        i1 = _enqueue(pool, WorkLevel.MAINTENANCE, "identity", 1)[0]
        pool.evaluate()
        # V1 by rule (c).
        assert v1.slot is not None
        assert (v2.slot, t.slot) == (None, None)
        v1.slot.release()
        # T next: its source is now the least recently granted.
        assert t.slot is not None
        assert v2.slot is None
        t.slot.release()
        assert v2.slot is not None
        v2.slot.release()
        # A and I1 are never granted at budget 0.
        assert (a.slot, i1.slot) == (None, None)
        assert pool.running == 0
        assert waiting_requests(pool) == 2
    finally:
        pool.close()
    assert pool.running == 0


def _line_events(call: Callable[[], object]) -> int:
    count = 0

    def tracer(frame: FrameType, event: str, arg: object) -> "TraceFunction":
        nonlocal count
        if event == "line":
            count += 1
        return tracer

    previous = sys.gettrace()  # coverage's, which later tests in this process need
    sys.settrace(tracer)
    try:
        call()
    finally:
        sys.settrace(previous)
    return count


def _ready_pool(warmups: int, acquires: int, hard_max: int = 1) -> WorkPool:
    pool = polling_pool(hard_max, budget=1)
    _enqueue(pool, WorkLevel.MAINTENANCE, "warmup", warmups)
    _enqueue(pool, WorkLevel.MAINTENANCE, "identity", 1)
    _enqueue(pool, WorkLevel.BULK, "upload_check", acquires)
    _enqueue(pool, WorkLevel.BULK, "import_folder", 3)
    _enqueue(pool, WorkLevel.INTERACTIVE, "tag_edit", 1)
    return pool


@pytest.mark.parametrize("hard_max", [1, 12])
def test_a_grant_does_the_same_work_with_1000_and_with_50000_waiting(hard_max: int) -> None:
    counts = []
    for warmups, acquires in ((990, 5), (48_995, 1_000)):
        pool = _ready_pool(warmups, acquires, hard_max)
        assert waiting_requests(pool) == warmups + acquires + 5
        counts.append(_line_events(pool.evaluate))
        assert pool.running == 1  # the tag edit, then the bulk head is refused
    assert counts[0] == counts[1]


class _ReweighOptions(TypedDict, total=False):
    between: Callable[[Callable[[], bool]], bool]
    level: WorkLevel


class _Reweigh:
    """A re-weigh on its own thread, so a test can stop it if it never returns."""

    def __init__(self, slot: Slot, slots: int, **kwargs: Unpack[_ReweighOptions]) -> None:
        self.stop = threading.Event()
        self.answer: bool | None = None
        self.done = threading.Event()

        def run() -> None:
            self.answer = slot.reweigh(slots, should_stop=self.stop.is_set, **kwargs)
            self.done.set()

        self.thread = threading.Thread(target=run, daemon=True)
        self.thread.start()

    def end(self) -> None:
        self.stop.set()
        self.thread.join(5)


@pytest.mark.parametrize("hard_max", [1, 12])
def test_no_grant_happens_between_a_reweighs_release_and_its_request(hard_max: int) -> None:
    pool = polling_pool(hard_max, budget=1)
    a = must(pool.acquire(WorkLevel.BULK, source="upload_check", should_stop=never))
    order, waiters = [], {}
    reweigh = None
    try:
        # A waiting one-slot request of a source never granted at bulk.
        queue_waiter(pool, order, waiters, "W", WorkLevel.BULK, "import_folder")
        reweigh = _Reweigh(a, 1)
        wait_until(reweigh.done.is_set, timeout_s=2.0)
        assert reweigh.answer is True
        assert order == []
        assert a.released is False
        assert a.count == 1
        assert pool.running == 1
        assert waiting_requests(pool) == 1
        a.release()
        wait_until(lambda: order == ["W"])
    finally:
        if reweigh is not None:
            reweigh.end()
        end_all(waiters)
        a.release()
    assert pool.running == 0


@pytest.mark.parametrize("hard_max", [2, 12])
def test_a_reweighed_request_heads_its_level(hard_max: int) -> None:
    pool = polling_pool(hard_max, budget=2)
    a = must(pool.acquire(WorkLevel.BULK, source="upload_check", should_stop=never))
    b = acquire_on_own_thread(pool, WorkLevel.BULK, source="upload_check", should_stop=never)
    order, waiters = [], {}
    reweigh = None
    try:
        # An older request of a source never granted at bulk would head the level.
        queue_waiter(pool, order, waiters, "W", WorkLevel.BULK, "import_folder")
        reweigh = _Reweigh(a, 2)
        wait_until(lambda: pool.running == 1)
        assert reweigh.done.is_set() is False
        b.release()
        wait_until(reweigh.done.is_set)
        assert reweigh.answer is True
        assert order == []
        assert a.count == 2
        assert pool.running == 2
    finally:
        if reweigh is not None:
            reweigh.end()
        end_all(waiters)
        a.release()
        b.release()
    assert pool.running == 0


@pytest.mark.parametrize("hard_max", [1, 12])
def test_hand_walked_queue_four_a_checker_learns_it_has_a_flac(hard_max: int) -> None:
    pool = polling_pool(hard_max, budget=1)
    assert pool.budget == 1
    a = must(pool.acquire(WorkLevel.BULK, source="upload_check", should_stop=never))
    reweigh = None
    try:
        # Case one: one step, A heads bulk, and (b) grants it at once.
        reweigh = _Reweigh(a, WIDE_DECODE_SLOTS)
        wait_until(reweigh.done.is_set, timeout_s=2.0)
        assert reweigh.answer is True
        assert a.count == WIDE_DECODE_SLOTS
        assert a.level is WorkLevel.BULK
        assert pool.running == WIDE_DECODE_SLOTS
    finally:
        if reweigh is not None:
            reweigh.end()
        a.release()
    assert pool.running == 0


@pytest.mark.parametrize("hard_max", [1, 12])
def test_hand_walked_queue_four_a_reweigh_waits_beside_an_interactive_job(hard_max: int) -> None:
    pool = polling_pool(hard_max, budget=1)
    a = must(pool.acquire(WorkLevel.BULK, source="upload_check", should_stop=never))
    t = acquire_on_own_thread(pool, WorkLevel.INTERACTIVE, source="tag_edit", should_stop=never)
    assert pool.running == 2  # T by rule (c), beside A
    order, waiters = [], {}
    reweigh = None
    try:
        queue_waiter(pool, order, waiters, "W", WorkLevel.BULK, "import_folder")
        reweigh = _Reweigh(a, WIDE_DECODE_SLOTS)
        # Case two: A gave its slot back and asks 3; (a) and (b) refuse it.
        wait_until(lambda: pool.running == 1)
        assert a.released is True
        assert reweigh.done.is_set() is False
        assert order == []
        t.release()
        # (b) grants A alone; W does not pass it.
        wait_until(reweigh.done.is_set)
        assert reweigh.answer is True
        assert pool.running == WIDE_DECODE_SLOTS
        assert order == []
        a.release()
        wait_until(lambda: order == ["W"])
    finally:
        if reweigh is not None:
            reweigh.end()
        end_all(waiters)
        a.release()
        t.release()
    assert pool.running == 0


@pytest.mark.parametrize("hard_max", [1, 12])
def test_a_reweigh_stopped_while_it_waits_answers_false_with_nothing_held(hard_max: int) -> None:
    pool = polling_pool(hard_max, budget=1)
    a = must(pool.acquire(WorkLevel.BULK, source="upload_check", should_stop=never))
    t = acquire_on_own_thread(pool, WorkLevel.INTERACTIVE, source="tag_edit", should_stop=never)
    reweigh = _Reweigh(a, WIDE_DECODE_SLOTS)
    try:
        wait_until(lambda: pool.running == 1)
        reweigh.stop.set()
        wait_until(reweigh.done.is_set)
        assert reweigh.answer is False
        assert a.released is True
        assert waiting_requests(pool) == 0
        t.release()
        assert pool.running == 0
    finally:
        reweigh.end()
        t.release()


@pytest.mark.parametrize("hard_max", [1, 12])
def test_between_runs_with_no_slot_held_and_outside_the_lock(hard_max: int) -> None:
    pool = polling_pool(hard_max, budget=1)
    a = must(pool.acquire(WorkLevel.BULK, source="upload_check", should_stop=never))
    seen = {}

    def between(should_stop: Callable[[], bool]) -> bool:
        seen["running"] = pool.running
        seen["released"] = must(a).released
        seen["stop"] = should_stop()
        taken = pool._cond.acquire(timeout=2.0)
        if taken:
            pool._cond.release()
        seen["lock"] = taken
        return True

    reweigh = _Reweigh(a, 1, between=between)
    try:
        wait_until(reweigh.done.is_set)
        assert seen == {"running": 0, "released": True, "stop": False, "lock": True}
        assert reweigh.answer is True
        assert a.released is False
        assert pool.running == 1
    finally:
        reweigh.end()
        a.release()
    assert pool.running == 0


@pytest.mark.parametrize("hard_max", [1, 12])
def test_grants_happen_while_between_waits(hard_max: int) -> None:
    pool = polling_pool(hard_max, budget=1)
    a = must(pool.acquire(WorkLevel.BULK, source="upload_check", should_stop=never))
    order, waiters = [], {}
    reweigh = None
    try:
        queue_waiter(pool, order, waiters, "W", WorkLevel.BULK, "import_folder")

        def between(should_stop: Callable[[], bool]) -> bool:
            wait_until(lambda: order == ["W"])
            return True

        reweigh = _Reweigh(a, 1, between=between)
        wait_until(lambda: order == ["W"])
        # The new request waits for W's slot.
        wait_until(lambda: waiting_requests(pool) == 1)
        assert reweigh.done.is_set() is False
        let_go(pool, waiters, "W")
        wait_until(reweigh.done.is_set)
        assert reweigh.answer is True
        assert pool.running == 1
    finally:
        if reweigh is not None:
            reweigh.end()
        end_all(waiters)
        a.release()
    assert pool.running == 0


@pytest.mark.parametrize("hard_max", [1, 12])
def test_a_reweigh_from_an_interactive_slot_heads_the_level_it_asks_for(hard_max: int) -> None:
    pool = polling_pool(hard_max, budget=1)
    a = must(pool.acquire(WorkLevel.INTERACTIVE, source="upload_check", should_stop=never))
    order, waiters = [], {}
    reweigh = None
    try:
        queue_waiter(pool, order, waiters, "W1", WorkLevel.BULK, "import_folder")
        queue_waiter(pool, order, waiters, "W2", WorkLevel.BULK, "warmup")

        def between(should_stop: Callable[[], bool]) -> bool:
            wait_until(lambda: order == ["W1"])
            return True

        reweigh = _Reweigh(a, 1, between=between, level=WorkLevel.BULK)
        wait_until(lambda: waiting_requests(pool) == 2)
        assert reweigh.done.is_set() is False
        let_go(pool, waiters, "W1")
        # The re-weighed request goes before the older W2.
        wait_until(reweigh.done.is_set)
        assert reweigh.answer is True
        assert order == ["W1"]
        assert a.level is WorkLevel.BULK
        assert pool.running == 1
        assert pool._interactive_running == 0
        a.release()
        wait_until(lambda: order == ["W1", "W2"])
    finally:
        if reweigh is not None:
            reweigh.end()
        end_all(waiters)
        a.release()
    assert pool.running == 0


@pytest.mark.parametrize("hard_max", [1, 12])
def test_a_between_answering_false_returns_false_with_nothing_held(hard_max: int) -> None:
    pool = polling_pool(hard_max, budget=1)
    a = must(pool.acquire(WorkLevel.BULK, source="upload_check", should_stop=never))
    reweigh = _Reweigh(a, 1, between=lambda should_stop: False)
    try:
        wait_until(reweigh.done.is_set)
        assert reweigh.answer is False
        assert a.released is True
        assert pool.running == 0
        assert waiting_requests(pool) == 0
    finally:
        reweigh.end()


@pytest.mark.parametrize("hard_max", [1, 12])
def test_a_stop_during_between_returns_false_with_nothing_held(hard_max: int) -> None:
    pool = polling_pool(hard_max, budget=1)
    a = must(pool.acquire(WorkLevel.BULK, source="upload_check", should_stop=never))
    holder = {}

    def between(should_stop: Callable[[], bool]) -> bool:
        wait_until(lambda: "reweigh" in holder)
        holder["reweigh"].stop.set()
        return True

    reweigh = holder["reweigh"] = _Reweigh(a, 1, between=between)
    try:
        wait_until(reweigh.done.is_set)
        assert reweigh.answer is False
        assert a.released is True
        assert pool.running == 0
        assert waiting_requests(pool) == 0
    finally:
        reweigh.end()


def _ageing_pool(hard_max: int = 1, budget: int = 1) -> tuple[WorkPool, ManualClock]:
    clock = ManualClock()
    pool = work_pool.WorkPool(
        hard_maximum=hard_max, base_budget=budget, clock=clock, stop_poll_s=0.01
    )
    return pool, clock


def _wide(pool: WorkPool, level: WorkLevel, source: str) -> work_pool._Request:
    with pool._cond:
        pool._seq += 1
        request = work_pool._Request(level, None, source, WIDE_DECODE_SLOTS, pool._seq)
        pool._queues[level][source].append(request)
    return request


def _held(groups: dict[str, list[work_pool._Request]]) -> str:
    """The name of the one group whose request holds a slot now."""
    names = [
        name
        for name, requests in groups.items()
        for request in requests
        if request.slot is not None and not request.slot.released
    ]
    assert len(names) == 1, names
    return names[0]


def _release_held(groups: dict[str, list[work_pool._Request]]) -> None:
    for requests in groups.values():
        for request in requests:
            if request.slot is not None and not request.slot.released:
                request.slot.release()
                return
    raise AssertionError("nothing held")


def _turns(groups: dict[str, list[work_pool._Request]], count: int) -> list[str]:
    """Release what is held ``count`` times; the name granted after each."""
    names = []
    for _ in range(count):
        _release_held(groups)
        names.append(_held(groups))
    return names


def _aged_pool(
    bulk: int = 20, maintenance: int = 5, hard_max: int = 1
) -> tuple[WorkPool, ManualClock, Slot | None, dict[str, list[work_pool._Request]]]:
    """A pool at budget 1 where maintenance has waited ``AGEING_S`` behind bulk
    work; one bulk job holds the slot."""
    pool, clock = _ageing_pool(hard_max=hard_max)
    holder = pool.acquire(WorkLevel.BULK, source="import_folder", should_stop=never)
    groups = {
        "B": list(_enqueue(pool, WorkLevel.BULK, "upload_check", bulk)),
        "M": list(_enqueue(pool, WorkLevel.MAINTENANCE, "identity", maintenance)),
    }
    pool.evaluate()
    clock.now += work_pool.AGEING_S
    return pool, clock, holder, groups


@pytest.mark.parametrize("hard_max", [1, 12])
def test_maintenance_is_aged_only_after_waiting_ageing_s_behind_bulk_work(hard_max: int) -> None:
    assert work_pool.AGEING_S == 1800
    pool, clock = _ageing_pool(hard_max=hard_max)
    holder = must(pool.acquire(WorkLevel.BULK, source="import_folder", should_stop=never))
    groups = {
        "B": list(_enqueue(pool, WorkLevel.BULK, "upload_check", 10)),
        "M": list(_enqueue(pool, WorkLevel.MAINTENANCE, "identity", 3)),
    }
    pool.evaluate()
    clock.now += work_pool.AGEING_S - 1
    holder.release()
    assert _held(groups) == "B"
    clock.now += 1
    assert _turns(groups, 1) == ["M"]
    _release_held(groups)


@pytest.mark.parametrize("hard_max", [1, 12])
def test_a_gap_with_no_maintenance_waiter_restarts_the_ageing_clock(hard_max: int) -> None:
    pool, clock = _ageing_pool(hard_max=hard_max)
    holder = must(pool.acquire(WorkLevel.BULK, source="import_folder", should_stop=never))
    groups = {"B": list(_enqueue(pool, WorkLevel.BULK, "upload_check", 10))}
    order = []
    leaver = Waiter(pool, "L", order, source="identity", level=WorkLevel.MAINTENANCE).start()
    try:
        wait_until(lambda: waiting_requests(pool) == 11)
        clock.now += work_pool.AGEING_S - 1
        leaver.stop.set()
        wait_until(lambda: waiting_requests(pool) == 10)
    finally:
        leaver.end()
    assert order == []
    groups["M"] = list(_enqueue(pool, WorkLevel.MAINTENANCE, "identity", 3))
    pool.evaluate()
    clock.now += work_pool.AGEING_S - 1
    holder.release()
    assert _held(groups) == "B"
    clock.now += 1
    assert _turns(groups, 1) == ["M"]
    _release_held(groups)


@pytest.mark.parametrize("hard_max", [1, 12])
def test_a_maintenance_grant_restarts_the_ageing_clock(hard_max: int) -> None:
    pool, clock = _ageing_pool(hard_max=hard_max)
    holder = must(pool.acquire(WorkLevel.BULK, source="import_folder", should_stop=never))
    groups = {"M": list(_enqueue(pool, WorkLevel.MAINTENANCE, "identity", 3))}
    pool.evaluate()
    clock.now += work_pool.AGEING_S - 1
    holder.release()
    assert _held(groups) == "M"
    groups["B"] = list(_enqueue(pool, WorkLevel.BULK, "upload_check", 10))
    clock.now += work_pool.AGEING_S - 1
    assert _turns(groups, 1) == ["B"]
    clock.now += 1
    assert _turns(groups, 1) == ["M"]
    _release_held(groups)


@pytest.mark.parametrize("hard_max", [1, 12])
def test_once_aged_every_fourth_background_grant_goes_to_maintenance(hard_max: int) -> None:
    pool, clock, holder, groups = _aged_pool(maintenance=3, hard_max=hard_max)
    must(holder).release()
    assert _held(groups) == "M"
    assert _turns(groups, 8) == ["B", "B", "B", "M", "B", "B", "B", "M"]
    # Maintenance has no waiter left; the aged state lasts until its next turn
    # comes due, so a request that arrives before then still gets that turn.
    assert _turns(groups, 3) == ["B", "B", "B"]
    groups["M"] += list(_enqueue(pool, WorkLevel.MAINTENANCE, "identity", 1))
    pool.evaluate()
    assert _turns(groups, 1) == ["M"]
    # The next due turn finds no maintenance waiter: it goes to bulk work and
    # ends the aged state.
    assert _turns(groups, 4) == ["B", "B", "B", "B"]
    groups["M"] += list(_enqueue(pool, WorkLevel.MAINTENANCE, "identity", 2))
    pool.evaluate()
    assert _turns(groups, 4) == ["B", "B", "B", "B"]
    clock.now += work_pool.AGEING_S
    assert _turns(groups, 1) == ["M"]
    _release_held(groups)


@pytest.mark.parametrize("hard_max", [1, 12])
def test_an_aged_single_maintenance_worker_keeps_every_fourth_grant(hard_max: int) -> None:
    pool, clock = _ageing_pool(hard_max=hard_max, budget=1)
    holder = must(pool.acquire(WorkLevel.BULK, source="import_folder", should_stop=never))
    groups = {
        "B": list(_enqueue(pool, WorkLevel.BULK, "upload_check", 30)),
        "M": list(_enqueue(pool, WorkLevel.MAINTENANCE, "identity", 1)),
    }
    pool.evaluate()
    clock.now += work_pool.AGEING_S
    holder.release()
    names = [_held(groups)]
    for _ in range(11):
        released = _held(groups)
        _release_held(groups)
        if released == "M":
            # The one maintenance worker asks again as soon as its job ends.
            groups["M"] += list(_enqueue(pool, WorkLevel.MAINTENANCE, "identity", 1))
            pool.evaluate()
        names.append(_held(groups))
    assert names == ["M", "B", "B", "B"] * 3
    _release_held(groups)


@pytest.mark.parametrize("hard_max", [1, 12])
def test_an_aged_turn_due_with_no_maintenance_waiter_goes_to_bulk_and_ends_ageing(
    hard_max: int,
) -> None:
    pool, clock = _ageing_pool(hard_max=hard_max, budget=1)
    holder = must(pool.acquire(WorkLevel.BULK, source="import_folder", should_stop=never))
    groups = {
        "B": list(_enqueue(pool, WorkLevel.BULK, "upload_check", 20)),
        "M": list(_enqueue(pool, WorkLevel.MAINTENANCE, "identity", 1)),
    }
    pool.evaluate()
    clock.now += work_pool.AGEING_S
    holder.release()
    assert _held(groups) == "M"
    # Three bulk grants, then the due turn finds no maintenance waiter.
    assert _turns(groups, 4) == ["B", "B", "B", "B"]
    groups["M"] += list(_enqueue(pool, WorkLevel.MAINTENANCE, "identity", 1))
    pool.evaluate()
    assert _turns(groups, 4) == ["B", "B", "B", "B"]
    clock.now += work_pool.AGEING_S - 1
    assert _turns(groups, 1) == ["B"]
    clock.now += 1
    assert _turns(groups, 1) == ["M"]
    _release_held(groups)


@pytest.mark.parametrize("hard_max", [1, 12])
def test_a_reweighs_second_grant_does_not_count_toward_the_turn(hard_max: int) -> None:
    _, _clock, holder, groups = _aged_pool(hard_max=hard_max)
    must(holder).release()
    assert _held(groups) == "M"
    assert _turns(groups, 1) == ["B"]
    first = next(r for r in groups["B"] if r.slot is not None and not r.slot.released)
    assert must(first.slot).reweigh(1, should_stop=never) is True
    assert _held(groups) == "B"
    assert _turns(groups, 3) == ["B", "B", "M"]
    _release_held(groups)


@pytest.mark.parametrize("hard_max", [4, 12])
def test_a_wide_aged_maintenance_head_holds_back_the_background_until_it_fits(
    hard_max: int,
) -> None:
    pool, clock = _ageing_pool(hard_max=hard_max, budget=2)
    holders = [
        acquire_on_own_thread(pool, WorkLevel.BULK, source="import_folder", should_stop=never)
        for _ in range(2)
    ]
    bulk = list(_enqueue(pool, WorkLevel.BULK, "upload_check", 5))
    wide = _wide(pool, WorkLevel.MAINTENANCE, "identity")
    pool.evaluate()
    clock.now += work_pool.AGEING_S
    holders[0].release()
    assert pool.running == 1
    assert all(request.slot is None for request in bulk)
    assert wide.slot is None
    holders[1].release()
    # Rule (b): the wide head runs alone.
    assert wide.slot is not None
    assert pool.running == WIDE_DECODE_SLOTS
    assert all(request.slot is None for request in bulk)
    wide.slot.release()
    assert pool.running == 2
    for request in bulk[:2]:
        must(request.slot).release()


@pytest.mark.parametrize("hard_max", [1, 12])
def test_an_ageing_turn_never_displaces_interactive_work(hard_max: int) -> None:
    pool, clock = _ageing_pool(hard_max=hard_max)
    holder = must(pool.acquire(WorkLevel.INTERACTIVE, source="tag_edit", should_stop=never))
    groups = {
        "B": list(_enqueue(pool, WorkLevel.BULK, "upload_check", 5)),
        "M": list(_enqueue(pool, WorkLevel.MAINTENANCE, "identity", 3)),
        "T": list(_enqueue(pool, WorkLevel.INTERACTIVE, "conversion", 1)),
    }
    pool.evaluate()
    assert pool.running == 1
    clock.now += work_pool.AGEING_S
    holder.release()
    assert _held(groups) == "T"
    assert _turns(groups, 2) == ["M", "B"]
    _release_held(groups)


@pytest.mark.parametrize("hard_max", [1, 12])
def test_hand_walked_queue_four_an_ageing_turn_due_while_a_reweigh_waits(hard_max: int) -> None:
    pool, clock = _ageing_pool(hard_max=hard_max)
    a = must(pool.acquire(WorkLevel.BULK, source="upload_check", should_stop=never))
    groups = {
        "W": list(_enqueue(pool, WorkLevel.BULK, "import_folder", 2)),
        "I": list(_enqueue(pool, WorkLevel.MAINTENANCE, "identity", 2)),
    }
    pool.evaluate()
    clock.now += work_pool.AGEING_S
    # Case three: the turn is due at the evaluation where A's request waits.
    assert a.reweigh(WIDE_DECODE_SLOTS, should_stop=never) is True
    assert a.count == WIDE_DECODE_SLOTS
    assert pool.running == WIDE_DECODE_SLOTS
    assert all(r.slot is None for rs in groups.values() for r in rs)
    a.release()
    # The turn takes the next background grant.
    assert _held(groups) == "I"
    assert _turns(groups, 1) == ["W"]
    _release_held(groups)


def test_a_submitted_function_runs_only_after_a_grant_on_a_pool_thread() -> None:
    pool = polling_pool(1, budget=1)
    holder = must(pool.acquire(WorkLevel.BULK, source="upload_check", should_stop=never))
    seen = {}

    def job(slot: Slot, first: int, second: int) -> int:
        seen["thread"] = threading.current_thread()
        seen["slot"] = (slot.level, slot.source, slot.count, slot.released)
        return first + second

    future = pool.submit(WorkLevel.BULK, job, 2, 3, source="warmup")
    assert waiting_requests(pool) == 1
    assert seen == {}
    assert not future.done()
    holder.release()
    assert future.result(timeout=5) == 5
    assert seen["thread"] is not threading.current_thread()
    assert seen["slot"] == (WorkLevel.BULK, "warmup", 1, False)
    assert pool.running == 0
    assert pool._finished["warmup"] == 1


def test_a_raising_submitted_function_frees_its_slot_and_its_future_holds_the_error() -> None:
    pool = polling_pool(1, budget=1)
    error = RuntimeError("the conversion broke")

    def job(slot: Slot) -> NoReturn:
        raise error

    future = pool.submit(WorkLevel.INTERACTIVE, job, source="conversion")
    assert future.exception(timeout=5) is error
    assert pool.running == 0
    assert pool._finished["conversion"] == 1
    # The freed slot is granted again.
    assert (
        pool.submit(WorkLevel.BULK, lambda slot: "next", source="warmup").result(timeout=5)
        == "next"
    )


@pytest.mark.parametrize("hard_max", [1, 12])
def test_no_job_thread_is_started_under_the_pools_lock(
    monkeypatch: pytest.MonkeyPatch, hard_max: int
) -> None:
    pool = polling_pool(hard_max, budget=0)
    real_start = threading.Thread.start
    lock_held = []

    def start(thread: threading.Thread) -> None:
        if thread.name.startswith("work-pool-"):
            free = pool._cond.acquire(blocking=False)
            if free:
                pool._cond.release()
            lock_held.append(not free)
        real_start(thread)

    monkeypatch.setattr(threading.Thread, "start", start)
    let_go = threading.Event()
    futures = [
        pool.submit(WorkLevel.BULK, lambda slot: let_go.wait(5), source="warmup") for _ in range(2)
    ]
    # Granted by a budget change, and the second by the first job's release
    # where the hard maximum allows only one.
    pool.set_budget(2)
    let_go.set()
    assert [future.result(timeout=5) for future in futures] == [True, True]
    assert lock_held == [False, False]
    assert pool.running == 0


@pytest.mark.parametrize("hard_max", [1, 12])
def test_a_job_whose_thread_cannot_start_fails_its_future_and_frees_its_slot(
    monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture, hard_max: int
) -> None:
    pool = polling_pool(hard_max, budget=1)
    real_start = threading.Thread.start
    error = RuntimeError("can't start new thread")
    failed = []

    def start(thread: threading.Thread) -> None:
        if thread.name.startswith("work-pool-") and not failed:
            failed.append(thread)
            raise error
        real_start(thread)

    monkeypatch.setattr(threading.Thread, "start", start)
    before = pool.running
    with caplog.at_level("ERROR", logger=work_pool.__name__):
        future = pool.submit(WorkLevel.BULK, lambda slot: "never", source="warmup")
        assert future.exception(timeout=5) is error
    assert pool.running == before
    assert pool._finished["warmup"] == 0
    assert [r.getMessage() for r in caplog.records if r.levelname == "ERROR"] == [
        "work pool: a warmup job could not be started (RuntimeError)"
    ]
    assert (
        pool.submit(WorkLevel.BULK, lambda slot: "next", source="warmup").result(timeout=5)
        == "next"
    )
    assert pool.running == before


def test_a_job_cancelled_before_its_failed_start_does_not_stop_the_other_starts(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    pool = polling_pool(12, budget=0)
    real_start = threading.Thread.start
    error = RuntimeError("can't start new thread")
    futures = [
        pool.submit(WorkLevel.BULK, lambda slot: "first", source="warmup"),
        pool.submit(WorkLevel.BULK, lambda slot: "second", source="warmup"),
    ]
    failed = []

    def start(thread: threading.Thread) -> None:
        if thread.name.startswith("work-pool-") and not failed:
            failed.append(thread)
            # The caller cancels the granted job while its thread is not yet started.
            assert futures[0].cancel()
            raise error
        real_start(thread)

    monkeypatch.setattr(threading.Thread, "start", start)
    # Both are granted by the budget change; the first start fails after its cancel.
    pool.set_budget(2)
    assert futures[0].cancelled()
    assert futures[1].result(timeout=5) == "second"
    wait_until(lambda: pool.running == 0)


# The SystemExit is raised again in the job's own thread, as it should be.
@pytest.mark.filterwarnings("ignore::pytest.PytestUnhandledThreadExceptionWarning")
@pytest.mark.parametrize("hard_max", [1, 12])
def test_a_job_raising_system_exit_resolves_its_future_and_frees_its_slot(hard_max: int) -> None:
    pool = polling_pool(hard_max, budget=1)
    job_thread = []

    def job(slot: object) -> NoReturn:
        job_thread.append(threading.current_thread())
        raise SystemExit(3)

    future = pool.submit(WorkLevel.BULK, job, source="warmup")
    assert isinstance(future.exception(timeout=5), SystemExit)
    job_thread[0].join(timeout=5)  # the re-raise surfaces here, not in a later test
    assert not job_thread[0].is_alive()
    wait_until(lambda: pool.running == 0)
    assert pool._finished["warmup"] == 1
    assert (
        pool.submit(WorkLevel.BULK, lambda slot: "next", source="warmup").result(timeout=5)
        == "next"
    )


def test_close_cancels_the_queued_submitted_jobs_and_not_the_running_one() -> None:
    pool = polling_pool(1, budget=1)
    started, finish = threading.Event(), threading.Event()
    called = []

    def long_job(slot: object) -> str:
        started.set()
        finish.wait(5)
        return "done"

    running = pool.submit(WorkLevel.BULK, long_job, source="warmup")
    assert started.wait(5)
    queued = [pool.submit(WorkLevel.BULK, called.append, source="conversion") for _ in range(2)]
    pool.close()
    assert all(future.cancelled() for future in queued)
    assert not running.cancelled()
    late = pool.submit(WorkLevel.BULK, called.append, source="warmup")
    assert late.cancelled()
    finish.set()
    assert running.result(timeout=5) == "done"
    assert called == []
    assert waiting_requests(pool) == 0
    assert pool.running == 0


def test_wait_idle_is_true_only_when_nothing_waits_and_nothing_runs() -> None:
    pool = polling_pool(1, budget=0)
    assert pool.wait_idle(0) is True
    request = _enqueue(pool, WorkLevel.BULK, "warmup", 1)[0]
    # One waits and nothing runs: at budget zero bulk work is not granted.
    assert pool.running == 0
    assert pool.wait_idle(0.02) is False
    # Nothing waits and one runs.
    pool.set_budget(1)
    assert pool.running == 1
    assert waiting_requests(pool) == 0
    assert pool.wait_idle(0.02) is False
    must(request.slot).release()
    assert pool.wait_idle(0) is True


def test_wait_idle_waits_for_the_last_submitted_job_to_end() -> None:
    pool = polling_pool(1, budget=1)
    let_go = threading.Event()
    future = pool.submit(WorkLevel.BULK, lambda slot: let_go.wait(5), source="warmup")
    assert pool.wait_idle(0.02) is False
    threading.Thread(target=let_go.set, daemon=True).start()
    assert pool.wait_idle(5) is True
    assert pool.running == 0
    assert future.result(timeout=5) is True


@pytest.mark.parametrize("hard_max", [1, 12])
def test_only_finished_releases_count_in_the_snapshot(hard_max: int) -> None:
    pool = polling_pool(hard_max, budget=1)
    must(pool.acquire(WorkLevel.BULK, source="identity", should_stop=never)).release()
    must(pool.acquire(WorkLevel.BULK, source="identity", should_stop=never)).release(finished=True)
    slot = must(pool.acquire(WorkLevel.MAINTENANCE, source="warmup", should_stop=never))
    slot.release(finished=True)
    slot.release(finished=True)
    finished = pool.snapshot().finished
    assert finished["identity"] == 1
    assert finished["warmup"] == 1
    assert finished["conversion"] == 0


@pytest.mark.parametrize("hard_max", [1, 12])
def test_seconds_at_zero_follow_the_clock_only_while_the_budget_is_zero(hard_max: int) -> None:
    pool, clock = _ageing_pool(hard_max=hard_max, budget=1)
    clock.now += 100
    assert pool.snapshot().seconds_at_zero == 0
    pool.set_budget(0)
    clock.now += 30
    assert pool.snapshot().seconds_at_zero == 30
    clock.now += 10
    pool.set_budget(0)
    clock.now += 5
    pool.set_budget(1)
    assert pool.snapshot().seconds_at_zero == 45
    clock.now += 200
    pool.set_budget(2)
    clock.now += 50
    assert pool.snapshot().seconds_at_zero == 45


@pytest.mark.parametrize("hard_max", [4, 12])
def test_the_snapshot_counts_running_and_waiting_by_level_and_source_and_is_a_copy(
    hard_max: int,
) -> None:
    pool = polling_pool(hard_max, budget=3)
    wide = must(
        pool.acquire(
            WorkLevel.BULK, source="upload_import", should_stop=never, slots=WIDE_DECODE_SLOTS
        )
    )
    tag = acquire_on_own_thread(pool, WorkLevel.INTERACTIVE, source="tag_edit", should_stop=never)
    _enqueue(pool, WorkLevel.BULK, "upload_check", 2)
    _enqueue(pool, WorkLevel.MAINTENANCE, "identity", 1)
    snap = pool.snapshot()
    assert snap.budget == 3
    assert snap.base_budget == 3
    assert snap.hard_maximum == hard_max
    assert snap.adaptive is False
    assert snap.running == {
        WorkLevel.INTERACTIVE: 1,
        WorkLevel.BULK: WIDE_DECODE_SLOTS,
        WorkLevel.MAINTENANCE: 0,
    }
    assert snap.waiting[(WorkLevel.BULK, "upload_check")] == 2
    assert snap.waiting[(WorkLevel.MAINTENANCE, "identity")] == 1
    assert snap.waiting[(WorkLevel.BULK, "identity")] == 0
    pool.set_budget(1)
    tag.release(finished=True)
    wide.release(finished=True)
    assert snap.budget == 3
    assert snap.running[WorkLevel.INTERACTIVE] == 1
    assert snap.running[WorkLevel.BULK] == WIDE_DECODE_SLOTS
    assert snap.waiting[(WorkLevel.BULK, "upload_check")] == 2
    assert snap.finished["tag_edit"] == 0
    later = pool.snapshot()
    assert later.budget == 1
    assert later.base_budget == 3
    assert later.running[WorkLevel.INTERACTIVE] == 0
    assert later.running[WorkLevel.BULK] == 1
    assert later.waiting[(WorkLevel.BULK, "upload_check")] == 1
    assert later.finished["tag_edit"] == 1
    with pytest.raises(dataclasses.FrozenInstanceError):
        later.budget = 2


def test_users_never_served_come_first_in_id_order_then_the_least_recently_served() -> None:
    turns = work_pool.UserTurns()

    assert turns.order([7, 3, 5]) == [3, 5, 7]

    turns.served(5)
    turns.served(3)

    assert turns.order([3, 5, 7, 9]) == [7, 9, 5, 3]

    turns.served(5)

    assert turns.order([3, 5, 7]) == [7, 3, 5]


def test_two_threads_calling_order_and_served_with_no_lock_of_the_tests_stay_consistent() -> None:
    turns = work_pool.UserTurns()
    cycles = ([1, 2, 3], [11, 12, 13])
    calls = 4000
    barrier = threading.Barrier(2)
    served_count = [0, 0]
    errors = []

    def worker(index: int) -> None:
        mine, other = cycles[index], cycles[1 - index]
        try:
            barrier.wait(timeout=10)
            for n in range(calls):
                # The other thread serves its users in a fixed cycle while this
                # one reads them: whatever the interleaving, the answer is one
                # state of that cycle, each user exactly once.
                ordered = turns.order(other)
                rotations = [other[k:] + other[:k] for k in range(len(other))]
                if ordered not in rotations:
                    errors.append(ordered)
                turns.served(mine[n % len(mine)])
                served_count[index] += 1
        except BaseException as error:  # noqa: BLE001 - reported by the assertion below
            errors.append(error)

    threads = [threading.Thread(target=worker, args=(i,)) for i in range(2)]
    # A very short switch interval makes the two threads interleave inside the
    # calls; a class with no lock of its own would answer a torn order.
    interval = sys.getswitchinterval()
    sys.setswitchinterval(1e-6)
    try:
        for t in threads:
            t.start()
        for t in threads:
            t.join(timeout=60)
    finally:
        sys.setswitchinterval(interval)

    assert errors == []
    assert served_count == [calls, calls]
    # Every serve was counted once, and no two users share a serve number.
    assert turns._serves == 2 * calls
    assert len(set(turns._served.values())) == len(turns._served) == 6
    assert turns.order([1, 2, 3, 11, 12, 13]) == sorted(
        [1, 2, 3, 11, 12, 13], key=lambda owner: turns._served[owner]
    )
