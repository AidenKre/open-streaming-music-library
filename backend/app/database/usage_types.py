"""What the storage ledger and the usage reads hand around.

A leaf module: the core and the parts import it, and it imports no database module.
"""

from dataclasses import dataclass

from app.core.storage_limit import StorageLimitKind


@dataclass(frozen=True)
class OwnerUsage:
    """What one user's storage limit is read against. ``library_known`` is the sum of the
    known track sizes and ``sizes_unknown`` the number of tracks whose size is not known
    (never counted as zero); ``counted`` is the user's ledger rows that count toward the
    limit; ``limit_bytes`` is None when the user has no limit; ``limit_kind`` is the
    stored kind of the user's limit. The three figures are None when they were not read
    (an admission for a user without a limit): not read is not zero."""

    library_known: int | None
    sizes_unknown: int | None
    counted: int | None
    limit_bytes: int | None
    limit_kind: StorageLimitKind


@dataclass(frozen=True)
class StorageTotals:
    """Bytes held by the storage ledger: ``reserved`` (every row whose bytes are not already
    on disk) and ``owner`` (None when nothing about the owner was read)."""

    reserved: int
    owner: OwnerUsage | None


@dataclass(frozen=True)
class AllocationTotals:
    """What an allocation is admitted against: the owner's usage and ``announced``, the
    summed expected bytes of the owner's items that are allocated and not yet received (None
    when not read: the owner has no limit)."""

    usage: OwnerUsage
    announced: int | None
