"""The work monitor: every ``MONITOR_INTERVAL_S`` it counts what waits in four sources and
how old the oldest waiting job is, and stores the figures as one JSON value.

The four sources are ``upload_check`` (interactive and bulk apart), ``upload_import``,
``identity`` and ``import_folder``. The counting queries are the database's; the pool's
counters come from ``WorkPool.snapshot()``, of which only ``budget``, ``base_budget``,
``playback``, ``other_load``, ``hard_maximum``, ``finished``, ``finished_by_level`` and
``seconds_at_zero`` are read.

The stored value (``app_settings`` key ``WORK_STATUS_KEY``) is the dict built in ``measure``;
``work status`` prints its 24-hour figures and computes none of its own. ``samples``,
``warned_at``, ``uncleared`` and ``zero_at`` are read back at start, so a restart keeps them; a
stored value without ``zero_at`` or ``uncleared`` reads as none known.

The identity age
  The time since the identity count last read zero in this run: at a start the age runs
  from the first measurement, so a stop is never counted in it.

The 24-hour figures
  The pool's counters (``finished`` per line, ``seconds_at_zero``) only grow, and start at
  0 again with the server. A figure over 24 hours therefore sums the differences of
  consecutive points of the same boot and adds the first point of each later boot as it
  stands; it is never negative. A count (not a counter) changes by the count now minus the
  count of the sample 24 hours earlier, or is unknown (``None``) while no sample is that old
  or the latest that old is older than ``START_MAX_AGE_S`` (the server was stopped between).
"""

import itertools
import json
import time
from collections.abc import Callable, Sequence
from dataclasses import dataclass
from typing import Protocol

from app.core.invariant import not_none
from app.core.operator_log import operator_logger
from app.core.sqlite_busy import is_sqlite_busy
from app.database.database import Database
from app.services.work_pool import PoolSnapshot, failure_line_due
from app.services.worker_thread import WorkerThread

MONITOR_INTERVAL_S = 60
WORK_STATUS_KEY = "work_status"

STATUS_VERSION = 2
SAMPLE_EVERY_S = 3600
MAX_SAMPLES = 25
WINDOW_S = 24 * 3600
# At most one WARNING per source and level in this time while a condition holds.
WARN_EVERY_S = 24 * 3600
# The oldest a sample may be to start a count's 24 hours: samples come once an hour, so an
# older one means the monitor did not run between (a stop), and the figure would span it.
START_MAX_AGE_S = WINDOW_S + 2 * SAMPLE_EVERY_S

# The pool's sources the monitor measures and the levels each is reported at.
SOURCE_LEVELS = (
    ("upload_check", "interactive"),
    ("upload_check", "bulk"),
    ("upload_import", "bulk"),
    ("identity", "maintenance"),
    ("import_folder", "bulk"),
)


@dataclass(frozen=True)
class BacklogThresholds:
    interactive_age_s: int
    bulk_age_s: int
    maintenance_age_s: int


def window_points(samples: list[dict], current: dict, now: int) -> list[dict]:
    """The points a 24-hour figure is made of: from the latest sample at least 24 hours
    old (or from the oldest sample when none is that old), up to the current point."""
    start = 0
    for index, sample in enumerate(samples):
        if sample["at"] <= now - WINDOW_S:
            start = index
    return [*samples[start:], current]


def counter_sum(points: list[dict], read: Callable[[dict], float]) -> int:
    """The growth of one counter over ``points``: the differences of consecutive points of
    the same boot, and the first point of each later boot as it stands. Never negative."""
    total = 0.0
    for before, after in itertools.pairwise(points):
        if before["boot_id"] == after["boot_id"]:
            total += max(0.0, read(after) - read(before))
        else:
            total += max(0.0, read(after))
    return int(total)


def day_start(samples: list[dict], now: int) -> dict | None:
    """The sample a count's 24 hours start at: the latest at least 24 hours old, if it is
    not older than ``START_MAX_AGE_S``; else None."""
    earlier = None
    for sample in samples:
        if sample["at"] <= now - WINDOW_S:
            earlier = sample
    if earlier is None or earlier["at"] < now - START_MAX_AGE_S:
        return None
    return earlier


def count_change(samples: list[dict], key: str, waiting_now: int, now: int) -> int | None:
    """``waiting_now`` minus the count of the day's start sample (``day_start``); None
    while there is none or that sample did not measure ``key``."""
    earlier = day_start(samples, now)
    if earlier is None or key not in earlier["waiting"]:
        return None
    return waiting_now - earlier["waiting"][key]


def above_zero_for_a_day(samples: list[dict], key: str, now: int, last_zero_at: int | None) -> bool:
    """True when the count of ``key`` was above zero without a break for the last 24 hours:
    the latest sample at least 24 hours old exists and reads above zero, no sample since
    reads zero (or lacks the key), and ``last_zero_at`` (the last measurement that read zero,
    kept across a restart) is not inside the 24 hours. The day's start sample is
    ``day_start``'s."""
    cutoff = now - WINDOW_S
    if last_zero_at is not None and last_zero_at > cutoff:
        return False
    earlier = day_start(samples, now)
    if earlier is None or earlier["waiting"].get(key, 0) <= 0:
        return False
    return all(sample["waiting"].get(key, 0) > 0 for sample in samples if sample["at"] >= cutoff)


class _PoolCounters(Protocol):
    def snapshot(self) -> PoolSnapshot: ...


class _WaitingFiles(Protocol):
    def waiting_count(self) -> tuple[int, float | None]: ...


class WorkMonitor(WorkerThread):
    thread_name = "work-monitor"

    def __init__(
        self,
        database: Database,
        *,
        pool: _PoolCounters,
        watchers: Callable[[], Sequence[_WaitingFiles]],
        identity_enabled: bool,
        thresholds: BacklogThresholds,
        boot_id: str,
        clock: Callable[[], float] = time.time,
    ) -> None:
        super().__init__()
        self._database = database
        self._pool = pool
        self._watchers = watchers
        self._identity_enabled = identity_enabled
        self._thresholds = thresholds
        self._boot_id = boot_id
        self._clock = clock
        self._samples: list[dict] = []
        self._warned_at: dict[str, int] = {}
        # The keys that warned and have not read zero since: what decides the cleared line.
        self._uncleared: set[str] = set()
        # The last measurement that read zero, per "source/level": the hourly samples cannot
        # show a zero that came and went between two of them. Stored, so a restart keeps it.
        self._zero_at: dict[str, int] = {}
        # This run's first measurement: the identity age never runs from before it.
        self._first_measured_at: int | None = None
        # When a measurement failure of each kind (busy, or the exception's type name) was
        # last logged; emptied by a measurement that worked. Kinds are few, so it stays small.
        self._failure_logged_at: dict[str, float] = {}
        self._read_stored()
        # The last measurement: its stored value and its 24-hour figures.
        self.last_status: dict | None = None
        self.last_figures: dict | None = None

    def _read_stored(self) -> None:
        raw = self._database.get_setting(WORK_STATUS_KEY)
        if not raw:
            return
        try:
            stored = json.loads(raw)
            if stored["v"] != STATUS_VERSION:
                return
            samples = [
                {
                    "at": int(s["at"]),
                    "boot_id": str(s["boot_id"]),
                    "finished": {k: int(v) for k, v in s["finished"].items()},
                    "budget_zero_s": int(s["budget_zero_s"]),
                    "waiting": {k: int(v) for k, v in s["waiting"].items()},
                }
                for s in stored["samples"]
            ]
            warned_at = {k: int(v) for k, v in stored["warned_at"].items()}
            uncleared = {str(k) for k in stored.get("uncleared", [])}
            source_zero_at = {k: int(v) for k, v in stored.get("zero_at", {}).items()}
        except (ValueError, TypeError, KeyError, AttributeError):
            return  # a value this code did not write: start the history again
        self._samples = samples[-MAX_SAMPLES:]
        self._warned_at = warned_at
        self._uncleared = uncleared
        self._zero_at = source_zero_at

    def _folder_backlog(self) -> tuple[int, int | None]:
        waiting = 0
        starts = []
        for watcher in self._watchers():
            count, oldest = watcher.waiting_count()
            waiting += count
            if oldest is not None:
                starts.append(oldest)
        if not starts:
            return waiting, None
        return waiting, max(0, int(time.monotonic() - min(starts)))

    def _measure_sources(self, now: int) -> tuple[dict, dict[str, int]]:
        """The ``sources`` of the stored value and the waiting count per ``source/level``."""

        def state(waiting: int, oldest_age_s: int | None) -> dict:
            return {"waiting": waiting, "oldest_age_s": oldest_age_s}

        check = self._database.upload_check_backlog(now, self._boot_id)
        imports = self._database.upload_import_backlog(now, self._boot_id)
        folder = self._folder_backlog()
        sources: dict = {
            "upload_check": {
                "interactive": state(*check["interactive"]),
                "bulk": state(*check["bulk"]),
            },
            "upload_import": {"bulk": state(*imports)},
        }
        if self._identity_enabled:
            layers = self._database.identity_backlog()
            # From the last zero of this run, or this run's first measurement (a stop is not
            # in the age). The zero of this measurement is recorded with the others.
            first = not_none(self._first_measured_at, "the first measurement")
            zero = max(self._zero_at.get("identity/maintenance", first), first)
            sources["identity"] = {
                "maintenance": state(
                    layers["pending"],
                    None if layers["pending"] == 0 else max(0, now - zero),
                ),
                "layers": {k: layers[k] for k in ("exact", "fingerprint", "match")},
            }
        sources["import_folder"] = {"bulk": state(*folder)}
        waiting = {
            f"{source}/{level}": sources[source][level]["waiting"]
            for source, level in SOURCE_LEVELS
            if source in sources
        }
        return sources, waiting

    def run_step(self) -> float:
        try:
            self.measure()
        # Reason: Busy or another error, the next interval measures again.
        except Exception as e:  # noqa: BLE001
            # The database was busy, or another error: the next interval measures again. A
            # failure that repeats, busy or not, is logged once an hour.
            now = self._clock()
            busy = is_sqlite_busy(e)
            kind = "busy" if busy else type(e).__name__
            if failure_line_due(self._failure_logged_at.get(kind), now):
                self._failure_logged_at[kind] = now
                if busy:
                    operator_logger.warning(
                        "work monitor measurement failed: the database was busy"
                    )
                else:
                    operator_logger.error("work monitor measurement failed: %s", type(e).__name__)
        else:
            self._failure_logged_at.clear()
        return MONITOR_INTERVAL_S

    @staticmethod
    def _finished_count(snap: PoolSnapshot, source: str, level: str) -> int:
        """The jobs finished at one line's level: by level where the source has several
        lines, else every finished job of the source (its waiting count covers every level)."""
        if sum(1 for s, _ in SOURCE_LEVELS if s == source) > 1:
            return int(snap.finished_by_level.get(f"{source}/{level}", 0))
        return int(snap.finished.get(source, 0))

    def measure(self) -> None:
        """One measurement: count the backlogs, work out the 24-hour figures, add the hourly
        sample when one is due, and store the snapshot."""
        now = int(self._clock())
        # A clock that stepped back leaves times in the future: drop them, so the samples and
        # the warnings start again from what can be trusted.
        self._samples = [s for s in self._samples if s["at"] <= now]
        self._warned_at = {k: at for k, at in self._warned_at.items() if at <= now}
        self._zero_at = {k: at for k, at in self._zero_at.items() if at <= now}
        if self._first_measured_at is None or self._first_measured_at > now:
            self._first_measured_at = now
        snap = self._pool.snapshot()
        sources, waiting = self._measure_sources(now)
        current = {
            "at": now,
            "boot_id": self._boot_id,
            "finished": {
                f"{source}/{level}": self._finished_count(snap, source, level)
                for source, level in SOURCE_LEVELS
            },
            "budget_zero_s": int(snap.seconds_at_zero),
            "waiting": waiting,
        }
        points = window_points(self._samples, current, now)
        figures = {
            "finished_24h": {
                key: counter_sum(points, lambda p, key=key: p["finished"].get(key, 0))
                for key in waiting
            },
            "budget_zero_s_24h": counter_sum(points, lambda p: p["budget_zero_s"]),
            "change_24h": {
                key: count_change(self._samples, key, count, now) for key, count in waiting.items()
            },
        }
        self._check_backlogs(now, sources, waiting, figures, snap)
        if not self._samples or now - self._samples[-1]["at"] >= SAMPLE_EVERY_S:
            self._samples = [*self._samples, current][-MAX_SAMPLES:]
        status = {
            "v": STATUS_VERSION,
            "taken_at": now,
            "hard_maximum": int(snap.hard_maximum),
            "budget": int(snap.budget),
            "base_budget": int(snap.base_budget),
            "playback": int(snap.playback),
            "other_load": None if snap.other_load is None else float(snap.other_load),
            "budget_zero_s_24h": figures["budget_zero_s_24h"],
            "finished_24h": figures["finished_24h"],
            "change_24h": figures["change_24h"],
            "sources": sources,
            "samples": self._samples,
            "warned_at": self._warned_at,
            "uncleared": sorted(self._uncleared),
            "identity_zero_at": self._zero_at.get("identity/maintenance"),
            "zero_at": self._zero_at,
        }
        self.last_status = status
        self.last_figures = figures
        self._database.set_setting(WORK_STATUS_KEY, json.dumps(status))

    def _threshold_s(self, level: str) -> int:
        if level == "interactive":
            return self._thresholds.interactive_age_s
        if level == "maintenance":
            return self._thresholds.maintenance_age_s
        return self._thresholds.bulk_age_s

    def _check_backlogs(
        self, now: int, sources: dict, waiting: dict[str, int], figures: dict, snap: PoolSnapshot
    ) -> None:
        """Warn for each source and level whose backlog is too old or not shrinking (at most
        once in 24 hours), and say so once when a source that warned is empty again. A warning
        time is dropped only by its age."""
        self._warned_at = {
            key: at for key, at in self._warned_at.items() if 0 <= now - at < WARN_EVERY_S
        }
        for source, level in SOURCE_LEVELS:
            key = f"{source}/{level}"
            if key not in waiting:
                continue
            count = waiting[key]
            if count == 0:
                self._zero_at[key] = now
                if key in self._uncleared:
                    # The first zero since the warning.
                    self._uncleared.discard(key)
                    operator_logger.info(
                        "work backlog: source=%s level=%s reason=cleared", source, level
                    )
                continue
            oldest = sources[source][level]["oldest_age_s"]
            change = figures["change_24h"][key]
            if oldest is not None and oldest >= self._threshold_s(level):
                reason = "too_old"
            elif (
                change is not None
                and change >= 0
                and above_zero_for_a_day(self._samples, key, now, self._zero_at.get(key))
            ):
                reason = "not_shrinking"
            else:
                continue
            last = self._warned_at.get(key)
            if last is not None and 0 <= now - last < WARN_EVERY_S:
                continue
            self._warned_at[key] = now
            self._uncleared.add(key)
            operator_logger.warning(
                "work backlog: source=%s level=%s reason=%s waiting=%d oldest_age_s=%s "
                "change_24h=%s finished_24h=%d budget_now=%d budget_zero_s_24h=%d",
                source,
                level,
                reason,
                count,
                "unknown" if oldest is None else oldest,
                "unknown" if change is None else f"{change:+d}",
                figures["finished_24h"][key],
                snap.budget,
                figures["budget_zero_s_24h"],
            )
