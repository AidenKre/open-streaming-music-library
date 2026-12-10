"""The size pass: a background worker that records the size of every track whose size
is unknown (NULL).

Every writer of a master file records the size with the change, so the pass has no
backlog; it repairs a recovery that could not read the file and any writer that missed.
It stats the files outside any transaction, writes the sizes in one short transaction,
runs no audio tool and takes no pool slot. A track with a kept journal row is skipped by
the read (its path may hold another track's file).

Once after each start it also compares every recorded size with its file, in batches a
second apart. A file that is no longer the size recorded for it is handed to the settle
check, whose refresh records its size, duration, bitrate and codec and marks its audio
identity stale in one go; the check writes nothing to it, so a refresh that never lands is
found again at the next start. A file that cannot be read keeps the size recorded
for it. A check stopped before its end writes no line: the next start checks again.
"""

import logging
import os
import time
from collections.abc import Callable
from pathlib import Path

from app.core.operator_log import operator_logger
from app.database.database import Database
from app.database.size_pass_queries import ChangedSize, FoundSize
from app.services.settle_check import SettleCheck
from app.services.work_pool import failure_line_due
from app.services.worker_thread import WorkerThread

log = logging.getLogger(__name__)

SIZE_PASS_INTERVAL_S = 60.0
SIZE_PASS_BATCH = 500
# The wait between two batches of the check after start.
SIZE_CHECK_GAP_S = 1.0
# The lines at the end of the check after start, each written only when its count is above 0.
HANDED_ONE_LINE = (
    "Size check after start: 1 file is no longer the size recorded for it; it is read again (size, "
    "duration, bitrate and codec) and its audio identity is checked again."
)
HANDED_LINE = (
    "Size check after start: %d files are no longer the size recorded for them; each is read again "
    "(size, duration, bitrate and codec) and its audio identity is checked again."
)
UNREADABLE_ONE_LINE = (
    "Size check after start: 1 file could not be read and keeps the size recorded for it."
)
UNREADABLE_LINE = (
    "Size check after start: %d files could not be read and keep the size recorded for them."
)


class SizePass(WorkerThread):
    thread_name = "size-pass"

    def __init__(
        self,
        database: Database,
        *,
        interval_s: float = SIZE_PASS_INTERVAL_S,
        batch: int = SIZE_PASS_BATCH,
        clock: Callable[[], float] = time.monotonic,
        settle_check: SettleCheck,
    ) -> None:
        super().__init__()
        self._database = database
        self._interval_s = interval_s
        self._batch = batch
        self._clock = clock
        self._last_owner: int | None = None  # None after a start
        self._resume: dict[int, int] = {}
        # When the last failure was logged; None after a pass that did not fail.
        self._failure_logged_at: float | None = None
        self._check_after: int | None = 0  # None once the check is done
        self._check_changed = 0
        self._check_unreadable = 0
        self._settle_check = settle_check

    def run_step(self) -> float:
        checking = False
        try:
            self._pass()
            checking = self._check()
        # Reason: A failed pass must not end the worker thread; the line is rate limited.
        except Exception as e:  # noqa: BLE001
            now = self._clock()
            if failure_line_due(self._failure_logged_at, now):
                self._failure_logged_at = now
                log.warning("size pass failed: %s", type(e).__name__)
        else:
            self._failure_logged_at = None
        return SIZE_CHECK_GAP_S if checking else self._interval_s

    def _pass(self) -> None:
        rows = self._database.tracks_missing_size(
            limit=self._batch, last_owner=self._last_owner, resume=self._resume
        )
        if not rows:
            return
        self._last_owner = rows[-1].owner
        found: list[FoundSize] = []
        unreadable = 0
        for _owner, uuid_id, path, revision in rows:
            if self._stop.is_set():
                break
            try:
                size = os.stat(path).st_size
            except OSError:
                unreadable += 1  # unknown stays NULL and is tried again next pass
                continue
            found.append(FoundSize(uuid_id, path, revision, size))
        recorded = self._database.fill_track_sizes(found)
        if recorded:
            operator_logger.info(
                "Size pass: %d file sizes recorded, %d files could not be read.",
                recorded,
                unreadable,
            )

    def _check(self) -> bool:
        """One batch of the check after start; True while batches are left."""
        if self._check_after is None:
            return False
        rows = self._database.tracks_with_known_size(limit=self._batch, after_id=self._check_after)
        changed: list[ChangedSize] = []
        read: dict[str, tuple[int, str]] = {}
        stopped = False
        unreadable = 0
        for _id, owner_id, uuid_id, path, revision, recorded in rows:
            read[uuid_id] = (owner_id, path)
            if self._stop.is_set():
                stopped = True
                break
            try:
                size = os.stat(path).st_size
            except OSError:
                unreadable += 1  # unknown stays unknown: nothing is written
                continue
            if size != recorded:
                changed.append(ChangedSize(uuid_id, path, revision, recorded, size))
        found = self._database.changed_tracks_still_as_read(changed)
        # Only after the database answered: a batch it refused is read again by the next step.
        self._check_unreadable += unreadable
        if rows:
            self._check_after = rows[-1].id
        if found:
            self._check_changed += len(found)
            # No signature, so the refresh runs once the window has passed.
            for uuid_id in found:
                owner_id, path = read[uuid_id]
                self._settle_check.schedule(uuid_id, owner_id, Path(path), None)
        if stopped or len(rows) < self._batch:
            self._check_after = None
            if not stopped:
                self._log_check_end()
            return False
        return True

    def _log_check_end(self) -> None:
        for count, one, several in (
            (self._check_changed, HANDED_ONE_LINE, HANDED_LINE),
            (self._check_unreadable, UNREADABLE_ONE_LINE, UNREADABLE_LINE),
        ):
            if count == 1:
                operator_logger.info(one)
            elif count > 1:
                operator_logger.info(several, count)
