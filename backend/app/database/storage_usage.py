"""A user's storage usage: the bytes their storage limit is read against.

One part of ``Database`` (``app/database/database.py``). It imports the shared
core and never another part. The sums themselves are the core's
(``_owner_usage_in``, ``_storage_totals_in``), because the ledger's admission
reads them in its own write transaction.
"""

import sqlite3
from typing import Literal

from app.core.invariant import not_none
from app.core.owner import _require_owner
from app.core.upload_states import TALLY_GROUPS
from app.database.core import DatabaseCore, OwnerUsage


class StorageUsagePart(DatabaseCore):
    """The read behind a user's usage line and their limit."""

    def owner_usage(self, *, owner_id: int, default_limit_bytes: int | None) -> OwnerUsage:
        owner = _require_owner(owner_id)
        with self._connection() as conn:
            # A connection context alone does not give SELECTs a shared snapshot.
            conn.execute("BEGIN")
            return self._owner_usage_in(conn, owner, default_limit_bytes=default_limit_bytes)

    @staticmethod
    def _of_tally_group_in(
        conn: sqlite3.Connection,
        owner_id: int,
        group: str,
        figure: Literal["COUNT(*)", "MIN(progress_at)"],
    ) -> int | None:
        """``figure`` over the owner's upload items in a state of the tally group
        ``group``, through ``idx_upload_items_owner_state``, inside the caller's
        transaction. The minimum is None when there is no such item."""
        states = sorted(TALLY_GROUPS[group])
        marks = ",".join("?" * len(states))
        return conn.execute(
            # Reason: the figure is one of two literals and the marks are placeholders.
            f"SELECT {figure} FROM upload_items WHERE owner_id = ? AND state IN ({marks})",  # noqa: S608
            (owner_id, *states),
        ).fetchone()[0]

    def upload_usage_figures(
        self, *, owner_id: int, default_limit_bytes: int | None
    ) -> tuple[OwnerUsage, int, int, int | None]:
        """The usage answer's figures from one snapshot: the owner's usage, the count of
        their items waiting to be checked, the summed expected bytes of their files
        announced and not yet sent (``allocated``), the sum the allocation check reads,
        and the oldest progress of their items waiting for review (None without one)."""
        owner = _require_owner(owner_id)
        with self._connection() as conn:
            conn.execute("BEGIN")
            usage = self._owner_usage_in(conn, owner, default_limit_bytes=default_limit_bytes)
            review_since = self._of_tally_group_in(conn, owner, "need_review", "MIN(progress_at)")
            waiting = self._of_tally_group_in(conn, owner, "waiting_to_check", "COUNT(*)")
            return (
                usage,
                not_none(waiting, "the count waiting to be checked"),
                self._announced_bytes_in(conn, owner),
                review_since,
            )
