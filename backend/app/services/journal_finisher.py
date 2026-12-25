"""Finishes, while the server runs, the file changes a writer had to leave behind."""

import logging
from pathlib import Path

from app.database.database import Database
from app.services.identity_wakeup import Notifier
from app.services.journal_recovery import PendingOldMasters
from app.services.track_locks import TrackLocks
from app.services.worker_thread import WorkerThread

log = logging.getLogger(__name__)

JOURNAL_FINISH_INTERVAL_S = 60.0


class JournalFinisher(WorkerThread):
    """Passes over the kept journal rows at a steady interval, whatever other work waits."""

    thread_name = "journal-finisher"

    def __init__(
        self,
        database: Database,
        music_library_dir: Path,
        track_locks: TrackLocks,
        *,
        identity_signal: Notifier,
        pending_old_masters: PendingOldMasters,
    ) -> None:
        super().__init__()

    def run_step(self) -> float:
        raise NotImplementedError
