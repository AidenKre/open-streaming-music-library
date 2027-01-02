"""Storage reservation ledger.

A reservation is admitted only while the library filesystem's free space,
minus every live reservation, minus the configured floor, still covers it.
Free space is read inside the database's write transaction. Unknown free
space is refused. Errors carry a stable code and numbers, never a path.

A purpose may be *on disk*: its bytes already exist on the filesystem, so they
are not subtracted from free space a second time. A reservation is made durable
(unleased, of an on-disk purpose) inside the transaction that records its file, by
``DatabaseCore._settle_reservation_in`` (see ``app/database/uploads.py``); the ledger
itself never settles.

A purpose may *count for the owner*: its bytes count toward the owner's own
storage limit, and an admission that counts bytes is checked against it.
"""

import logging
import shutil
from collections.abc import Callable
from pathlib import Path

from app.core.byte_sizes import format_bytes
from app.core.disk_room import Room, room_for
from app.core.invariant import not_none
from app.core.operator_log import operator_logger
from app.core.owner import _require_owner
from app.core.storage_purposes import (
    ALL_PURPOSES,
    CONVERSION,
    COUNTED_FOR_OWNER,
    IMPORT_UNPACK,
    TAG_WRITE,
    UPLOAD_EXPAND,
    UPLOAD_RECEIVE,
    UPLOAD_SOURCE,
    UPLOAD_WORK_RESERVE,
)
from app.database.core import StorageTotals
from app.database.database import Database

# Re-exported: other modules import these from here.
__all__ = [
    "CONVERSION",
    "IMPORT_UNPACK",
    "TAG_WRITE",
    "UPLOAD_EXPAND",
    "UPLOAD_RECEIVE",
    "UPLOAD_SOURCE",
    "UPLOAD_WORK_RESERVE",
]

logger = logging.getLogger(__name__)


class InsufficientStorage(Exception):
    def __init__(self, code: str, message: str, *, needed: int, available: int | None) -> None:
        super().__init__(message)
        self.code = code
        self.message = message
        self.needed = needed
        self.available = available


class StorageLimitExceeded(InsufficientStorage):
    """The bytes would take the owner's library past the owner's own storage limit."""

    left: int  # of the limit; 0 when the library is already past it

    def __init__(self, *, needed: int, used: int, limit: int, sizes_unknown: int) -> None:
        self.left = max(0, limit - used)
        super().__init__(
            "storage_limit_exceeded",
            "This upload would take your library past its storage limit.",
            needed=needed,
            available=self.left,
        )
        self.used = used
        self.limit = limit
        self.sizes_unknown = sizes_unknown


def _non_negative_int(name: str, value: object) -> None:
    if isinstance(value, bool) or not isinstance(value, int):
        raise TypeError(f"{name} must be an int")
    if value < 0:
        raise ValueError(f"{name} must be >= 0")


class StorageLedger:
    def __init__(
        self,
        database: Database,
        *,
        path: Path,
        floor_bytes: int,
        boot_id: str,
        default_limit_bytes: int | None,
        disk_usage: Callable[[Path], object] = shutil.disk_usage,
    ) -> None:
        if not isinstance(boot_id, str) or not boot_id:
            # A NULL lease would look durable and never be reconciled.
            raise ValueError("boot_id must be a non-empty str")
        self._database = database
        self._path = path
        self._floor = floor_bytes
        self._boot_id = boot_id
        self._default_limit = default_limit_bytes
        self._disk_usage = disk_usage

    @property
    def floor_bytes(self) -> int:
        return self._floor

    def _validate(self, owner_id: int, purpose: str, nbytes: int) -> None:
        _require_owner(owner_id)
        if purpose not in ALL_PURPOSES:
            raise ValueError("storage purpose is not registered")
        _non_negative_int("nbytes", nbytes)

    def _counted(
        self, purpose: str, nbytes: int, counts: int | None, credit: int
    ) -> tuple[int, int]:
        """The bytes this admission counts toward the owner's limit (``counts``: by default
        ``nbytes`` for a counted purpose, 0 otherwise) and the owner's bytes it replaces."""
        if counts is not None:
            _non_negative_int("counts", counts)
        _non_negative_int("credit", credit)
        if purpose not in COUNTED_FOR_OWNER:
            if counts:
                raise ValueError("a purpose that does not count for the owner counts no bytes")
            return 0, credit
        return (nbytes if counts is None else counts), credit

    def _admitter(
        self, nbytes: int, counts: int = 0, credit: int = 0
    ) -> Callable[[StorageTotals], None]:
        def admit(totals: StorageTotals) -> None:
            if counts > 0:
                # Counted bytes read the totals with the owner's usage.
                owner = not_none(totals.owner, "the owner's usage")
                limit = owner.limit_bytes
                # Without a limit the sums were not read (None), and nothing is checked.
                used = (
                    not_none(owner.library_known, "library_known")
                    + not_none(owner.counted, "counted")
                    - credit
                    if limit is not None
                    else None
                )
                # While sizes are unknown, only the known bytes are checked against the limit.
                if limit is not None and used is not None and used + counts > limit:
                    raise StorageLimitExceeded(
                        needed=counts,
                        limit=limit,
                        used=used,
                        sizes_unknown=not_none(owner.sizes_unknown, "sizes_unknown"),
                    )
            # What the live reservations hold is asked for with the bytes: one subtraction.
            answer = room_for(
                self._path, nbytes + totals.reserved, self._floor, reader=self._disk_usage
            )
            if answer.answer is Room.UNKNOWN:
                logger.warning(
                    "storage free space unreadable (%s)",
                    type(answer.error).__name__ if answer.error is not None else "not a folder",
                )  # nothing raised: the path is a file
                raise InsufficientStorage(
                    "free_space_unknown",
                    "Free disk space could not be determined.",
                    needed=nbytes,
                    available=None,
                ) from None
            # Below the floor nothing is admitted, not even an empty reservation.
            if answer.answer is Room.NOT_ENOUGH:
                raise InsufficientStorage(
                    "insufficient_storage",
                    f"Not enough free disk space on the server: {format_bytes(nbytes)} needed.",
                    needed=nbytes,
                    available=max(
                        0, not_none(answer.free, "the free space") - totals.reserved - self._floor
                    ),
                )

        return admit

    def reserve(
        self,
        *,
        owner_id: int,
        purpose: str,
        nbytes: int,
        subject_ref: str | None = None,
        counts: int | None = None,
        credit: int = 0,
    ) -> int:
        self._validate(owner_id, purpose, nbytes)
        counts, credit = self._counted(purpose, nbytes, counts, credit)
        return self._database.reserve_storage(
            owner_id=owner_id,
            purpose=purpose,
            nbytes=nbytes,
            subject_ref=subject_ref,
            lease_boot_id=self._boot_id,
            admit=self._admitter(nbytes, counts, credit),
            with_owner=counts > 0,
            default_limit_bytes=self._default_limit,
        )

    def check(
        self,
        *,
        owner_id: int,
        purpose: str,
        nbytes: int,
        counts: int | None = None,
        credit: int = 0,
    ) -> None:
        self._validate(owner_id, purpose, nbytes)
        counts, credit = self._counted(purpose, nbytes, counts, credit)
        totals = self._database.storage_totals(
            owner_id=owner_id,
            with_owner=counts > 0,
            default_limit_bytes=self._default_limit,
        )
        self._admitter(nbytes, counts, credit)(totals)

    def lower(self, reservation_id: int, nbytes: int) -> None:
        """Give back ``nbytes`` of a reservation, or all it still holds when that is less."""
        _non_negative_int("nbytes", nbytes)
        self._database.lower_storage(reservation_id, nbytes)

    def release(self, reservation_id: int) -> bool:
        return self._database.release_storage(reservation_id)

    def release_or_leave(self, reservation_id: int) -> bool:
        """``release`` for work whose outcome is already decided: a failure is logged,
        never raised, and answers False. The next start releases what stayed held."""
        try:
            self.release(reservation_id)
        # Reason: A failed release never replaces the outcome of the work it was held for.
        except Exception as e:  # noqa: BLE001
            operator_logger.warning("storage reservation not released (%s)", type(e).__name__)
            return False
        return True

    def reconcile(self) -> int:
        """Startup: release every reservation leased by a previous server run."""
        released = self._database.release_storage_leases_except(self._boot_id)
        if released:
            operator_logger.info(
                "released %d storage reservations of a previous server run", released
            )
        return released
