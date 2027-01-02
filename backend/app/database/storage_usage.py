"""A user's storage usage: the bytes their storage limit is read against.

One part of ``Database`` (``app/database/database.py``). It imports the shared
core and never another part. The sums themselves are the core's
(``_owner_usage_in``, ``_storage_totals_in``), because the ledger's admission
reads them in its own write transaction.
"""

import sqlite3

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
    def _waiting_to_check_in(conn: sqlite3.Connection, owner_id: int) -> int:
        """The owner's upload items in a state of the tally's ``waiting_to_check`` group,
        through ``idx_upload_items_owner_state``, inside the caller's transaction."""
        states = sorted(TALLY_GROUPS["waiting_to_check"])
        marks = ",".join("?" * len(states))
        return conn.execute(
            # Reason: only a list of placeholders is spliced; values are bound.
            f"SELECT COUNT(*) FROM upload_items WHERE owner_id = ? AND state IN ({marks})",  # noqa: S608
            (owner_id, *states),
        ).fetchone()[0]

    def upload_usage_figures(
        self, *, owner_id: int, default_limit_bytes: int | None
    ) -> tuple[OwnerUsage, int, int, int | None]:
        """The usage answer's figures from one snapshot: the owner's usage, the count of
        their items waiting to be checked, and the summed expected bytes of their files
        announced and not yet sent (``allocated``), the sum the allocation check reads."""
        owner = _require_owner(owner_id)
        with self._connection() as conn:
            conn.execute("BEGIN")
            return (
                self._owner_usage_in(conn, owner, default_limit_bytes=default_limit_bytes),
                self._waiting_to_check_in(conn, owner),
                self._announced_bytes_in(conn, owner),
                None,
            )
