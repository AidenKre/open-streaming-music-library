"""The threads of an import folder's watcher, handed to the folders inside it in turn."""

import functools
import itertools
import threading
from collections import deque
from collections.abc import Callable
from concurrent.futures import Future, ThreadPoolExecutor
from dataclasses import dataclass, field
from pathlib import Path
from typing import NamedTuple

from app.services.ingestion import is_archive
from app.services.work_pool import UserTurns


class Turn(NamedTuple):
    """The line a job waits in. ``folder``: None for work that is not the import of a file."""

    folder: str | None = None
    archive: bool = False


def file_turn(path: Path, people: Path | None) -> Turn:
    """The turn of the import of ``path``. ``people``: the folder whose first level is one folder
    for each person (compared as the dispatcher does, without case); None when all files share
    one line."""
    folder = ""
    if people is not None and path.is_relative_to(people):
        parts = path.relative_to(people).parts
        folder = parts[0].casefold() if len(parts) > 1 else ""
    return Turn(folder, is_archive(path))


class _Job[T](NamedTuple):
    number: int  # in the order of arrival
    archive: bool
    future: Future[T]
    call: Callable[[], T]

    def run(self) -> None:
        if not self.future.set_running_or_notify_cancel():
            return
        try:
            result = self.call()
        # Reason: As in the standard executor, the error belongs to whoever reads the future.
        except BaseException as exc:  # noqa: BLE001
            self.future.set_exception(exc)
        else:
            self.future.set_result(result)


@dataclass
class _Line:
    """The waiting jobs of one folder. Two queues, so that a song passes an archive that
    must wait for others to end."""

    songs: deque[_Job] = field(default_factory=deque)
    archives: deque[_Job] = field(default_factory=deque)

    def add(self, job: _Job) -> None:
        (self.archives if job.archive else self.songs).append(job)

    def take(self, *, archives: bool) -> _Job | None:
        """The oldest job, or with ``archives`` false the oldest that is no archive."""
        ready = [self.songs, self.archives] if archives else [self.songs]
        queues = [queue for queue in ready if queue]
        if not queues:
            return None
        return min(queues, key=lambda queue: queue[0].number).popleft()


class TurnExecutor(ThreadPoolExecutor):
    """Hands each free thread to the folder whose last job started longest ago; the jobs of one
    folder start in their order. Archives hold at most half of the threads.

    The standard executor queues one ``_work`` for each job. A thread that finds only archives
    that must wait goes idle; the thread that ends an archive then takes the next one."""

    def __init__(self, threads: int, turn_of: Callable[..., Turn]) -> None:
        """``turn_of`` is asked with the positional arguments of ``submit``."""
        super().__init__(max_workers=threads)
        self._turn_of = turn_of
        self._archives_max = max(1, threads // 2)
        self._lock = threading.Lock()  # guards all below
        self._archives_running = 0
        self._numbers = itertools.count()
        self._folder_ids: dict[str | None, int] = {}  # in the order they were first seen
        self._lines: dict[int, _Line] = {}  # only folders with a waiting job
        self._turns = UserTurns()

    def submit[**P, T](self, fn: Callable[P, T], /, *args: P.args, **kwargs: P.kwargs) -> Future[T]:
        turn = self._turn_of(fn, *args)
        future: Future[T] = Future()
        with self._lock:
            super().submit(self._work)  # raises after a shutdown: nothing is queued then
            job = _Job(
                next(self._numbers), turn.archive, future, functools.partial(fn, *args, **kwargs)
            )
            folder = self._folder_ids.setdefault(turn.folder, len(self._folder_ids))
            self._lines.setdefault(folder, _Line()).add(job)
        return future

    def shutdown(self, wait: bool = True, *, cancel_futures: bool = False) -> None:
        dropped: list[_Line] = []
        with self._lock:
            super().shutdown(wait=False, cancel_futures=cancel_futures)
            if cancel_futures:
                dropped.extend(self._lines.values())
                self._lines.clear()
        for line in dropped:
            for job in (*line.songs, *line.archives):
                job.future.cancel()
        if wait:
            super().shutdown(wait=True)

    def _work(self) -> None:
        while (job := self._take()) is not None:
            try:
                job.run()
            finally:
                if job.archive:
                    with self._lock:
                        self._archives_running -= 1

    def _take(self) -> _Job | None:
        with self._lock:
            archives = self._archives_running < self._archives_max
            for folder in self._turns.order(self._lines):
                line = self._lines[folder]
                job = line.take(archives=archives)
                if job is None:
                    continue
                if not line.songs and not line.archives:
                    del self._lines[folder]
                self._turns.served(folder)
                self._archives_running += job.archive
                return job
            return None
