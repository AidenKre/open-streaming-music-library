"""An import folder watched with a list of waiting work, on a clock the test moves.

A test that uses it also takes the ``virtual_stability`` fixture (or one built on
it), so no quiet window waits on real time."""

import os
from collections.abc import Callable
from pathlib import Path

from watchdog.events import FileSystemEvent

from app.services.import_outcome import ImportOutcome
from app.services.waiting_work import WaitingWork
from tests.file_watcher_rig import build_watcher, settle
from tests.manual_clock import ManualClock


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
        self.watcher = build_watcher(import_dir, on_file, threads=1, waiting_work=self.waiting)

    def dispatch(self, event: FileSystemEvent) -> None:
        self.watcher.dispatch(event)
        settle(self.watcher)

    def pass_time(self, seconds: float) -> None:
        self.clock.advance(seconds)
        self.waiting.pass_due(self.clock.now)
        settle(self.watcher)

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
