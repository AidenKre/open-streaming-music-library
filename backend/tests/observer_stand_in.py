"""An inert stand-in for watchdog's ``Observer``: no platform watch, no thread,
no event delivered.

It keeps what a watcher asks of it (``scheduled``) and the life a stop relies
on: ``start`` makes it alive, ``stop`` records the stop request, and ``join``
ends it only after that request, so a teardown that skips a stop leaves it
alive. A stop or a join before a successful start fails, as a teardown that
meets an observer that never ran must not happen.

``inert_observer`` installs it as ``file_watcher.Observer`` for one test;
``FileWatcher.start_file_watcher`` and ``stop_watchers`` stay real.
"""

import pytest
from watchdog.events import FileSystemEventHandler


class InertObserver:
    def __init__(self, *args: object, **kwargs: object) -> None:
        self.scheduled: list[tuple[FileSystemEventHandler, str, bool]] = []
        self.alive = False
        self.started = False
        self.stop_requested = False

    def schedule(self, handler: FileSystemEventHandler, path: str, recursive: bool = False) -> None:
        self.scheduled.append((handler, path, recursive))

    def start(self) -> None:
        self.started = True
        self.alive = True

    def stop(self) -> None:
        if not self.started:
            raise RuntimeError("an observer that never started was stopped")
        self.stop_requested = True

    def join(self, timeout: float | None = None) -> None:
        if not self.started:
            raise RuntimeError("an observer that never started was joined")
        if self.stop_requested:
            self.alive = False

    def is_alive(self) -> bool:
        return self.alive


@pytest.fixture
def inert_observer(monkeypatch: pytest.MonkeyPatch) -> type[InertObserver]:
    """``file_watcher.Observer`` is ``InertObserver`` for this test (monkeypatch
    puts the real one back after the test's client has stopped)."""
    from app.services import file_watcher

    monkeypatch.setattr(file_watcher, "Observer", InertObserver)
    return InertObserver
