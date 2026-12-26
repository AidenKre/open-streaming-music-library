"""The work pool: one budget of slots for the server's background work.

It holds the ceiling of that budget (the hard maximum), its base value, and the
pool that grants slots by level under the budget.

Two layers: ``WorkPool.acquire`` and ``submit`` are the mechanism, which grants any
level to any source (its tests may use any level); product code asks through the
kind layer, ``acquire_for`` and ``submit_for``, which takes the level from ``WORK_KINDS``.
"""

import logging
import math
import os
import threading
import time
from collections import deque
from collections.abc import Callable, Iterable, Iterator
from concurrent.futures import Future
from contextlib import contextmanager
from dataclasses import dataclass, field
from enum import StrEnum
from typing import TYPE_CHECKING, Any, Literal, Protocol

from app.core.invariant import not_none
from app.core.operator_log import operator_logger

if TYPE_CHECKING:
    from app.services.load_probe import LoadProbe

log = logging.getLogger(__name__)
_Job = tuple[Callable[..., object], tuple[object, ...], Future[Any]]  # (fn, args, future)
type LevelOf = Callable[[], WorkLevel | None]
type Stop = Callable[[], bool]
type Between = Callable[[Stop], bool] | None

# Slots a job that will decode FLAC, ALAC or an unknown codec asks for. Measured:
# ffmpeg decodes FLAC on about 2.5 cores even with one thread.
WIDE_DECODE_SLOTS = 3
# Seconds a worker waits after the database answered busy.
BUSY_RETRY_S = 5.0
# Seconds between two ticks of the pool's clock.
TICK_S = 5
# Seconds maintenance waits behind background work, with no grant, before it is aged.
AGEING_S = 1800
# Once aged, maintenance gets every fourth background grant.
_AGED_TURN_EVERY = 4
# Seconds between two lines about the same failure that repeats.
FAILURE_LOG_EVERY_S = 3600


def failure_line_due(last: float | None, now: float, every_s: float = FAILURE_LOG_EVERY_S) -> bool:
    """True when a failure that repeats is to be logged again: none was logged yet, or
    ``every_s`` have passed. A clock that stepped back (``now`` before ``last``) counts as
    due, so the interval never runs below zero and the line is not silenced."""
    return last is None or not 0 <= now - last < every_s


_WIDE_CODECS = frozenset({"flac", "alac"})


class WorkLevel(StrEnum):
    INTERACTIVE = "interactive"
    BULK = "bulk"
    MAINTENANCE = "maintenance"


class WorkSource(StrEnum):
    """A kind of work in the pool; its value is the source's name everywhere."""

    UPLOAD_CHECK = "upload_check"
    UPLOAD_IMPORT = "upload_import"
    IDENTITY = "identity"
    IMPORT_FOLDER = "import_folder"
    WARMUP = "warmup"
    CONVERSION = "conversion"
    TAG_EDIT = "tag_edit"
    BATCH_EDIT = "batch_edit"
    SETTLE_CHECK = "settle_check"
    COVER_ART = "cover_art"
    UPLOAD_COVER = "upload_cover"


@dataclass(frozen=True)
class PerRequest:
    """A kind whose level each request gives; ``reason`` says why it is not fixed."""

    reason: str


@dataclass(frozen=True)
class WorkKind:
    """One kind's definition: its level, fixed or given per request."""

    level: WorkLevel | PerRequest


WORK_KINDS: dict[WorkSource, WorkKind] = {
    WorkSource.UPLOAD_CHECK: WorkKind(
        PerRequest("a check follows its queue's level: interactive or bulk")
    ),
    WorkSource.UPLOAD_IMPORT: WorkKind(
        PerRequest("an import follows its queue's and its importers' level")
    ),
    WorkSource.IDENTITY: WorkKind(WorkLevel.MAINTENANCE),
    WorkSource.IMPORT_FOLDER: WorkKind(WorkLevel.BULK),
    WorkSource.WARMUP: WorkKind(WorkLevel.MAINTENANCE),
    WorkSource.CONVERSION: WorkKind(WorkLevel.INTERACTIVE),
    WorkSource.TAG_EDIT: WorkKind(WorkLevel.INTERACTIVE),
    WorkSource.BATCH_EDIT: WorkKind(WorkLevel.BULK),
    WorkSource.SETTLE_CHECK: WorkKind(WorkLevel.BULK),
    WorkSource.COVER_ART: WorkKind(WorkLevel.MAINTENANCE),
    WorkSource.UPLOAD_COVER: WorkKind(WorkLevel.INTERACTIVE),
}

SOURCES = tuple(kind.value for kind in WORK_KINDS)


def needs_wide_decode(codec: str | None) -> bool:
    """True for a codec whose decode runs on several cores: FLAC, ALAC and an
    unknown codec (None). Not media_types.is_lossless, which counts WAV."""
    return codec is None or codec in _WIDE_CODECS


def hard_maximum(
    setting: int | None,
    *,
    affinity: Callable[[], set[int]] | None = None,
    cpu_count: Callable[[], int | None] = os.cpu_count,
    cpu_max: Callable[[], int | None] = lambda: None,
) -> int:
    """The usable cores, at least 1; lowered to the cgroup quota when that is
    known. A setting above the result is clamped to it, with one WARNING."""
    if affinity is None:
        sched_getaffinity = getattr(os, "sched_getaffinity", None)
        if sched_getaffinity is not None:
            affinity = lambda: sched_getaffinity(0)  # noqa: E731
    cores = len(affinity()) if affinity is not None else (cpu_count() or 1)
    result = max(1, cores)
    quota = cpu_max()
    if quota is not None:
        result = max(1, min(result, quota))
    if setting is not None and setting > result:
        operator_logger.warning(
            "WORK_POOL_MAX_SLOTS=%d is above the %d usable cores; using %d",
            setting,
            result,
            result,
        )
        return result
    return result if setting is None else setting


def budget_from(base: int, playback: int, other_load: float, hard_max: int) -> int:
    """The adaptive budget: the base less the playback transcodes and the rest
    of the machine's load (rounded half up), kept from 0 up to the hard
    maximum."""
    return max(0, min(base - playback - math.floor(other_load + 0.5), hard_max))


def base_budget(setting: int | None, hard_max: int) -> int:
    """The budget on a quiet server: the setting, else one less than the hard
    maximum, never below 1. A setting above the hard maximum is clamped, with
    one WARNING."""
    if setting is None:
        return max(1, hard_max - 1)
    if setting > hard_max:
        operator_logger.warning(
            "WORK_POOL_SLOTS=%d is above the work pool's maximum of %d slots; using %d",
            setting,
            hard_max,
            hard_max,
        )
        return hard_max
    return setting


class Slot:
    """One grant: ``count`` slots at ``level`` for ``source``. Releasing it twice
    is harmless; leaving its ``with`` block releases it."""

    def __init__(self, pool: "WorkPool", level: WorkLevel, source: str, count: int) -> None:
        self._pool = pool
        self.level = level
        self.source = source
        self.count = count
        self.released = False

    def release(self, *, finished: bool = False) -> None:
        self._pool._release(self, finished)

    def reweigh(
        self,
        slots: int,
        *,
        should_stop: Callable[[], bool],
        between: Callable[[Callable[[], bool]], bool] | None = None,
        level: WorkLevel | None = None,
    ) -> bool:
        """Give the slot back and ask for ``slots`` at the level it was granted
        at, or at ``level`` when one is given; the new request heads its level.
        Without ``between``, the release and the new request are one step under
        the pool's lock: no grant is evaluated between the two. With
        ``between``, the slot is released (grants are evaluated), then
        ``between(should_stop)`` runs on this thread outside the pool's lock and
        with no slot held, then the new request is entered. Blocks until
        granted; False when the stop came first, ``between`` answered False or
        the pool closed, with nothing held."""
        return self._pool._reweigh(self, slots, should_stop, between, level)

    def __enter__(self) -> "Slot":
        return self

    def __exit__(self, exc_type: object, exc: object, tb: object) -> Literal[False]:
        self.release()
        return False


@dataclass(frozen=True)
class PoolSnapshot:
    """The pool's state at one moment, a copy: what the monitor reads."""

    budget: int
    base_budget: int
    hard_maximum: int
    running: dict[WorkLevel, int]  # slots held per level
    waiting: dict[tuple[WorkLevel, str], int]  # waiting requests per level and source
    finished: dict[str, int]  # releases with finished=True per source
    seconds_at_zero: float
    adaptive: bool
    playback: int  # stream and prefetch transcodes running now
    other_load: float | None  # the rest of the machine's load; None for a fixed pool: not measured
    finished_by_level: dict[str, int] = field(default_factory=dict)  # per "source/level"


class TickedWorker(Protocol):
    def on_tick(self) -> object: ...


class _Request:
    __slots__ = (
        "count",
        "job",
        "level",
        "level_of",
        "reweigh_of",
        "seq",
        "slot",
        "source",
        "withdrawn",
    )

    def __init__(
        self, level: WorkLevel, level_of: LevelOf | None, source: str, count: int, seq: int
    ) -> None:
        self.level = level
        self.level_of = level_of  # the callable the level is read from, or None
        self.source = source
        self.count = count
        self.seq = seq
        self.slot: Slot | None = None
        self.withdrawn = False
        self.reweigh_of: Slot | None = None  # the slot a re-weigh asks for again
        self.job: _Job | None = None  # a submitted job's (fn, args, future), run on a pool thread


class WorkPool:
    """Grants slots to jobs by level, within a budget. Requests wait in one queue
    per source inside each level, oldest first."""

    def __init__(
        self,
        *,
        hard_maximum: int,
        base_budget: int,
        clock: Callable[[], float] = time.monotonic,
        stop_poll_s: float = 1.0,
        load_probe: "LoadProbe | None" = None,
        adaptive: bool = False,
    ) -> None:
        self._hard_maximum = hard_maximum
        self._base_budget = base_budget
        self._budget = base_budget
        self._clock = clock
        self._adaptive = adaptive
        self._load_probe = load_probe
        self._other_load = 0.0  # the rest of the machine's load, as last read
        # True while the last tick's probe read a real figure; a failing probe's 0.0 is not one
        self._other_load_measured = False
        self._own_load = 0.0  # the pool's own load: running slots and playback, averaged
        # The budget a rise would apply: the computed budget at the last tick if
        # it was above the budget then, else None.
        self._rise_pending: int | None = None
        self._stop_poll_s = stop_poll_s
        self._cond = threading.Condition(threading.Lock())
        self._queues = {level: {source: deque() for source in SOURCES} for level in WorkLevel}
        self._running = 0
        self._playback = 0  # stream and prefetch transcodes running now
        self._running_by_level: dict[WorkLevel, int] = dict.fromkeys(WorkLevel, 0)
        self._interactive_running = 0
        # Seconds spent at budget 0, counted up to the last budget change, and
        # when the present stretch at 0 began (None while the budget is above 0).
        self._seconds_at_zero = 0.0
        self._zero_since: float | None = clock() if base_budget == 0 else None
        self._seq = 0
        self._following: list[_Request] = []  # waiting requests whose level is a callable
        self._finished: dict[str, int] = dict.fromkeys(SOURCES, 0)
        self._finished_by_level: dict[str, int] = {
            f"{source}/{level.value}": 0 for source in SOURCES for level in WorkLevel
        }
        self._closed = False
        self._workers: list[TickedWorker] = []  # pooled workers, woken by the pool's clock
        self._source_levels: list[SourceLevel] = []  # refreshed by the pool's clock
        self.matcher_token = MatcherToken(stop_poll_s=stop_poll_s)
        # Per level, the grant number of each source's last grant there; a source
        # never granted at a level has no entry.
        self._granted_at: dict[WorkLevel, dict[str, int]] = {level: {} for level in WorkLevel}
        self._grants = 0
        # Per level, the waiting re-weighed requests: each heads its level.
        self._reweighed: dict[WorkLevel, deque[_Request]] = {level: deque() for level in WorkLevel}
        # Ageing: when maintenance's present wait without a grant began (None
        # while it has no waiter), whether it is aged, and the background grants
        # since its last grant while aged.
        self._maintenance_since: float | None = None
        self._aged = False
        self._since_turn = 0
        # Granted submitted jobs whose threads are not started yet; never started under the lock.
        self._to_start: deque[tuple[Slot, _Job]] = deque()

    @property
    def budget(self) -> int:
        return self._budget

    @property
    def running(self) -> int:
        return self._running

    @property
    def hard_maximum(self) -> int:
        return self._hard_maximum

    @property
    def playback(self) -> int:
        """The stream and prefetch transcodes counted now."""
        return self._playback

    def playback_started(self) -> None:
        """A stream's or a prefetch's transcode begins: count it and evaluate
        at once."""
        with self._cond:
            self._playback += 1
            self._lower_budget_locked()
            self._evaluate_locked()
        self._start_granted()

    def playback_ended(self) -> None:
        """That transcode ended (also when it raised): uncount it and evaluate
        at once."""
        with self._cond:
            self._playback = max(0, self._playback - 1)
            self._lower_budget_locked()
            self._evaluate_locked()
        self._start_granted()

    def acquire(
        self,
        level: WorkLevel | Callable[[], WorkLevel | None],
        *,
        source: str,
        should_stop: Callable[[], bool],
        slots: int = 1,
        timeout_s: float | None = None,
    ) -> Slot | None:
        """Block until ``slots`` slots are granted; None when the pool is closed,
        when ``should_stop()`` turned true first, when ``timeout_s`` passed, or
        when the level callable answered None (the source has no work). A
        callable level is read again at every evaluation."""
        if source not in SOURCES:
            raise ValueError(f"unknown work pool source: {source!r}")
        if callable(level):
            level_of, current = level, None
        else:
            level_of, current = None, WorkLevel(level)
        try:
            with self._cond:
                if self._closed:
                    return None
                deadline = None if timeout_s is None else self._clock() + timeout_s
                if level_of is not None:
                    current = level_of()
                if current is None:
                    return None
                self._seq += 1
                request = _Request(current, level_of, source, slots, self._seq)
                self._queues[current][source].append(request)
                if level_of is not None:
                    self._following.append(request)
                self._evaluate_locked()
                return self._wait_locked(request, should_stop, deadline)
        finally:
            self._start_granted()

    def _wait_locked(
        self, request: _Request, should_stop: Stop, deadline: float | None
    ) -> Slot | None:
        """Wait under the pool's lock until ``request`` is granted (its slot), or
        withdrawn, stopped or timed out (None)."""
        try:
            while True:
                if request.slot is not None:
                    return request.slot
                if request.withdrawn:
                    return None
                # The caller's code never runs under the pool's lock; nor does the
                # start of a job this thread's evaluation granted.
                self._cond.release()
                try:
                    self._start_granted()
                    stop = should_stop()
                finally:
                    self._cond.acquire()
                # A grant or a withdrawal that landed meanwhile is seen before any wait.
                if request.slot is not None:
                    return request.slot
                if request.withdrawn:
                    return None
                now = self._clock()
                if stop or (deadline is not None and now >= deadline):
                    self._drop_locked(request)
                    self._evaluate_locked()
                    return None
                # A deadline nearer than the next poll is waited for, not overslept.
                self._cond.wait(
                    self._stop_poll_s
                    if deadline is None
                    else min(deadline - now, self._stop_poll_s)
                )
        except BaseException:
            # A raise (a failing stop check) leaves no slot held and no request queued.
            if request.slot is not None:
                self._give_back_locked(request.slot)
            elif not request.withdrawn:
                self._drop_locked(request)
            self._evaluate_locked()
            raise

    def submit[T](
        self, level: WorkLevel, fn: Callable[..., T], *args: object, source: str
    ) -> Future[T]:
        """Run ``fn(slot, *args)`` on a pool-owned thread once one slot is
        granted, for callers without a thread of their own. The slot is released
        with ``finished=True`` after ``fn`` returns or raises; the future holds
        the result or the exception. A closed pool answers a cancelled future."""
        if source not in SOURCES:
            raise ValueError(f"unknown work pool source: {source!r}")
        level = WorkLevel(level)
        future: Future[T] = Future()
        with self._cond:
            if self._closed:
                future.cancel()
                return future
            self._seq += 1
            request = _Request(level, None, source, 1, self._seq)
            request.job = (fn, args, future)
            self._queues[level][source].append(request)
            self._evaluate_locked()
        self._start_granted()
        return future

    def _start_granted(self) -> None:
        """Start the granted jobs' threads, outside the pool's lock and in grant order. A
        failed start frees the job's slot and fails its future; the other starts go on."""
        while True:
            with self._cond:
                if not self._to_start:
                    return
                slot, (fn, args, future) = self._to_start.popleft()
            try:
                threading.Thread(
                    target=self._run_job,
                    args=(slot, fn, args, future),
                    name=f"work-pool-{slot.source}",
                    daemon=True,
                ).start()
            # Reason: A thread that cannot start for any reason fails that job's future.
            except Exception as e:  # noqa: BLE001
                log.error(
                    "work pool: a %s job could not be started (%s)", slot.source, type(e).__name__
                )
                slot.release()
                if not future.done():
                    future.set_exception(e)

    def _run_job(
        self, slot: Slot, fn: Callable[..., object], args: tuple[object, ...], future: Future[Any]
    ) -> None:
        if not future.set_running_or_notify_cancel():
            slot.release()
            return
        try:
            try:
                result = fn(slot, *args)
            finally:
                slot.release(finished=True)
        except BaseException as e:
            future.set_exception(e)
            if not isinstance(e, Exception):
                raise
        else:
            future.set_result(result)

    def wait_idle(self, timeout: float) -> bool:
        """True when nothing waits and nothing runs, waiting up to ``timeout``
        seconds of real time for it."""
        deadline = time.monotonic() + timeout
        with self._cond:
            while not self._idle_locked():
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    return False
                self._cond.wait(min(remaining, self._stop_poll_s))
            return True

    def _idle_locked(self) -> bool:
        if self._running:
            return False
        return not any(queue for queues in self._queues.values() for queue in queues.values())

    def set_budget(self, n: int) -> None:
        """Set the budget, clamped to 0 up to the hard maximum, and evaluate at
        once. A budget below what runs stops nothing."""
        with self._cond:
            self._set_budget_locked(n)
            self._evaluate_locked()
        self._start_granted()

    def _set_budget_locked(self, n: int) -> None:
        now = self._clock()
        if self._zero_since is not None:
            self._seconds_at_zero += now - self._zero_since
        self._budget = max(0, min(n, self._hard_maximum))
        self._zero_since = now if self._budget == 0 else None

    def _lower_budget_locked(self) -> None:
        """With an adaptive budget, apply at once a computed budget below the
        present one; a higher one waits for the clock's ticks."""
        if not self._adaptive:
            return
        computed = budget_from(
            self._base_budget, self._playback, self._other_load, self._hard_maximum
        )
        if computed < self._budget:
            self._set_budget_locked(computed)
            self._rise_pending = None

    def _follow_load_locked(self) -> None:
        """At a tick: apply a computed budget below the present one at once, and
        one above it only when the budget computed at the tick before was above
        it too (the lower of the two applies)."""
        computed = budget_from(
            self._base_budget, self._playback, self._other_load, self._hard_maximum
        )
        if computed <= self._budget:
            self._rise_pending = None
            if computed < self._budget:
                self._set_budget_locked(computed)
            return
        pending = self._rise_pending
        if pending is None:
            self._rise_pending = computed
            return
        self._set_budget_locked(min(pending, computed))
        self._rise_pending = computed if computed > self._budget else None

    def snapshot(self) -> PoolSnapshot:
        """The budget, what runs and waits, and the counters, copied under the
        pool's lock."""
        with self._cond:
            seconds_at_zero = self._seconds_at_zero
            if self._zero_since is not None:
                seconds_at_zero += self._clock() - self._zero_since
            return PoolSnapshot(
                budget=self._budget,
                base_budget=self._base_budget,
                hard_maximum=self._hard_maximum,
                running=dict(self._running_by_level),
                waiting={
                    (level, source): len(queue)
                    for level, queues in self._queues.items()
                    for source, queue in queues.items()
                },
                finished=dict(self._finished),
                seconds_at_zero=seconds_at_zero,
                adaptive=self._adaptive,
                playback=self._playback,
                other_load=(
                    self._other_load if self._adaptive and self._other_load_measured else None
                ),
                finished_by_level=dict(self._finished_by_level),
            )

    def close(self) -> None:
        """Refuse new requests and wake every waiter with None. Slots already
        held are kept until their jobs release them; queued submitted jobs end
        cancelled."""
        futures = []
        with self._cond:
            self._closed = True
            for queues in self._queues.values():
                for queue in queues.values():
                    for request in queue:
                        request.withdrawn = True
                        if request.job is not None:
                            futures.append(request.job[2])
                    queue.clear()
            self._following.clear()
            for reweighed in self._reweighed.values():
                reweighed.clear()
            self._cond.notify_all()
        # A future's callbacks are the caller's code: never under the pool's lock.
        for future in futures:
            future.cancel()

    def register_worker(self, worker: TickedWorker) -> None:
        """Add a pooled worker to those the pool's clock wakes."""
        with self._cond:
            self._workers.append(worker)

    def register_source_level(self, level: "SourceLevel") -> None:
        """Add a source's level to those the pool's clock refreshes."""
        with self._cond:
            self._source_levels.append(level)

    def tick(self) -> None:
        """Refresh every registered source level, wake every registered worker,
        then evaluate."""
        # A refresh may query and a worker's wake is the worker's code: both run
        # on copies, outside the pool's lock.
        with self._cond:
            levels = list(self._source_levels)
            workers = list(self._workers)
            if self._adaptive:
                decay = math.exp(-TICK_S / 60)
                self._own_load = self._own_load * decay + (self._running + self._playback) * (
                    1 - decay
                )
            own = self._own_load
        other_load = self._read_other_load(own)
        probe = self._load_probe
        measured = other_load is not None and probe is not None and bool(probe.works)
        for level in levels:
            level.refresh()
        for worker in workers:
            # One worker's failing wake never stops the clock nor the others.
            try:
                worker.on_tick()
            # Reason: One worker's failing wake never stops the clock nor the others.
            except Exception as e:  # noqa: BLE001
                name = getattr(worker, "thread_name", None) or type(worker).__name__
                log.error(
                    "work pool: on_tick of %s failed (%s); the clock goes on",
                    name,
                    type(e).__name__,
                )
        if other_load is not None:
            with self._cond:
                self._other_load = other_load
                self._other_load_measured = measured
                self._follow_load_locked()
        self.evaluate()

    def _read_other_load(self, own: float) -> float | None:
        """The rest of the machine's load for an adaptive pool, read outside the
        pool's lock; None for a fixed pool. Without a probe it is 0."""
        if not self._adaptive:
            return None
        if self._load_probe is None:
            return 0.0
        return self._load_probe.other_load(own, self._hard_maximum)

    def evaluate(self) -> None:
        """One grant evaluation under the pool's lock."""
        with self._cond:
            self._evaluate_locked()
        self._start_granted()

    def _drop_locked(self, request: _Request) -> None:
        self._queues[request.level][request.source].remove(request)
        if request.reweigh_of is not None:
            self._reweighed[request.level].remove(request)
        if request.level_of is not None:
            self._following.remove(request)

    def _follow_levels_locked(self) -> bool:
        """Move each waiting request to the level its callable answers now; an
        answer of None withdraws it. True when one was withdrawn."""
        withdrawn = False
        for request in list(self._following):
            try:
                level = not_none(request.level_of, "a following request's level")()
            # Reason: A request whose level cannot be read is left where it is.
            except Exception as e:  # noqa: BLE001
                # Left where it is: the evaluation goes on with the other requests.
                log.debug("work level of %s not read: %s", request.source, type(e).__name__)
                continue
            if level is request.level:
                continue
            self._drop_locked(request)
            if level is None:
                request.withdrawn = True
                withdrawn = True
                continue
            request.level = level
            queue = self._queues[level][request.source]
            at = len(queue)
            while at > 0 and queue[at - 1].seq > request.seq:
                at -= 1
            queue.insert(at, request)
            self._following.append(request)
        return withdrawn

    def _head(self, level: WorkLevel) -> _Request | None:
        """The longest-waiting request of the source granted least recently at
        this level; sources never granted here come first, the one whose oldest
        request waited longest ahead. Looks only at each source's oldest request."""
        if self._reweighed[level]:
            return self._reweighed[level][0]
        granted_at = self._granted_at[level]
        best = None
        best_key = None
        for source, queue in self._queues[level].items():
            if not queue:
                continue
            last = granted_at.get(source)
            key = (0, queue[0].seq) if last is None else (1, last)
            if best_key is None or key < best_key:
                best, best_key = queue[0], key
        return best

    def _age_locked(self, now: float) -> None:
        """Start or keep maintenance's ageing at one evaluation. Once aged, an
        empty maintenance queue does not end it (a worker with one request at a
        time keeps its turns between its jobs): only a due turn granted to bulk
        work does."""
        if not any(self._queues[WorkLevel.MAINTENANCE].values()):
            if self._aged:
                return
            self._aged = False
            self._maintenance_since = None
            return
        if self._maintenance_since is None:
            self._maintenance_since = now
        if not self._aged and now - self._maintenance_since >= AGEING_S:
            self._aged = True
            # The next background grant is maintenance's.
            self._since_turn = _AGED_TURN_EVERY - 1

    def _choose_locked(self) -> _Request | None:
        """The one request this evaluation looks at: the interactive head; else a
        re-weighed bulk request; else the maintenance head when its ageing turn
        is due; else the bulk head; else the maintenance head."""
        request = self._head(WorkLevel.INTERACTIVE)
        if request is not None:
            return request
        if self._reweighed[WorkLevel.BULK]:
            return self._reweighed[WorkLevel.BULK][0]
        if self._aged and self._since_turn >= _AGED_TURN_EVERY - 1:
            request = self._head(WorkLevel.MAINTENANCE)
            if request is not None:
                return request
        request = self._head(WorkLevel.BULK)
        if request is not None:
            return request
        return self._head(WorkLevel.MAINTENANCE)

    def _count_background_grant_locked(self, level: WorkLevel, now: float) -> None:
        if level is WorkLevel.MAINTENANCE:
            self._maintenance_since = now
            self._since_turn = 0
        elif self._aged:
            if self._since_turn >= _AGED_TURN_EVERY - 1:
                # The due turn found no maintenance waiter and went to bulk work.
                self._aged = False
                self._maintenance_since = None
            else:
                self._since_turn += 1

    def _evaluate_locked(self) -> None:
        granted = False
        now = self._clock()
        while True:
            if self._follow_levels_locked():
                granted = True  # wake the withdrawn requests' waiters
            self._age_locked(now)
            request = self._choose_locked()
            if request is None or not self._grantable(request):
                break  # a refused head: nothing else is granted in this evaluation
            self._drop_locked(request)
            self._grants += 1
            self._granted_at[request.level][request.source] = self._grants
            self._running += request.count
            self._running_by_level[request.level] += request.count
            if request.level is WorkLevel.INTERACTIVE:
                self._interactive_running += 1
            elif request.reweigh_of is None:
                # A re-weigh's second grant is not counted toward the turn.
                self._count_background_grant_locked(request.level, now)
            if request.reweigh_of is not None:
                slot = request.reweigh_of
                slot.level = request.level
                slot.count = request.count
                slot.released = False
                request.slot = slot
            else:
                request.slot = Slot(self, request.level, request.source, request.count)
            if request.job is not None:
                # Started once the pool's lock is released (_start_granted).
                self._to_start.append((request.slot, request.job))
            granted = True
        if granted:
            self._cond.notify_all()

    def _grantable(self, request: _Request) -> bool:
        # (a) it fits in the budget
        if self._running + request.count <= self._budget:
            return True
        # (b) a job wider than the whole budget runs alone
        if self._budget >= 1 and self._running == 0:
            return True
        # (c) one interactive job runs whatever the budget
        return request.level is WorkLevel.INTERACTIVE and self._interactive_running == 0

    def _release(self, slot: Slot, finished: bool) -> None:
        with self._cond:
            if slot.released:
                return
            self._give_back_locked(slot)
            if finished:
                self._finished[slot.source] += 1
                self._finished_by_level[f"{slot.source}/{slot.level.value}"] += 1
            self._evaluate_locked()
            if self._running == 0:
                self._cond.notify_all()  # wakes wait_idle
        self._start_granted()

    def _give_back_locked(self, slot: Slot) -> None:
        slot.released = True
        self._running -= slot.count
        self._running_by_level[slot.level] -= slot.count
        if slot.level is WorkLevel.INTERACTIVE:
            self._interactive_running -= 1

    def _reweigh(
        self, slot: Slot, slots: int, should_stop: Stop, between: Between, level: WorkLevel | None
    ) -> bool:
        try:
            return self._reweigh_granting(slot, slots, should_stop, between, level)
        finally:
            self._start_granted()

    def _reweigh_granting(
        self, slot: Slot, slots: int, should_stop: Stop, between: Between, level: WorkLevel | None
    ) -> bool:
        level = slot.level if level is None else WorkLevel(level)
        with self._cond:
            if slot.released:
                return False
            self._give_back_locked(slot)
            if self._closed:
                self._evaluate_locked()
                return False
            if between is None:
                # The new request is entered before any grant is evaluated.
                return self._reweigh_request_locked(slot, slots, level, should_stop)
            self._evaluate_locked()
        self._start_granted()
        # The caller's wait runs outside the pool's lock, with no slot held.
        if not between(should_stop) or should_stop():
            return False
        with self._cond:
            if self._closed:
                return False
            return self._reweigh_request_locked(slot, slots, level, should_stop)

    def _reweigh_request_locked(
        self, slot: Slot, slots: int, level: WorkLevel, should_stop: Stop
    ) -> bool:
        self._seq += 1
        request = _Request(level, None, slot.source, slots, self._seq)
        request.reweigh_of = slot
        self._queues[level][slot.source].appendleft(request)
        self._reweighed[level].append(request)
        self._evaluate_locked()
        return self._wait_locked(request, should_stop, None) is not None


_OWN_REFRESH = threading.local()  # set while a worker refreshes its source after its own step


def _level_of_kind[L: WorkLevel | LevelOf](
    kind: WorkSource | str, level: L | None
) -> tuple[WorkSource, L | WorkLevel]:
    """The kind and the level a request of it asks at: a fixed kind's own level
    (another given is refused), a per-request kind's given level (none is refused)."""
    try:
        kind = WorkSource(kind)
    except ValueError:
        raise ValueError(f"unknown work pool source: {kind!r}") from None
    defined = WORK_KINDS[kind].level
    if isinstance(defined, PerRequest):
        if level is None:
            raise ValueError(
                f"work of kind {kind.value} needs a level per request: {defined.reason}"
            )
        return kind, level
    if level is not None and (callable(level) or WorkLevel(level) is not defined):
        raise ValueError(f"work of kind {kind.value} runs at {defined.value}, not at {level!r}")
    return kind, defined


def acquire_for(
    pool: WorkPool,
    kind: WorkSource | str,
    *,
    level: WorkLevel | Callable[[], WorkLevel | None] | None = None,
    should_stop: Callable[[], bool],
    slots: int = 1,
    timeout_s: float | None = None,
) -> Slot | None:
    """``pool.acquire`` for a kind of work, at the level its definition gives."""
    kind, level = _level_of_kind(kind, level)
    return pool.acquire(
        level, source=kind.value, should_stop=should_stop, slots=slots, timeout_s=timeout_s
    )


def submit_for[T](
    pool: WorkPool,
    kind: WorkSource | str,
    fn: Callable[..., T],
    *args: object,
    level: WorkLevel | None = None,
) -> Future[T]:
    """``pool.submit`` for a kind of work, at the level its definition gives."""
    kind, level = _level_of_kind(kind, level)
    return pool.submit(level, fn, *args, source=kind.value)


@contextmanager
def own_refresh() -> Iterator[None]:
    """Inside, a refresh on this thread is a worker's own, after its step: it
    wakes the source's workers only when the level it read has changed. An
    unchanged level holds nothing new for them, and an empty step of theirs
    would answer with a refresh of its own that wakes this worker."""
    _OWN_REFRESH.active = True
    try:
        yield
    finally:
        _OWN_REFRESH.active = False


class SourceLevel:
    """The level of the best work a two-level source has, kept in memory.

    ``refresh()`` runs the source's read query, stores the answer, then makes
    the pool evaluate and wakes the source's workers (inside ``own_refresh()``
    only when the answer changed). ``current()`` is what
    ``acquire`` is given: one attribute read, so the pool never runs a query
    under its lock. Until the first refresh it answers None (no work known).
    """

    def __init__(
        self,
        source: str,
        query: Callable[[], WorkLevel | None],
        *,
        pool: WorkPool,
        wake: Callable[[], object],
    ) -> None:
        self.source = source
        self._query = query
        self._pool = pool
        self._wake = wake
        self._level: WorkLevel | None = None

    def current(self) -> WorkLevel | None:
        return self._level

    def refresh(self) -> None:
        """Read the level again; on a query error keep the last value. Never raises."""
        try:
            level = self._query()
        # Reason: Never raises; on any query error the last value is kept.
        except Exception as e:  # noqa: BLE001
            log.debug("work level of %s not refreshed: %s", self.source, type(e).__name__)
            return
        changed = level != self._level
        self._level = level
        try:
            self._pool.evaluate()
            if changed or not getattr(_OWN_REFRESH, "active", False):
                self._wake()
        # Reason: Never raises; the level is kept even when it cannot be announced.
        except Exception as e:  # noqa: BLE001
            log.debug(
                "work level of %s refreshed but not announced: %s", self.source, type(e).__name__
            )


class UserTurns:
    """Which user goes next, kept in memory for one source: the least recently
    served first; a user never served comes first, in user-ID order or ``as_given``."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._serves = 0
        self._served: dict[int, int] = {}  # owner id -> serve counter

    def order(self, ids: Iterable[int], *, as_given: bool = False) -> list[int]:
        with self._lock:
            return sorted(ids, key=lambda owner: (self._served.get(owner, 0), as_given or owner))

    def served(self, owner: int) -> None:
        with self._lock:
            self._serves += 1
            self._served[owner] = self._serves


class MatcherToken:
    """One process-wide token: one fingerprint comparison loop at a time."""

    def __init__(self, *, stop_poll_s: float = 1.0) -> None:
        self._stop_poll_s = stop_poll_s
        self._cond = threading.Condition(threading.Lock())
        self._held = False

    @property
    def held(self) -> bool:
        """True between a successful take and its release; it does not say
        which thread holds the token."""
        with self._cond:
            return self._held

    def take(self, should_stop: Callable[[], bool]) -> bool:
        """Wait for the token and take it; False when the stop came first."""
        with self._cond:
            if not self._wait_free_locked(should_stop):
                return False
            self._held = True
            return True

    def try_take(self) -> bool:
        """Take the token if it is free; never waits."""
        with self._cond:
            if self._held:
                return False
            self._held = True
            return True

    def release(self) -> None:
        with self._cond:
            self._held = False
            self._cond.notify_all()

    def wait_free(self, *, should_stop: Callable[[], bool]) -> bool:
        """Wait until the token is free, without taking it; False when the stop
        came first."""
        with self._cond:
            return self._wait_free_locked(should_stop)

    def _wait_free_locked(self, should_stop: Callable[[], bool]) -> bool:
        while True:
            if not self._held:
                return True
            # The caller's code never runs under the token's lock.
            self._cond.release()
            try:
                stop = should_stop()
            finally:
                self._cond.acquire()
            if not self._held:
                return True
            if stop:
                return False
            self._cond.wait(self._stop_poll_s)
