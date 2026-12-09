"""A real work pool with one source's shared objects, as the app makes them:
one ``SourceLevel`` on the database's queue level (registered with the pool),
one ``sources`` dict holding it and one ``UserTurns``. ``CommitPool``,
``CheckPool`` and the ZIP tests' pool are thin wrappers of ``SourcePoolRig``.

``spy_pool_condition`` is opt-in: it lets a test see a worker arrive at the
pool's wait and wake it there, so a stop is proved without a poll's time."""

import threading
from collections.abc import Callable
from typing import Optional

from app.services.work_pool import SourceLevel, UserTurns, WorkLevel, WorkPool, base_budget

BOOT = "boot-current"


class SourcePoolRig:
    """``source`` is the level's source name; ``queue_level(boot_id=...)`` the
    database's answer for it; ``make_worker(db, root, *, pool, sources, turns,
    instance, **kwargs)`` builds one worker. ``query`` replaces the level's
    query (default: the database's answer); ``clock`` is the pool's clock
    (default: the product's). With ``wake`` the level's wake wakes every worker
    built through ``worker``; without it, the wake does nothing. Workers are
    numbered from ``first_instance``."""

    def __init__(
        self,
        db,
        *,
        source: str,
        queue_level: Callable,
        make_worker: Callable,
        hard_maximum: int = 2,
        budget: int | None = None,
        boot_id: str = BOOT,
        query=None,
        clock: Callable[[], float] | None = None,
        wake: bool = True,
        first_instance: int = 0,
    ):
        pool_kwargs = {} if clock is None else {"clock": clock}
        self.pool = WorkPool(
            hard_maximum=hard_maximum,
            base_budget=budget if budget is not None else base_budget(None, hard_maximum),
            **pool_kwargs,
        )
        self.workers: list = []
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

    def worker(self, db, root, *, instance: int | None = None, **kwargs):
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

    def __init__(self, real):
        self._real = real
        self.entered = threading.Event()

    def __enter__(self):
        return self._real.__enter__()

    def __exit__(self, *exc):
        return self._real.__exit__(*exc)

    def acquire(self, *args, **kwargs):
        return self._real.acquire(*args, **kwargs)

    def release(self):
        self._real.release()

    def wait(self, timeout=None):
        self.entered.set()
        return self._real.wait()

    def notify(self, n=1):
        self._real.notify(n)

    def notify_all(self):
        self._real.notify_all()

    def wake_all(self) -> None:
        with self._real:
            self._real.notify_all()


def spy_pool_condition(pool: WorkPool) -> PoolConditionSpy:
    """Install the spy on ``pool`` before any thread waits on it."""
    spy = PoolConditionSpy(pool._cond)
    pool._cond = spy
    return spy
