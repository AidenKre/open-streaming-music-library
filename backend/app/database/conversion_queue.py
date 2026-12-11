"""The conversion queue: which ``queued`` conversion job a granted call claims next.

The claim takes users in turn (the caller's ``order``), the oldest queued job
of a user first, through ``idx_conversion_jobs_queue``, and marks it
``running`` in the transaction that selects it. A user being deleted gets no
more work.

It imports the shared core and nothing from ``app.services``.
"""

from collections.abc import Callable

from app.core.owner import _and_owner, _require_owner
from app.database.core import CONVERSION_JOB_COLUMNS, DatabaseCore


class ConversionQueuePart(DatabaseCore):
    def claim_next_conversion(
        self,
        *,
        order: Callable[[list[int]], list[int]],
        served: Callable[[int], None],
        now: int,
    ) -> dict | None:
        """Claim the oldest queued job of the first owner in ``order`` (any owner,
        server-wide like the upload workers), mark it ``running`` and pass its owner
        to ``served`` before the commit. None when no job is queued."""
        with self._connection(immediate=True, commit=True) as conn:
            ids = [
                row[0]
                for row in conn.execute(
                    "SELECT u.id FROM users u WHERE u.deleting_at IS NULL"
                    " AND EXISTS (SELECT 1 FROM conversion_jobs j"
                    " WHERE j.owner_id = u.id AND j.status = 'queued')"
                    " ORDER BY u.id"
                )
            ]
            if not ids:
                return None
            owner = order(ids)[0]
            row = conn.execute(
                # Reason: spliced text is a module constant; values are bound.
                f"SELECT {CONVERSION_JOB_COLUMNS} FROM conversion_jobs"  # noqa: S608
                " WHERE owner_id = ? AND status = 'queued' ORDER BY id LIMIT 1",
                (owner,),
            ).fetchone()
            if row is None:
                return None
            conn.execute(
                "UPDATE conversion_jobs SET status = 'running', updated_at = ?"
                " WHERE id = ? AND status = 'queued'",
                (now, row["id"]),
            )
            served(owner)
            return {**dict(row), "status": "running", "updated_at": now}

    def requeue_conversion_job(self, job_id: int, *, owner_id: int) -> bool:
        """Put a ``running`` job back to ``queued`` (its text cleared): one the
        server's stop ended, so it runs again by itself after the next start.
        Any other status is left alone, so a cancelled or finished job stays as
        it is."""
        _require_owner(owner_id)
        suffix, params = _and_owner("owner_id", owner_id)
        with self._connection(commit=True) as conn:
            cursor = conn.execute(
                # Reason: only the fixed owner suffix is spliced; values are bound.
                "UPDATE conversion_jobs SET status = 'queued', error_text = NULL, "  # noqa: S608
                "retryable = NULL, "
                "updated_at = unixepoch() WHERE id = ? AND status = 'running'" + suffix,
                (job_id, *params),
            )
            return cursor.rowcount > 0
