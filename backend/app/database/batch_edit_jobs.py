"""The batch edits the server accepted to run in the background (``batch_edit_jobs``).

A batch id has a row here or an operation receipt, never both. The row is there from
the acceptance until the batch is saved: the save deletes it in its own transaction
(``apply_batch_metadata_edit``), and its receipt holds the result from then on. The
row of a refused batch stays with the answer, until the same id is sent again.
"""

import json
import sqlite3
from collections.abc import Callable
from typing import Any, Literal, NamedTuple

from app.core import job_runtime
from app.core.owner import _require_owner
from app.database.batch_edits import BATCH_EDIT_KIND, SavedBatch, saved_batch
from app.database.core import DatabaseCore
from app.database.operation_receipts import OperationConflict, Replay, request_hash
from app.models.batch_edit import TrackBatchEditRequest
from app.models.write_mode import WriteMode


class BatchEditJob(NamedTuple):
    """An accepted batch this process claimed."""

    owner_id: int
    batch_id: str
    request_json: str
    """The ``TrackBatchEditRequest`` as it was accepted."""


class UnendedBatch(NamedTuple):
    status: Literal["waiting", "running"]
    track_count: int
    tracks_prepared: int
    """The tracks that need nothing more before the save."""


class RefusedBatch(NamedTuple):
    """The HTTP error the batch ended with, as the request would have been answered."""

    status_code: int
    detail: Any


def _unended_in(conn: sqlite3.Connection, request: TrackBatchEditRequest, owner: int) -> bool:
    row = conn.execute(
        "SELECT request_hash FROM batch_edit_jobs"
        " WHERE owner_id = ? AND batch_id = ? AND status <> 'refused'",
        (owner, str(request.batch_id)),
    ).fetchone()
    if row is None:
        return False
    if row["request_hash"] != request_hash(request.receipt_model()):
        raise OperationConflict(f"batch {request.batch_id} is another request's")
    return True


def _claimable(
    conn: sqlite3.Connection, *, library_only: bool, job_id: int | None = None
) -> list[sqlite3.Row]:
    """The oldest unended batch of each owner, where it waits and may run now, oldest
    first; with ``job_id`` only that one."""
    return conn.execute(
        "SELECT j.id, j.owner_id, j.batch_id FROM batch_edit_jobs j"
        " JOIN users u ON u.id = j.owner_id"
        " WHERE j.id IN (SELECT MIN(id) FROM batch_edit_jobs"
        " WHERE status <> 'refused' GROUP BY owner_id)"
        " AND j.status = 'waiting' AND j.writes_files <= ? AND u.deleting_at IS NULL"
        " AND j.id = COALESCE(?, j.id) ORDER BY j.id",
        (not library_only, job_id),
    ).fetchall()


class BatchEditJobsPart(DatabaseCore):
    def has_unended_batch_edit(self, request: TrackBatchEditRequest, *, owner_id: int) -> bool:
        """Whether this very request waits or runs; ``OperationConflict`` when
        another request under its batch id does."""
        owner = _require_owner(owner_id)
        with self._connection() as conn:
            return _unended_in(conn, request, owner)

    def accept_batch_edit(
        self, request: TrackBatchEditRequest, *, owner_id: int
    ) -> SavedBatch | None:
        """Put the batch behind its owner's others; None once it waits there, also
        when it already did. A batch saved before is answered with its result.
        ``OperationConflict`` when the id is another request's, unless that one was
        refused: a refused batch does not hold its id."""
        owner = _require_owner(owner_id)
        with self._connection(commit=True, immediate=True) as conn:
            replay = self._find_operation_in(
                conn,
                owner_id=owner,
                operation_uuid=request.batch_id,
                kind=BATCH_EDIT_KIND,
                request_model=request.receipt_model(),
            )
            if replay is not None:
                return saved_batch(replay)
            if not _unended_in(conn, request, owner):
                # Replaces the row of a refused batch: a new id, so a new place in the queue.
                conn.execute(
                    "INSERT OR REPLACE INTO batch_edit_jobs"
                    " (owner_id, batch_id, request_hash, request, writes_files, track_count)"
                    " VALUES (?, ?, ?, ?, ?, ?)",
                    (
                        owner,
                        str(request.batch_id),
                        request_hash(request.receipt_model()),
                        # An unset field is untouched, a null one is cleared.
                        request.model_dump_json(exclude_unset=True),
                        request.write_mode is not WriteMode.db_only,
                        len(request.tracks),
                    ),
                )
        return None

    def claim_next_batch_edit(
        self,
        *,
        boot_id: str,
        library_only: bool = False,
        turns: Callable[[list[int]], list[int]] | None = None,
        served: Callable[[int], None] | None = None,
    ) -> BatchEditJob | None:
        """Claim the oldest batch of the first owner in ``turns``, which is asked with the
        owners in the order their batches came (None: in that order), and pass the owner to
        ``served`` before the commit. An owner whose batch runs, or who is being deleted, is
        left out; with ``library_only`` also one whose oldest batch writes files, since the
        batches of one owner run in their order. None when there is none to claim."""

        def find(conn: sqlite3.Connection) -> sqlite3.Row | None:
            rows = {row["owner_id"]: row for row in _claimable(conn, library_only=library_only)}
            owners = list(rows)
            if turns is not None:
                owners = turns(owners)
            return rows[owners[0]] if owners else None

        def reselect(conn: sqlite3.Connection, found: sqlite3.Row) -> sqlite3.Row | None:
            rows = _claimable(conn, library_only=library_only, job_id=found["id"])
            return rows[0] if rows else None

        def take(conn: sqlite3.Connection, row: sqlite3.Row) -> BatchEditJob | None:
            key = {"owner_id": row["owner_id"], "batch_id": row["batch_id"]}
            if not job_runtime.claim(
                conn, "batch_edit_jobs", key, boot_id=boot_id, from_state="waiting"
            ):
                return None
            [request] = conn.execute(
                "SELECT request FROM batch_edit_jobs WHERE id = ?", (row["id"],)
            ).fetchone()
            return BatchEditJob(**key, request_json=request)

        with self._connection() as conn:
            return job_runtime.claim_next(
                conn, find=find, reselect=reselect, take=take, served=served
            )

    def record_batch_edit_progress(
        self, job: BatchEditJob, tracks_prepared: int, *, boot_id: str
    ) -> None:
        with self._connection(commit=True) as conn:
            conn.execute(
                "UPDATE batch_edit_jobs SET tracks_prepared = ?"
                " WHERE owner_id = ? AND batch_id = ? AND status = 'running'"
                " AND lease_boot_id = ?",
                (tracks_prepared, job.owner_id, job.batch_id, boot_id),
            )

    def refuse_batch_edit(self, job: BatchEditJob, refusal: RefusedBatch, *, boot_id: str) -> None:
        """End a batch this boot runs. Changes nothing once the batch is saved."""
        with self._connection(commit=True) as conn:
            conn.execute(
                "UPDATE batch_edit_jobs SET status = 'refused', refusal = ?, request = NULL"
                " WHERE owner_id = ? AND batch_id = ? AND status = 'running'"
                " AND lease_boot_id = ?",
                (json.dumps(refusal._asdict()), job.owner_id, job.batch_id, boot_id),
            )

    def reclaim_batch_edits(self, *, boot_id: str) -> int:
        """At start-up: put the batches another boot was running back in their place
        in the queue; returns how many."""
        with self._connection(commit=True) as conn:
            return conn.execute(
                "UPDATE batch_edit_jobs"
                " SET status = 'waiting', lease_boot_id = NULL, tracks_prepared = 0"
                " WHERE status = 'running' AND lease_boot_id IS NOT ?",
                (boot_id,),
            ).rowcount

    def get_batch_edit(
        self, batch_id: str, *, owner_id: int
    ) -> UnendedBatch | RefusedBatch | SavedBatch | None:
        """Where the owner's batch stands, one that ran inline too; None for an id
        no batch of the owner has."""
        key = (_require_owner(owner_id), batch_id)
        with self._connection() as conn:
            # The job first: a save between the two reads takes the row away and
            # leaves the receipt, so the batch is found in one of them.
            job = conn.execute(
                "SELECT status, track_count, tracks_prepared, refusal FROM batch_edit_jobs"
                " WHERE owner_id = ? AND batch_id = ?",
                key,
            ).fetchone()
            if job is not None:
                if job["refusal"] is not None:
                    return RefusedBatch(**json.loads(job["refusal"]))
                return UnendedBatch(job["status"], job["track_count"], job["tracks_prepared"])
            receipt = conn.execute(
                "SELECT result FROM operation_receipts"
                " WHERE owner_id = ? AND operation_uuid = ? AND kind = ?",
                (*key, BATCH_EDIT_KIND),
            ).fetchone()
        return None if receipt is None else saved_batch(Replay(receipt["result"]))

    def unfinished_batch_files(self, saved: SavedBatch, *, owner_id: int) -> set[str]:
        """The tracks of a saved batch whose new file is not in its final place yet,
        or whose old one is still to be deleted."""
        owner = _require_owner(owner_id)
        copied = {uuid_id for uuid_id, track in saved.tracks.items() if track.copied}
        if not copied:
            return set()
        with self._connection() as conn:
            # A conversion starts only once an edit's file is in place.
            rows = conn.execute(
                "SELECT uuid_id FROM edit_journal WHERE owner_id = ? AND intent <> 'convert'",
                (owner,),
            )
            return copied & {row["uuid_id"] for row in rows}
