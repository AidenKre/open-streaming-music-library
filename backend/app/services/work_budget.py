"""The sizes of the work pool's budget: its ceiling, its base value and the adaptive value."""

import math
import os
from collections.abc import Callable

from app.core.operator_log import operator_logger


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
