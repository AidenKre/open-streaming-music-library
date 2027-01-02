"""The rest of the machine's load, for the work pool's adaptive budget.

The load average is the whole machine's, so the pool subtracts its own load and
the cores it never uses.
"""

import math
import os
import time
from collections.abc import Callable
from pathlib import Path

from app.core.operator_log import operator_logger
from app.services.work_pool import failure_line_due

_FAILED_TEXT = "the load probe failed; the work pool follows playback only"


def _system_loadavg() -> tuple[float, float, float]:
    """The system's load average, looked up when it is read, so a system
    without one still imports this module; the read then fails like any other
    failing read."""
    loadavg = getattr(os, "getloadavg", None)
    if loadavg is None:
        raise OSError("no load average on this system")
    return loadavg()


class LoadProbe:
    """Reads the one-minute load average. When it cannot be read, the rest of
    the machine's load is 0 for that tick, with one WARNING an hour."""

    def __init__(
        self,
        *,
        loadavg: Callable[[], tuple[float, float, float]] = _system_loadavg,
        cpu_count: Callable[[], int | None] = os.cpu_count,
        clock: Callable[[], float] = time.monotonic,
    ) -> None:
        self._loadavg = loadavg
        self._cpu_count = cpu_count
        self._clock = clock
        self._last_warning: float | None = None
        self.works = True  # the last read succeeded

    def other_load(self, own: float, hard_max: int) -> float | None:
        """Cores' worth of work by the rest of the machine: the one-minute load
        less the pool's own load and the cores the pool never uses, never below 0."""
        load = self._read()
        if load is None:
            self._warn()
            return 0.0
        cores = self._cpu_count()
        spare = max(0, cores - hard_max) if cores is not None else 0
        return max(0.0, load - own - spare)

    def check(self) -> bool:
        """One read with no warning (the start-up read, which has its own line)."""
        self._read()
        return self.works

    def _read(self) -> float | None:
        try:
            load = float(self._loadavg()[0])
        # Reason: Any failure to read the load average marks the probe as not working.
        except Exception:  # noqa: BLE001
            self.works = False
            return None
        self.works = True
        return load

    def _warn(self) -> None:
        now = self._clock()
        if not failure_line_due(self._last_warning, now):
            return
        self._last_warning = now
        operator_logger.warning(_FAILED_TEXT)


def read_cpu_max(path: Path = Path("/sys/fs/cgroup/cpu.max")) -> int | None:
    """The container's processor quota in whole cores (rounded up), or None for
    no quota, an unreadable file or a malformed one. Control group version 2
    only."""
    try:
        quota_text, period_text = path.read_text(encoding="utf-8").split()[:2]
        if quota_text == "max":
            return None
        quota = int(quota_text)
        period = int(period_text)
    except (OSError, ValueError):
        return None
    if quota <= 0 or period <= 0:
        return None
    return math.ceil(quota / period)
