"""Streamed upload byte receipt: the receipt of one item's content, with its
one terminal handler."""

import asyncio
import contextlib
import errno
import functools
import hashlib
import logging
import os
import stat
import threading
import time
import uuid
from collections.abc import AsyncGenerator, AsyncIterator, Awaitable, Callable
from dataclasses import dataclass, field
from pathlib import Path
from typing import TYPE_CHECKING, BinaryIO, NamedTuple

import anyio
from anyio import to_thread

from app.core import job_runtime
from app.core.bounded_body import BodyTooLarge, capped_chunks
from app.core.disk_full import is_disk_full
from app.core.durable_fs import fsync_dir
from app.core.invariant import not_none
from app.core.operator_log import operator_logger
from app.core.permission_refusal import (
    MAKE_FOLDER_IN_IT,
    OPEN_FOR_WRITING,
    RENAME_FILE_IN_IT,
    permission_refusal,
    report_permission_refusal,
)
from app.core.sqlite_busy import is_sqlite_busy
from app.core.upload_states import COMPLETED_STATES, ENDED_STATES
from app.database import Database, DatabaseError
from app.models.api_return_models import UploadLimitsInfo
from app.services.path_sanitize import assert_within
from app.services.storage_ledger import (
    UPLOAD_RECEIVE,
    UPLOAD_SOURCE,
    InsufficientStorage,
    StorageLedger,
)
from app.services.transfer_count import TransferCount, TransferSlot
from app.services.upload_errors import (
    UploadError,
    upload_cleanup_failed,
    upload_digest_mismatch,
    upload_disk_full,
    upload_idle_timeout,
    upload_incomplete,
    upload_interrupted,
    upload_item_cancelled,
    upload_item_not_found,
    upload_item_not_receivable,
    upload_length_mismatch,
    upload_permission_refused,
    upload_slots_busy,
    upload_storage_refused,
    upload_too_large,
    upload_transfer_in_progress,
    upload_write_failed,
)
from app.services.waiting_work import WaitingWork

if TYPE_CHECKING:
    from app.library import Library

type _Lib = Library
type _Chunks = AsyncIterator[bytes]
type _Write = Callable[..., bool] | None
type _Sink = Callable[[bytes], Awaitable[None]]
type _Token = job_runtime.CancelToken

logger = logging.getLogger(__name__)

CHUNK_SIZE = 1024 * 1024
IDLE_TIMEOUT_S = 30
COMPLETE_RECEIPT_TRIES = 4  # the final write: one try and three more while the database is busy
COMPLETE_RECEIPT_RETRY_S = 0.2  # sleep between those tries, in the worker thread
PROGRESS_INTERVAL_S = 1.0
BUSY_RETRY_AFTER_S = 5
# The one operator line of a closing write the database refused for a full disk.
# It names no state of the row: a refusing database cannot be read to make it true.
END_REFUSED_LINE = (
    "An upload's transfer ended, but the database did not record its end (the disk is full);"
    " it is tried again later."
)
# The same for a database still busy after the write's ordinary tries.
END_BUSY_LINE = (
    "An upload's transfer ended, but the database did not record its end (the database was busy);"
    " it is tried again later."
)
# The lines of a reservation the database did not let a receive give back
# after its closing write landed (a full disk, a busy database).
RELEASE_REFUSED_LINE = (
    "An upload's reserved space was not given back after its transfer ended (the disk is full);"
    " it is tried again later."
)
RELEASE_BUSY_LINE = (
    "An upload's reserved space was not given back after its transfer ended "
    "(the database was busy);"
    " it is tried again later."
)
# The same two for any other database error (a failing disk, say).
END_ERROR_LINE = (
    "An upload's transfer ended, but the database did not record its end (a database error);"
    " it is tried again later."
)
RELEASE_ERROR_LINE = (
    "An upload's reserved space was not given back after its transfer ended (a database error);"
    " it is tried again later."
)
# Guards ``ReceiptRuntime.late_lines``: a request and the list's thread both write it.
_LATE_LINES_LOCK = threading.Lock()


class ReceiptFiles:
    """The one place the receipt touches the filesystem; every method blocks,
    so callers run them in a worker thread."""

    def make_dir(self, path: Path) -> None:
        path.mkdir(parents=True, exist_ok=True, mode=0o700)

    def open_part(self, path: Path) -> BinaryIO:
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        return os.fdopen(fd, "wb")

    def write_block(self, handle: BinaryIO, block: bytes) -> None:
        handle.write(block)

    def sync_close(self, handle: BinaryIO) -> None:
        try:
            handle.flush()
            os.fsync(handle.fileno())
        finally:
            handle.close()

    def close(self, handle: BinaryIO) -> None:
        handle.close()

    def rename(self, source: Path, target: Path) -> None:
        os.replace(source, target)

    def sync_dir(self, path: Path) -> None:
        """Best effort: not every platform can open a directory."""
        fsync_dir(path)

    def remove(self, path: Path) -> None:
        with contextlib.suppress(FileNotFoundError):
            os.unlink(path)


def remove_verified(files: ReceiptFiles, path: Path) -> bool:
    """Remove ``path`` and report whether it is gone (missing counts as gone). A
    removal that raises is logged by type only; only the file's absence counts."""
    try:
        files.remove(path)
    # Reason: A removal that raises is logged by type only; the file's absence decides.
    except Exception as exc:  # noqa: BLE001
        logger.warning("upload file removal failed (%s)", type(exc).__name__)
    try:
        os.lstat(path)
    except FileNotFoundError:
        return True
    except OSError:
        return False
    return False


def remove_then_release[T](
    files: ReceiptFiles,
    path: Path,
    release: Callable[[], T],
    *,
    within: Path | None = None,
    remove: Callable[[ReceiptFiles, Path], bool] | None = None,
    between: Callable[[], None] | None = None,
) -> T | None:
    """Give a staged file back, in this order: check that ``path`` lies inside
    ``within`` (when given; ``ValueError`` otherwise: nothing removed, nothing
    released), remove it verifiably, and only once it is gone call
    ``release()``, the database write that forgets the path and its quota row.
    A file that is still there is never released, so its bytes stay counted; nor
    is one while the folder ``within`` is not there (a disk that may not be mounted).

    ``between`` (a crash seam) runs after the removal attempt, whatever its outcome,
    and before the release. Returns
    ``None`` while the file is not known to be gone, else what ``release()`` returned.
    Raises what the check, the seam or the release raise; each caller keeps its
    own handling and log line."""
    if within is not None:
        assert_within(path, within)
    reachable = within is None or os.path.isdir(within)
    gone = reachable and (remove or remove_verified)(files, path)
    if between is not None:
        between()
    if not gone:
        return None
    return release()


def release_staged_source(
    database: "Database | Library",
    *,
    item_uuid: str,
    path: Path | None,
    files: ReceiptFiles,
    within: Path,
    now: int,
    from_states: tuple[str, ...],
    owner_id: int | None = None,
    remove: Callable[[ReceiptFiles, Path], bool] | None = None,
    between: Callable[[], None] | None = None,
) -> bool | None:
    """Give an item's staged source back: the one way every site does it.

    No recorded source (``path`` None): False, nothing removed, nothing
    released. Otherwise ``remove_then_release`` inside ``within``, the release
    being ``release_removed_upload_source`` guarded on ``from_states`` and the
    path. ``owner_id`` is left out when None: ``database`` is then an owner's
    ``Library``, which binds it. Returns None while the file is not known to be gone,
    else the release's answer; raises what the check, the seam or the release
    raise."""
    if path is None:
        return False
    owner = {} if owner_id is None else {"owner_id": owner_id}

    def release() -> bool:
        return database.release_removed_upload_source(
            item_uuid, source_path=str(path), now=now, from_states=from_states, **owner
        )

    return remove_then_release(files, path, release, within=within, remove=remove, between=between)


class _LateLines(NamedTuple):
    lines: set[str]  # the operator lines the item's late work wrote
    waiting_keys: set  # the keys of its attempts that still wait


@dataclass
class ReceiptRuntime:
    ledger: StorageLedger
    slots: TransferCount
    tokens: job_runtime.CancelTokens
    uploads_root: Path
    boot_id: str
    files: ReceiptFiles = field(default_factory=ReceiptFiles)
    sleep: Callable[[float], Awaitable[None]] = anyio.sleep
    monotonic: Callable[[], float] = time.monotonic
    chunk_size: int = CHUNK_SIZE
    idle_timeout_s: float = IDLE_TIMEOUT_S
    progress_interval_s: float = PROGRESS_INTERVAL_S
    waiting_work: WaitingWork | None = (
        None  # None: a refused closing write waits for the next start
    )
    late_lines: dict[tuple[int, str], _LateLines] = field(default_factory=dict)
    write_failures_logged: set[tuple[str, str]] = field(default_factory=set)


class ClientGone(Exception):
    """The client disconnected before the body ended (the route adapts its
    framework's signal to this)."""


@dataclass(frozen=True)
class Outcome:
    """How an uncommitted receipt ends: the item's next state and error, which
    are also the HTTP answer. The two are decided together, but they can still
    differ afterwards: when a clean-up fails, the stored state is not the one
    the answer named."""

    to_state: str
    error: UploadError


INTERRUPTED = Outcome("allocated", upload_interrupted())
# DELETE already moved the row to cancelled; the receipt only cleans up.
CANCELLED = Outcome("cancelled", upload_item_cancelled())
IDLE = Outcome("allocated", upload_idle_timeout())


def _classify(exc: Exception) -> Outcome | None:
    """The one place an exception becomes an outcome; None = not ours (re-raised)."""
    if isinstance(exc, BodyTooLarge):
        # More than was allocated: the allocation cannot take these bytes.
        return Outcome("failed", upload_too_large())
    if isinstance(exc, ClientGone):
        return INTERRUPTED
    if is_disk_full(exc):  # the one full-disk rule: a file's disk or the database's
        return Outcome("allocated", upload_disk_full())
    if isinstance(exc, OSError):
        # A refusal of access is the admin's to fix: final, never sent again.
        if permission_refusal(exc) is not None:
            return Outcome("allocated", upload_permission_refused())
        if exc.errno in (errno.ENOSPC, errno.EDQUOT):
            return Outcome("allocated", upload_disk_full())
        return Outcome("allocated", upload_write_failed())
    return None


def _safe_uuid(value: str) -> str:
    if str(uuid.UUID(value)) != value:
        raise ValueError("not a canonical uuid")
    return value


def owner_dir(uploads_root: Path, owner_id: int) -> Path:
    """``<uploads root>/<owner>``: the only place an owner's staged files live.
    A recorded path is trusted only inside its own owner's folder."""
    if not isinstance(owner_id, int) or isinstance(owner_id, bool) or owner_id <= 0:
        raise ValueError("owner_id must be a positive int")
    return uploads_root / str(owner_id)


def _item_dir(uploads_root: Path, owner_id: int, row: dict) -> Path:
    """``<uploads root>/<owner>/<batch>/<item>`` from the owner id and a row's
    own ids, never from the client's filename. Item ids are per owner, so the
    owner is part of the path."""
    folder = (
        owner_dir(uploads_root, owner_id)
        / _safe_uuid(row["batch_uuid"])
        / _safe_uuid(row["item_uuid"])
    )
    assert_within(folder, uploads_root)
    return folder


def discard_child_files(
    files: ReceiptFiles, uploads_root: Path, owner_id: int, child_row: dict
) -> bool:
    """Remove one archive child's staged files (fixed names only, folder from its ids)
    and report whether both names are gone."""
    folder = _item_dir(uploads_root, owner_id, child_row)
    gone = [remove_verified(files, folder / name) for name in ("source.part", "source")]
    return all(gone)


async def _current_item(library: _Lib, item_uuid: str) -> dict | None:
    return await to_thread.run_sync(library.get_upload_item, item_uuid)


def _retried_while_busy[T](function: Callable[..., T]) -> Callable[..., T]:
    """A blocking call tried ``COMPLETE_RECEIPT_TRIES`` times in all while it
    raises a busy error, sleeping between tries; any other error, or the last
    busy one, is raised. Runs in a worker thread, never on the event loop."""

    def run(*args: object, **kwargs: object) -> T:
        for attempt in range(COMPLETE_RECEIPT_TRIES):
            try:
                return function(*args, **kwargs)
            except Exception as exc:
                if not is_sqlite_busy(exc) or attempt == COMPLETE_RECEIPT_TRIES - 1:
                    raise
            time.sleep(COMPLETE_RECEIPT_RETRY_S)
        raise RuntimeError("COMPLETE_RECEIPT_TRIES is at least 1")

    return run


async def _shielded[T](function: Callable[..., T], *args: object, **kwargs: object) -> T:
    """Run a blocking call to completion even if this task is cancelled, so
    its result (a claim, a reservation, a commit) is never lost."""
    with anyio.CancelScope(shield=True):
        return await to_thread.run_sync(lambda: function(*args, **kwargs))
    raise RuntimeError("a shielded scope ended without its call's result")


_END = object()


async def _watched(
    stream: AsyncIterator[bytes],
    token: job_runtime.CancelToken,
    sleep: Callable[[float], Awaitable[None]],
    idle_timeout_s: float,
) -> AsyncGenerator[bytes]:
    """``stream``'s chunks, each read raced against the cancel token and an
    idle timeout (restarted for every read). The token fires from another
    thread, so it is bridged into this loop. A fired token (even one fired
    before the first read) ends the transfer as cancelled, and wins over an
    idle timeout that is ready at the same time; the losing sides of every
    race are cancelled, so no task is left behind."""
    loop = asyncio.get_running_loop()
    cancelled = anyio.Event()

    def fire() -> None:
        with contextlib.suppress(RuntimeError):  # this loop is gone: nobody is reading any more
            loop.call_soon_threadsafe(cancelled.set)

    token.on_cancel(fire)
    chunks = stream.__aiter__()
    while True:
        # A next chunk that is already there never suspends the read, so the
        # race below could not see a fired token: look before every read.
        if token.cancelled or cancelled.is_set():
            raise _Ended(CANCELLED)
        box: list = []
        failure: Exception | None = None
        async with anyio.create_task_group() as tg:

            async def watch() -> None:
                await cancelled.wait()
                # Reason: The task group ends inside this iteration, so box is still this
                # iteration's.
                box.append(_Ended(CANCELLED))  # noqa: B023
                tg.cancel_scope.cancel()

            async def idle() -> None:
                await sleep(idle_timeout_s)
                # Reason: The task group ends inside this iteration, so box is still this
                # iteration's.
                box.append(_Ended(CANCELLED if cancelled.is_set() else IDLE))  # noqa: B023
                tg.cancel_scope.cancel()

            tg.start_soon(watch)
            tg.start_soon(idle)
            try:
                box.append(await chunks.__anext__())
            except StopAsyncIteration:
                box.append(_END)
            # Reason: Kept and re-raised below, outside the task group.
            except Exception as exc:  # noqa: BLE001
                failure = exc
            tg.cancel_scope.cancel()
        if failure is not None:
            raise failure
        item = box[0]
        if isinstance(item, _Ended):
            raise item
        if item is _END:
            return
        yield item


def _hash_and_write(
    files: ReceiptFiles, handle: BinaryIO, hasher: "hashlib._Hash", block: bytes
) -> None:
    hasher.update(block)
    files.write_block(handle, block)


class _Ended(Exception):
    """The body ended in a known way that is not a success."""

    def __init__(self, outcome: Outcome) -> None:
        self.outcome = outcome


class _Receipt:
    """What one transfer acquired, and the one terminal handler that gives it
    all back exactly once."""

    def __init__(self, runtime: ReceiptRuntime, library: _Lib, item_uuid: str, now: int) -> None:
        self.runtime = runtime
        self.library = library
        self.item_uuid = item_uuid
        self.now = now
        self.start: float | None = None
        self.slot: TransferSlot | None = None
        self.reservation_id: int | None = None
        self.claimed = False
        self.part: Path | None = None
        self.source: Path | None = None
        self.source_created = False
        self.handle: BinaryIO | None = None
        # The file call in progress (None between calls), for the operator's line.
        self.current_step: str | None = None
        self.token_key: tuple[int, str] | None = None
        self.committed = False
        self.outcome = INTERRUPTED
        self._finished = False

    def stamp(self) -> int:
        """Row time: the request's wall clock plus the monotonic time elapsed
        since the claim."""
        if self.start is None:
            return self.now
        return self.now + int(self.runtime.monotonic() - self.start)

    async def file_call[T](self, step: str, function: Callable[..., T], *args: object) -> T:
        """One file call of the receipt, named for the operator's line should it fail."""
        self.current_step = step
        result = await to_thread.run_sync(function, *args)
        self.current_step = None
        return result

    def log_write_failure(self, exc: Exception) -> None:
        """One operator line per (step, system error) per start for a file call that
        failed with an OSError (a refused permission is the operator's to fix, not
        an upload fault), so a client that retries cannot flood the log. Never a
        path, never a user."""
        if (
            not isinstance(exc, OSError)
            or isinstance(exc, PermissionError)
            or self.current_step is None
        ):
            return
        name = None if exc.errno is None else errno.errorcode.get(exc.errno)
        key = (self.current_step, name or "unknown error")
        if key in self.runtime.write_failures_logged:
            return
        self.runtime.write_failures_logged.add(key)
        operator_logger.warning(
            "An upload could not be written to the uploads folder (%s: %s); "
            "the app will send it again.",
            *key,
        )

    def report_refusal(self, exc: Exception) -> None:
        """The operator's line for a file call refused by permission, naming the
        folder the refused step was to happen in (never the per-attempt part
        file), so that one refused folder is named once for a whole upload."""
        refusal = permission_refusal(exc) if isinstance(exc, OSError) else None
        if refusal is None or self.current_step is None or self.part is None:
            return
        item_dir = self.part.parent
        if self.current_step == "make the folder":
            # The folder the system refused to make, as its mkdir names it;
            # the line names the existing folder it was to be made in.
            made = Path(refusal.filename) if refusal.filename else item_dir
            path, attempt = made.parent, MAKE_FOLDER_IN_IT
        elif self.current_step == "rename":
            path, attempt = item_dir, RENAME_FILE_IN_IT
        else:
            path, attempt = item_dir, OPEN_FOR_WRITING
        report_permission_refusal(
            user_id=self.library.owner_id,
            root=self.runtime.uploads_root,
            path=path,
            attempt=attempt,
            exc=refusal,
        )

    async def _step(
        self, name: str, function: Callable[..., object], *args: object, **kwargs: object
    ) -> Exception | None:
        """One guarded sub-step of finish: a failure is logged by type only and
        returned; None when the step ran without an error."""
        try:
            await to_thread.run_sync(lambda: function(*args, **kwargs))
        # Reason: A cleanup step's failure of any type is logged and returned to the caller.
        except Exception as exc:  # noqa: BLE001
            logger.warning("upload receipt cleanup step %s failed (%s)", name, type(exc).__name__)
            return exc
        return None

    async def _removed(self, name: str, path: Path) -> bool:
        """Remove one owned file; True only when it is verifiably gone."""
        try:
            return await to_thread.run_sync(remove_verified, self.runtime.files, path)
        # Reason: A removal that fails for any reason is not verifiably gone.
        except Exception as exc:  # noqa: BLE001
            logger.warning("upload receipt cleanup step %s failed (%s)", name, type(exc).__name__)
            return False

    async def finish(self) -> None:
        """Run once, from a ``finally``, shielded from cancellation."""
        if self._finished:
            return
        self._finished = True
        rt = self.runtime
        with anyio.CancelScope(shield=True):
            # First: once the end write makes the item claimable again, a new
            # transfer must not find this one's (ended) token.
            if self.token_key is not None:
                await self._step("discard_token", rt.tokens.discard, self.token_key)
            if self.handle is not None:
                await self._step("close", rt.files.close, self.handle)
                self.handle = None
            # A leftover that cannot be removed stays recorded and counted.
            part_left = source_left = False
            if self.part is not None:
                part_left = not await self._removed("remove_part", self.part)
            if self.source_created and not self.committed:
                source = not_none(self.source, "the source path")
                source_left = not await self._removed("remove_source", source)
            cleaned = not (part_left or source_left)
            end = self.outcome
            if not cleaned:
                end = Outcome("failed", upload_cleanup_failed())
            end_refused = release_refused = None
            end_write = None
            if self.claimed and not self.committed:
                end_write = functools.partial(
                    self.library.end_upload_receipt,
                    self.item_uuid,
                    boot_id=rt.boot_id,
                    part_path=str(self.part),
                    to_state=end.to_state,
                    error_code=end.error.code,
                    error_message=end.error.message,
                    error_retryable=end.error.retryable,
                    now=self.stamp(),
                    keep_part=not cleaned,
                    # The file on disk is what is recorded: the source once the part was renamed.
                    kept_path=str(self.source) if source_left and not part_left else None,
                )
                end_refused = await self._step("end", _retried_while_busy(end_write))
            # A row the end write could not return keeps its reservation with it.
            release = self.reservation_id is not None and not self.committed and cleaned
            if release and end_refused is None:
                release_refused = await self._step(
                    "release_reservation",
                    _retried_while_busy(rt.ledger.release),
                    self.reservation_id,
                )
            if self.slot is not None:
                await self._step("release_slot", self.slot.release)
            if end_refused is not None:
                self._hand_late(end_write, end_refused, self.reservation_id if release else None)
            # The end landed, or nothing was claimed: only the release is done later.
            if release_refused is not None:
                self._hand_late(end_write, release_refused, self.reservation_id, ended=True)

    def _hand_late(
        self, end_write: _Write, exc: Exception, reservation_id: int | None, *, ended: bool = False
    ) -> None:
        """The refused closing write (``ended``: only its release) is done later by the list."""
        line = (_release_refused_line if ended else _end_refused_line)(exc)
        waiting = self.runtime.waiting_work
        if line is not None and waiting is not None:
            _LateEnd(
                self.runtime,
                waiting,
                self.library.owner_id,
                self.item_uuid,
                end_write,
                reservation_id,
                self.stamp,
                part_path=str(self.part),
                ended=ended,
            ).wait(line)


def _end_refused_line(exc: Exception) -> str | None:
    """The operator line of a closing write the database refused for a full
    disk or for being busy, or for any other database error; None for an error
    that is not the database's (it is not tried later)."""
    if is_disk_full(exc):
        return END_REFUSED_LINE
    if is_sqlite_busy(exc):
        return END_BUSY_LINE
    if isinstance(exc, DatabaseError):
        return END_ERROR_LINE
    return None


def _release_refused_line(exc: Exception) -> str | None:
    """The same for the release that follows a closing write that landed."""
    if is_disk_full(exc):
        return RELEASE_REFUSED_LINE
    if is_sqlite_busy(exc):
        return RELEASE_BUSY_LINE
    if isinstance(exc, DatabaseError):
        return RELEASE_ERROR_LINE
    return None


class _LateEnd:
    """A closing write the database refused, handed back by the list of waiting work on its own
    thread: the same write, fenced by owner, item and lease, then the release of this attempt's
    reservation. Refused again, it waits again with no new line for the same reason; if the claim
    moved on meanwhile, only the reservation is released and the wait ends. Each attempt waits as
    its own work (the key carries its part path). ``ended``: the end already landed (or nothing
    was claimed), so only the release is owed."""

    def __init__(
        self,
        runtime: ReceiptRuntime,
        waiting: WaitingWork,
        owner_id: int,
        item_uuid: str,
        end_write: _Write,
        reservation_id: int | None,
        stamp: Callable[[], int],
        *,
        part_path: str | None = None,
        ended: bool = False,
    ) -> None:
        self._waiting = waiting
        self._ledger = runtime.ledger
        self._end_write = end_write
        self._reservation_id = reservation_id
        self._stamp = stamp
        self._ended = ended
        self._line_for = _release_refused_line if ended else _end_refused_line
        if end_write is None:
            self._key = ("upload_receipt", owner_id, item_uuid, ("hold", reservation_id))
            self._version = (runtime.boot_id, reservation_id)
        else:
            self._key = ("upload_receipt", owner_id, item_uuid, part_path)
            self._version = (runtime.boot_id, part_path)
        self._told = runtime.late_lines
        self._item = (owner_id, item_uuid)

    def wait(self, line: str) -> None:
        # One line per item and reason while any attempt of the item waits.
        with _LATE_LINES_LOCK:
            if self._waiting._closed:  # the stop: the list takes nothing, so nothing is recorded
                return
            told = self._told.setdefault(self._item, _LateLines(set(), set()))
            new = line not in told.lines
            told.lines.add(line)
            told.waiting_keys.add(self._key)
        self._waiting.wait(self._key, self._version, line if new else (), self)

    def _end(self) -> None:
        self._waiting.forget(self._key, self._version)
        with _LATE_LINES_LOCK:
            told = self._told.get(self._item)
            if told is not None:
                told.waiting_keys.discard(self._key)
                if (
                    not told.waiting_keys
                ):  # the last attempt of the item: its lines may be written again
                    self._told.pop(self._item, None)

    def __call__(self) -> None:
        if self._waiting._closed:  # the stop, checked again on entry: nothing is written
            return
        try:
            if not self._ended:
                # True: it landed; False: the claim moved on. Either way, as in
                # finish, the reservation of this attempt goes next.
                not_none(self._end_write, "the closing write")(now=self._stamp())
                self._ended = True
                # From here only the release is owed: its refusal names the release.
                self._line_for = _release_refused_line
            if self._reservation_id is not None:
                self._ledger.release(self._reservation_id)
        # Reason: Any failed late write either waits for a known refusal or is logged.
        except Exception as exc:  # noqa: BLE001
            line = self._line_for(exc)
            if line is not None:
                self.wait(line)
                return
            logger.warning("upload receipt late closing write failed (%s)", type(exc).__name__)
        self._end()


async def _read_blocks(
    stream: _Chunks, token: _Token, runtime: ReceiptRuntime, expected_bytes: int, sink: _Sink
) -> None:
    """The one body reader: chunks (watched for cancel and idle, capped at the
    allocated size) re-cut into blocks of ``runtime.chunk_size`` and handed to
    ``sink``. The write path and the verify-only path differ only in the sink."""
    buffer = bytearray()
    size = runtime.chunk_size
    async for chunk in capped_chunks(
        _watched(stream, token, runtime.sleep, runtime.idle_timeout_s), expected_bytes
    ):
        buffer += chunk
        while len(buffer) >= size:
            block = bytes(buffer[:size])
            del buffer[:size]
            await sink(block)
    if buffer:
        await sink(bytes(buffer))


def _error_for(receipt: "_Receipt", exc: Exception) -> UploadError | None:
    """The error that answers ``exc`` (recording its outcome on the receipt), or
    None when it is not ours: a refusal before the claim, or a bug."""
    outcome = exc.outcome if isinstance(exc, _Ended) else _classify(exc)
    if outcome is None:
        return None
    receipt.outcome = outcome
    return outcome.error


async def _verify_content(
    runtime: ReceiptRuntime,
    library: _Lib,
    item_uuid: str,
    stream: _Chunks,
    row: dict,
    *,
    session_hash: str,
    now: int,
) -> dict:
    """Content sent again for a completed receipt: read it through the same
    reader, hash it, and answer the item's current status when it is the
    allocated content. Nothing is written, reserved or claimed."""
    receipt = _Receipt(runtime, library, item_uuid, now)
    try:
        receipt.slot = runtime.slots.try_acquire(session_hash)
        if receipt.slot is None:
            raise upload_slots_busy(retry_after_s=BUSY_RETRY_AFTER_S)
        hasher = hashlib.sha256()
        received = 0

        async def sink(block: bytes) -> None:
            nonlocal received
            await to_thread.run_sync(hasher.update, block)
            received += len(block)

        await _read_blocks(stream, job_runtime.CancelToken(), runtime, row["expected_bytes"], sink)
        if received != row["expected_bytes"]:
            raise _Ended(Outcome("allocated", upload_incomplete()))
        if hasher.hexdigest() != row["expected_sha256"]:
            raise _Ended(Outcome("allocated", upload_digest_mismatch()))
    except Exception as exc:
        error = _error_for(receipt, exc)
        if error is None:
            raise
        raise error from None
    finally:
        await receipt.finish()
    return not_none(await _current_item(library, item_uuid), "the received item")


def _refusal_for_state(state: str | None) -> UploadError:
    """The refusal for an item that cannot start a receipt in ``state`` (None:
    the item is gone). The one state-to-refusal mapping, for the entry check
    and for a lost claim."""
    if state is None:
        return upload_item_not_found()
    if state == "receiving":
        return upload_transfer_in_progress()
    return upload_item_not_receivable(state)


def _check_declared_length(declared: str | None, expected: int) -> None:
    """A Content-Length, when sent, must equal the allocated size. Absent is
    fine: the actual counter is the enforcement."""
    if declared is None:
        return
    if not (declared.isascii() and declared.isdecimal()):
        raise upload_length_mismatch()
    if int(declared) > expected:
        raise upload_too_large()
    if int(declared) < expected:
        raise upload_length_mismatch()


async def _raise_if_lost(library: _Lib, item_uuid: str, *, always: bool = False) -> None:
    """The transfer's durable guard failed (or is being re-checked): end it as
    cancelled if the item was cancelled, else as interrupted. Without
    ``always`` nothing is raised while the item is still receiving."""
    current = await _current_item(library, item_uuid)
    state = current["state"] if current else None
    if state == "cancelled":
        raise _Ended(CANCELLED)
    if always or state != "receiving":
        raise _Ended(INTERRUPTED)


async def receive_content(
    runtime: ReceiptRuntime,
    library: _Lib,
    limits: UploadLimitsInfo,
    item_uuid: str,
    stream: AsyncIterator[bytes],
    *,
    declared_length: str | None = None,
    session_hash: str,
    now: int,
) -> dict:
    """Receive the body of one allocated item; returns the item's row (status
    after the receipt). Raises UploadError for every refusal."""
    row = await _current_item(library, item_uuid)
    if row is None:
        raise upload_item_not_found()
    if row["parent_item_uuid"] is not None:
        raise upload_item_not_receivable(row["state"])  # a child's content comes from its archive
    if row["state"] != "allocated" and row["state"] not in COMPLETED_STATES:
        raise _refusal_for_state(row["state"])
    _check_declared_length(declared_length, row["expected_bytes"])
    if row["state"] != "allocated":
        return await _verify_content(
            runtime, library, item_uuid, stream, row, session_hash=session_hash, now=now
        )
    return await _receive_allocated(
        runtime, library, limits, item_uuid, stream, row, session_hash=session_hash, now=now
    )


async def _receive_allocated(
    runtime: ReceiptRuntime,
    library: _Lib,
    limits: UploadLimitsInfo,
    item_uuid: str,
    stream: _Chunks,
    row: dict,
    *,
    session_hash: str,
    now: int,
) -> dict:
    """The receipt of an allocated item: slot, reservation, claim, streamed
    write, verification, atomic rename and commit, ending through the one
    terminal handler."""
    receipt = _Receipt(runtime, library, item_uuid, now)
    try:
        receipt.slot = runtime.slots.try_acquire(session_hash)
        if receipt.slot is None:
            raise upload_slots_busy(retry_after_s=BUSY_RETRY_AFTER_S)
        expected_bytes = row["expected_bytes"]
        receipt.reservation_id = await _reserve(runtime, library, item_uuid, expected_bytes)
        item_dir, token = await _claim(receipt, row)
        received, digest = await _write_part(receipt, item_dir, stream, token, expected_bytes)
        if received != expected_bytes:
            raise _Ended(Outcome("allocated", upload_incomplete()))
        if digest != row["expected_sha256"]:
            raise _Ended(Outcome("failed", upload_digest_mismatch()))
        await _commit_source(receipt, item_dir, received, digest)
    except Exception as exc:
        receipt.log_write_failure(exc)
        receipt.report_refusal(exc)
        error = _error_for(receipt, exc)
        if error is None:
            raise  # a refusal before the claim, or a bug: unchanged
        raise error from None
    finally:
        await receipt.finish()
    return not_none(await _current_item(library, item_uuid), "the received item")


async def _reserve(
    runtime: ReceiptRuntime, library: _Lib, item_uuid: str, expected_bytes: int
) -> int:
    try:
        return await _shielded(
            runtime.ledger.reserve,
            owner_id=library.owner_id,
            purpose=UPLOAD_RECEIVE,
            nbytes=expected_bytes,
            subject_ref=item_uuid,
        )
    except InsufficientStorage as exc:
        # A request that claimed the item meanwhile holds room of its own:
        # answer by the item's state, not by the room that request took.
        current = await _current_item(library, item_uuid)
        state = current["state"] if current else None
        if state != "allocated":
            raise _refusal_for_state(state) from None
        raise upload_storage_refused(exc) from None


async def _claim(receipt: _Receipt, row: dict) -> tuple[Path, job_runtime.CancelToken]:
    """Record the part path and claim the item; returns its folder and the transfer's token."""
    runtime, library, item_uuid = receipt.runtime, receipt.library, receipt.item_uuid
    # A server-made part name inside the row's own item dir.
    # assert_within resolves paths (filesystem calls): off the event loop.
    item_dir = await to_thread.run_sync(_item_dir, runtime.uploads_root, library.owner_id, row)
    receipt.part = item_dir / f"{uuid.uuid4()}.part"
    receipt.source = item_dir / "source"

    # The part path is recorded before the file exists.
    receipt.start = runtime.monotonic()
    receipt.claimed = await _shielded(
        library.begin_upload_receipt,
        item_uuid,
        boot_id=runtime.boot_id,
        part_path=str(receipt.part),
        now=receipt.now,
    )
    if not receipt.claimed:
        # Another request got there first: answer by the item's state now.
        current = await _current_item(library, item_uuid)
        raise _refusal_for_state(current["state"] if current else None)
    receipt.token_key = (library.owner_id, item_uuid)
    token = runtime.tokens.register(receipt.token_key)
    # A DELETE between the claim and the token would be missed by the token.
    await _raise_if_lost(library, item_uuid)
    return item_dir, token


async def _write_part(
    receipt: _Receipt, item_dir: Path, stream: _Chunks, token: _Token, expected_bytes: int
) -> tuple[int, str]:
    """Stream the body into the part file, recording progress;
    returns the bytes received and their SHA-256."""
    runtime, library, item_uuid = receipt.runtime, receipt.library, receipt.item_uuid
    files = runtime.files
    await receipt.file_call("make the folder", files.make_dir, item_dir)
    receipt.handle = await receipt.file_call("open the file", files.open_part, receipt.part)

    hasher = hashlib.sha256()
    received = 0
    last_persisted = not_none(receipt.start, "the claim's start")

    async def write(block: bytes) -> None:
        nonlocal received, last_persisted
        await receipt.file_call("write", _hash_and_write, files, receipt.handle, hasher, block)
        received += len(block)
        if runtime.monotonic() - last_persisted < runtime.progress_interval_s:
            return
        last_persisted = runtime.monotonic()
        try:
            held = await to_thread.run_sync(
                lambda: library.record_upload_progress(
                    item_uuid,
                    boot_id=runtime.boot_id,
                    part_path=str(receipt.part),
                    received_bytes=received,
                    now=receipt.stamp(),
                )
            )
        except Exception as exc:
            if not is_sqlite_busy(exc):
                raise
            return  # a busy database skips this progress write; the transfer goes on
        if not held:
            await _raise_if_lost(library, item_uuid, always=True)

    await _read_blocks(stream, token, runtime, expected_bytes, write)
    return received, hasher.hexdigest()


async def _commit_source(receipt: _Receipt, item_dir: Path, received: int, digest: str) -> None:
    """The verified part becomes the item's source, durably, and the receipt is committed."""
    runtime, library, item_uuid = receipt.runtime, receipt.library, receipt.item_uuid
    files = runtime.files
    handle, receipt.handle = receipt.handle, None
    await receipt.file_call("sync", files.sync_close, handle)
    # Marked first: a cancel raised at the rename's await, the rename done,
    # still finds the source to remove (a missing source reads as gone).
    receipt.source_created = True
    await receipt.file_call("rename", files.rename, receipt.part, receipt.source)
    await receipt.file_call("sync", files.sync_dir, item_dir)
    receipt.committed = await _shielded(
        _retried_while_busy(library.complete_upload_receipt),
        item_uuid,
        boot_id=runtime.boot_id,
        part_path=str(receipt.part),
        source_path=str(receipt.source),
        received_bytes=received,
        received_sha256=digest,
        reservation_id=receipt.reservation_id,
        settled_purpose=UPLOAD_SOURCE,
        now=receipt.stamp(),
    )
    if not receipt.committed:
        await _raise_if_lost(library, item_uuid, always=True)


# ── startup reconcile of receiving rows ──


def _file_matches(path: Path, expected_bytes: int, expected_sha256: str) -> bool:
    """True only for a regular file of exactly the allocated length and digest,
    re-hashed in fixed blocks (a filename is never trusted)."""
    if not path.is_file() or path.stat().st_size != expected_bytes:
        return False
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        while block := handle.read(CHUNK_SIZE):
            digest.update(block)
    return digest.hexdigest() == expected_sha256


def _reservation_kept(reservation: dict, uploads_root: Path) -> bool:
    """A path outside the owner's own folder keeps nothing; an ended item's keeps any file.
    Gone only when verifiably so: a source that cannot be inspected, or whose owner's
    folder is not there (a disk that may not be mounted), stays counted."""
    try:
        source_path, state = reservation["source_path"], reservation["state"]
        if source_path is None or state is None:
            return False
        folder = owner_dir(uploads_root, reservation["owner_id"])
        assert_within(Path(source_path), folder)
    # Reason: A reservation whose path cannot be proven inside the owner's folder keeps nothing.
    except Exception:  # noqa: BLE001
        return False
    try:
        mode = os.lstat(source_path).st_mode
    except FileNotFoundError:
        return not os.path.isdir(folder)
    except OSError:
        return True
    return state in ENDED_STATES or stat.S_ISREG(mode)


def reconcile_upload_receipts(
    database: Database, uploads_root: Path, *, boot_id: str, files: ReceiptFiles | None = None
) -> int:
    """Startup, before any transfer: settle or release what dead transfers left.

    A receiving row of another boot advances to validating when its complete
    source exists with the allocated length and digest, else its partials are
    removed and it returns to allocated. A cancelled row's leftovers are
    removed. Every received file keeps its quota row only while its item still
    holds the file. While an owner's folder is not there (a disk that may not be
    mounted) the owner's rows stay as they are. Idempotent; one bad row never stops
    the rest; nothing outside an owner's own folder is touched. Returns the number of changes."""
    files = files or ReceiptFiles()
    uploads_root = Path(uploads_root)
    now = int(time.time())
    advanced = returned = cleared = released = 0

    def remove_owned(recorded: str | None, owner: int) -> bool:
        """True when nothing owned remains at ``recorded``. A path outside the
        owner's folder is never touched, and is not ours to keep recorded."""
        if not recorded:
            return True
        path = Path(recorded)
        try:
            assert_within(path, owner_dir(uploads_root, owner))
        # Reason: A path that cannot be proven inside the owner's folder is never touched.
        except Exception:  # noqa: BLE001
            return True
        return remove_verified(files, path)

    def return_dead(owner: int, item: str) -> bool:
        """Receiving -> allocated with ``upload_interrupted``; its in-flight quota
        row goes. Only once nothing of the transfer is left on disk."""
        error = upload_interrupted()
        return database.return_dead_upload_receipt(
            owner_id=owner,
            item_uuid=item,
            boot_id=boot_id,
            receive_purpose=UPLOAD_RECEIVE,
            error_code=error.code,
            error_message=error.message,
            now=now,
        )

    rows = database.list_upload_receipts_to_reconcile(boot_id=boot_id)
    for row in (r for r in rows if os.path.isdir(owner_dir(uploads_root, r["owner_id"]))):
        try:
            source = _item_dir(uploads_root, row["owner_id"], row) / "source"
            owner, item = row["owner_id"], row["item_uuid"]
            if row["state"] != "receiving":
                gone = remove_owned(row["part_path"], row["owner_id"])
                if row["source_path"] is None:
                    gone = remove_verified(files, source) and gone
                if gone:
                    database.clear_upload_part(owner_id=owner, item_uuid=item)
                    cleared += 1
                continue
            try:
                complete = _file_matches(source, row["expected_bytes"], row["expected_sha256"])
            # Reason: An unreadable source is not a trusted one, and the row must not stall.
            except Exception as exc:  # noqa: BLE001
                logger.warning("upload source check failed (%s)", type(exc).__name__)
                complete = False
            part_gone = remove_owned(row["part_path"], row["owner_id"])
            if complete:
                advanced += database.advance_dead_upload_receipt(
                    owner_id=owner,
                    item_uuid=item,
                    boot_id=boot_id,
                    source_path=str(source),
                    received_bytes=row["expected_bytes"],
                    received_sha256=row["expected_sha256"],
                    receive_purpose=UPLOAD_RECEIVE,
                    settled_purpose=UPLOAD_SOURCE,
                    now=now,
                    keep_part=not part_gone,
                )
            elif (
                part_gone
                # Reason: remove_then_release calls the lambda before it returns, in this iteration.
                and (back := remove_then_release(files, source, lambda: return_dead(owner, item)))  # noqa: B023
                is not None
            ):
                returned += back
            else:
                error = upload_cleanup_failed()
                database.fail_dead_upload_receipt(
                    owner_id=owner,
                    item_uuid=item,
                    boot_id=boot_id,
                    error_code=error.code,
                    error_message=error.message,
                    now=now,
                    # The file on disk is what is recorded: the source once the part is gone.
                    kept_path=str(source) if part_gone else None,
                )
        # Reason: One row's failure must not stop the start-up reconcile of the others.
        except Exception as exc:  # noqa: BLE001
            logger.warning("upload receipt reconcile of one row failed (%s)", type(exc).__name__)

    for reservation in database.list_upload_source_reservations(purpose=UPLOAD_SOURCE):
        if not _reservation_kept(reservation, uploads_root):
            released += bool(database.release_storage(reservation["id"]))

    total = advanced + returned + cleared + released
    if total:
        operator_logger.info(
            "upload receipts reconciled: %d advanced, %d returned, %d cleared, "
            "%d reservations released",
            advanced,
            returned,
            cleared,
            released,
        )
    return total
