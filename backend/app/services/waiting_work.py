"""The one list of server work that waits, in memory only.

Work that could not go on registers itself under a key (with a version where
the thing can change) and a callable that hands it back to its own entry
point. The list's own thread runs ``pass_due`` when the work pool's clock
signals it (the tick sets an event and nothing else: a question or a
hand-back is a disk read, and a read on a dead mount hangs; it then holds up
waiting work only). Each entry is looked at no more than once per
``LOOK_INTERVAL_S`` from its registration or its last look. A wait for room
asks the room question and is handed back only on enough; not enough and
unknown keep waiting. Any other wait is handed back when its look is due. One
look that fails ends neither the pass nor its entry.

A handed-back key is not handed back again until the work registers it again
(it failed once more), puts it back (``again``: it could not be tried now) or
the owner forgets it (it finished, or is gone). The caller's ready sentence is
written to the operator log once per key, version and sentence: a key that
waits again for another reason writes that one line; a changed version starts
over. A closed list hands nothing back, quietly takes no new entry and stops
its thread; the stop waits ``STOP_JOIN_S`` for it at most."""

import logging
import shutil
import threading
import time
from collections.abc import Callable, Hashable, Iterable
from dataclasses import dataclass, field
from pathlib import Path
from typing import NamedTuple

from app.core.disk_room import Room, room_for
from app.core.operator_log import operator_logger
from app.services.worker_thread import WorkerThread

logger = logging.getLogger(__name__)

LOOK_INTERVAL_S = 600
# How long the stop waits for the list's thread; a look that hangs past it is left behind.
STOP_JOIN_S = 3.0


class RoomNeeded(NamedTuple):
    """What a wait for room asks: whether ``directory``'s
    disk keeps ``floor`` bytes free after ``nbytes``."""

    directory: Path
    nbytes: int
    floor: int


@dataclass(eq=False)
class _Entry:
    version: Hashable
    hand_back: Callable[[], object]
    room: RoomNeeded | None
    since: float  # registration or last look
    in_flight: bool = field(default=False)


@dataclass(eq=False)
class _Announced:
    version: Hashable
    sentences: set = field(default_factory=set)


_ANY = object()  # ``forget`` without a version


class WaitingWork(WorkerThread):
    thread_name = "waiting-work"
    join_timeout_s = STOP_JOIN_S

    def __init__(
        self,
        *,
        clock: Callable[[], float] = time.monotonic,
        reader: Callable[[Path], object] = shutil.disk_usage,
    ) -> None:
        super().__init__()
        self._clock = clock
        self._reader = reader
        self._lock = threading.Lock()
        self._entries: dict[Hashable, _Entry] = {}
        self._announced: dict[Hashable, _Announced] = {}
        self._closed = False
        self._left_behind_told = False

    def wait(
        self,
        key: Hashable,
        version: Hashable,
        reason: str | Iterable[str] | None,
        hand_back: Callable[[], object],
        room: RoomNeeded | None = None,
        own: str | tuple[str, ...] | None = None,
    ) -> None:
        """``reason`` is one sentence, or the lines of one attempt (none: the work had no line
        of its own). ``own``: the sentence (or the tuple of sentences) that names the reason,
        when the lines carry others beside it (a diagnostic that differs between attempts);
        the lines are written once per ``own``, else once per distinct lines."""
        lines = (reason,) if isinstance(reason, str) else tuple(reason or ())
        reason_key = lines if own is None else own
        with self._lock:
            if self._closed:
                return
            self._entries[key] = _Entry(version, hand_back, room, self._clock())
            told = self._announced.get(key)
            if told is None or told.version != version:
                told = _Announced(version)
                self._announced[key] = told
            announce = reason_key not in told.sentences
            told.sentences.add(reason_key)
        if announce:
            for line in lines:
                operator_logger.warning("%s", line)

    def pass_due(self, now: float) -> None:
        with self._lock:
            if self._closed:
                return
            started = self._clock()
            due = [
                (key, entry)
                for key, entry in self._entries.items()
                if not entry.in_flight and now - entry.since >= LOOK_INTERVAL_S
            ]
        for key, entry in due:
            with self._lock:
                if self._closed:  # a stop during the pass asks no further question
                    return
                # Stamped at this entry's own look: a slow look before it does not shorten its wait.
                entry.since = now + (self._clock() - started)
            room = entry.room
            if room is not None:
                try:
                    answer = room_for(
                        room.directory, room.nbytes, room.floor, reader=self._reader
                    ).answer
                # Reason: This entry waits on and the pass goes on to the others.
                except Exception as exc:  # noqa: BLE001
                    logger.warning(
                        "the room for waiting work could not be asked (%s)", type(exc).__name__
                    )
                    continue
                if answer is not Room.ENOUGH:
                    continue
            with self._lock:
                if self._closed or self._entries.get(key) is not entry or entry.in_flight:
                    continue
                entry.in_flight = True
            try:
                entry.hand_back()
            # Reason: A failed hand-back leaves the entry waiting for the next pass.
            except Exception as exc:  # noqa: BLE001
                logger.warning("waiting work could not be handed back (%s)", type(exc).__name__)
                with self._lock:
                    entry.in_flight = False

    def again(self, key: Hashable, version: Hashable) -> None:
        """A handed-back work that could not be tried now waits again, as it was
        (its question, no new line); one for another version no longer waits."""
        with self._lock:
            entry = self._entries.get(key)
            if entry is None or not entry.in_flight:
                return
            if entry.version != version:
                self._entries.pop(key, None)
                self._announced.pop(key, None)
                return
            entry.in_flight = False
            entry.since = self._clock()

    def forget(self, key: Hashable, version: Hashable = _ANY) -> None:
        """Ends the wait of ``key``; with a version, only while that version waits
        (a late hand-back of an old version leaves a newer one alone)."""
        with self._lock:
            if version is not _ANY:
                entry = self._entries.get(key)
                if entry is None or entry.version != version:
                    return
            self._entries.pop(key, None)
            self._announced.pop(key, None)

    def close(self) -> None:
        """Hands nothing back from now on and stops the list's thread."""
        with self._lock:
            self._closed = True
            self._entries.clear()
        WorkerThread.request_stop(self)

    def on_tick(self) -> None:
        """The work pool's clock: signals the list's thread, nothing else."""
        self.wake()

    # The list's thread: one pass when signalled (or at the latest after one
    # interval), at the list's own clock.
    def _first_wait_s(self) -> float | None:
        return LOOK_INTERVAL_S

    def run_step(self) -> float:
        self.pass_due(self._clock())
        return LOOK_INTERVAL_S

    # In the teardown's list of background workers, so that it is closed before the
    # pool's clock and every worker are drained.
    def request_stop(self) -> None:
        self.close()

    def join(self, timeout: float | None = None) -> bool:
        """Waits for the list's thread, never longer than ``join_timeout_s``; a
        thread still in a look then is left behind (a daemon) with one line."""
        bound = self.join_timeout_s if timeout is None else min(timeout, self.join_timeout_s)
        ended = super().join(bound)
        if not ended and not self._left_behind_told:
            self._left_behind_told = True
            operator_logger.warning("Waiting work could not be stopped in time.")
        return ended
