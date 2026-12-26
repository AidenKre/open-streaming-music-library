"""The storage ledger's rows and the owner's usage sums, inside a caller's transaction.

A base of ``DatabaseCore`` (``app/database/core.py``). It imports no part and
nothing from ``app.services`` at its top.
"""

import itertools
from collections.abc import Iterable
from sqlite3 import Connection

from app.core.invariant import not_none
from app.core.storage_limit import StorageLimitKind, effective_limit_bytes
from app.core.storage_purposes import COUNTED_FOR_OWNER, ON_DISK
from app.database.usage_types import OwnerUsage, StorageTotals


class StorageRows:
    """The storage reservations and usage sums: transaction primitives of ``DatabaseCore``."""

    @staticmethod
    def _storage_totals_in(
        conn: Connection,
        owner_id: int,
        *,
        with_owner: bool,
        default_limit_bytes: int | None,
        on_disk_purposes: Iterable[str] = ON_DISK,
        minus: tuple[str, tuple[object, ...]] = ("", ()),
    ) -> StorageTotals:
        """The ledger's totals inside the caller's transaction, from indexed sums.

        ``reserved`` leaves out the on-disk purposes (their bytes are already off the free
        count): the ranges of purpose names between the on-disk ones, read through
        ``idx_storage_reservations_purpose``. With ``with_owner`` the owner's usage is read
        too (``_owner_usage_in``); without it nothing about the owner is read. ``minus`` (a
        SQL term and its values) is subtracted from ``reserved`` in the same statement."""
        names = sorted(set(on_disk_purposes))
        if names:
            terms = ["purpose < ?"]
            args = [names[0]]
            for low, high in itertools.pairwise(names):
                terms.append("(purpose > ? AND purpose < ?)")
                args += [low, high]
            terms.append("purpose > ?")
            args.append(names[-1])
            where = " WHERE " + " OR ".join(terms)
        else:
            where, args = "", []
        reserved = conn.execute(
            # Reason: minus is a SQL term passed by a caller in code, not checked here; values are
            # bound.
            "SELECT COALESCE(SUM(bytes), 0)" + minus[0] + " FROM storage_reservations" + where,  # noqa: S608
            [*minus[1], *args],
        ).fetchone()[0]
        owner = (
            StorageRows._owner_usage_in(
                conn, owner_id, default_limit_bytes=default_limit_bytes, sums_when_unlimited=False
            )
            if with_owner
            else None
        )
        return StorageTotals(reserved=reserved, owner=owner)

    @staticmethod
    def _owner_usage_in(
        conn: Connection,
        owner_id: int,
        *,
        default_limit_bytes: int | None,
        sums_when_unlimited: bool = True,
    ) -> OwnerUsage:
        """One user's usage inside the caller's transaction: the known track sizes and the
        number of unknown ones through ``idx_tracks_owner_size``, and the counted ledger rows
        through ``idx_storage_reservations_owner``; the user's own limit from the two
        columns of ``users`` (a missing row reads as the default kind). The user's limit is
        read first: with ``sums_when_unlimited`` False and no limit, the three sums are not
        read and stay None (an admission never uses them for a user without a limit)."""
        row = conn.execute(
            "SELECT storage_limit_kind, storage_limit_bytes FROM users WHERE id = ?",
            (owner_id,),
        ).fetchone()
        if row is None:
            kind, stored_bytes = StorageLimitKind.DEFAULT, None
        else:
            kind, stored_bytes = StorageLimitKind(row[0]), row[1]
        limit = effective_limit_bytes(kind, stored_bytes, default_limit_bytes)
        if limit is None and not sums_when_unlimited:
            return OwnerUsage(
                library_known=None,
                sizes_unknown=None,
                counted=None,
                limit_bytes=None,
                limit_kind=kind,
            )
        known, unknown = conn.execute(
            "SELECT COALESCE(SUM(file_size), 0), COUNT(*) - COUNT(file_size)"
            " FROM tracks WHERE owner_id = ?",
            (owner_id,),
        ).fetchone()
        marks = ",".join("?" * len(COUNTED_FOR_OWNER))
        counted = conn.execute(
            # Reason: Constant SQL and one ? per counted purpose; the purposes are bound.
            "SELECT COALESCE(SUM(bytes), 0) FROM storage_reservations"  # noqa: S608
            f" WHERE owner_id = ? AND purpose IN ({marks})",
            (owner_id, *COUNTED_FOR_OWNER),
        ).fetchone()[0]
        return OwnerUsage(
            library_known=known,
            sizes_unknown=unknown,
            counted=counted,
            limit_bytes=limit,
            limit_kind=kind,
        )

    @staticmethod
    def _announced_bytes_in(conn: Connection, owner_id: int) -> int:
        """The summed ``expected_bytes`` of the owner's ``allocated`` upload items, inside
        the caller's transaction."""
        return conn.execute(
            "SELECT COALESCE(SUM(expected_bytes), 0) FROM upload_items"
            " WHERE owner_id = ? AND state = 'allocated'",
            (owner_id,),
        ).fetchone()[0]

    @staticmethod
    def _insert_reservation_in(
        conn: Connection,
        *,
        owner_id: int,
        purpose: str,
        subject_ref: str | None,
        nbytes: int,
        lease_boot_id: str | None,
    ) -> int:
        """Insert one reservation row inside the caller's transaction; its id."""
        cursor = conn.execute(
            "INSERT INTO storage_reservations"
            " (owner_id, purpose, subject_ref, bytes, lease_boot_id, created_at)"
            " VALUES (?, ?, ?, ?, ?, unixepoch())",
            (owner_id, purpose, subject_ref, nbytes, lease_boot_id),
        )
        return not_none(cursor.lastrowid, "the new reservation's id")

    @staticmethod
    def _settle_reservation_in(conn: Connection, reservation_id: int, *, purpose: str) -> bool:
        """Make a reservation a durable (unleased) row of ``purpose`` inside the caller's
        transaction. False when nothing changed (unknown id, already settled)."""
        cursor = conn.execute(
            "UPDATE storage_reservations SET purpose = ?, lease_boot_id = NULL"
            " WHERE id = ? AND (purpose <> ? OR lease_boot_id IS NOT NULL)",
            (purpose, reservation_id, purpose),
        )
        return cursor.rowcount > 0

    @staticmethod
    def _lower_reservation_in(conn: Connection, reservation_id: int, nbytes: int) -> None:
        """Take ``nbytes`` off a reservation, down to nothing, inside the caller's
        transaction."""
        conn.execute(
            "UPDATE storage_reservations SET bytes = MAX(0, bytes - ?) WHERE id = ?",
            (nbytes, reservation_id),
        )

    @staticmethod
    def _delete_reservations_in(conn: Connection, *, where: str, args: tuple[object, ...]) -> int:
        """Delete the reservation rows matching ``where`` inside the caller's transaction;
        the number deleted."""
        # Reason: where is a SQL condition passed by callers in code, not checked here; args are
        # bound.
        cursor = conn.execute(f"DELETE FROM storage_reservations WHERE {where}", args)  # noqa: S608
        return cursor.rowcount
