"""Upload expiry janitor: expires unconfirmed items, removes the owned stages
of ended ones and cleans finished commit journals."""

import json
import logging
import os
import shutil
import time
from collections.abc import Callable, Iterable
from dataclasses import dataclass, field
from pathlib import Path
from typing import Protocol

import app.database.core as database_core
from app.core.invariant import not_none
from app.core.operator_log import operator_logger
from app.database import Database, DatabaseError
from app.services import upload_recovery
from app.services.path_sanitize import assert_within
from app.services.upload_receipt import (
    ReceiptFiles,
    _item_dir,
    _safe_uuid,
    owner_dir,
    release_staged_source,
    remove_then_release,
    remove_verified,
)
from app.services.worker_thread import WorkerThread

log = logging.getLogger(__name__)

DAY = 86_400

# The folder pass reads back this far before the second the previous pass began: a
# write stamped just before that second can commit after the read (it waits for the
# database), and the margin is at least as long as such a write can wait.
FOLDER_READ_MARGIN_S = 120

# The row of app_settings in which the hourly janitor keeps when it last ran
# (seen_at) and when the running expiry grace started (grace_from).
EXPIRY_GRACE_KEY = "upload_expiry_grace"


def _count(n: int, one: str, many: str) -> str:
    return f"{n:,} {one if n == 1 else many}"


def _every(interval_s: int) -> str:
    """The pass interval as words: 'every hour', 'every
    6 hours', 'every 5 minutes', 'every 45 seconds'."""
    for unit_s, one, many in ((3_600, "hour", "hours"), (60, "minute", "minutes")):
        if interval_s % unit_s == 0:
            n = interval_s // unit_s
            return f"every {one}" if n == 1 else f"every {n:,} {many}"
    return "every second" if interval_s == 1 else f"every {interval_s:,} seconds"


def _stuck_line(files: int, batches: int, interval_s: int = 3_600) -> str:
    """The operator's line for what could not be given back; a part with no count is left out."""
    every = _every(interval_s)
    held = "it still counts" if files == 1 else "they still count"
    tried = "it is tried" if batches == 1 else "they are tried"
    file_part = _count(files, "staged upload file", "staged upload files")
    batch_part = _count(batches, "finished upload batch", "finished upload batches")
    if files and batches:
        return (
            f"{file_part} could not be removed; {held} toward storage. "
            f"{batch_part} could not be cleared. Both are tried again {every}."
        )
    if files:
        return (
            f"{file_part} could not be removed; {held} toward storage and "
            f"{'is' if files == 1 else 'are'} tried again {every}."
        )
    return f"{batch_part} could not be cleared; {tried} again {every}."


@dataclass
class _PassState:
    """What one janitor hands to the next, so nothing is visited twice."""

    folders_since: int | None = None  # None: the first pass reads everything
    folders_to_retry: set[tuple[int, str, str | None]] = field(default_factory=set)
    told_at: int | None = None

    def handed_over(self) -> "_PassState":
        return _PassState(self.folders_since, set(self.folders_to_retry), self.told_at)


class UploadJanitor:
    def __init__(
        self,
        database: Database,
        *,
        uploads_root: Path,
        music_library_dir: Path,
        cover_art: upload_recovery.CoverArt | None,
        clock: Callable[[], float] = time.time,
        expiry_s: int = 7 * DAY,
        retention_s: int = 30 * DAY,
        journal_grace_s: int = 3600,
        interval_s: int = 3_600,
        continue_from: "UploadJanitor | None" = None,
        expire: bool = True,
        expiry_grace_s: int = 0,
    ) -> None:
        """``continue_from``: the start-up janitor, whose pass state this one takes over."""
        self._database = database
        self._uploads_root = uploads_root
        self._music_library_dir = music_library_dir
        self._cover_art = cover_art
        self._clock = clock
        self._expiry_s = expiry_s
        self._retention_s = retention_s
        self._journal_grace_s = journal_grace_s
        self._interval_s = interval_s
        self._expires = expire
        self._expiry_grace_s = expiry_grace_s
        self._grace_from: int | None = None  # None: not yet read in this janitor's life
        self._stuck_files: int | None = None  # None: not known yet
        self._stuck_batches: int | None = None
        self._pass = _PassState() if continue_from is None else continue_from._pass.handed_over()

    def run_once(self) -> None:
        now = int(self._clock())
        for part in (
            self._clean_journals,
            self._cancel_orphaned_children,
            self._expire,
            self._remove_ended_stages,
            self._remove_empty_folders,
            self._retain,
        ):
            try:
                part(now)
            # Reason: One failed step must not keep the janitor's other steps from running.
            except Exception as e:  # noqa: BLE001
                log.warning("upload janitor step failed: %s", type(e).__name__)
        self._tell_the_operator(now)

    def _tell_the_operator(self, now: int) -> None:
        """One line a day while staged files or finished batches cannot be given back,
        and one when nothing is left. Counts only: no path, no user, no item. Kept in
        memory only: a restart may tell again."""
        files, batches = self._stuck_files or 0, self._stuck_batches or 0
        if files or batches:
            if self._pass.told_at is None or now - self._pass.told_at >= DAY:
                self._pass.told_at = now
                operator_logger.warning(_stuck_line(files, batches, self._interval_s))
        elif self._pass.told_at is not None:
            self._pass.told_at = None
            operator_logger.info(
                "The staged upload files and upload batches that could not be cleaned up "
                "earlier are cleaned up now."
            )

    def _each[R](self, rows: Iterable[R], fn: Callable[[R], object]) -> None:
        """One row's failure is logged (type name only); the rest still run."""
        for row in rows:
            try:
                fn(row)
            # Reason: One row's failure is logged by type only and the rest still run.
            except Exception as e:  # noqa: BLE001
                log.warning("upload janitor row failed: %s", type(e).__name__)

    def _clean_journals(self, now: int) -> None:
        rows = self._database.list_finished_upload_commit_journals(
            updated_before=now - self._journal_grace_s
        )
        self._each(
            rows,
            lambda row: upload_recovery.clean_finished_journal(
                self._database,
                row,
                uploads_root=self._uploads_root,
                music_library_dir=self._music_library_dir,
                cover_art=self._cover_art,
                clock=self._clock,
            ),
        )

    def _expire(self, now: int) -> None:
        """The start-up pass expires nothing. After the server was not running for at least
        the grace, a person gets the grace to come back before anything expires; a shorter
        stop does not start it again (the row ``EXPIRY_GRACE_KEY``)."""
        if not self._expires or (self._expiry_grace_s and not self._grace_has_run(now)):
            return
        rows = self._database.list_expirable_upload_items(progress_before=now - self._expiry_s)
        self._each(
            rows,
            lambda row: self._database.expire_upload_item(
                row["item_uuid"],
                owner_id=row["owner_id"],
                from_state=row["state"],
                progress_before=now - self._expiry_s,
                now=now,
            ),
        )

    def _grace_has_run(self, now: int) -> bool:
        """Records this pass in the grace row, then answers whether the grace in force
        has run out. A row that cannot be read or written: not for this pass."""
        try:
            grace_from = self._grace_from
            if grace_from is None:
                grace_from = self._grace_from_row(now)
            self._database.set_setting(
                EXPIRY_GRACE_KEY, json.dumps({"seen_at": now, "grace_from": grace_from})
            )
        except DatabaseError:
            return False
        self._grace_from = grace_from
        return now >= grace_from + self._expiry_grace_s

    def _grace_from_row(self, now: int) -> int:
        """The stored grace after a short stop; now (a new grace) after a stop of at
        least the grace, a clock that stepped back, or no row that can be read."""
        try:
            raw = self._database.read_setting(EXPIRY_GRACE_KEY)
            if raw is None:
                return now
            stored = json.loads(raw)
            seen_at, grace_from = stored["seen_at"], stored["grace_from"]
        except (TypeError, ValueError, KeyError, IndexError):
            return now
        if type(seen_at) is not int or type(grace_from) is not int:
            return now
        if seen_at > now or now - seen_at >= self._expiry_grace_s:
            return now
        return grace_from

    def _cancel_orphaned_children(self, now: int) -> None:
        """An archive's children left behind by a cancel cut short are cancelled, so
        the next step gives their files back. The search takes no write lock; each
        chunk is its own transaction, and a chunk that failed is found by the next pass."""
        groups: dict[tuple[int, str, str], list[str]] = {}
        for row in self._database.list_orphaned_upload_children():
            key = (row["owner_id"], row["batch_uuid"], row["parent_item_uuid"])
            groups.setdefault(key, []).append(row["item_uuid"])
        size = database_core.ROWS_PER_TRANSACTION
        chunks = [
            (key, uuids[start : start + size])
            for key, uuids in sorted(groups.items())
            for start in range(0, len(uuids), size)
        ]
        self._each(
            chunks,
            lambda c: self._database.cancel_orphaned_upload_children(
                owner_id=c[0][0], batch_uuid=c[0][1], parent_item_uuid=c[0][2], chunk=c[1], now=now
            ),
        )

    def _remove_ended_stages(self, now: int) -> None:
        rows = self._database.list_staged_ended_upload_items()
        self._stuck_files = 0
        self._each(rows, lambda row: self._remove_ended_stage(row, now))

    def _count_stuck_file(self, n: int = 1) -> None:
        self._stuck_files = not_none(self._stuck_files, "the pass's count") + n

    def _count_stuck_batch(self) -> None:
        self._stuck_batches = not_none(self._stuck_batches, "the pass's count") + 1

    def _remove_ended_stage(self, row: dict, now: int) -> None:
        owner = row["owner_id"]
        stage = owner_dir(self._uploads_root, owner)
        files = ReceiptFiles()
        # The part and the source are independent: one failing never stops the other.
        failure = None
        # Outside the stage: not ours, never removed, left recorded.
        if row["part_path"]:
            try:
                if (
                    remove_then_release(
                        files,
                        Path(row["part_path"]),
                        lambda: self._release_part(row),
                        within=stage,
                        remove=remove_verified,
                    )
                    is None
                ):
                    self._count_stuck_file()
            # Reason: The failure is kept and raised after the source is tried as well.
            except Exception as e:  # noqa: BLE001
                failure = e
                self._count_stuck_file()
        if row["source_path"]:
            try:
                still_there = (
                    release_staged_source(
                        self._database,
                        item_uuid=row["item_uuid"],
                        path=Path(row["source_path"]),
                        files=files,
                        within=stage,
                        now=now,
                        from_states=(row["state"],),
                        owner_id=owner,
                        remove=remove_verified,
                    )
                    is None
                )
                self._count_stuck_file(still_there)
            # Reason: The first failure is kept and raised once both files were tried.
            except Exception as e:  # noqa: BLE001
                failure = failure or e
                self._count_stuck_file()
        if failure is not None:
            raise failure

    def _release_part(self, row: dict) -> bool:
        self._database.clear_upload_part(owner_id=row["owner_id"], item_uuid=row["item_uuid"])
        return True

    def _remove_empty_folders(self, now: int) -> None:
        """Reads only the ended items updated since the previous pass began, less the margin
        (the first pass after a start reads them all), and retries each pass the folders whose
        removal failed, until they go."""
        since = (
            None
            if self._pass.folders_since is None
            else self._pass.folders_since - FOLDER_READ_MARGIN_S
        )
        rows = self._database.list_ended_upload_items(updated_since=since)
        self._pass.folders_since = now
        batches: dict[tuple[int, str], set[str]] = {}
        for owner, batch, item in self._pass.folders_to_retry:
            items = batches.setdefault((owner, batch), set())
            if item is not None:
                items.add(item)
        for row in rows:
            batches.setdefault((row["owner_id"], row["batch_uuid"]), set()).add(row["item_uuid"])
        self._pass.folders_to_retry = set()
        self._each(sorted(batches.items()), self._remove_folders)

    def _remove_folders(self, entry: tuple[tuple[int, str], set[str]]) -> None:
        """One batch: its ended items' empty folders, then, when no item of it is
        live any more, its own folder. Live items are counted once per batch."""
        (owner, batch), items = entry
        failed: set[tuple[int, str, str | None]] = set()
        for item in sorted(items):
            folder = _item_dir(self._uploads_root, owner, {"batch_uuid": batch, "item_uuid": item})
            if not self._rmdir(folder):
                failed.add((owner, batch, item))
        try:
            live = self._database.count_live_upload_items(owner_id=owner, batch_uuid=batch)
        except Exception:
            self._pass.folders_to_retry |= failed | {(owner, batch, None)}
            raise
        if live == 0:
            folder = owner_dir(self._uploads_root, owner) / _safe_uuid(batch)
            assert_within(folder, owner_dir(self._uploads_root, owner))
            if not self._rmdir(folder):
                failed.add((owner, batch, None))
        self._pass.folders_to_retry |= failed

    @staticmethod
    def _rmdir(folder: Path) -> bool:
        """True once the folder is gone (removed now, or already missing)."""
        try:
            os.rmdir(folder)
        except FileNotFoundError:
            return True
        except OSError:
            return False  # holds something, or refused: stays, tried at the next pass
        return True

    def _retain(self, now: int) -> None:
        """Batch and item records go once everything in them ended and aged out;
        receipts stay. The batch folder, with whatever is left in it, goes first."""
        cutoff = now - self._retention_s
        rows = self._database.list_upload_batches_for_retention(updated_before=cutoff)
        self._stuck_batches = 0
        self._each(rows, lambda row: self._prune(row, cutoff))

    def _prune(self, row: dict, cutoff: int) -> None:
        owner = row["owner_id"]
        batch = row["batch_uuid"]
        if not self._database.prune_upload_batch(
            owner_id=owner, batch_uuid=batch, updated_before=cutoff, dry_run=True
        ):
            return
        # No row names a file in it any more: whatever a failed removal left goes
        # with the folder. A removal that fails keeps the batch for the next pass.
        folder = owner_dir(self._uploads_root, owner) / _safe_uuid(batch)
        assert_within(folder, owner_dir(self._uploads_root, owner))
        try:
            shutil.rmtree(folder)
        except FileNotFoundError:
            pass
        except OSError:
            self._count_stuck_batch()
            return
        self._database.prune_upload_batch(owner_id=owner, batch_uuid=batch, updated_before=cutoff)


class _Janitor(Protocol):
    def run_once(self) -> None: ...


class UploadJanitorThread(WorkerThread):
    """Runs ``janitor.run_once()`` every ``interval_s`` until stopped. Startup
    already ran a pass, so the first periodic one waits one interval."""

    thread_name = "upload-janitor"

    def __init__(self, janitor: _Janitor, *, interval_s: int) -> None:
        super().__init__()
        self._janitor = janitor
        self._interval_s = interval_s

    def _first_wait_s(self) -> int:
        return self._interval_s

    def run_step(self) -> int:
        try:
            self._janitor.run_once()
        # Reason: A failed pass must not end the janitor thread; it runs again next interval.
        except Exception as e:  # noqa: BLE001
            log.warning("upload janitor pass failed: %s", type(e).__name__)
        return self._interval_s
