"""``KeyedLocks``: one lock for each key. ``lock_all`` takes every lock of a set
of keys, in one order and against one deadline, or none of them."""

import threading
from collections.abc import Iterable
from typing import cast

import pytest

from app.services.keyed_locks import KeyedLocks, LocksBusy
from tests.manual_clock import ManualClock


class _Lock:
    """The lock of ``key``: free after ``waits[key]`` seconds of the clock."""

    def __init__(self, locks: "_TimedLocks", key: str) -> None:
        self.locks, self.key = locks, key

    def acquire(self, timeout: float) -> bool:
        assert timeout >= 0
        self.locks.asked.append((self.key, timeout))
        wait = self.locks.waits.get(self.key, 0.0)
        self.locks.clock.advance(min(wait, timeout))
        if wait > timeout:
            return False
        self.locks.held.append(self.key)
        return True

    def release(self) -> None:
        self.locks.held.remove(self.key)


class _TimedLocks(KeyedLocks[str]):
    def __init__(self, **waits: float) -> None:
        self.clock = ManualClock()
        super().__init__(clock=self.clock)
        self.waits = waits
        self.asked: list[tuple[str, float]] = []
        self.held: list[str] = []

    def lock_for(self, key: str) -> threading.Lock:
        return cast(threading.Lock, _Lock(self, key))


def test_a_key_keeps_one_lock_that_no_other_key_shares() -> None:
    locks = KeyedLocks[tuple[str, str]]()
    first = locks.lock_for(("song", "192"))

    with locks.lock(("song", "192")):
        assert locks.lock_for(("song", "192")) is first
    assert locks.lock_for(("song", "192")) is first  # kept once it is free again

    other_quality = locks.lock_for(("song", "320"))
    other_song = locks.lock_for(("tune", "192"))
    assert len({first, other_quality, other_song}) == 3


@pytest.mark.parametrize("keys", [["a", "b", "c"], ["c", "a", "b"], {"b", "c", "a"}])
def test_every_caller_takes_the_locks_in_the_same_order(keys: Iterable[str]) -> None:
    locks = _TimedLocks()

    with locks.lock_all(keys, 5.0):
        assert locks.held == ["a", "b", "c"]

    assert locks.held == []


def test_a_key_given_twice_is_locked_once() -> None:
    locks = KeyedLocks[str]()

    with locks.lock_all(["a", "b", "a"], 0.0):
        assert locks.lock_for("a").locked()
        assert locks.lock_for("b").locked()

    assert not locks.lock_for("a").locked()
    assert not locks.lock_for("b").locked()


def test_all_the_keys_share_one_deadline() -> None:
    locks = _TimedLocks(a=2.0, b=3.0)

    with locks.lock_all("abc", 5.0):
        assert locks.asked == [("a", 5.0), ("b", 3.0), ("c", 0.0)]


def test_a_lock_that_is_not_free_in_time_gives_back_the_others() -> None:
    locks = _TimedLocks(a=2.0, b=4.0)

    with pytest.raises(LocksBusy), locks.lock_all("abc", 5.0):
        pytest.fail("the block ran without every lock")

    assert locks.asked == [("a", 5.0), ("b", 3.0)]
    assert locks.held == []


def test_a_lock_someone_else_holds_stays_theirs() -> None:
    locks = KeyedLocks[str]()

    with locks.lock("b"):
        with pytest.raises(LocksBusy), locks.lock_all("abc", 0.0):
            pytest.fail("the block ran without every lock")
        assert not locks.lock_for("a").locked()
        assert locks.lock_for("b").locked()
        assert "c" not in locks


def test_an_error_in_the_block_gives_every_lock_back() -> None:
    locks = _TimedLocks()

    with pytest.raises(ValueError, match="edit"), locks.lock_all("ab", 5.0):
        raise ValueError("edit")

    assert locks.held == []
