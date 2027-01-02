"""An import folder watched with a list of waiting work, on a clock the test moves.

A test that uses it also takes the ``virtual_stability`` fixture (or one built on
it), so no quiet window waits on real time."""

import os
from collections.abc import Callable
from pathlib import Path

from watchdog.events import FileSystemEvent

from app.services import file_watcher
from app.services.file_watcher import FileWatcher
from app.services.import_outcome import ImportOutcome
from app.services.waiting_work import WaitingWork
from tests.manual_clock import ManualClock
from tests.test_file_watcher_events import _settle


class WatchedFolder:
    def __init__(
        self, import_dir: Path, ingest: Callable[[Path], ImportOutcome], clock: ManualClock
    ) -> None:
        self.attempts: list[tuple[str, ImportOutcome]] = []

        def on_file(path: Path) -> ImportOutcome:
            outcome = ingest(path)
            self.attempts.append((path.name, outcome))
            return outcome

        self.clock = clock
        self.waiting = WaitingWork(clock=clock)
        self.watcher = FileWatcher(
            import_dir,
            on_file,
            pool=None,
            threads=1,
            quiet_window_s=file_watcher.STABILITY_QUIET_WINDOW_S,
            poll_s=0.2,
            waiting_work=self.waiting,
        )

    def dispatch(self, event: FileSystemEvent) -> None:
        self.watcher.dispatch(event)
        _settle(self.watcher)

    def pass_time(self, seconds: float) -> None:
        self.clock.advance(seconds)
        self.waiting.pass_due(self.clock.now)
        _settle(self.watcher)

    def files(self) -> list[str]:
        root = self.watcher.import_dir
        return sorted(p.relative_to(root).as_posix() for p in root.rglob("*") if p.is_file())


def replace_with_twin(path: Path, content: bytes) -> None:
    """Another file at ``path``, of the old one's date: with content as long as the old
    one's, only the entry itself tells the two apart."""
    old = path.stat()
    assert len(content) == old.st_size
    twin = path.with_name(f"{path.name}.part")
    twin.write_bytes(content)
    os.utime(twin, ns=(old.st_atime_ns, old.st_mtime_ns))
    twin.replace(path)
