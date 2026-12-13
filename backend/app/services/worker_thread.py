"""The one background worker thread lifecycle.

A worker is one daemon thread that runs ``run_step`` over and over until it is
stopped. This module owns everything around the step; a subclass owns only
what one step does.

What a subclass supplies
  * ``thread_name``: the thread's name and the name used in log messages.
  * ``run_step()``: one step. It returns ``None`` to run the next step at once,
    or a number of seconds (0 included) to wait before the next step.
  * optionally ``_first_wait_s()``: seconds to wait before the very first step
    (default ``None``: no wait; a periodic worker returns its interval).
  * optionally ``_wait(timeout)`` and ``_signal()``: how a wait is made and how
    it is ended early, for a worker that has its own wake-up object. The
    defaults use one ``threading.Event`` and always clear it after a wait.

Wake-up and stop
  ``wake()`` ends the current wait so the next step runs at once.
  ``request_stop()`` sets the stop flag and signals, so a wait ends and the
  loop leaves without another step; it never interrupts plain Python work in a
  step, which finishes first (``stop`` then reports False until the thread has
  ended, or after its timeout). ``start`` may be called once; ``join`` and
  ``stop`` return True once the thread has ended or was never started.
  ``done`` is a Future resolved when the thread has ended (or by join/stop of a
  worker that never started).

A stop during a process step
  A step that runs an external process wraps it in ``_process_step(fn, ...,
  job_id=...)``, which publishes the job id and passes it on to ``fn`` as the
  keyword ``job_id``. ``request_stop`` then sets
  ``_stop_hit_step`` (the step's result is not to be trusted) and, when a
  ``kill_registry`` was given, calls ``kill_registry.kill(job_id)``.
"""

import enum
import functools
import logging
import threading
import time
from collections.abc import Callable, Hashable
from concurrent.futures import Future
from enum import StrEnum
from typing import TYPE_CHECKING, Protocol

from app.core.invariant import not_none
from app.core.sqlite_busy import is_sqlite_busy
from app.services.work_pool import (
    BUSY_RETRY_S,
    TICK_S,
    Slot,
    SourceLevel,
    WorkLevel,
    WorkPool,
    acquire_for,
    failure_line_due,
    own_refresh,
)
from app.services.work_pool import log as pool_log

if TYPE_CHECKING:
    from app.services.waiting_work import WaitingWork

log = logging.getLogger(__name__)

# A give-back that raises an error that is not busy is tried this many times
# (BUSY_RETRY_S apart, about two minutes in all), then waits on the list of
# waiting work (without one it is given up).
GIVE_BACK_TRIES = 24


class _Default(enum.Enum):
    DEFAULT = enum.auto()


_DEFAULT = _Default.DEFAULT


class KillRegistry(Protocol):
    def kill(self, job_id: Hashable, /) -> object: ...


class WorkerThread:
    thread_name = "worker"
    join_timeout_s = 5.0

    def __init__(self, *, kill_registry: KillRegistry | None = None) -> None:
        self._stop = threading.Event()
        self._wake = threading.Event()
        self._thread: threading.Thread | None = None
        self._current_job: Hashable | None = None
        self._stop_hit_step = False
        self._kill_registry = kill_registry
        self.done: Future[None] = (
            Future()
        )  # resolved when the thread has ended (or was never started)

    def run_step(self) -> float | None:
        """One step: None for the next step at once, else seconds to wait first."""
        raise NotImplementedError

    def _first_wait_s(self) -> float | None:
        return None

    def _wait(self, timeout: float | None) -> None:
        self._wake.wait(timeout)
        self._wake.clear()

    def _signal(self) -> None:
        self._wake.set()

    def wake(self) -> None:
        self._signal()

    def request_stop(self) -> None:
        """Stop soon: end the wait and kill the process step in flight."""
        self._stop.set()
        self._signal()
        job_id = self._current_job
        if job_id is not None:
            self._stop_hit_step = True  # a process step was in flight: its result is not trusted
            if self._kill_registry is not None:
                self._kill_registry.kill(job_id)

    def start(self) -> None:
        if self._thread is not None:
            raise RuntimeError(f"{self.thread_name} is already started")
        self._thread = threading.Thread(
            target=self._thread_main, name=self.thread_name, daemon=True
        )
        try:
            self._thread.start()
        except BaseException:
            self._thread = None  # never started: stop/join resolve `done`
            raise

    def _run_loop(self) -> None:
        wait_s = self._first_wait_s()
        while not self._stop.is_set():
            if wait_s is not None:
                self._wait(wait_s)
                if self._stop.is_set():
                    break
            wait_s = self.run_step()

    def _thread_main(self) -> None:
        try:
            self._run_loop()
        # Reason: The thread's end is logged and its done future still set.
        except Exception as e:  # noqa: BLE001
            log.error("%s stopped unexpectedly: %s", self.thread_name, type(e).__name__)
        finally:
            if not self.done.done():
                self.done.set_result(None)

    def is_alive(self) -> bool:
        return self._thread is not None and self._thread.is_alive()

    def join(self, timeout: float | None = None) -> bool:
        """True once the thread has ended (or never started)."""
        if self._thread is None:
            if not self.done.done():
                self.done.set_result(None)
            return True
        self._thread.join(timeout)
        return not self._thread.is_alive()

    def stop(self, timeout: float | _Default | None = _DEFAULT) -> bool:
        self.request_stop()
        return self.join(self.join_timeout_s if timeout is _DEFAULT else timeout)

    def _process_step[T](
        self, fn: Callable[..., T], *args: object, job_id: Hashable, **kwargs: object
    ) -> T:
        """Run one process step with its job id published, so a stop can kill it.
        ``fn`` gets the job id as the keyword ``job_id``."""
        self._current_job = job_id
        try:
            return fn(*args, job_id=job_id, **kwargs)
        finally:
            self._current_job = None


class StepOutcome(StrEnum):
    """What ``process_one`` returns when its run returned nothing of its own."""

    IDLE = "idle"
    BUSY = "busy"
    ERROR = "error"


class PollingWorkerThread(WorkerThread):
    """Runs ``process_one`` back to back; waits ``idle_poll_s`` after an idle or error."""

    IDLE_OUTCOMES = (StepOutcome.IDLE, StepOutcome.ERROR)

    def __init__(self, *, idle_poll_s: float, kill_registry: KillRegistry | None = None) -> None:
        super().__init__(kill_registry=kill_registry)
        self._idle_poll_s = idle_poll_s

    def process_one(self) -> object:
        raise NotImplementedError

    def run_step(self) -> float | None:
        return self._idle_poll_s if self.process_one() in self.IDLE_OUTCOMES else None


class PooledWorker:
    """Mixin for a worker that takes its slots from the work pool.

    ``instance`` numbers the workers of one kind: it is in the thread name and
    in every job id from ``job_id``, so instances that share a kill registry
    never kill each other's tools. ``slot`` is the slot the worker holds, which
    it hands to ``ToolOptions(held=...)``. With ``pool`` None the worker is run
    only through ``process_one()``, with no loop, and registers nowhere; with a
    pool it registers itself so that the pool's clock reaches ``on_tick``."""

    job_kind: str = "pooled"
    thread_name: str

    if TYPE_CHECKING:

        def wake(self) -> None: ...

    def __init__(self, *, pool: WorkPool | None, source: str, instance: int, **kw: object) -> None:
        super().__init__(**kw)
        self.pool = pool
        self.source = source
        self.instance = instance
        self.slot: Slot | None = None
        self.thread_name = f"{type(self).thread_name}-{instance}"
        if pool is not None:
            pool.register_worker(self)

    def live_pool(self) -> WorkPool:
        """The pool, which a worker holding a slot or running its loop always has."""
        return not_none(self.pool, "the work pool")

    def job_id(self, n: int) -> tuple[str, int, int]:
        return (self.job_kind, self.instance, n)

    def on_tick(self) -> None:
        """The pool's clock: end the worker's idle wait at the latest now."""
        self.wake()


class PooledPollingWorker[C](PooledWorker, PollingWorkerThread):
    """A polling worker whose every step takes a slot from the pool first.

    ``level`` is a fixed ``WorkLevel`` or the source's ``SourceLevel`` (followed while the
    request waits). With a slot: ``claim(slot.level)``, ``run(claim, slot)``, slot released in a
    ``finally``. A claim that finds nothing refreshes the ``SourceLevel`` and asks again; at a
    fixed level it waits for ``wake()``.

    A busy database is a retry, never an item's failure: the claim is given back after the slot
    is released (``_give_back_until_done``) and the step waits ``BUSY_RETRY_S``. A step that ends
    ``error`` waits ``idle_poll_s``.

    Subclasses give ``claim``, ``run``, ``give_back`` and ``fail``. ``process_one()`` with no
    arguments claims at any level with no slot."""

    def __init__(
        self,
        *,
        pool: WorkPool | None,
        source: str,
        instance: int,
        level: WorkLevel | SourceLevel,
        idle_poll_s: float,
        kill_registry: KillRegistry | None = None,
    ) -> None:
        super().__init__(
            pool=pool,
            source=source,
            instance=instance,
            idle_poll_s=idle_poll_s,
            kill_registry=kill_registry,
        )
        self.level = level
        self._claimed = False
        self._job_ended = False
        self._busy = False
        self._give_back_later: C | None = None
        # When a claim or fail failure was last logged, by hook and kind of error.
        self._hook_failure_logged_at: dict[tuple[str, str], float] = {}
        self._own_refresh: int | None = None  # the thread running this worker's own refresh
        self.waiting_work: WaitingWork | None = (
            None  # None: a give-back that keeps failing is given up until the next start
        )
        # What the list handed back, by its key: run by the next step. Guarded:
        # the list's thread adds.
        self._handed_back: dict[Hashable, Callable[[], object]] = {}
        self._handed_back_lock = threading.Lock()

    # Seconds clock for the hourly rule of a repeating claim or fail failure.
    hook_clock = staticmethod(time.monotonic)

    def wake(self) -> None:
        if self._own_refresh != threading.get_ident():
            super().wake()

    def _refresh_own(self, source_level: SourceLevel) -> None:
        """Refresh ``source_level`` without waking this worker: the source wakes
        every worker of the source, and its own wake, left set, would end this
        worker's next wait at once. A wake from any other thread still lands.
        The other workers are woken only when the level changed."""
        self._own_refresh = threading.get_ident()
        try:
            with own_refresh():
                source_level.refresh()
        finally:
            self._own_refresh = None

    def start(self) -> None:
        if self.pool is None:
            raise RuntimeError(
                f"{self.thread_name} has no pool: it runs only through process_one()"
            )
        super().start()

    def claim(self, level: WorkLevel | None) -> C | None:
        """The next item at ``level`` (None: at any level), or None."""
        raise NotImplementedError

    def run(self, claim: C, /, slot: Slot | None) -> object:
        raise NotImplementedError

    def give_back(self, claim: C, /) -> None:
        raise NotImplementedError

    def fail(self, claim: C, /, error: BaseException) -> object:
        raise NotImplementedError

    def process_one(self, *, level: WorkLevel | None = None, slot: Slot | None = None) -> object:
        """One claim and its run. ``IDLE`` when nothing was claimed; ``BUSY``
        when the database was busy (the claim given back); else what ``run``
        returned, or what ``fail`` returned when ``run`` raised."""
        self.slot = slot
        self._claimed = False
        self._job_ended = False
        self._busy = False
        self._give_back_later = None
        try:
            claim = self.claim(level)
        # Reason: A busy claim returns BUSY for retry; other errors are hook failures.
        except Exception as e:  # noqa: BLE001
            if is_sqlite_busy(e):
                self._busy = True
                return StepOutcome.BUSY
            self._hook_failed("claim", e)
            return StepOutcome.ERROR
        self._hook_recovered("claim")
        if claim is None:
            return StepOutcome.IDLE
        self._claimed = True
        try:
            outcome = self.run(claim, slot)
        # Reason: A busy run is given back; any other error is the job's failure.
        except Exception as e:  # noqa: BLE001
            if is_sqlite_busy(e):
                self._give_back_after(claim, slot)
                self._busy = True
                return StepOutcome.BUSY
            self._job_ended = True
            try:
                outcome = self.fail(claim, e)
                self._hook_recovered("fail")
                return outcome
            # Reason: A failure that cannot be written gives the item back, never left leased.
            except Exception as fail_error:  # noqa: BLE001
                self._hook_failed("fail", fail_error)
                self._give_back_after(claim, slot)  # the item is not left leased
                return StepOutcome.ERROR
        self._job_ended = True
        return outcome

    def _give_back_after(self, claim: C, slot: Slot | None) -> None:
        """Gives ``claim`` back now, or with a slot once it is released."""
        if slot is not None:
            self._give_back_later = claim
        else:
            self._give_back_until_done(claim)

    def _hook_failed(self, hook: str, error: BaseException) -> None:
        kind = type(error).__name__
        if hook == "give_back":
            log.warning("%s: %s failed (%s); the worker goes on", self.thread_name, hook, kind)
            return
        now = self.hook_clock()
        if not failure_line_due(self._hook_failure_logged_at.get((hook, kind)), now):
            return
        self._hook_failure_logged_at[(hook, kind)] = now
        log.warning(
            "%s: %s failed (%s); the worker goes on (repeats are logged once an hour)",
            self.thread_name,
            hook,
            kind,
        )

    def _hook_recovered(self, hook: str) -> None:
        """A claim or fail that returned ends its run of failures: the next is logged at once."""
        for key in [k for k in self._hook_failure_logged_at if k[0] == hook]:
            del self._hook_failure_logged_at[key]

    def _give_back_until_done(self, claim: C) -> None:
        """``give_back`` again every ``BUSY_RETRY_S`` until it lands, so the item
        does not stay leased by this boot, which no claim of the boot takes; an
        error that is not busy is logged once and tried ``GIVE_BACK_TRIES``
        times in all, then waits on ``waiting_work`` with one warning (without
        it, given up with one warning; a busy error is tried without a bound).
        A stop ends the retries (the next start's lease rule recovers the item)."""
        logged = False
        failures = 0
        while True:
            try:
                self.give_back(claim)
                return
            # Reason: Any failed give-back is retried, then waits on the list.
            except Exception as e:  # noqa: BLE001
                if not is_sqlite_busy(e):
                    if not logged:
                        self._hook_failed("give_back", e)
                        logged = True
                    failures += 1
                    if failures >= GIVE_BACK_TRIES and self.waiting_work is not None:
                        log.warning(
                            "%s: give_back kept failing (%s); it is tried again by itself",
                            self.thread_name,
                            type(e).__name__,
                        )
                        key = ("give back", self.thread_name, object())
                        self._wait_on_list(
                            key, (), functools.partial(self._give_back_late, key, claim)
                        )
                        return
                    if failures >= GIVE_BACK_TRIES:
                        log.warning(
                            "%s: give_back kept failing (%s); the item stays held "
                            "until the server is started again",
                            self.thread_name,
                            type(e).__name__,
                        )
                        return
            if self._stop.is_set():
                return
            self._wait(BUSY_RETRY_S)
            if self._stop.is_set():
                return

    def _waiting(self) -> "WaitingWork":
        return not_none(self.waiting_work, "the list of waiting work")

    def _wait_on_list(
        self, key: Hashable, lines: str | tuple[str, ...], retry: Callable[[], object]
    ) -> None:
        """``retry`` waits on ``waiting_work`` under ``key``; handed back, it is
        run by this worker's next step."""
        self._waiting().wait(key, None, lines, functools.partial(self._hand_back, key, retry))

    def _hand_back(self, key: Hashable, retry: Callable[[], object]) -> None:
        # The list's thread: queued for this worker, which is woken; a stop hands nothing back.
        if self._stop.is_set():
            return
        with self._handed_back_lock:
            self._handed_back[key] = retry
        self.wake()

    def _run_handed_back(self) -> bool:
        """Runs what the list handed back; True when there was any."""
        with self._handed_back_lock:
            due, self._handed_back = list(self._handed_back.items()), {}
        for key, retry in due:
            if self._stop.is_set():
                break  # the next start's lease rule recovers it
            # One retry's error neither ends the worker nor loses the retries after it.
            try:
                retry()
            # Reason: One retry's error neither ends the worker nor loses the retries after it.
            except Exception as e:  # noqa: BLE001
                log.warning(
                    "%s: a handed-back retry failed (%s); it waits again",
                    self.thread_name,
                    type(e).__name__,
                )
                if self.waiting_work is not None:
                    self._wait_on_list(key, (), retry)
        return bool(due)

    def _give_back_late(self, key: Hashable, claim: C) -> None:
        """Handed back: one more give-back; one that fails waits again."""
        try:
            self.give_back(claim)
        # Reason: A give-back that fails for any reason waits again on the list.
        except Exception:  # noqa: BLE001
            self._wait_on_list(key, (), functools.partial(self._give_back_late, key, claim))
            return
        self._waiting().forget(key)

    def run_step(self) -> None:
        if self._run_handed_back():
            return
        level = self.level
        source_level = None if isinstance(level, WorkLevel) else level
        slot = acquire_for(
            self.live_pool(),
            self.source,
            level=level if isinstance(level, WorkLevel) else level.current,
            should_stop=self._stop.is_set,
        )
        if slot is None:
            if not self._stop.is_set():
                self._wait(None)
            return
        # Handed back while this step waited for its slot: the owed work goes
        # before a new check. The slot goes back unused (no job done) and the
        # owed work runs holding none; the next step asks again.
        with self._handed_back_lock:
            owed = bool(self._handed_back)
        if owed:
            slot.release()
            self._run_handed_back()
            return
        self._claimed = False
        self._job_ended = False
        self._busy = False
        self._give_back_later = None
        try:
            if self._stop.is_set():
                return
            outcome = self.process_one(level=slot.level, slot=slot)
        finally:
            self.slot = None
            slot.release(finished=self._job_ended)
        # A give-back writes a row and starts no tool: it and its busy retries
        # run after the release, so no busy wait holds a slot.
        claim, self._give_back_later = self._give_back_later, None
        if claim is not None:
            self._give_back_until_done(claim)
        if self._busy:
            if not self._stop.is_set():
                self._wait(BUSY_RETRY_S)
            return
        if outcome == StepOutcome.ERROR:
            # The claim failed, or a claimed item's result could not be written
            # (it was given back): the usual idle wait, so the same item is not
            # claimed and run again at once.
            if not self._stop.is_set():
                self._wait(self._idle_poll_s)
            return
        if not self._claimed:
            if source_level is not None:
                self._refresh_own(source_level)
                # A level that stays while its claim finds nothing (an item held
                # elsewhere): wait once, so the loop does not spin on the pool.
                # A level that changed is asked for again at once.
                if source_level.current() == slot.level and not self._stop.is_set():
                    self._wait(self._idle_poll_s)
            else:
                self._wait(None)
        return


class PoolClock(WorkerThread):
    """The pool's clock: ``pool.tick()`` every interval, until stopped."""

    thread_name = "work-pool-clock"

    def __init__(
        self,
        pool: WorkPool,
        *,
        interval_s: float = TICK_S,
        clock: Callable[[], float] = time.monotonic,
    ) -> None:
        super().__init__()
        self._pool = pool
        self._interval_s = interval_s
        self._clock = clock
        # When the last tick failure was logged; None after a tick that worked.
        self._failure_logged_at: float | None = None

    def _first_wait_s(self) -> float | None:
        return self._interval_s

    def run_step(self) -> float:
        try:
            self._pool.tick()
        # Reason: A failing tick never ends the clock, or the queues would stop draining.
        except Exception as e:  # noqa: BLE001
            # A failing tick never ends the clock: the queues would stop draining. A
            # failure that repeats is logged once an hour.
            now = self._clock()
            if failure_line_due(self._failure_logged_at, now):
                self._failure_logged_at = now
                pool_log.error("work pool: tick failed (%s); the clock goes on", type(e).__name__)
        else:
            self._failure_logged_at = None
        return self._interval_s
