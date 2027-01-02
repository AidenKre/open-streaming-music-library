import io
import logging
import threading
import time
import tokenize
from collections.abc import Callable
from pathlib import Path
from typing import NoReturn, Self, cast

import pytest

from app.services import work_pool
from app.services.work_budget import base_budget, hard_maximum
from app.services.work_pool import (
    BUSY_RETRY_S,
    SOURCES,
    WIDE_DECODE_SLOTS,
    LevelOf,
    Slot,
    SourceLevel,
    Stop,
    WorkLevel,
    WorkPool,
    needs_wide_decode,
)
from tests.conftest import acquire_on_own_thread
from tests.rows import must


def _warnings(caplog: pytest.LogCaptureFixture) -> list[str]:
    return [r.getMessage() for r in caplog.records if r.levelno == logging.WARNING]


@pytest.mark.parametrize(
    "affinity_cores, cpu_count_answer, setting, expected",
    [
        (1, 12, None, 1),
        (4, 12, None, 4),
        (12, 12, None, 12),
        (1, None, None, 1),
        (8, 12, 3, 3),
        (8, 12, 1, 1),
    ],
)
def test_hard_maximum_table(
    affinity_cores: int, cpu_count_answer: int | None, setting: int | None, expected: int
) -> None:
    result = hard_maximum(
        setting,
        affinity=lambda: set(range(affinity_cores)),
        cpu_count=lambda: cpu_count_answer,
    )
    assert result == expected


def test_hard_maximum_without_affinity_function_uses_cpu_count(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    import os

    monkeypatch.delattr(os, "sched_getaffinity", raising=False)
    assert hard_maximum(None, cpu_count=lambda: 6) == 6
    assert hard_maximum(None, cpu_count=lambda: None) == 1


def test_hard_maximum_defaults_to_the_real_affinity_where_it_exists() -> None:
    import os

    if not hasattr(os, "sched_getaffinity"):
        pytest.skip("no sched_getaffinity on this platform")
    assert hard_maximum(None) == max(1, len(os.sched_getaffinity(0)))


def test_empty_affinity_answer_gives_one() -> None:
    assert hard_maximum(None, affinity=set) == 1


def test_cpu_max_lowers_the_result() -> None:
    assert hard_maximum(None, affinity=lambda: set(range(8)), cpu_max=lambda: 2) == 2


def test_cpu_max_above_the_cores_does_not_raise_the_result() -> None:
    assert hard_maximum(None, affinity=lambda: set(range(2)), cpu_max=lambda: 8) == 2


def test_cpu_max_none_changes_nothing() -> None:
    assert hard_maximum(None, affinity=lambda: set(range(5)), cpu_max=lambda: None) == 5


def test_setting_above_detected_count_is_clamped_and_warned_once(
    caplog: pytest.LogCaptureFixture,
) -> None:
    with caplog.at_level(logging.WARNING, logger="uvicorn.error"):
        result = hard_maximum(16, affinity=lambda: set(range(4)))
    assert result == 4
    assert _warnings(caplog) == ["WORK_POOL_MAX_SLOTS=16 is above the 4 usable cores; using 4"]


def test_setting_above_the_cpu_max_lowered_count_is_clamped(
    caplog: pytest.LogCaptureFixture,
) -> None:
    with caplog.at_level(logging.WARNING, logger="uvicorn.error"):
        result = hard_maximum(6, affinity=lambda: set(range(8)), cpu_max=lambda: 2)
    assert result == 2
    assert _warnings(caplog) == ["WORK_POOL_MAX_SLOTS=6 is above the 2 usable cores; using 2"]


def test_setting_within_the_count_logs_nothing(caplog: pytest.LogCaptureFixture) -> None:
    with caplog.at_level(logging.WARNING, logger="uvicorn.error"):
        assert hard_maximum(4, affinity=lambda: set(range(4))) == 4
    assert _warnings(caplog) == []


@pytest.mark.parametrize("hard_max, expected", [(1, 1), (2, 1), (3, 2), (8, 7), (12, 11)])
def test_base_budget_default_is_one_less_than_the_maximum_and_at_least_one(
    hard_max: int, expected: int, caplog: pytest.LogCaptureFixture
) -> None:
    with caplog.at_level(logging.WARNING, logger="uvicorn.error"):
        assert base_budget(None, hard_max) == expected
    assert _warnings(caplog) == []


def test_base_budget_setting_within_the_maximum_is_used(caplog: pytest.LogCaptureFixture) -> None:
    with caplog.at_level(logging.WARNING, logger="uvicorn.error"):
        assert base_budget(3, 8) == 3
        assert base_budget(8, 8) == 8
    assert _warnings(caplog) == []


def test_base_budget_above_the_maximum_is_clamped_and_warned_once(
    caplog: pytest.LogCaptureFixture,
) -> None:
    with caplog.at_level(logging.WARNING, logger="uvicorn.error"):
        result = base_budget(8, 1)
    assert result == 1
    assert _warnings(caplog) == [
        "WORK_POOL_SLOTS=8 is above the work pool's maximum of 1 slots; using 1"
    ]


@pytest.mark.parametrize("codec", ["flac", "alac", None])
def test_wide_codecs_need_the_wide_decode(codec: str | None) -> None:
    assert needs_wide_decode(codec) is True


@pytest.mark.parametrize("codec", ["pcm_s16le", "wav", "mp3", "aac"])
def test_other_codecs_do_not_need_the_wide_decode(codec: str) -> None:
    assert needs_wide_decode(codec) is False


def test_constants_and_members_are_those_of_the_sheet() -> None:
    assert WIDE_DECODE_SLOTS == 3
    assert BUSY_RETRY_S == 5.0
    assert [(m.name, m.value) for m in WorkLevel] == [
        ("INTERACTIVE", "interactive"),
        ("BULK", "bulk"),
        ("MAINTENANCE", "maintenance"),
    ]
    assert WorkLevel.BULK == "bulk"
    assert SOURCES == (
        "upload_check",
        "upload_import",
        "identity",
        "import_folder",
        "warmup",
        "conversion",
        "tag_edit",
        "batch_edit",
        "settle_check",
        "cover_art",
        "upload_cover",
    )


def test_the_weight_three_is_written_only_as_the_named_constant() -> None:
    source = Path(work_pool.__file__).read_text()
    lines_with_three = [
        tok.start[0]
        for tok in tokenize.generate_tokens(io.StringIO(source).readline)
        if tok.type == tokenize.NUMBER and tok.string == "3"
    ]
    text = source.splitlines()
    assert [text[n - 1].strip() for n in lines_with_three] == ["WIDE_DECODE_SLOTS = 3"]


def _never() -> bool:
    return False


def _pool(hard_max: int, budget: int | None = None) -> WorkPool:
    return WorkPool(
        hard_maximum=hard_max,
        base_budget=base_budget(None, hard_max) if budget is None else budget,
        stop_poll_s=0.01,
    )


def _wait_until(predicate: Callable[[], bool], timeout_s: float = 5.0) -> None:
    deadline = time.monotonic() + timeout_s
    while not predicate():
        assert time.monotonic() < deadline, "condition not reached in time"
        threading.Event().wait(0.002)


def _waiting(pool: WorkPool) -> int:
    return sum(len(q) for queues in pool._queues.values() for q in queues.values())


class _Waiter:
    """A thread that asks the pool for a slot and holds it until told to let go."""

    def __init__(
        self,
        pool: WorkPool,
        name: str,
        order: list[str],
        *,
        source: str = "upload_check",
        level: WorkLevel | LevelOf = WorkLevel.BULK,
        slots: int = 1,
    ) -> None:
        self.slot: Slot | None = None
        self.let_go = threading.Event()
        self.stop = threading.Event()

        def run() -> None:
            slot = pool.acquire(level, source=source, should_stop=self.stop.is_set, slots=slots)
            if slot is None:
                return
            self.slot = slot
            order.append(name)
            self.let_go.wait(5)
            slot.release()

        self.thread = threading.Thread(target=run, daemon=True)

    def start(self) -> Self:
        self.thread.start()
        return self

    def end(self) -> None:
        self.stop.set()
        self.let_go.set()
        self.thread.join(5)


@pytest.mark.parametrize("hard_max", [1, 12])
def test_never_more_slots_held_than_the_budget(hard_max: int) -> None:
    pool = _pool(hard_max)
    held = [
        acquire_on_own_thread(pool, WorkLevel.BULK, source="upload_check", should_stop=_never)
        for _ in range(pool.budget)
    ]
    assert pool.running == pool.budget
    order = []
    extra = _Waiter(pool, "extra", order).start()
    try:
        _wait_until(lambda: _waiting(pool) == 1)
        assert order == []
        assert pool.running == pool.budget
        held[0].release()
        _wait_until(lambda: order == ["extra"])
        assert pool.running == pool.budget
    finally:
        extra.end()
        for slot in held:
            slot.release()
    assert pool.running == 0


@pytest.mark.parametrize("hard_max", [1, 12])
def test_a_second_release_is_harmless(hard_max: int) -> None:
    pool = _pool(hard_max)
    first = must(pool.acquire(WorkLevel.BULK, source="identity", should_stop=_never))
    other = (
        acquire_on_own_thread(pool, WorkLevel.BULK, source="identity", should_stop=_never)
        if pool.budget > 1
        else None
    )
    first.release()
    first.release()
    assert first.released is True
    assert pool.running == (1 if other is not None else 0)
    if other is not None:
        other.release()
    assert pool.running == 0


@pytest.mark.parametrize("hard_max", [1, 12])
def test_a_job_raising_inside_its_slot_frees_the_slot(hard_max: int) -> None:
    pool = _pool(hard_max)
    slot = must(pool.acquire(WorkLevel.BULK, source="warmup", should_stop=_never))
    with pytest.raises(RuntimeError), slot:
        raise RuntimeError("the job failed")
    assert slot.released is True
    assert pool.running == 0
    again = pool.acquire(WorkLevel.BULK, source="warmup", should_stop=_never)
    assert again is not None
    again.release()


@pytest.mark.parametrize("hard_max", [1, 12])
def test_within_one_source_the_longest_waiting_request_goes_first(hard_max: int) -> None:
    pool = _pool(hard_max, budget=1)
    holder = must(pool.acquire(WorkLevel.BULK, source="upload_check", should_stop=_never))
    order = []
    first = _Waiter(pool, "first", order).start()
    second = None
    try:
        _wait_until(lambda: _waiting(pool) == 1)
        second = _Waiter(pool, "second", order).start()
        _wait_until(lambda: _waiting(pool) == 2)
        holder.release()
        _wait_until(lambda: order == ["first"])
        assert pool.running == 1
        first.let_go.set()
        _wait_until(lambda: order == ["first", "second"])
    finally:
        first.end()
        if second is not None:
            second.end()
    assert pool.running == 0


@pytest.mark.parametrize("hard_max", [1, 12])
def test_an_unknown_source_raises(hard_max: int) -> None:
    pool = _pool(hard_max)
    with pytest.raises(ValueError):
        pool.acquire(WorkLevel.BULK, source="someone", should_stop=_never)
    assert pool.running == 0
    assert _waiting(pool) == 0


@pytest.mark.parametrize("hard_max", [1, 12])
def test_a_finished_release_is_counted_for_its_source(hard_max: int) -> None:
    pool = _pool(hard_max)
    plain = must(pool.acquire(WorkLevel.BULK, source="conversion", should_stop=_never))
    plain.release()
    assert pool._finished["conversion"] == 0
    done = must(pool.acquire(WorkLevel.BULK, source="conversion", should_stop=_never))
    done.release(finished=True)
    done.release(finished=True)
    assert pool._finished["conversion"] == 1
    assert pool._finished["identity"] == 0


@pytest.mark.parametrize("hard_max", [1, 12])
def test_a_finished_release_is_counted_for_its_source_and_level(hard_max: int) -> None:
    pool = _pool(hard_max)
    must(pool.acquire(WorkLevel.INTERACTIVE, source="upload_check", should_stop=_never)).release(
        finished=True
    )
    for _ in range(2):
        must(pool.acquire(WorkLevel.BULK, source="upload_check", should_stop=_never)).release(
            finished=True
        )
    must(pool.acquire(WorkLevel.BULK, source="upload_check", should_stop=_never)).release()

    snapshot = pool.snapshot()
    assert snapshot.finished_by_level["upload_check/interactive"] == 1
    assert snapshot.finished_by_level["upload_check/bulk"] == 2
    assert snapshot.finished["upload_check"] == 3


def _queue(
    pool: WorkPool,
    order: list[str],
    waiters: dict[str, _Waiter],
    name: str,
    level: WorkLevel | LevelOf,
    source: str,
    slots: int = 1,
) -> _Waiter:
    """Start a waiter and return once its request is queued or granted."""
    before = _waiting(pool) + len(order)
    waiter = _Waiter(pool, name, order, source=source, level=level, slots=slots).start()
    waiters[name] = waiter
    _wait_until(lambda: _waiting(pool) + len(order) == before + 1)
    return waiter


def _let_go(pool: WorkPool, waiters: dict[str, _Waiter], name: str) -> None:
    waiters[name].let_go.set()
    _wait_until(lambda: must(waiters[name].slot).released)


def _end_all(waiters: dict[str, _Waiter]) -> None:
    for waiter in waiters.values():
        waiter.end()


@pytest.mark.parametrize("hard_max", [1, 12])
def test_one_interactive_job_runs_beside_background_work_but_never_a_second(hard_max: int) -> None:
    pool = _pool(hard_max, budget=1)
    background = must(pool.acquire(WorkLevel.BULK, source="upload_check", should_stop=_never))
    order, waiters = [], {}
    try:
        _queue(pool, order, waiters, "edit", WorkLevel.INTERACTIVE, "tag_edit")
        _wait_until(lambda: order == ["edit"])
        assert pool.running == 2
        _queue(pool, order, waiters, "edit2", WorkLevel.INTERACTIVE, "tag_edit")
        assert order == ["edit"]
        assert _waiting(pool) == 1
        assert pool.running == 2
        _let_go(pool, waiters, "edit")
        _wait_until(lambda: order == ["edit", "edit2"])
    finally:
        _end_all(waiters)
        background.release()
    assert pool.running == 0


@pytest.mark.parametrize("hard_max", [1, 12])
def test_one_interactive_job_runs_at_budget_zero_but_never_a_second(hard_max: int) -> None:
    pool = _pool(hard_max, budget=0)
    order, waiters = [], {}
    try:
        _queue(pool, order, waiters, "first", WorkLevel.INTERACTIVE, "conversion")
        _wait_until(lambda: order == ["first"])
        assert pool.running == 1
        _queue(pool, order, waiters, "second", WorkLevel.INTERACTIVE, "conversion")
        assert order == ["first"]
        assert pool.running == 1
        _let_go(pool, waiters, "first")
        _wait_until(lambda: order == ["first", "second"])
    finally:
        _end_all(waiters)
    assert pool.running == 0


@pytest.mark.parametrize("hard_max, budget", [(1, 1), (12, 2)])
def test_a_job_wider_than_the_budget_runs_alone(hard_max: int, budget: int) -> None:
    pool = _pool(hard_max, budget=budget)
    order, waiters = [], {}
    try:
        _queue(pool, order, waiters, "wide", WorkLevel.BULK, "upload_check", WIDE_DECODE_SLOTS)
        _wait_until(lambda: order == ["wide"])
        assert pool.running == WIDE_DECODE_SLOTS
        _queue(pool, order, waiters, "narrow", WorkLevel.BULK, "upload_check")
        _queue(pool, order, waiters, "hash", WorkLevel.MAINTENANCE, "identity")
        assert order == ["wide"]
        assert pool.running == WIDE_DECODE_SLOTS
        _let_go(pool, waiters, "wide")
        # One evaluation may grant both at a budget of 2, and their threads then
        # report in any order: only the set of those run after the wide job is
        # asserted here; the level order is proven at budget 1 below.
        _wait_until(lambda: "narrow" in order)
        _let_go(pool, waiters, "narrow")
        _wait_until(lambda: len(order) == 3)
        assert order[0] == "wide"
        assert set(order[1:]) == {"narrow", "hash"}
    finally:
        _end_all(waiters)
    assert pool.running == 0


@pytest.mark.parametrize("hard_max", [1, 12])
def test_after_a_wide_job_bulk_is_granted_before_maintenance(hard_max: int) -> None:
    pool = _pool(hard_max, budget=1)
    order, waiters = [], {}
    try:
        _queue(pool, order, waiters, "wide", WorkLevel.BULK, "upload_check", WIDE_DECODE_SLOTS)
        _wait_until(lambda: order == ["wide"])
        _queue(pool, order, waiters, "hash", WorkLevel.MAINTENANCE, "identity")
        _queue(pool, order, waiters, "narrow", WorkLevel.BULK, "upload_check")
        assert order == ["wide"]
        _let_go(pool, waiters, "wide")
        # At budget 1 only one request is granted at a time, so the report order
        # is the grant order: bulk first, though maintenance asked earlier.
        _wait_until(lambda: order == ["wide", "narrow"])
        assert pool.running == 1
        assert _waiting(pool) == 1
        _let_go(pool, waiters, "narrow")
        _wait_until(lambda: order == ["wide", "narrow", "hash"])
    finally:
        _end_all(waiters)
    assert pool.running == 0


def test_nothing_passes_a_waiting_wide_head() -> None:
    pool = _pool(12, budget=11)
    held = [
        acquire_on_own_thread(pool, WorkLevel.BULK, source="upload_check", should_stop=_never)
        for _ in range(11)
    ]
    order, waiters = [], {}
    try:
        _queue(pool, order, waiters, "wide", WorkLevel.BULK, "upload_check", WIDE_DECODE_SLOTS)
        _queue(pool, order, waiters, "narrow1", WorkLevel.BULK, "upload_check")
        _queue(pool, order, waiters, "narrow2", WorkLevel.BULK, "upload_check")
        held[0].release()
        held[1].release()
        assert pool.running == 9
        assert _waiting(pool) == 3
        held[2].release()
        _wait_until(lambda: order == ["wide"])
        assert pool.running == 11
        assert _waiting(pool) == 2
    finally:
        _end_all(waiters)
        for slot in held:
            slot.release()
    assert pool.running == 0


@pytest.mark.parametrize("hard_max", [1, 12])
def test_a_refused_request_stops_the_evaluation(hard_max: int) -> None:
    pool = _pool(hard_max, budget=min(2, hard_max))
    holder = must(pool.acquire(WorkLevel.BULK, source="upload_check", should_stop=_never))
    order, waiters = [], {}
    try:
        _queue(pool, order, waiters, "wide", WorkLevel.BULK, "upload_check", WIDE_DECODE_SLOTS)
        _queue(pool, order, waiters, "narrow", WorkLevel.BULK, "upload_check")
        _queue(pool, order, waiters, "hash", WorkLevel.MAINTENANCE, "identity")
        pool.evaluate()
        assert order == []
        assert pool.running == 1
        assert _waiting(pool) == 3
    finally:
        _end_all(waiters)
        holder.release()
    assert pool.running == 0


def test_hand_walked_queue_one_at_budget_one() -> None:
    pool = _pool(1)
    assert pool.budget == 1
    holder = must(pool.acquire(WorkLevel.INTERACTIVE, source="conversion", should_stop=_never))
    order, waiters = [], {}
    try:
        _queue(pool, order, waiters, "A", WorkLevel.BULK, "upload_check")
        _queue(pool, order, waiters, "F", WorkLevel.BULK, "import_folder", WIDE_DECODE_SLOTS)
        _queue(pool, order, waiters, "I1", WorkLevel.MAINTENANCE, "identity")
        _queue(pool, order, waiters, "T", WorkLevel.INTERACTIVE, "tag_edit")
        assert order == []
        holder.release()
        # T by rule (a); the bulk head A is refused and I1 is not looked at.
        _wait_until(lambda: order == ["T"])
        assert pool.running == 1
        _let_go(pool, waiters, "T")
        # A by rule (a); A asks again at once and waits behind F.
        _wait_until(lambda: order == ["T", "A"])
        _queue(pool, order, waiters, "A2", WorkLevel.BULK, "upload_check")
        assert pool.running == 1
        assert order == ["T", "A"]
        _let_go(pool, waiters, "A")
        # F by rule (b), alone.
        _wait_until(lambda: order == ["T", "A", "F"])
        assert pool.running == WIDE_DECODE_SLOTS
        # C by rule (c).
        _queue(pool, order, waiters, "C", WorkLevel.INTERACTIVE, "tag_edit")
        _wait_until(lambda: order == ["T", "A", "F", "C"])
        assert pool.running == WIDE_DECODE_SLOTS + 1
        _let_go(pool, waiters, "F")
        assert order == ["T", "A", "F", "C"]
        _let_go(pool, waiters, "C")
        _wait_until(lambda: order == ["T", "A", "F", "C", "A2"])
        # I1 still waits while bulk work runs.
        assert pool.running == 1
        assert _waiting(pool) == 1
    finally:
        _end_all(waiters)
    assert pool.running == 0


def test_hand_walked_queue_two_at_budget_zero() -> None:
    pool = _pool(1, budget=0)
    order, waiters = [], {}
    try:
        _queue(pool, order, waiters, "V1", WorkLevel.INTERACTIVE, "conversion")
        _queue(pool, order, waiters, "V2", WorkLevel.INTERACTIVE, "conversion")
        _queue(pool, order, waiters, "T", WorkLevel.INTERACTIVE, "tag_edit")
        _queue(pool, order, waiters, "A", WorkLevel.BULK, "upload_check")
        _queue(pool, order, waiters, "I1", WorkLevel.MAINTENANCE, "identity")
        # V1 by rule (c); no other interactive request while it runs, bulk not looked at.
        _wait_until(lambda: order == ["V1"])
        assert pool.running == 1
        assert _waiting(pool) == 4
        _let_go(pool, waiters, "V1")
        _wait_until(lambda: order == ["V1", "T"])
        assert pool.running == 1
        _let_go(pool, waiters, "T")
        _wait_until(lambda: order == ["V1", "T", "V2"])
        assert pool.running == 1
        _let_go(pool, waiters, "V2")
        # A and I1 are never granted at budget 0.
        assert order == ["V1", "T", "V2"]
        assert pool.running == 0
        assert _waiting(pool) == 2
    finally:
        _end_all(waiters)
    assert pool.running == 0


@pytest.mark.parametrize("hard_max", [1, 12])
def test_a_budget_below_running_stops_nothing_and_starts_no_bulk_job(hard_max: int) -> None:
    pool = _pool(hard_max, budget=1)
    running = must(pool.acquire(WorkLevel.BULK, source="upload_check", should_stop=_never))
    order, waiters = [], {}
    try:
        pool.set_budget(0)
        assert pool.budget == 0
        assert running.released is False
        assert pool.running == 1
        _queue(pool, order, waiters, "bulk", WorkLevel.BULK, "import_folder")
        assert order == []
        _queue(pool, order, waiters, "edit", WorkLevel.INTERACTIVE, "tag_edit")
        _wait_until(lambda: order == ["edit"])
        assert pool.running == 2
        _let_go(pool, waiters, "edit")
        running.release()
        assert order == ["edit"]
        assert pool.running == 0
        assert _waiting(pool) == 1
    finally:
        _end_all(waiters)
        running.release()
    assert pool.running == 0


@pytest.mark.parametrize("hard_max", [1, 12])
def test_set_budget_clamps_to_zero_and_to_the_hard_maximum(hard_max: int) -> None:
    pool = _pool(hard_max)
    pool.set_budget(-3)
    assert pool.budget == 0
    pool.set_budget(hard_max + 5)
    assert pool.budget == hard_max
    pool.set_budget(hard_max)
    assert pool.budget == hard_max


@pytest.mark.parametrize("hard_max", [1, 12])
def test_a_raised_budget_grants_a_waiting_request_at_once(hard_max: int) -> None:
    pool = _pool(hard_max, budget=0)
    order, waiters = [], {}
    try:
        _queue(pool, order, waiters, "bulk", WorkLevel.BULK, "upload_check")
        assert pool.running == 0
        pool.set_budget(1)
        # Granted inside set_budget itself: no clock and no later evaluation.
        assert pool.running == 1
        assert _waiting(pool) == 0
        _wait_until(lambda: order == ["bulk"])
    finally:
        _end_all(waiters)
    assert pool.running == 0


def test_hand_walked_queue_three_budget_one_dropping_to_zero_with_a_wide_head() -> None:
    pool = _pool(1)
    assert pool.budget == 1
    x = must(pool.acquire(WorkLevel.BULK, source="upload_check", should_stop=_never))
    order, waiters = [], {}
    try:
        _queue(pool, order, waiters, "F", WorkLevel.BULK, "import_folder", WIDE_DECODE_SLOTS)
        _queue(pool, order, waiters, "A", WorkLevel.BULK, "upload_check")
        assert order == []
        pool.set_budget(0)
        x.release()
        # F is refused ((a) no, (b) needs a budget of at least 1); A is not looked at.
        assert order == []
        assert pool.running == 0
        assert _waiting(pool) == 2
        pool.set_budget(1)
        # F by rule (b), alone.
        _wait_until(lambda: order == ["F"])
        assert pool.running == WIDE_DECODE_SLOTS
        assert _waiting(pool) == 1
    finally:
        _end_all(waiters)
        x.release()
    assert pool.running == 0


class _Level:
    """A level that a test turns while a request waits."""

    def __init__(self, level: WorkLevel | None) -> None:
        self.value: WorkLevel | None = level

    def __call__(self) -> WorkLevel | None:
        return self.value


@pytest.mark.parametrize("hard_max", [1, 12])
def test_a_waiting_request_is_granted_at_the_level_it_has_turned_to(hard_max: int) -> None:
    pool = _pool(hard_max, budget=1)
    holder = must(pool.acquire(WorkLevel.BULK, source="upload_import", should_stop=_never))
    level = _Level(WorkLevel.BULK)
    order, waiters = [], {}
    try:
        _queue(pool, order, waiters, "check", level, "upload_check")
        assert order == []
        level.value = WorkLevel.INTERACTIVE
        assert order == []
        assert pool.running == 1
        pool.evaluate()
        # Granted by rule (c) inside that evaluation, at its new level.
        assert pool.running == 2
        assert _waiting(pool) == 0
        _wait_until(lambda: order == ["check"])
        assert waiters["check"].slot.level is WorkLevel.INTERACTIVE
        assert waiters["check"].slot.source == "upload_check"
    finally:
        _end_all(waiters)
        holder.release()
    assert pool.running == 0


@pytest.mark.parametrize("hard_max", [1, 12])
def test_a_level_answering_none_withdraws_the_request(hard_max: int) -> None:
    pool = _pool(hard_max, budget=0)
    level = _Level(WorkLevel.BULK)
    stop = threading.Event()
    result = []

    def run() -> None:
        result.append(pool.acquire(level, source="upload_check", should_stop=stop.is_set))

    thread = threading.Thread(target=run, daemon=True)
    thread.start()
    try:
        _wait_until(lambda: _waiting(pool) == 1)
        level.value = None
        pool.evaluate()
        _wait_until(lambda: result == [None])
        assert stop.is_set() is False
        assert _waiting(pool) == 0
        assert pool.running == 0
    finally:
        stop.set()
        thread.join(5)


def test_a_level_answering_none_at_the_start_returns_none_at_once() -> None:
    pool = _pool(12)
    assert pool.acquire(lambda: None, source="upload_import", should_stop=_never) is None
    assert _waiting(pool) == 0
    assert pool.running == 0


class _Clock:
    """A monotonic clock that only a test moves."""

    def __init__(self) -> None:
        self.now = 1000.0

    def __call__(self) -> float:
        return self.now


class _Asker:
    """A thread waiting in ``acquire``; ``result`` holds what it returned."""

    def __init__(
        self,
        pool: WorkPool,
        *,
        level: WorkLevel | LevelOf = WorkLevel.BULK,
        should_stop: Stop = _never,
        timeout_s: float | None = None,
    ) -> None:
        self.result: list[Slot | None] = []

        def run() -> None:
            self.result.append(
                pool.acquire(
                    level, source="upload_check", should_stop=should_stop, timeout_s=timeout_s
                )
            )

        self.thread = threading.Thread(target=run, daemon=True)
        self.thread.start()


@pytest.mark.parametrize("hard_max", [1, 12])
def test_a_waiting_request_ends_with_none_when_should_stop_turns_true(hard_max: int) -> None:
    pool = _pool(hard_max, budget=0)
    stop = threading.Event()
    asker = _Asker(pool, should_stop=stop.is_set)
    _wait_until(lambda: _waiting(pool) == 1)
    assert asker.result == []
    stop.set()
    _wait_until(lambda: asker.result == [None])
    asker.thread.join(5)
    assert _waiting(pool) == 0
    assert pool.running == 0
    pool.set_budget(hard_max)
    assert pool.running == 0


@pytest.mark.parametrize("hard_max", [1, 12])
def test_close_wakes_every_waiter_with_none(hard_max: int) -> None:
    pool = _pool(hard_max, budget=0)
    askers = [
        _Asker(pool, level=WorkLevel.BULK),
        _Asker(pool, level=WorkLevel.MAINTENANCE),
        _Asker(pool, level=_Level(WorkLevel.BULK)),
    ]
    _wait_until(lambda: _waiting(pool) == 3)
    pool.close()
    for asker in askers:
        asker.thread.join(5)
        assert asker.result == [None]
    assert _waiting(pool) == 0
    assert pool.running == 0
    pool.set_budget(hard_max)
    assert pool.running == 0


@pytest.mark.parametrize("hard_max", [1, 12])
def test_an_acquire_after_close_returns_none_at_once(hard_max: int) -> None:
    pool = _pool(hard_max)
    pool.close()
    for level in (WorkLevel.INTERACTIVE, WorkLevel.BULK, lambda: WorkLevel.BULK):
        assert pool.acquire(level, source="upload_check", should_stop=_never) is None
    assert _waiting(pool) == 0
    assert pool.running == 0


@pytest.mark.parametrize("hard_max", [1, 12])
def test_a_slot_held_at_close_is_kept_and_releases_cleanly(hard_max: int) -> None:
    pool = _pool(hard_max)
    held = must(pool.acquire(WorkLevel.BULK, source="upload_check", should_stop=_never))
    pool.close()
    # A running job is never interrupted.
    assert held.released is False
    assert pool.running == 1
    held.release()
    assert pool.running == 0


@pytest.mark.parametrize("hard_max", [1, 12])
def test_should_stop_runs_without_the_pool_lock_held(hard_max: int) -> None:
    pool = _pool(hard_max, budget=0)
    evaluated = []

    def should_stop() -> bool:
        # Another thread must be able to take the pool's lock while this runs.
        other = threading.Thread(target=pool.evaluate, daemon=True)
        other.start()
        other.join(2)
        evaluated.append(not other.is_alive())
        return True

    assert pool.acquire(WorkLevel.BULK, source="upload_check", should_stop=should_stop) is None
    assert evaluated and all(evaluated)
    assert _waiting(pool) == 0
    assert pool.running == 0


@pytest.mark.parametrize("hard_max", [1, 12])
def test_a_grant_that_lands_while_should_stop_runs_is_returned(hard_max: int) -> None:
    pool = _pool(hard_max, budget=1)
    held = pool.acquire(WorkLevel.BULK, source="upload_check", should_stop=_never)
    assert held is not None
    result = []

    def should_stop() -> bool:
        # Free the held slot, so the waiting request is granted, then ask to stop.
        held.release()
        return True

    def run() -> None:
        result.append(pool.acquire(WorkLevel.BULK, source="upload_check", should_stop=should_stop))

    asker = threading.Thread(target=run, daemon=True)
    asker.start()
    asker.join(5)
    assert not asker.is_alive(), "acquire did not return"
    slot = result[0]
    assert slot is not None
    assert slot.released is False
    assert pool.running == 1
    assert _waiting(pool) == 0
    slot.release()
    assert pool.running == 0


def _acquire_raising(pool: WorkPool, should_stop: Stop) -> list[RuntimeError]:
    """Ask for a bulk slot on another thread; answers what the call raised."""
    raised = []

    def run() -> None:
        try:
            pool.acquire(WorkLevel.BULK, source="warmup", should_stop=should_stop)
        except RuntimeError as e:
            raised.append(e)

    asker = threading.Thread(target=run, daemon=True)
    asker.start()
    asker.join(5)
    assert not asker.is_alive(), "acquire did not return"
    return raised


def test_a_raising_stop_check_leaves_no_request_to_be_granted_to_nobody() -> None:
    pool = _pool(1, budget=1)
    held = pool.acquire(WorkLevel.BULK, source="upload_check", should_stop=_never)
    assert held is not None

    def boom() -> NoReturn:
        raise RuntimeError("the stop check failed")

    assert len(_acquire_raising(pool, boom)) == 1
    held.release()
    assert pool.running == 0
    assert all(count == 0 for count in pool.snapshot().waiting.values())


def test_a_grant_that_lands_before_the_stop_check_raises_is_given_back() -> None:
    pool = _pool(1, budget=1)
    held = pool.acquire(WorkLevel.BULK, source="upload_check", should_stop=_never)
    assert held is not None

    def boom() -> NoReturn:
        # Free the held slot, so the waiting request is granted, then fail.
        held.release()
        raise RuntimeError("the stop check failed")

    assert len(_acquire_raising(pool, boom)) == 1
    assert pool.running == 0
    assert all(count == 0 for count in pool.snapshot().waiting.values())


@pytest.mark.parametrize("hard_max", [1, 12])
def test_a_waiting_request_ends_with_none_after_its_time_out(hard_max: int) -> None:
    clock = _Clock()
    pool = WorkPool(hard_maximum=hard_max, base_budget=0, clock=clock, stop_poll_s=0.01)
    polls = []
    asker = _Asker(pool, timeout_s=5.0, should_stop=lambda: polls.append(1) or False)
    _wait_until(lambda: _waiting(pool) == 1)
    clock.now += 4.9
    # Still waiting: only the injected clock counts, never real time. Two polls
    # that began after the clock moved have each read it and found it short.
    seen = len(polls)
    _wait_until(lambda: len(polls) >= seen + 2)
    assert asker.result == []
    assert _waiting(pool) == 1
    clock.now += 0.1
    _wait_until(lambda: asker.result == [None])
    asker.thread.join(5)
    assert _waiting(pool) == 0
    assert pool.running == 0
    pool.set_budget(hard_max)
    assert pool.running == 0


@pytest.mark.parametrize("hard_max", [1, 12])
def test_a_request_granted_before_its_time_out_keeps_its_slot(hard_max: int) -> None:
    clock = _Clock()
    pool = WorkPool(hard_maximum=hard_max, base_budget=0, clock=clock, stop_poll_s=0.01)
    asker = _Asker(pool, timeout_s=5.0)
    _wait_until(lambda: _waiting(pool) == 1)
    pool.set_budget(1)
    _wait_until(lambda: len(asker.result) == 1)
    slot = asker.result[0]
    assert slot is not None
    clock.now += 10.0
    assert slot.released is False
    assert pool.running == 1
    slot.release()
    assert pool.running == 0


class _Query:
    """The read query of a source: answers ``value``, or raises when ``fail`` is set."""

    def __init__(self, value: WorkLevel | None) -> None:
        self.value: WorkLevel | None = value
        self.fail = False
        self.calls = 0

    def __call__(self) -> WorkLevel | None:
        self.calls += 1
        if self.fail:
            raise RuntimeError("database is locked")
        return self.value


class _Wake:
    def __init__(self) -> None:
        self.calls = 0

    def __call__(self) -> None:
        self.calls += 1


@pytest.mark.parametrize("hard_max", [1, 12])
def test_a_source_level_answers_its_last_refreshed_value(hard_max: int) -> None:
    pool = _pool(hard_max)
    query, wake = _Query(WorkLevel.BULK), _Wake()
    level = SourceLevel("upload_check", query, pool=pool, wake=wake)
    level.refresh()
    assert level.current() is WorkLevel.BULK
    query.value = WorkLevel.INTERACTIVE
    # current() reads the stored answer; it never runs the query.
    assert level.current() is WorkLevel.BULK
    assert query.calls == 1
    level.refresh()
    assert level.current() is WorkLevel.INTERACTIVE
    query.value = None
    level.refresh()
    assert level.current() is None


@pytest.mark.parametrize("hard_max", [1, 12])
def test_a_raising_query_keeps_the_last_value_and_does_not_raise(
    hard_max: int, caplog: pytest.LogCaptureFixture
) -> None:
    pool = _pool(hard_max)
    query, wake = _Query(WorkLevel.INTERACTIVE), _Wake()
    level = SourceLevel("upload_check", query, pool=pool, wake=wake)
    level.refresh()
    query.fail = True
    with caplog.at_level(logging.DEBUG, logger="app.services.work_pool"):
        level.refresh()
    assert query.calls == 2
    assert level.current() is WorkLevel.INTERACTIVE
    assert [r.levelno for r in caplog.records if r.name == "app.services.work_pool"] == [
        logging.DEBUG
    ]


@pytest.mark.parametrize("hard_max", [1, 12])
def test_refresh_calls_the_sources_wake(hard_max: int) -> None:
    pool = _pool(hard_max)
    wake = _Wake()
    level = SourceLevel("upload_import", _Query(WorkLevel.BULK), pool=pool, wake=wake)
    level.refresh()
    assert wake.calls == 1
    level.refresh()
    assert wake.calls == 2


@pytest.mark.parametrize("hard_max", [1, 12])
def test_refresh_moves_a_waiting_request_to_its_new_level_at_once(hard_max: int) -> None:
    pool = _pool(hard_max, budget=1)
    holder = must(pool.acquire(WorkLevel.BULK, source="upload_import", should_stop=_never))
    query = _Query(WorkLevel.BULK)
    level = SourceLevel("upload_check", query, pool=pool, wake=_Wake())
    level.refresh()
    order, waiters = [], {}
    try:
        _queue(pool, order, waiters, "check", level.current, "upload_check")
        assert order == []
        query.value = WorkLevel.INTERACTIVE
        level.refresh()
        # Granted by rule (c) inside refresh itself: no tick and no later evaluation.
        assert pool.running == 2
        assert _waiting(pool) == 0
        _wait_until(lambda: order == ["check"])
        assert waiters["check"].slot.level is WorkLevel.INTERACTIVE
    finally:
        _end_all(waiters)
        holder.release()
    assert pool.running == 0


class _RaisingLevel:
    """A level callable that answers ``value`` until ``fail`` is set, then raises."""

    def __init__(self, value: WorkLevel | None) -> None:
        self.value: WorkLevel | None = value
        self.fail = False

    def __call__(self) -> WorkLevel | None:
        if self.fail:
            raise RuntimeError("level not readable")
        return self.value


@pytest.mark.parametrize("hard_max", [1, 12])
def test_a_raising_level_does_not_escape_an_unrelated_release(
    hard_max: int, caplog: pytest.LogCaptureFixture
) -> None:
    pool = _pool(hard_max, budget=1)
    holder = must(pool.acquire(WorkLevel.BULK, source="upload_import", should_stop=_never))
    raising = _RaisingLevel(WorkLevel.MAINTENANCE)
    order, waiters = [], {}
    try:
        _queue(pool, order, waiters, "raising", raising, "identity")
        _queue(pool, order, waiters, "plain", WorkLevel.BULK, "upload_check")
        assert order == []
        raising.fail = True
        with caplog.at_level(logging.DEBUG, logger="app.services.work_pool"):
            holder.release()
        # The other waiting request is granted in that same evaluation.
        assert pool.running == 1
        _wait_until(lambda: order == ["plain"])
        # The raising request stays where it was, still following its callable.
        assert len(pool._queues[WorkLevel.MAINTENANCE]["identity"]) == 1
        assert len(pool._following) == 1
        assert "work level of identity not read: RuntimeError" in [
            r.getMessage() for r in caplog.records if r.levelno == logging.DEBUG
        ]
    finally:
        _end_all(waiters)
    assert pool.running == 0


@pytest.mark.parametrize("hard_max", [1, 12])
def test_refresh_does_not_raise_when_wake_raises(
    hard_max: int, caplog: pytest.LogCaptureFixture
) -> None:
    pool = _pool(hard_max)

    def wake() -> NoReturn:
        raise RuntimeError("wake failed")

    query = _Query(WorkLevel.BULK)
    level = SourceLevel("upload_check", query, pool=pool, wake=wake)
    with caplog.at_level(logging.DEBUG, logger="app.services.work_pool"):
        level.refresh()
    assert level.current() is WorkLevel.BULK
    assert "work level of upload_check refreshed but not announced: RuntimeError" in [
        r.getMessage() for r in caplog.records if r.levelno == logging.DEBUG
    ]


@pytest.mark.parametrize("hard_max", [1, 12])
def test_a_level_given_by_value_is_granted_and_an_unknown_value_raises(hard_max: int) -> None:
    pool = _pool(hard_max)
    # Deliberately passes a raw value through the value path.
    slot = pool.acquire(cast(WorkLevel, "bulk"), source="upload_check", should_stop=_never)
    assert slot is not None
    assert slot.level is WorkLevel.BULK
    slot.release()
    with pytest.raises(ValueError):
        pool.acquire(cast(WorkLevel, "nonsense"), source="upload_check", should_stop=_never)
    assert _waiting(pool) == 0
    assert pool.running == 0
    after = pool.acquire(WorkLevel.BULK, source="upload_check", should_stop=_never)
    assert after is not None
    after.release()
    assert pool.running == 0


@pytest.mark.parametrize("hard_max", [1, 12])
def test_current_answers_while_another_thread_holds_the_pools_lock(hard_max: int) -> None:
    pool = _pool(hard_max)
    level = SourceLevel("upload_check", _Query(WorkLevel.BULK), pool=pool, wake=_Wake())
    level.refresh()
    answers = []
    with pool._cond:
        reader = threading.Thread(target=lambda: answers.append(level.current()), daemon=True)
        reader.start()
        reader.join(5)
        assert answers == [WorkLevel.BULK]


def test_hand_walked_queue_five_budget_zero_with_a_level_that_changes() -> None:
    pool = _pool(1, budget=0)
    query = _Query(WorkLevel.BULK)
    level = SourceLevel("upload_check", query, pool=pool, wake=_Wake())
    level.refresh()
    order, waiters = [], {}
    try:
        _queue(pool, order, waiters, "C1", level.current, "upload_check")
        _queue(pool, order, waiters, "C2", level.current, "upload_check")
        assert order == []
        assert len(pool._queues[WorkLevel.BULK]["upload_check"]) == 2
        query.value = WorkLevel.INTERACTIVE
        level.refresh()
        # C1 by rule (c), at once; C2 is interactive too and (c) refuses it while C1 runs.
        assert pool.running == 1
        _wait_until(lambda: order == ["C1"])
        assert waiters["C1"].slot.level is WorkLevel.INTERACTIVE
        assert len(pool._queues[WorkLevel.INTERACTIVE]["upload_check"]) == 1
        query.value = WorkLevel.BULK
        level.refresh()
        # C2 waits at bulk, and budget 0 grants no bulk request.
        assert len(pool._queues[WorkLevel.BULK]["upload_check"]) == 1
        assert len(pool._queues[WorkLevel.INTERACTIVE]["upload_check"]) == 0
        _let_go(pool, waiters, "C1")
        assert pool.running == 0
        assert order == ["C1"]
        assert _waiting(pool) == 1
    finally:
        _end_all(waiters)
    assert pool.running == 0


# The level of each kind of work whose every request asks at one level. A change
# of a kind's level is a change here and in the pool's definitions.
_FIXED_LEVELS = {
    "identity": WorkLevel.MAINTENANCE,
    "import_folder": WorkLevel.BULK,
    "warmup": WorkLevel.MAINTENANCE,
    "conversion": WorkLevel.INTERACTIVE,
    "tag_edit": WorkLevel.INTERACTIVE,
    "batch_edit": WorkLevel.BULK,
    "settle_check": WorkLevel.BULK,
    "cover_art": WorkLevel.MAINTENANCE,
    "upload_cover": WorkLevel.INTERACTIVE,
}
_PER_REQUEST = ("upload_check", "upload_import")


def test_every_kind_of_work_has_one_definition_in_the_order_of_the_sources() -> None:
    assert tuple(work_pool.WORK_KINDS) == tuple(work_pool.WorkSource)
    assert [kind.value for kind in work_pool.WorkSource] == list(SOURCES)
    assert all(type(source) is str for source in SOURCES)
    assert work_pool.WorkSource.IMPORT_FOLDER == "import_folder"


def test_the_fixed_levels_are_those_written_out_here() -> None:
    fixed = {
        kind.value: definition.level
        for kind, definition in work_pool.WORK_KINDS.items()
        if isinstance(definition.level, WorkLevel)
    }
    assert fixed == _FIXED_LEVELS
    per_request = [
        kind.value
        for kind, definition in work_pool.WORK_KINDS.items()
        if isinstance(definition.level, work_pool.PerRequest)
    ]
    assert per_request == list(_PER_REQUEST)
    assert all(
        definition.level.reason
        for definition in work_pool.WORK_KINDS.values()
        if isinstance(definition.level, work_pool.PerRequest)
    )


@pytest.mark.parametrize("kind", sorted(_FIXED_LEVELS))
def test_a_fixed_kind_is_granted_at_its_defined_level(kind: str) -> None:
    pool = _pool(4)
    slot = must(work_pool.acquire_for(pool, kind, should_stop=_never))
    try:
        assert pool.snapshot().running[_FIXED_LEVELS[kind]] == 1
        assert pool.running == 1
    finally:
        slot.release()
    pool.close()


def test_a_fixed_kind_given_its_own_level_is_accepted() -> None:
    pool = _pool(4)
    slot = must(
        work_pool.acquire_for(
            pool, work_pool.WorkSource.SETTLE_CHECK, level=WorkLevel.BULK, should_stop=_never
        )
    )
    try:
        assert pool.snapshot().running[WorkLevel.BULK] == 1
    finally:
        slot.release()
    pool.close()


def test_a_submitted_fixed_kind_runs_at_its_defined_level() -> None:
    pool = _pool(4)
    seen = []
    future = work_pool.submit_for(
        pool,
        work_pool.WorkSource.WARMUP,
        lambda slot, n: seen.append((n, pool.snapshot().running[WorkLevel.MAINTENANCE])),
        7,
    )
    future.result(timeout=5)
    assert seen == [(7, 1)]
    assert pool.wait_idle(5)
    assert pool.snapshot().finished["warmup"] == 1
    pool.close()


def test_a_per_request_kind_is_granted_at_the_level_it_asks() -> None:
    pool = _pool(4)
    slot = must(
        work_pool.acquire_for(
            pool, "upload_import", level=WorkLevel.INTERACTIVE, should_stop=_never
        )
    )
    try:
        assert pool.snapshot().running[WorkLevel.INTERACTIVE] == 1
    finally:
        slot.release()
    pool.close()


@pytest.mark.parametrize(
    "kind, level, refusal",
    [
        ("tag_edit", WorkLevel.BULK, "runs at"),
        ("identity", WorkLevel.INTERACTIVE, "runs at"),
        ("upload_check", None, "needs a level per request"),
        ("upload_import", None, "needs a level per request"),
        ("no_such_work", WorkLevel.BULK, "unknown work pool source"),
        ("no_such_work", None, "unknown work pool source"),
    ],
)
def test_the_kind_layer_refuses_a_wrong_missing_or_unknown_level_or_kind(
    kind: str, level: WorkLevel | None, refusal: str
) -> None:
    pool = _pool(4)
    with pytest.raises(ValueError, match=refusal):
        work_pool.acquire_for(pool, kind, level=level, should_stop=_never)
    with pytest.raises(ValueError, match=refusal):
        work_pool.submit_for(pool, kind, lambda slot: None, level=level)
    assert _waiting(pool) == 0 and pool.running == 0
    pool.close()


def test_a_name_and_the_enum_are_the_same_request(monkeypatch: pytest.MonkeyPatch) -> None:
    pool = _pool(4)
    asked = []
    real: Callable[..., Slot | None] = pool.acquire

    def acquire(level: WorkLevel, **kwargs: object) -> Slot | None:
        asked.append((level, type(kwargs["source"]), kwargs))
        return real(level, **kwargs)

    monkeypatch.setattr(pool, "acquire", acquire)
    for kind in ("tag_edit", work_pool.WorkSource.TAG_EDIT):
        must(work_pool.acquire_for(pool, kind, should_stop=_never, timeout_s=1.0)).release()
    assert asked[0] == asked[1]
    assert asked[0][0] is WorkLevel.INTERACTIVE and asked[0][1] is str
    assert asked[0][2]["source"] == "tag_edit"
    pool.close()


def _ends(slot: Slot) -> None:
    return None


def _fails(slot: Slot) -> NoReturn:
    raise RuntimeError("the job failed")


def test_only_the_submitted_jobs_still_running_are_named(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    pool = WorkPool(hard_maximum=4, base_budget=1)
    # An idle pool answers at once, however long the wait may be.
    assert pool.unfinished_jobs(3600) == set()
    pool.submit(WorkLevel.BULK, _ends, source="import_folder").result(5)
    assert pool.submit(WorkLevel.BULK, _fails, source="import_folder").exception(5)
    hold = threading.Event()
    try:
        running = pool.submit(WorkLevel.BULK, lambda slot: hold.wait(10), source="batch_edit")
        queued = pool.submit(WorkLevel.BULK, _ends, source="settle_check")

        assert pool.unfinished_jobs(0) == {running}

        pool.close()
        assert queued.cancelled()
        assert pool.unfinished_jobs(0) == {running}

        real_wait, waited = work_pool.wait, []

        def end_the_job_then_wait(jobs: set, timeout: float) -> object:
            waited.append(timeout)
            hold.set()
            return real_wait(jobs, timeout)

        monkeypatch.setattr(work_pool, "wait", end_the_job_then_wait)
        assert pool.unfinished_jobs(3600) == set()
        assert waited == [3600]
    finally:
        hold.set()


def test_a_granted_job_is_named_before_its_thread_has_started(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    pool = WorkPool(hard_maximum=4, base_budget=1)
    named: list[set] = []

    class NoThread:
        def __init__(self, **kwargs: object) -> None:
            pass

        def start(self) -> None:
            named.append(pool.unfinished_jobs(0))
            raise RuntimeError("no thread")

    with monkeypatch.context() as patch:
        patch.setattr(work_pool.threading, "Thread", NoThread)
        future = pool.submit(WorkLevel.BULK, _ends, source="batch_edit")

    assert named == [{future}]
    # A job whose thread could not start has ended.
    assert pool.unfinished_jobs(0) == set()
