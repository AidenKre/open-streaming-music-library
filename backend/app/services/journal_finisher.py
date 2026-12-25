"""Finishes, while the server runs, the file changes a writer had to leave behind."""

import logging
from pathlib import Path

from app.database.database import Database
from app.services.identity_wakeup import Notifier
from app.services.journal_recovery import PendingOldMasters, finish_kept_journal_rows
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
        self._database = database
        self._music_library_dir = music_library_dir
        self._track_locks = track_locks
        self._identity_signal = identity_signal
        self._pending_old_masters = pending_old_masters
        self._reported: set[tuple] = set()

    def _first_wait_s(self) -> float:
        # Start-up has just settled the journal.
        return JOURNAL_FINISH_INTERVAL_S

    def run_step(self) -> float:
        try:
            finish_kept_journal_rows(
                self._database,
                self._music_library_dir,
                self._track_locks,
                self._identity_signal,
                reported=self._reported,
                pending_old_masters=self._pending_old_masters,
            )
        # Reason: A failed pass must not end the worker thread; the next one tries again.
        except Exception as e:  # noqa: BLE001
            log.warning("journal finisher failed: %s", type(e).__name__)
        return JOURNAL_FINISH_INTERVAL_S
