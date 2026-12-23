"""The removal of closed accounts while the server runs.

A pass goes over every account marked for deletion: its files, then its rows,
then the covers nothing names. The emptied ``users`` row stays until
``QUIET_PASSES`` timed passes in a row have found nothing, so that work which
started before the mark has nowhere left to write. The count is held in memory:
a start finishes every deletion itself (``user_delete.start_user_deletes``).

Lock order: the cover-art lock, then a database transaction.
"""

import logging
import threading
import time
from collections.abc import Callable
from concurrent.futures import Future
from contextlib import AbstractContextManager

from app.core.operator_log import operator_logger
from app.database.database import Database
from app.database.table_registry import delete_order
from app.services.encoded_cache import TrackCaches
from app.services.user_delete import (
    DeletePaths,
    DiskNotProven,
    check_delete_guards,
    delete_rows,
    delete_user_row,
    remove_files,
    require_disk_marks,
    sweep_art_files,
)
from app.services.worker_thread import WorkerThread

logger = logging.getLogger(__name__)

PASS_INTERVAL_S = 60.0
# Counted in passes, not in time: a computer that sleeps runs none.
QUIET_PASSES = 15


class AccountRemovalWorker(WorkerThread):
    """One thread, so passes never overlap. A timed pass goes over every marked
    account; a requested one (``request``) only over that account, and never
    counts as quiet."""

    thread_name = "account-removal"

    def __init__(
        self,
        database: Database,
        paths: DeletePaths,
        *,
        cover_lock: Callable[[], AbstractContextManager[object]],
        caches: tuple[TrackCaches, TrackCaches],
        clock: Callable[[], float] = time.monotonic,
    ) -> None:
        super().__init__()
        self._database = database
        self._paths = paths
        self._cover_lock = cover_lock
        self._caches = caches
        self._clock = clock
        self._next_pass = clock() + PASS_INTERVAL_S
        self._requests: dict[int, Future[bool]] = {}
        self._requests_lock = threading.Lock()
        # Quiet passes in a row, by account.
        self._quiet: dict[int, int] = {}
        # What was last logged, so that a lasting problem is said once.
        self._disk_problem: str | None = None
        self._problems: dict[int | None, str] = {}

    def request(self, user_id: int) -> Future[bool]:
        """A pass over ``user_id`` as soon as possible. True once it has removed
        everything it found, False when it could not."""
        with self._requests_lock:
            if self._stop.is_set():
                ended: Future[bool] = Future()
                ended.set_result(False)
                return ended
            ticket = self._requests.setdefault(user_id, Future())
        self.wake()
        return ticket

    def request_stop(self) -> None:
        super().request_stop()
        for ticket in self._take_requests().values():
            ticket.set_result(False)

    def _first_wait_s(self) -> float:
        return PASS_INTERVAL_S

    def run_step(self) -> float:
        for user_id, ticket in self._take_requests().items():
            found = self._attempt(user_id, drop_empty_row=False)
            if found != 0:
                self._quiet.pop(user_id, None)
            ticket.set_result(found is not None)
        if self._clock() >= self._next_pass:
            self.run_pass()
            self._next_pass = self._clock() + PASS_INTERVAL_S
        return max(0.0, self._next_pass - self._clock())

    def run_pass(self) -> None:
        """One timed pass over every marked account."""
        try:
            marked = self._database.get_deleting_user_ids()
        # Reason: A read that fails must not end the worker; the next pass reads again.
        except Exception as exc:  # noqa: BLE001
            self._quiet.clear()
            self._say(None, "Could not read which accounts are being deleted: %s", exc)
            return
        self._problems.pop(None, None)
        for user_id in sorted(marked):
            if self._stop.is_set():
                return
            quiet = self._quiet.pop(user_id, 0) + 1
            found = self._attempt(user_id, drop_empty_row=quiet >= QUIET_PASSES)
            if found == 0 and quiet < QUIET_PASSES:
                self._quiet[user_id] = quiet

    def _take_requests(self) -> dict[int, Future[bool]]:
        with self._requests_lock:
            taken, self._requests = self._requests, {}
        return taken

    def _attempt(self, user_id: int, *, drop_empty_row: bool) -> int | None:
        """How much was removed, or None when the account's pass failed."""
        try:
            found = self._remove(user_id, drop_empty_row)
        except DiskNotProven as exc:
            self._quiet.clear()
            if str(exc) != self._disk_problem:
                self._disk_problem = str(exc)
                operator_logger.error("%s", exc)
            return None
        # Reason: One account's failure never stops another's, nor the worker.
        except Exception as exc:  # noqa: BLE001
            self._say(user_id, "Could not finish deleting an account: %s", exc)
            return None
        self._problems.pop(user_id, None)
        return found

    def _say(self, about: int | None, line: str, exc: Exception) -> None:
        text = f"{type(exc).__name__}: {exc}"
        if self._problems.get(about) != text:
            self._problems[about] = text
            # Not the operator logger: a reason may hold a folder's absolute path.
            logger.error(line, text)

    def _check_disk(self) -> None:
        require_disk_marks(self._database, self._paths)
        self._disk_problem = None

    def _remove(self, user_id: int, drop_empty_row: bool) -> int:
        database, paths = self._database, self._paths
        user = database.get_user(user_id)
        if user is None or user["deleting_at"] is None:
            return 0
        self._check_disk()
        others = [u for u in database.list_user_folders() if u["id"] != user_id]
        in_use = not database.import_folder_removed(user_id)
        check_delete_guards(user, paths, others=others, import_folder=in_use)
        found = remove_files(database, user, paths, caches=self._caches)
        with self._cover_lock():
            if database.user_rows_remain(user_id, delete_order()):
                self._check_disk()
                found += delete_rows(database, user, paths)
            self._check_disk()
            found += sweep_art_files(database, user, paths)
        # A disk that went away during the pass looks like nothing left.
        self._check_disk()
        if drop_empty_row and not found:
            delete_user_row(database, user, paths)
        return found
