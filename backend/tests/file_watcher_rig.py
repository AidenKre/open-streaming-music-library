"""The set-up the tests of the import folder's watcher share: a watcher with the usual
arguments, and stand-ins for its executor, its clock and its stop flag."""

import threading
from collections.abc import Callable
from concurrent.futures import Future
from pathlib import Path
from typing import Any, TypedDict, Unpack, cast

from app.services import file_watcher
from app.services.file_watcher import FileWatcher
from app.services.import_outcome import ImportOutcome
from app.services.waiting_work import WaitingWork
from app.services.work_pool import WorkPool
from tests.manual_clock import ManualClock
from tests.rows import must

# A look's clock far above every file's mtime: each file is older than the look's minimum age.
LATE_LOOK_CLOCK = 4_000_000_000.0
# The operator's line for a file the server cannot open for reading.
UNREADABLE_LINE = (
    "A file in an import folder cannot be opened for reading by the server, so it was "
    "not imported; it is looked at again when it changes."
)


class WatcherOptions(TypedDict, total=False):
    """The watcher's arguments that a test gives only when it is about them."""

    stop_event: threading.Event | None
    waiting_work: WaitingWork | None
    rescan_clock: Callable[[], float] | None
    follow_folder_links: bool
    owned_folders: Callable[[], set[str] | None] | None


def build_watcher(
    import_dir: Path,
    on_file: Callable[[Path], ImportOutcome | None],
    *,
    pool: WorkPool | None = None,
    threads: int = 8,
    quiet_window_s: float | None = None,
    poll_s: float = 0.2,
    **options: Unpack[WatcherOptions],
) -> FileWatcher:
    if quiet_window_s is None:
        quiet_window_s = file_watcher.STABILITY_QUIET_WINDOW_S
    return FileWatcher(
        import_dir,
        on_file,
        pool=pool,
        threads=threads,
        quiet_window_s=quiet_window_s,
        poll_s=poll_s,
        **options,
    )


class DrivenExecutor:
    """An executor that runs a submitted import only when the test says so, on
    the test's own thread: nothing waits on a real future or on real time. An
    import that feeds another (a hand-back) is run in the same drain."""

    def __init__(self) -> None:
        self.pending: list[
            tuple[Future, Callable[..., object], tuple[object, ...], dict[str, object]]
        ] = []
        self.closed = False

    def submit(self, fn: Callable[..., object], *args: object, **kwargs: object) -> Future:
        if self.closed:
            raise RuntimeError("cannot schedule new futures after shutdown")
        future: Future = Future()
        self.pending.append((future, fn, args, kwargs))
        return future

    def run_next(self) -> None:
        """A job that raises raises here; its future holds the error too, so a stop
        does not wait for it."""
        future, fn, args, kwargs = self.pending.pop(0)
        if not future.set_running_or_notify_cancel():
            return
        try:
            future.set_result(fn(*args, **kwargs))
        except BaseException as error:
            future.set_exception(error)
            raise

    def run_pending(self) -> None:
        while self.pending:
            self.run_next()

    def shutdown(self, wait: bool = True, *, cancel_futures: bool = False) -> None:
        self.closed = True
        if cancel_futures:
            for future, *_ in self.pending:
                future.cancel()
            self.pending.clear()


def drive(watcher: FileWatcher) -> DrivenExecutor:
    """Shuts the watcher's executor down and puts a driven one in its place."""
    watcher.executor.shutdown(wait=False)
    driven = DrivenExecutor()
    cast(Any, watcher).executor = driven
    return driven


def settle(watcher: FileWatcher) -> None:
    """Wait for every submitted import to finish, and for every import one of them
    queued in turn (it is recorded before the one that queued it ends); an error the
    watcher did not catch fails the test here. A driven executor runs them here instead."""
    if isinstance(watcher.executor, DrivenExecutor):
        watcher.executor.run_pending()
        return
    drained: set = set()
    while pending := watcher._futures.copy() - drained:
        for future in pending:
            future.result(timeout=10)
            drained.add(future)


class FakeClock(ManualClock):
    """A monotonic clock that only moves when the code under test sleeps.
    ``events`` maps a time to a callback run once the clock reaches it (a
    writer appending, a touch)."""

    def __init__(self, events: dict[float, Callable[[], object]] | None = None) -> None:
        super().__init__(now=0.0)
        self.events = sorted((events or {}).items())

    def advance(self, seconds: float) -> None:
        self.now = round(self.now + seconds, 6)

    def sleep(self, seconds: float) -> None:
        self.advance(seconds)
        while self.events and self.events[0][0] <= self.now:
            _, action = self.events.pop(0)
            action()


class ClockedStop(threading.Event):
    """The watcher's stop flag whose poll wait moves the fake clock instead of waiting."""

    def __init__(self, clock: FakeClock) -> None:
        super().__init__()
        self.clock = clock

    def wait(self, timeout: float | None = None) -> bool:
        if not self.is_set():
            self.clock.sleep(must(timeout))
        return self.is_set()
