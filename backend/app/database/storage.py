"""The storage reservation ledger's rows.

One part of ``Database`` (``app/database/database.py``). It imports the shared
core and never another part.
"""

import sqlite3
from collections.abc import Callable

from app.core.owner import _require_owner
from app.core.storage_purposes import UPLOAD_RECEIVE
from app.database.core import DatabaseCore, StorageTotals

# What a file being received has written, subtracted from the reserved sum: per receiving
# item, its received bytes up to its largest receive reservation.
_WRITTEN_CREDIT = (
    " - (SELECT COALESCE(SUM(MIN(i.received_bytes, (SELECT MAX(r.bytes)"
    " FROM storage_reservations r WHERE r.owner_id = i.owner_id AND r.purpose = ?"
    " AND r.subject_ref = i.item_uuid))), 0)"
    " FROM upload_items i WHERE i.state = 'receiving')",
    (UPLOAD_RECEIVE,),
)


class StoragePart(DatabaseCore):
    """The ``storage_reservations`` rows behind ``StorageLedger``: admit and
    reserve, totals, settle, lower, release."""

    def reserve_storage(
        self,
        *,
        owner_id: int,
        purpose: str,
        nbytes: int,
        subject_ref: str | None,
        lease_boot_id: str | None,
        admit: Callable[[StorageTotals], None],
        with_owner: bool = False,
        default_limit_bytes: int | None = None,
    ) -> int:
        """Admit and insert one reservation inside a single write transaction.

        ``admit(totals)`` runs under the write lock and raises to refuse; a
        refusal rolls back, so no row is stored.
        """
        owner = _require_owner(owner_id)
        with self._connection(commit=True, immediate=True) as conn:
            admit(
                self._totals_in(
                    conn,
                    owner,
                    with_owner=with_owner,
                    default_limit_bytes=default_limit_bytes,
                )
            )
            return self._insert_reservation_in(
                conn,
                owner_id=owner,
                purpose=purpose,
                subject_ref=subject_ref,
                nbytes=nbytes,
                lease_boot_id=lease_boot_id,
            )

    def storage_totals(
        self,
        *,
        owner_id: int,
        with_owner: bool = False,
        default_limit_bytes: int | None = None,
    ) -> StorageTotals:
        owner = _require_owner(owner_id)
        with self._connection() as conn:
            return self._totals_in(
                conn,
                owner,
                with_owner=with_owner,
                default_limit_bytes=default_limit_bytes,
            )

    @staticmethod
    def _totals_in(
        conn: sqlite3.Connection,
        owner_id: int,
        *,
        with_owner: bool,
        default_limit_bytes: int | None,
    ) -> StorageTotals:
        """The ledger's totals, where a file being received holds against free space only
        what it has not written yet: its written bytes are already off the free count. The
        owner's limit still counts the whole file, and a row no longer receiving (a kept
        leftover) counts in full. The credit is read in the same statement as the reserved
        sum (one snapshot), and once per receiving item however many receive reservations
        name it."""
        return DatabaseCore._storage_totals_in(
            conn,
            owner_id,
            minus=_WRITTEN_CREDIT,
            with_owner=with_owner,
            default_limit_bytes=default_limit_bytes,
        )

    def release_storage_leases_except(self, boot_id: str) -> int:
        """Delete reservations leased by any boot other than ``boot_id``; unleased rows stay."""
        with self._connection(commit=True) as conn:
            return self._delete_reservations_in(
                conn, where="lease_boot_id IS NOT NULL AND lease_boot_id <> ?", args=(boot_id,)
            )

    def release_storage(self, reservation_id: int) -> bool:
        with self._connection(commit=True) as conn:
            return self._delete_reservations_in(conn, where="id = ?", args=(reservation_id,)) > 0

    def lower_storage(self, reservation_id: int, nbytes: int) -> None:
        with self._connection(commit=True) as conn:
            self._lower_reservation_in(conn, reservation_id, nbytes)
