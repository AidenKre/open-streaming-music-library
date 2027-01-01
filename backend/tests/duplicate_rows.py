"""Stored pairs of possible duplicates, planted and read back with plain SQL, so an
expected value never comes from the code under test.
"""

from collections.abc import Iterable
from typing import Any

from tests.sqlite_helpers import DatabaseTarget

# The keyset position of a pair: band rank, score, then the two uuids.
Key = tuple[int, float, str, str]


def pair(a: str, b: str) -> tuple[str, str]:
    """The two uuids in the order a stored pair holds them."""
    raise NotImplementedError


def all_pairs(uuids: list[str]) -> list[tuple[str, str]]:
    raise NotImplementedError


def expected_order(keys: Iterable[Key]) -> list[Key]:
    """The listing order: band ascending, score descending, uuids ascending."""
    raise NotImplementedError


def plant_pair(
    db: DatabaseTarget,
    a: str,
    b: str,
    *,
    kind: str = "exact",
    band_rank: int = 0,
    score: float = 1.0,
    status: str = "open",
    status_changed_at: int | None = None,
    detected_at: int = 1,
) -> Key:
    """Store the pair of tracks ``a`` and ``b``, given in either order, for their owner."""
    raise NotImplementedError


def plant_tiers(db: DatabaseTarget, uuids: list[str]) -> list[Key]:
    """Every pair of 12 tracks (66): 30 exact ones at score 1.0, 20 in band 1
    tied at 0.95 and 0.9, and 16 in band 2 tied at 0.7."""
    raise NotImplementedError


def stored_pairs(db: DatabaseTarget) -> dict[tuple[str, str], dict[str, Any]]:
    """Every stored pair's whole row, by its two uuids."""
    raise NotImplementedError


def stored_pair(db: DatabaseTarget, a: str, b: str) -> dict[str, Any] | None:
    raise NotImplementedError


def mark_pairs(db: DatabaseTarget, status: str, *, status_changed_at: int | None = None) -> None:
    """Give every stored pair this status and time of its last change."""
    raise NotImplementedError


def forget_pairs(db: DatabaseTarget) -> None:
    raise NotImplementedError
