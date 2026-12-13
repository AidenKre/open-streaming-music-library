"""No thread waits for a pool slot while it holds a track lock, the matcher
token or another slot.

The autouse fixture ``_lock_order_guard`` in ``tests/conftest.py`` wraps
``WorkPool.acquire``, ``MatcherToken.take`` / ``try_take`` and
``TrackLocks.lock_for`` for the whole suite and keeps a count per thread of
what each thread holds. These tests drive the guard it installs: a violation is
recorded when ``acquire`` is entered, the test that left one fails at teardown.
Waiting while holding an unpack slot or a leased item is allowed.
"""

import threading
from collections.abc import Callable
from pathlib import Path

import pytest

from app.services.import_archive import unpack_slot
from app.services.track_locks import TrackLocks
from app.services.work_pool import Slot, WorkLevel, WorkPool
from tests.conftest import LockOrderGuard
from tests.deletion_world import BOOT, accept_job, add_master, build_world

WAIT_S = 10


def _pool() -> WorkPool:
    return WorkPool(hard_maximum=4, base_budget=4)


def _acquire(pool: WorkPool) -> Slot:
    slot = pool.acquire(
        WorkLevel.BULK, source="import_folder", should_stop=lambda: False, timeout_s=WAIT_S
    )
    assert slot is not None
    return slot


def _in_thread(fn: Callable[[], object]) -> None:
    """Run ``fn`` on a thread of its own and wait for it."""
    errors: list[BaseException] = []

    def run() -> None:
        try:
            fn()
        # Reason: a thread's failure is surfaced on the test thread
        except BaseException as e:  # noqa: BLE001
            errors.append(e)

    thread = threading.Thread(target=run)
    thread.start()
    thread.join(WAIT_S)
    assert not thread.is_alive()
    if errors:
        raise errors[0]


# ── what is a violation ────────────────────────────────────────────────────


def test_a_thread_holding_a_track_lock_that_enters_acquire_is_a_violation(
    _lock_order_guard: LockOrderGuard,
) -> None:
    pool, locks = _pool(), TrackLocks()
    with locks.lock("a"):
        _acquire(pool).release()

    violations = _lock_order_guard.take_violations()
    assert len(violations) == 1
    assert "track lock" in violations[0]
    assert "import_folder" in violations[0]


def test_a_track_lock_taken_by_its_acquire_counts_too(_lock_order_guard: LockOrderGuard) -> None:
    pool, locks = _pool(), TrackLocks()
    lock = locks.lock_for("a")
    assert lock.acquire(timeout=WAIT_S)  # as the deletion worker takes it
    try:
        _acquire(pool).release()
    finally:
        lock.release()

    violations = _lock_order_guard.take_violations()
    assert len(violations) == 1 and "track lock" in violations[0]


def test_a_thread_holding_the_matcher_token_that_enters_acquire_is_a_violation(
    _lock_order_guard: LockOrderGuard,
) -> None:
    pool = _pool()
    assert pool.matcher_token.try_take()
    try:
        _acquire(pool).release()
    finally:
        pool.matcher_token.release()
    assert pool.matcher_token.take(lambda: False)
    try:
        _acquire(pool).release()
    finally:
        pool.matcher_token.release()

    violations = _lock_order_guard.take_violations()
    assert len(violations) == 2
    assert all("matcher token" in v for v in violations)


def test_a_thread_holding_a_slot_that_enters_acquire_is_a_violation(
    _lock_order_guard: LockOrderGuard,
) -> None:
    pool = _pool()
    with _acquire(pool):
        _acquire(pool).release()

    violations = _lock_order_guard.take_violations()
    assert len(violations) == 1 and "slot" in violations[0]


def test_a_submitted_job_that_enters_acquire_is_a_violation(
    _lock_order_guard: LockOrderGuard,
) -> None:
    pool = _pool()
    pool.submit(
        WorkLevel.INTERACTIVE, lambda slot: _acquire(pool).release(), source="conversion"
    ).result(timeout=WAIT_S)

    violations = _lock_order_guard.take_violations()
    assert len(violations) == 1 and "slot" in violations[0]


def test_the_guard_fails_a_test_that_left_a_violation(_lock_order_guard: LockOrderGuard) -> None:
    pool, locks = _pool(), TrackLocks()
    with locks.lock("a"):
        _acquire(pool).release()

    with pytest.raises(pytest.fail.Exception, match="track lock"):
        _lock_order_guard.check()
    assert _lock_order_guard.take_violations() == []


# ── what is allowed ────────────────────────────────────────────────────────


def test_a_thread_holding_an_unpack_slot_may_wait_for_a_slot(
    _lock_order_guard: LockOrderGuard,
) -> None:
    pool = _pool()
    with unpack_slot(lambda: False):
        _acquire(pool).release()

    assert _lock_order_guard.take_violations() == []


def test_a_thread_holding_a_leased_item_may_wait_for_a_slot(
    _lock_order_guard: LockOrderGuard, tmp_path: Path
) -> None:
    world = build_world(tmp_path)
    uuid_id = add_master(world, "Radiohead/OK Computer/01 Lucky.flac")
    accept_job(world, (uuid_id, 1))
    assert world.db.claim_next_deletion_item(boot_id=BOOT) is not None  # leased now

    _acquire(_pool()).release()

    assert _lock_order_guard.take_violations() == []


def test_acquire_first_and_then_the_track_lock_is_not_a_violation(
    _lock_order_guard: LockOrderGuard,
) -> None:
    pool, locks = _pool(), TrackLocks()
    with _acquire(pool), locks.lock("a"):
        assert pool.matcher_token.try_take()
        pool.matcher_token.release()

    assert _lock_order_guard.take_violations() == []


def test_what_was_given_back_no_longer_counts(_lock_order_guard: LockOrderGuard) -> None:
    pool, locks = _pool(), TrackLocks()
    with locks.lock("a"):
        pass
    lock = locks.lock_for("b")
    assert lock.acquire(blocking=False)
    lock.release()
    assert pool.matcher_token.try_take()
    pool.matcher_token.release()
    slot = _acquire(pool)
    slot.release()
    slot.release()  # a second release of the same slot is harmless and counts nothing

    _acquire(pool).release()

    assert _lock_order_guard.take_violations() == []


# ── per thread ─────────────────────────────────────────────────────────────


def test_another_threads_lock_token_or_slot_does_not_count(
    _lock_order_guard: LockOrderGuard,
) -> None:
    pool, locks = _pool(), TrackLocks()
    held, done = threading.Event(), threading.Event()

    def holder() -> None:
        with _acquire(pool), locks.lock("a"):
            assert pool.matcher_token.try_take()
            held.set()
            assert done.wait(WAIT_S)
            pool.matcher_token.release()

    thread = threading.Thread(target=holder)
    thread.start()
    try:
        assert held.wait(WAIT_S)
        _acquire(pool).release()
    finally:
        done.set()
        thread.join(WAIT_S)

    assert not thread.is_alive()
    assert _lock_order_guard.take_violations() == []


def test_a_release_on_a_thread_that_holds_nothing_is_ignored(
    _lock_order_guard: LockOrderGuard,
) -> None:
    pool, locks = _pool(), TrackLocks()
    lock = locks.lock_for("a")
    assert lock.acquire()

    def release_then_acquire() -> None:
        lock.release()  # taken on the test thread, released here
        _acquire(pool).release()

    _in_thread(release_then_acquire)

    assert _lock_order_guard.take_violations() == []


def test_a_test_that_undoes_its_monkeypatch_is_still_guarded(
    monkeypatch: pytest.MonkeyPatch, _lock_order_guard: LockOrderGuard
) -> None:
    monkeypatch.undo()
    pool, locks = _pool(), TrackLocks()
    with locks.lock("a"):
        _acquire(pool).release()

    violations = _lock_order_guard.take_violations()
    assert len(violations) == 1 and "track lock" in violations[0]


def test_a_wrapped_track_lock_is_the_same_object_for_the_same_key(
    _lock_order_guard: LockOrderGuard,
) -> None:
    locks = TrackLocks()
    assert locks.lock_for("a") is locks.lock_for("a")
    assert locks.lock_for("a") is not locks.lock_for("b")
    lock = locks.lock_for("a")
    assert not lock.locked()
    with lock:
        assert lock.locked()
        assert not locks.lock_for("a").acquire(blocking=False)
    assert not lock.locked()
