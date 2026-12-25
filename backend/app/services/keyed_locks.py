import threading
import time
from collections.abc import Callable, Hashable, Iterable, Iterator
from contextlib import ExitStack, contextmanager
from typing import Protocol, Self


class LockKey(Hashable, Protocol):
    """A key that sorts, so that ``lock_all`` has one order for every caller."""

    def __lt__(self, other: Self, /) -> bool: ...


class LocksBusy(Exception):
    """``lock_all`` could not take every lock in time; it holds none."""


class KeyedLocks[K: LockKey]:
    """Lazily-created, never-deleted per-key ``threading.Lock`` registry: two
    callers for the same key always get the identical lock object. Entries are
    never deleted so get-or-create stays race-free without a delete/recreate
    dance; key cardinality is bounded by the library size, so growth is fine."""

    def __init__(self, *, clock: Callable[[], float] = time.monotonic) -> None:
        self._clock = clock
        self._locks: dict[K, threading.Lock] = {}
        self._guard = threading.Lock()

    def lock_for(self, key: K) -> threading.Lock:
        with self._guard:
            lock = self._locks.get(key)
            if lock is None:
                lock = threading.Lock()
                self._locks[key] = lock
            return lock

    @contextmanager
    def lock(self, key: K) -> Iterator[None]:
        """Hold the per-key lock for the duration of the ``with`` block."""
        with self.lock_for(key):
            yield

    @contextmanager
    def lock_all(self, keys: Iterable[K], timeout_s: float) -> Iterator[None]:
        """Hold the locks of all ``keys`` for the duration of the ``with`` block.

        They are taken in sorted order, so two callers with keys in common cannot
        deadlock, and against one deadline ``timeout_s`` from now, so a busy key
        never keeps the others locked for long. Raises ``LocksBusy`` at the
        deadline, after giving back what it took."""
        deadline = self._clock() + timeout_s
        with ExitStack() as held:
            for key in sorted(set(keys)):
                lock = self.lock_for(key)
                if not lock.acquire(timeout=max(0.0, deadline - self._clock())):
                    raise LocksBusy
                held.callback(lock.release)
            yield

    def wait_until_free(self, keys: Iterable[K], timeout_s: float) -> None:
        """Wait until each of ``keys`` was seen free, or for ``timeout_s``. Each lock
        is given back as soon as it is taken, so another caller may have it by then."""
        deadline = self._clock() + timeout_s
        for key in sorted(set(keys)):
            lock = self.lock_for(key)
            if not lock.acquire(timeout=max(0.0, deadline - self._clock())):
                return
            lock.release()

    def __contains__(self, key: K) -> bool:
        with self._guard:
            return key in self._locks

    def __len__(self) -> int:
        with self._guard:
            return len(self._locks)
