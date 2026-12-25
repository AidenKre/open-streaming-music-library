"""The run of a batch edit, and the worker that runs the ones accepted for the
background, one at a time."""

import contextlib
import logging
from collections.abc import Callable, Iterator
from contextlib import AbstractContextManager
from dataclasses import dataclass
from pathlib import Path

from fastapi import HTTPException

from app.core.sqlite_busy import is_sqlite_busy
from app.database import DatabaseRefused
from app.database.batch_edit_jobs import BatchEditJob, RefusedBatch
from app.database.database import Database
from app.library import Library, library_root
from app.models.batch_edit import BatchEditResponse, TrackBatchEditRequest
from app.services.tag_edit_answers import batch_edit_errors
from app.services.track_editor import TrackEditor
from app.services.track_locks import TAG_EDIT_WAIT_S, TrackLocks
from app.services.work_pool import Slot, WorkPool, WorkSource, acquire_for
from app.services.worker_thread import PollingWorkerThread, StepOutcome

logger = logging.getLogger(__name__)

# An accepted batch wakes the worker; this finds the ones put back in the queue.
IDLE_POLL_S = 5.0

# How often at most a batch writes its progress.
PROGRESS_WRITES = 100


def run_batch_edit(
    library: Library,
    request: TrackBatchEditRequest,
    *,
    track_editor: TrackEditor,
    track_locks: TrackLocks,
    lock_wait_s: float,
    slot: Slot | None,
) -> BatchEditResponse:
    """The edit of a batch that is answered at once: under the lock of every listed
    track that is the library's, taken within ``lock_wait_s``, from its first step to
    its last. ``slot`` is the pool slot the caller took when the batch writes files."""
    with _lock_listed(library, request, track_locks, lock_wait_s):
        return track_editor.apply_batch_edit(library, request, turns=_AllHeld(slot))


def _lock_listed(
    library: Library, request: TrackBatchEditRequest, track_locks: TrackLocks, wait_s: float
) -> AbstractContextManager[None]:
    # A foreign or unknown uuid must neither wait on nor create a track lock.
    owned = library.filter_owned_track_uuids([str(t.uuid_id) for t in request.tracks])
    return track_locks.lock_all(owned, wait_s)


class _AllHeld:
    """The ``BatchTurns`` of an edit whose caller holds the slot and every lock throughout."""

    def __init__(self, slot: Slot | None) -> None:
        self._slot = slot

    def planning(self, uuid_id: str) -> AbstractContextManager[None]:
        return contextlib.nullcontext()

    def copying(self, uuid_id: str) -> AbstractContextManager[Slot | None]:
        return contextlib.nullcontext(self._slot)

    def saving(self) -> AbstractContextManager[None]:
        return contextlib.nullcontext()


class _Stopped(Exception):
    """The server stops: the batch is left to the next start."""


@dataclass(frozen=True)
class _FileByFile:
    """The ``BatchTurns`` of a background edit: between two of its files it holds
    nothing, so that other work gets the slot and the other tracks stay free."""

    library: Library
    request: TrackBatchEditRequest
    track_locks: TrackLocks
    lock_wait_s: float
    pool: WorkPool
    should_stop: Callable[[], bool]

    def planning(self, uuid_id: str) -> AbstractContextManager[None]:
        if self.should_stop():
            raise _Stopped
        return self.track_locks.lock_all((uuid_id,), self.lock_wait_s)

    @contextlib.contextmanager
    def copying(self, uuid_id: str) -> Iterator[Slot]:
        # The slot, waited for as long as it takes, comes before the lock: no thread
        # waits for a slot while it holds a track lock.
        slot = acquire_for(self.pool, WorkSource.BATCH_EDIT, should_stop=self.should_stop)
        if slot is None:
            raise _Stopped
        with slot, self.planning(uuid_id):
            yield slot

    def saving(self) -> AbstractContextManager[None]:
        return _lock_listed(self.library, self.request, self.track_locks, self.lock_wait_s)


@dataclass
class _Claimed:
    job: BatchEditJob
    refusal: RefusedBatch | None = None
    """How the batch ended, while that is not written yet."""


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
        self._database = database
        self._track_editor = track_editor
        self._track_locks = track_locks
        self._pool = pool
        self._music_library_dir = music_library_dir
        self._boot_id = boot_id
        self._lock_wait_s = lock_wait_s
        self._claimed: _Claimed | None = None

    def process_one(self) -> str:
        """Run the batch that has waited longest: ``done`` once it is saved or
        refused, ``idle`` when none waits, ``error`` to try the same one again."""
        try:
            if self._claimed is None:
                job = self._database.claim_next_batch_edit(boot_id=self._boot_id)
                if job is None:
                    return StepOutcome.IDLE
                self._claimed = _Claimed(job)
            self._end(self._claimed)
        except _Stopped:
            return StepOutcome.IDLE
        # Reason: One escaping error would end the thread; the claimed batch is tried again.
        except Exception as exc:  # noqa: BLE001
            logger.warning("batch edit worker step failed: %s", type(exc).__name__)
            return StepOutcome.ERROR
        self._claimed = None
        return "done"

    def _end(self, claimed: _Claimed) -> None:
        """Run the batch until it is saved or refused, and write a refusal."""
        if claimed.refusal is None:
            claimed.refusal = self._run(claimed.job)
        if claimed.refusal is not None:
            self._database.refuse_batch_edit(claimed.job, claimed.refusal, boot_id=self._boot_id)

    def _run(self, job: BatchEditJob) -> RefusedBatch | None:
        """None once the batch is saved, else the answer the inline route would give."""
        try:
            request = TrackBatchEditRequest.model_validate_json(job.request_json)
            root = library_root(self._music_library_dir, self._database.get_user(job.owner_id))
            library = Library(self._database, job.owner_id, root=root)
            turns = _FileByFile(
                library,
                request,
                track_locks=self._track_locks,
                lock_wait_s=self._lock_wait_s,
                pool=self._pool,
                should_stop=self._stop.is_set,
            )
            on_prepared = self._progress(job, len(request.tracks))
            with batch_edit_errors():
                self._track_editor.apply_batch_edit(
                    library, request, turns=turns, on_prepared=on_prepared
                )
        except HTTPException as refused:
            headers = dict(refused.headers) if refused.headers else None
            return RefusedBatch(refused.status_code, refused.detail, headers)
        except _Stopped:
            raise
        # Reason: Whatever else ends the edit ends the batch, as it ends an inline request.
        except Exception as exc:
            if is_sqlite_busy(exc):
                raise
            logger.warning("batch edit failed: %s", type(exc).__name__)
            return RefusedBatch(500, "Internal Server Error")
        return None

    def _progress(self, job: BatchEditJob, track_count: int) -> Callable[[int], None]:
        step = max(1, track_count // PROGRESS_WRITES)
        written = 0

        def prepared(tracks: int) -> None:
            nonlocal written
            if self._stop.is_set():
                raise _Stopped
            if tracks - written < step and tracks < track_count:
                return
            written = tracks
            # A number that could not be written is no reason to end the batch.
            with contextlib.suppress(DatabaseRefused):
                self._database.record_batch_edit_progress(job, tracks, boot_id=self._boot_id)

        return prepared
