"""The batch edits the server accepted to run in the background (``batch_edit_jobs``).

A batch id has a row here or an operation receipt, never both. The row is there from
the acceptance until the batch is saved: the save deletes it in its own transaction
(``apply_batch_metadata_edit``), and its receipt holds the result from then on. The
row of a refused batch stays with the answer, until the same id is sent again.
"""

from typing import Any, Literal, NamedTuple

from app.database.batch_edits import SavedBatch
from app.database.core import DatabaseCore
from app.models.batch_edit import TrackBatchEditRequest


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
    """The HTTP error the batch ended with."""

    status_code: int
    detail: Any
    headers: dict[str, str] | None = None


class BatchEditJobsPart(DatabaseCore):
    def has_unended_batch_edit(self, request: TrackBatchEditRequest, *, owner_id: int) -> bool:
        """Whether this very request waits or runs; ``OperationConflict`` when
        another request under its batch id does."""
        raise NotImplementedError

    def accept_batch_edit(
        self, request: TrackBatchEditRequest, *, owner_id: int
    ) -> SavedBatch | None:
        """Put the batch at the end of the queue; None once it waits there, also
        when it already did. A batch saved before is answered with its result.
        ``OperationConflict`` when the id is another request's, unless that one was
        refused: a refused batch does not hold its id."""
        raise NotImplementedError

    def claim_next_batch_edit(self, *, boot_id: str) -> BatchEditJob | None:
        """Claim the batch that has waited longest, of any owner who is not being
        deleted. None when none waits."""
        raise NotImplementedError

    def record_batch_edit_progress(
        self, job: BatchEditJob, tracks_prepared: int, *, boot_id: str
    ) -> None:
        raise NotImplementedError

    def refuse_batch_edit(self, job: BatchEditJob, refusal: RefusedBatch, *, boot_id: str) -> None:
        """End a batch this boot runs. Changes nothing once the batch is saved."""
        raise NotImplementedError

    def reclaim_batch_edits(self, *, boot_id: str) -> int:
        """At start-up: put the batches another boot was running back in their place
        in the queue; returns how many."""
        raise NotImplementedError

    def get_batch_edit(
        self, batch_id: str, *, owner_id: int
    ) -> UnendedBatch | RefusedBatch | SavedBatch | None:
        """Where the owner's batch stands, one that ran inline too; None for an id
        no batch of the owner has."""
        raise NotImplementedError

    def unfinished_batch_files(self, saved: SavedBatch, *, owner_id: int) -> set[str]:
        """The tracks of a saved batch whose new file is not in its final place yet,
        or whose old one is still to be deleted."""
        raise NotImplementedError
