"""Stored pairs of possible duplicates, planted and read back with plain SQL, so an
expected value never comes from the code under test.
"""

from collections.abc import Iterable
from itertools import combinations
from typing import Any

from tests.sqlite_helpers import DatabaseTarget, sql_dicts, sql_exec

# The keyset position of a pair: band rank, score, then the two uuids.
Key = tuple[int, float, str, str]


def pair(a: str, b: str) -> tuple[str, str]:
    """The two uuids in the order a stored pair holds them."""
    return (a, b) if a < b else (b, a)


def all_pairs(uuids: list[str]) -> list[tuple[str, str]]:
    """Every pair of these tracks, each in stored order."""
    return [pair(a, b) for a, b in combinations(uuids, 2)]


def expected_order(keys: Iterable[Key]) -> list[Key]:
    """The listing order: band ascending, score descending, uuids ascending."""
    return sorted(keys, key=lambda k: (k[0], -k[1], k[2], k[3]))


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
    """Store the pair of tracks ``a`` and ``b``, given in either order, for the
    owner of the first in stored order."""
    uuid_a, uuid_b = pair(a, b)
    added = sql_dicts(
        db,
        "INSERT INTO track_duplicate_candidates (owner_id, uuid_a, uuid_b, kind, band_rank, "
        "sort_score, matcher_version, detected_at, status, status_changed_at) "
        "SELECT owner_id, ?, ?, ?, ?, ?, 'old', ?, ?, ? FROM tracks WHERE uuid_id = ? "
        "RETURNING uuid_a",
        (uuid_a, uuid_b, kind, band_rank, score, detected_at, status, status_changed_at, uuid_a),
    )
    assert len(added) == 1, f"no track {uuid_a}"
    return (band_rank, score, uuid_a, uuid_b)


def plant_tiers(db: DatabaseTarget, uuids: list[str]) -> list[Key]:
    """Every pair of 12 tracks (66): 30 exact ones at score 1.0, 20 in band 1
    tied at 0.95 and 0.9, and 16 in band 2 tied at 0.7."""
    pairs = all_pairs(uuids)
    keys = [plant_pair(db, a, b) for a, b in pairs[:30]]
    keys += [
        plant_pair(db, a, b, kind="fingerprint", band_rank=1, score=0.95 if i % 2 else 0.9)
        for i, (a, b) in enumerate(pairs[30:50])
    ]
    keys += [
        plant_pair(db, a, b, kind="fingerprint", band_rank=2, score=0.7) for a, b in pairs[50:]
    ]
    return keys


def stored_pairs(db: DatabaseTarget) -> dict[tuple[str, str], dict[str, Any]]:
    """Every stored pair's whole row, by its two uuids."""
    rows = sql_dicts(db, "SELECT * FROM track_duplicate_candidates")
    return {(r["uuid_a"], r["uuid_b"]): r for r in rows}


def stored_pair(db: DatabaseTarget, a: str, b: str) -> dict[str, Any] | None:
    return stored_pairs(db).get(pair(a, b))


def mark_pairs(db: DatabaseTarget, status: str, *, status_changed_at: int | None = None) -> None:
    """Give every stored pair this status and time of its last change."""
    sql_exec(
        db,
        "UPDATE track_duplicate_candidates SET status = ?, status_changed_at = ?",
        (status, status_changed_at),
    )


def forget_pairs(db: DatabaseTarget) -> None:
    sql_exec(db, "DELETE FROM track_duplicate_candidates")
