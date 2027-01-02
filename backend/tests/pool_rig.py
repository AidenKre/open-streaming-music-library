"""A real work pool with one source's shared objects, as the app makes them:
one ``SourceLevel`` on the database's queue level (registered with the pool),
one ``sources`` dict holding it and one ``UserTurns``. ``CommitPool``,
``CheckPool`` and the ZIP tests' pool are thin wrappers of ``SourcePoolRig``.

``spy_pool_condition`` is opt-in: it lets a test see a worker arrive at the
pool's wait and wake it there, so a stop is proved without a poll's time.

For the pool's own tests: a pool with a short poll, threads that ask it for a slot and
hold it until told to let go, and a load probe whose reading the test sets."""

import threading
import time
from collections.abc import Callable
from pathlib import Path
from types import TracebackType
from typing import NoReturn, Protocol, Self

from app.database import Database
from app.services.load_probe import LoadProbe
from app.services.work_budget import base_budget
from app.services.work_pool import (
    LevelOf,
    Slot,
    SourceLevel,
    UserTurns,
    WorkLevel,
    WorkPool,
)
from tests.rows import must

BOOT = "boot-current"


class PoolWorker(Protocol):
    def wake(self) -> object: ...

    def request_stop(self) -> object: ...

    def join(self, timeout: float | None = ..., /) -> object: ...


def no_room_question(path: object) -> NoReturn:
    """The disk reader of a worker's list of waiting work whose waits ask for no room."""
    raise AssertionError("this wait asks no room question")


class SourcePoolRig[W: PoolWorker]:
    """``source`` is the level's source name; ``queue_level(boot_id=...)`` the
    database's answer for it; ``make_worker(db, root, *, pool, sources, turns,
    instance, **kwargs)`` builds one worker. ``query`` replaces the level's
    query (default: the database's answer); ``clock`` is the pool's clock
    (default: the product's); ``budget`` the pool's base budget (default: one slot
    less than ``hard_maximum``, at least 1). With ``wake`` the level's wake wakes every worker
    built through ``worker``; without it, the wake does nothing. Workers are
    numbered from ``first_instance``."""

    def __init__(
        self,
        db: Database,
        *,
        source: str,
        queue_level: Callable[..., str | None],
        make_worker: Callable[..., W],
        hard_maximum: int = 2,
        budget: int | None = None,
        boot_id: str = BOOT,
        query: Callable[[], WorkLevel | None] | None = None,
        clock: Callable[[], float] | None = None,
        wake: bool = True,
        first_instance: int = 0,
    ) -> None:
        pool_kwargs = {} if clock is None else {"clock": clock}
        self.pool = WorkPool(
            hard_maximum=hard_maximum,
            base_budget=budget if budget is not None else max(1, hard_maximum - 1),
            **pool_kwargs,
        )
        self.workers: list[W] = []
        self._make_worker = make_worker
        self._first_instance = first_instance
        self.database_level = lambda: WorkLevel(v) if (v := queue_level(boot_id=boot_id)) else None
        self.level = SourceLevel(
            source,
            query or self.database_level,
            pool=self.pool,
            wake=(lambda: [w.wake() for w in self.workers]) if wake else (lambda: None),
        )
        self.pool.register_source_level(self.level)
        self.sources = {source: self.level}
        self.turns = UserTurns()

    def worker(
        self, db: Database, root: Path, *, instance: int | None = None, **kwargs: object
    ) -> W:
        worker = self._make_worker(
            db,
            root,
            pool=self.pool,
            sources=self.sources,
            turns=self.turns,
            instance=self._first_instance + len(self.workers) if instance is None else instance,
            **kwargs,
        )
        self.workers.append(worker)
        return worker

    def close(self) -> None:
        for worker in self.workers:
            worker.request_stop()
        self.pool.close()
        for worker in self.workers:
            worker.join(10)


class PoolConditionSpy:
    """Stands in for the pool's own condition (not the matcher token's): every
    call goes to the real condition, but ``wait`` ignores its poll time and
    waits for a notification only. ``entered`` is set at each wait, while the
    condition is held, so a ``wake_all`` after it cannot be lost: the real wait
    has released the lock before the waker can take it."""

    def __init__(self, real: "threading.Condition | PoolConditionSpy") -> None:
        self._real = real
        self.entered = threading.Event()

    def __enter__(self) -> bool:
        return self._real.__enter__()

    def __exit__(
        self,
        *exc: *tuple[type[BaseException] | None, BaseException | None, TracebackType | None],
    ) -> None:
        return self._real.__exit__(*exc)

    def acquire(self, blocking: bool = True, timeout: float = -1) -> bool:
        return self._real.acquire(blocking, timeout)

    def release(self) -> None:
        self._real.release()

    def wait(self, timeout: float | None = None) -> bool:
        self.entered.set()
        return self._real.wait()

    def notify(self, n: int = 1) -> None:
        self._real.notify(n)

    def notify_all(self) -> None:
        self._real.notify_all()

    def wake_all(self) -> None:
        with self._real:
            self._real.notify_all()


def spy_pool_condition(pool: WorkPool) -> PoolConditionSpy:
    """Install the spy on ``pool`` before any thread waits on it."""
    spy = PoolConditionSpy(pool._cond)
    pool._cond = spy
    return spy


class SetProbe(LoadProbe):
    """A load probe whose reading the test sets."""

    works = True

    def __init__(self, load: float = 0.0) -> None:
        self.load = load

    def other_load(self, own: float, hard_max: int) -> float:
        return self.load


def never() -> bool:
    return False


def polling_pool(hard_max: int, budget: int | None = None) -> WorkPool:
    return WorkPool(
        hard_maximum=hard_max,
        base_budget=base_budget(None, hard_max) if budget is None else budget,
        stop_poll_s=0.01,
    )


def wait_until(predicate: Callable[[], bool], timeout_s: float = 5.0) -> None:
    deadline = time.monotonic() + timeout_s
    while not predicate():
        assert time.monotonic() < deadline, "condition not reached in time"
        threading.Event().wait(0.002)


def waiting_requests(pool: WorkPool) -> int:
    return sum(len(q) for queues in pool._queues.values() for q in queues.values())


class Waiter:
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


def queue_waiter(
    pool: WorkPool,
    order: list[str],
    waiters: dict[str, Waiter],
    name: str,
    level: WorkLevel | LevelOf,
    source: str,
    slots: int = 1,
) -> Waiter:
    """Start a waiter and return once its request is queued or granted."""
    before = waiting_requests(pool) + len(order)
    waiter = Waiter(pool, name, order, source=source, level=level, slots=slots).start()
    waiters[name] = waiter
    wait_until(lambda: waiting_requests(pool) + len(order) == before + 1)
    return waiter


def let_go(pool: WorkPool, waiters: dict[str, Waiter], name: str) -> None:
    waiters[name].let_go.set()
    wait_until(lambda: must(waiters[name].slot).released)


def end_all(waiters: dict[str, Waiter]) -> None:
    for waiter in waiters.values():
        waiter.end()
