"""The worker that runs the batch edits accepted for the background, one at a time."""

from pathlib import Path

from app.database.database import Database
from app.services.track_editor import TrackEditor
from app.services.track_locks import TAG_EDIT_WAIT_S, TrackLocks
from app.services.work_pool import WorkPool
from app.services.worker_thread import PollingWorkerThread

# An accepted batch wakes the worker; this finds the ones put back in the queue.
IDLE_POLL_S = 5.0


class BatchEditWorker(PollingWorkerThread):
    thread_name = "batch edit worker"

    def __init__(
        self,
        database: Database,
        *,
        track_editor: TrackEditor,
        track_locks: TrackLocks,
        pool: WorkPool,
        music_library_dir: Path,
        boot_id: str,
        lock_wait_s: float = TAG_EDIT_WAIT_S,
    ) -> None:
        super().__init__(idle_poll_s=IDLE_POLL_S)

    def process_one(self) -> str:
        """Run the batch that has waited longest: ``done`` once it is saved or
        refused, ``idle`` when none waits, ``error`` to try the same one again."""
        raise NotImplementedError
