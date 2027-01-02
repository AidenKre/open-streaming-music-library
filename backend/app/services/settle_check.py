"""Settle check.

After a loose file is organized into the library the import records the size
and modification time it was read at. This deferred check re-reads them after
a settle window much longer than the quiet window; if they changed, the track
is refreshed and the check repeats until one full window passes with no
change. Entries live in memory only (a stop loses them), the clock is
injected, and no lock is held while a refresh runs or while waiting.
"""

import functools
import itertools
import logging
import math
import threading
import time
from collections.abc import Callable
from contextlib import nullcontext
from enum import Enum
from pathlib import Path
from typing import NamedTuple

from app.core.disk_full import is_disk_full
from app.core.invariant import not_none
from app.database.database import Database
from app.library import Library
from app.services.audio_identity import snapshot_size, stat_snapshot
from app.services.encoded_cache import EncodedCache, evict_track_caches
from app.services.encoder_coordinator import EncoderCoordinator
from app.services.ffmpeg_runner import ToolOptions
from app.services.identity_wakeup import Notifier
from app.services.import_outcome import file_signature
from app.services.metadata import ProbeUnavailable, get_track_metadata, tool_options
from app.services.track_locks import TrackLocks
from app.services.waiting_work import WaitingWork
from app.services.work_pool import WorkPool, WorkSource, acquire_for
from app.services.worker_thread import WorkerThread

logger = logging.getLogger(__name__)

SETTLE_WINDOW_S = 30.0
# Longest real wait between looks at the stop flag and at new entries.
_POLL_S = 1.0
_MAX_DEFER_DOUBLINGS = 7
_MAX_REFRESH_FAILURES = 5
FULL_LINE = (
    "A track whose file changed after its import was not refreshed now"
    " (the disk is full); it is tried again later."
)


class Refresh(Enum):
    """What a refresh answered; ``run_due`` gives FULL or FAILED to one that raised."""

    KEEP_CHECKING = "keep_checking"
    DONE = "done"
    # For a track pending deletion: its entry waits again,
    # the gap doubling each time up to _MAX_DEFER_DOUBLINGS.
    DEFER = "defer"
    # The database refused the refresh for a full disk: the entry waits on the waiting-work list.
    FULL = "full"
    # Retried after a doubling gap; dropped after _MAX_REFRESH_FAILURES in a row.
    FAILED = "failed"


class _Entry(NamedTuple):
    """One track's scheduled look; deferrals and failures count those in a row.
    ``schedule_id`` tells a later schedule of the track from this one even when
    both carry the same signature."""

    owner_id: int
    path: Path
    signature: tuple[int, int] | None
    due: float
    schedule_id: int
    deferrals: int = 0
    failures: int = 0


class SettleCheck(WorkerThread):
    thread_name = "settle-check"

    def __init__(
        self,
        *,
        refresh: Callable[[str, int, Path], Refresh],
        clock: Callable[[], float] = time.monotonic,
        stop_event: threading.Event | None = None,
        window: float = SETTLE_WINDOW_S,
        waiting_work: WaitingWork | None = None,
    ) -> None:
        super().__init__()
        self._refresh = refresh
        # The application's list of waiting work (None: a refresh the database
        # refused is retried on the check's own back-off).
        self._waiting_work = waiting_work
        # Public and read at each use, so a test can swap it before scheduling.
        self.clock = clock
        # The shared import stop flag: a set flag ends the wait at once.
        if stop_event is not None:
            self._stop = stop_event
        self._window = window
        self._lock = threading.Lock()
        self._entries: dict[str, _Entry] = {}
        self._schedule_ids = itertools.count()

    def schedule(
        self, uuid_id: str, owner_id: int, path: Path, signature: tuple[int, int] | None
    ) -> None:
        with self._lock:
            self._entries.pop(uuid_id, None)
            self._entries[uuid_id] = _Entry(
                owner_id,
                Path(path),
                signature,
                self.clock() + self._window,
                next(self._schedule_ids),
            )

    def pending(self) -> list[str]:
        with self._lock:
            return list(self._entries)

    def run_due(self) -> None:
        now = self.clock()
        with self._lock:
            due = [(u, e) for u, e in self._entries.items() if e.due <= now]
        for uuid_id, scheduled in due:
            if self._stop.is_set():
                return
            signature = scheduled.signature
            current = file_signature(scheduled.path)
            if current is None or current == signature:
                self._drop(uuid_id, scheduled)
                continue
            try:
                result = self._refresh(uuid_id, scheduled.owner_id, scheduled.path)
            except Exception as exc:
                logger.exception("settle check: refresh of %s failed", uuid_id)
                result = (
                    Refresh.FULL
                    if self._waiting_work is not None and is_disk_full(exc)
                    else Refresh.FAILED
                )
            with self._lock:
                stored = self._entries.get(uuid_id)
                if stored is None or stored.schedule_id != scheduled.schedule_id:
                    # Rescheduled meanwhile: the newer entry stands (this
                    # signature's wait, if any, ends below).
                    result = None
                else:
                    kept = self._after(result, stored, current)
                    if kept is None:
                        del self._entries[uuid_id]
                    else:
                        self._entries[uuid_id] = kept
            if result is Refresh.FULL:
                not_none(self._waiting_work, "the list of waiting work").wait(
                    (self.thread_name, uuid_id),
                    signature,
                    FULL_LINE,
                    functools.partial(self._hand_back, uuid_id, signature),
                )
            else:
                self._end_wait(uuid_id, signature)

    def _after(self, result: Refresh, entry: _Entry, current: tuple[int, int]) -> _Entry | None:
        """``entry`` after a refresh that answered ``result``; None ends it."""
        if result is Refresh.FULL:
            # Nothing was refreshed: keep the scheduled signature so the
            # change is seen again when the list hands it back.
            return entry._replace(due=math.inf)
        if result is Refresh.DEFER:
            gap = self._window * 2 ** min(entry.deferrals, _MAX_DEFER_DOUBLINGS)
            return entry._replace(due=self.clock() + gap, deferrals=entry.deferrals + 1)
        if result is Refresh.FAILED:
            failures = entry.failures + 1
            if failures >= _MAX_REFRESH_FAILURES:
                return None
            return entry._replace(
                due=self.clock() + self._window * 2 ** (failures - 1), failures=failures
            )
        if result is Refresh.KEEP_CHECKING:
            return entry._replace(
                signature=current, due=self.clock() + self._window, deferrals=0, failures=0
            )
        return None

    def _hand_back(self, uuid_id: str, signature: tuple[int, int] | None) -> None:
        """The list's hand-back (on the list's own thread): the entry still
        waiting with that signature is due at once; one rescheduled meanwhile
        no longer waits at this signature."""
        if self._stop.is_set():
            return
        with self._lock:
            entry = self._entries.get(uuid_id)
            if entry is not None and entry.signature == signature and entry.due == math.inf:
                self._entries[uuid_id] = entry._replace(due=self.clock())
                return
        self._end_wait(uuid_id, signature)

    def _end_wait(self, uuid_id: str, signature: tuple[int, int] | None) -> None:
        if self._waiting_work is not None:
            self._waiting_work.forget((self.thread_name, uuid_id), signature)

    def _drop(self, uuid_id: str, scheduled: _Entry) -> None:
        with self._lock:
            entry = self._entries.get(uuid_id)
            if entry is not None and entry.schedule_id == scheduled.schedule_id:
                del self._entries[uuid_id]
        self._end_wait(uuid_id, scheduled.signature)

    def _wait_s(self) -> float:
        with self._lock:
            if not self._entries:
                return _POLL_S
            soonest = min(e.due for e in self._entries.values())
        return min(_POLL_S, max(0.0, soonest - self.clock()))

    def run_step(self) -> float:
        self.run_due()
        return self._wait_s()

    def _first_wait_s(self) -> float:
        return self._wait_s()

    def _wait(self, timeout: float | None) -> None:
        # The stop flag is the only thing that ends a wait early.
        self._stop.wait(timeout)

    def _run_loop(self) -> None:
        try:
            super()._run_loop()
        finally:
            with self._lock:
                self._entries.clear()

    def start(self) -> None:
        if self.is_running():
            return
        super().start()

    def is_running(self) -> bool:
        return self.is_alive()


def make_settle_refresh(
    *,
    database: Database,
    track_locks: TrackLocks,
    cache: EncodedCache,
    default_cache: EncodedCache | None,
    encoder_coordinator: EncoderCoordinator,
    identity_signal: Notifier | None = None,
    pool: WorkPool | None = None,
    should_stop: Callable[[], bool] = lambda: False,
) -> Callable[[str, int, Path], Refresh]:
    """The refresh the check calls when a file changed: re-read only the
    file-derived fields (never tags), then drop every cache entry built from
    the old content and, for the admin, warm again. DONE skips a track that
    was deleted, is pending deletion or was re-organized meanwhile. The refresh
    also marks the track's audio identity stale; ``identity_signal`` (anything
    with notify()) is woken once that has committed. With a ``pool`` the probe
    is a bulk job: its slot is asked for before the track lock (no thread waits
    for a slot while it holds a track lock), released on every exit, and a stop
    while waiting answers DEFER with nothing written. Without one no slot is
    taken."""

    def refresh(uuid_id: str, owner_id: int, path: Path) -> Refresh:
        slot = None
        if pool is not None:
            slot = acquire_for(pool, WorkSource.SETTLE_CHECK, should_stop=should_stop)
            if slot is None:
                return Refresh.DEFER
        with slot if slot is not None else nullcontext(), track_locks.lock(uuid_id):
            track = Library(database, owner_id).get_track_by_uuid(uuid_id)
            if track is None:
                # Deleted meanwhile: nothing to refresh, but an entry cached
                # from the old content would be orphaned.
                evict_track_caches(uuid_id, cache, default_cache)
                return Refresh.DONE
            if database.is_pending_deletion(uuid_id, owner_id=owner_id):
                # A deletion is in progress (its journal row is written under
                # this lock): write nothing. A committed deletion evicts the
                # caches itself; after a rollback the deferred entry is retried
                # (a window later at first, then with growing gaps).
                return Refresh.DEFER
            if Path(track.file_path).resolve() != Path(path).resolve():
                return Refresh.DONE
            try:
                with tool_options(ToolOptions(held=slot)):
                    meta = get_track_metadata(path)
            except ProbeUnavailable:
                meta = None
            if meta is None or meta.is_empty():
                # Unreadable for now, but the file changed: the identity from
                # the old bytes is stale.
                if (
                    database.mark_audio_identity_stale(uuid_id, "settle", owner_id=owner_id)
                    and identity_signal is not None
                ):
                    identity_signal.notify()
                return Refresh.KEEP_CHECKING
            stat = stat_snapshot(path)
            revision = database.refresh_track_audio_properties(
                uuid_id,
                codec=meta.codec,
                bitrate_kbps=meta.bitrate_kbps,
                sample_rate_hz=meta.sample_rate_hz,
                channels=meta.channels,
                duration=meta.duration,
                owner_id=owner_id,
                file_size=snapshot_size(stat),
            )
            if revision is None:
                return Refresh.DONE
            if identity_signal is not None:
                identity_signal.notify()
        evict_track_caches(uuid_id, cache, default_cache)
        encoder_coordinator.warm_imported(uuid_id, owner_id)
        return Refresh.KEEP_CHECKING

    return refresh
