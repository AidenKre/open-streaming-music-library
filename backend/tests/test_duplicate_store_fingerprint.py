"""The candidate store's fingerprint half.

- An upsert updates an existing row's kind, band and score, so a pair whose
  exact match is gone but whose prints still match becomes a fingerprint pair.
- An ``open`` fingerprint row is deleted only when the subject's print is
  ``current``, the partner is a live same-owner track whose print is
  ``current`` of the same algorithm, and the partner was compared and did not
  match. Pending, failed, low-information, other-algorithm, identity-less or
  non-live partners keep the pair (unknown is not "no match").
- Exact→MP3 conversion of one member: with a fingerprinter the pair
  becomes a strong fingerprint pair; without one it is removed.
"""

import sqlite3
from collections.abc import Iterable, Sequence
from pathlib import Path
from typing import Literal, TypedDict, Unpack

import pytest

from app.database.database import Database
from app.services.duplicate_detection import DuplicateMatch, TrackRef
from tests.database_fixtures import OwnedTestDatabase
from tests.fingerprint_fixtures import ALGO, fp_track
from tests.identity_matching_test_helpers import drain as _drain
from tests.identity_matching_test_helpers import mark_stale
from tests.identity_worker_fakes import FakeFingerprinter, make_worker
from tests.identity_worker_fixtures import add_track, identity, set_identity, sql
from tests.pending_deletion import mark_pending_deletion
from tests.rows import must

NOW = 1_800_000_000
V1 = "matcher-v1"


class _Partner(TypedDict, total=False):
    state: str
    items: Sequence[int] | None
    algorithm: str


def pair(a: str, b: str) -> tuple[str, ...]:
    return tuple(sorted((a, b)))


def candidates(db: OwnedTestDatabase) -> dict[tuple[str, ...], dict]:
    return {
        (r["uuid_a"], r["uuid_b"]): r for r in sql(db, "SELECT * FROM track_duplicate_candidates")
    }


def seed(
    db: OwnedTestDatabase,
    a: str,
    b: str,
    *,
    kind: str = "fingerprint",
    status: str = "open",
    band_rank: int = 1,
    score: float = 0.95,
) -> None:
    ua, ub = pair(a, b)
    sql(
        db,
        "INSERT INTO track_duplicate_candidates (owner_id, uuid_a, uuid_b, kind, band_rank, "
        "sort_score, matcher_version, detected_at, status) VALUES (?, ?, ?, ?, ?, ?, 'old', 1, ?)",
        (db.owner_id, ua, ub, kind, band_rank, score, status),
    )


def store(
    db: OwnedTestDatabase,
    uuid_id: str,
    matches: Iterable[DuplicateMatch] = (),
    **override: str | int,
) -> bool:
    row = must(identity(db, uuid_id))
    kwargs = {
        "generation": row["generation"],
        "exact_state": row["exact_state"],
        "fp_state": row["fp_state"],
        "matches": tuple(matches),
        "matcher_version": V1,
        "now": NOW,
        "owner_id": db.owner_id,
    }
    kwargs.update(override)
    return db.store_duplicate_candidates(uuid_id, **kwargs)


def fp(
    uuid_id: str, band: Literal["exact", "strong", "possible"] = "strong", score: float = 0.97
) -> DuplicateMatch:
    return DuplicateMatch(TrackRef(uuid_id), "fingerprint", band, score)


def subject_and_partner(db: OwnedTestDatabase, **partner: Unpack[_Partner]) -> tuple[str, str]:
    x = fp_track(db, "x")
    y = fp_track(db, "y", **partner)
    sql(db, "UPDATE track_audio_identity SET match_state = 'pending'")
    return x, y


# --- the fingerprint delete rule ---------------------------------------------------------------


def test_an_open_fingerprint_pair_is_removed_when_both_prints_are_current_and_no_longer_match(
    db: OwnedTestDatabase,
) -> None:
    x, y = subject_and_partner(db)
    seed(db, x, y)

    assert store(db, x) is True

    assert candidates(db) == {}


def test_a_fingerprint_pair_that_still_matches_is_updated_not_removed(
    db: OwnedTestDatabase,
) -> None:
    x, y = subject_and_partner(db)
    seed(db, x, y, band_rank=1, score=0.95)

    store(db, x, [fp(y, "possible", 0.86)])

    row = candidates(db)[pair(x, y)]
    assert (row["kind"], row["band_rank"], row["sort_score"], row["status"]) == (
        "fingerprint",
        2,
        0.86,
        "open",
    )


@pytest.mark.parametrize(
    "partner",
    [
        {"state": "pending"},
        {"state": "failed"},
        {"state": "low_information"},
        {"state": "unavailable", "items": None},
        {"algorithm": "chromaprint-1"},
    ],
)
def test_a_fingerprint_pair_survives_a_partner_whose_print_was_not_compared(
    db: OwnedTestDatabase, partner: _Partner
) -> None:
    x, y = subject_and_partner(db, **partner)
    seed(db, x, y)

    store(db, x)

    assert pair(x, y) in candidates(db)


def test_a_fingerprint_pair_survives_a_partner_with_no_identity_row(db: OwnedTestDatabase) -> None:
    x = fp_track(db, "x")
    sql(db, "UPDATE track_audio_identity SET match_state = 'pending'")
    y = add_track(db, "/m/y.flac", identity={"_none": True})
    seed(db, x, y)

    store(db, x)

    assert pair(x, y) in candidates(db)


def test_a_fingerprint_pair_survives_a_partner_that_is_not_live(db: OwnedTestDatabase) -> None:
    x, y = subject_and_partner(db)
    seed(db, x, y)
    mark_pending_deletion(db.context.database_path, y)

    store(db, x)

    assert pair(x, y) in candidates(db)


@pytest.mark.parametrize("state", ["low_information", "too_short", "unavailable", "failed"])
def test_nothing_is_removed_while_the_subjects_own_print_is_not_current(
    db: OwnedTestDatabase, state: str
) -> None:
    x, y = subject_and_partner(db)
    set_identity(db, x, fp_state=state)
    seed(db, x, y)

    store(db, x)

    assert pair(x, y) in candidates(db)


def test_a_dismissed_fingerprint_pair_is_never_removed(db: OwnedTestDatabase) -> None:
    x, y = subject_and_partner(db)
    seed(db, x, y, status="dismissed")

    store(db, x)

    assert candidates(db)[pair(x, y)]["status"] == "dismissed"


def test_an_exact_pair_is_not_judged_by_the_fingerprint_layer(db: OwnedTestDatabase) -> None:
    # Same digest: the exact layer still matches, so the exact rule keeps it.
    x = fp_track(db, "x", digest="ab" * 32)
    y = fp_track(db, "y", digest="ab" * 32)
    sql(db, "UPDATE track_audio_identity SET match_state = 'pending'")
    seed(db, x, y, kind="exact", band_rank=0, score=1.0)

    store(db, x, [DuplicateMatch(TrackRef(y), "exact", "exact", None)])

    assert candidates(db)[pair(x, y)]["kind"] == "exact"


def test_an_exact_pair_whose_audio_changed_but_prints_match_becomes_a_fingerprint_pair(
    db: OwnedTestDatabase,
) -> None:
    x, y = subject_and_partner(db)  # different digests, same print
    seed(db, x, y, kind="exact", band_rank=0, score=1.0)

    store(db, x, [fp(y, "strong", 0.97)])

    row = candidates(db)[pair(x, y)]
    assert (row["kind"], row["band_rank"], row["sort_score"]) == ("fingerprint", 1, 0.97)


def test_a_store_whose_print_state_changed_since_the_read_is_discarded(
    db: OwnedTestDatabase,
) -> None:
    x, y = subject_and_partner(db)
    seed(db, x, y)

    assert store(db, x, fp_state="pending") is False

    assert must(identity(db, x))["match_state"] == "pending"
    assert pair(x, y) in candidates(db)


def test_the_fingerprint_partner_read_looks_up_this_tracks_pairs_only(
    db: OwnedTestDatabase,
) -> None:
    conn = sqlite3.connect(db.context.database_path)
    try:
        plan = [
            row[3]
            for row in conn.execute(
                "EXPLAIN QUERY PLAN " + Database._FINGERPRINT_PARTNERS_SQL, ("u", db.owner_id, ALGO)
            )
        ]
    finally:
        conn.close()

    assert not any("idx_tdc_list" in step for step in plan), plan
    assert not any(step.startswith("SCAN") for step in plan), plan


# --- an exact pair after one member is converted to MP3 -----------------------------------


def _exact_pair_then_convert(
    db: OwnedTestDatabase, music: Path, fingerprinter: FakeFingerprinter | None
) -> tuple[str, str]:
    paths = {name: music / f"{name}.flac" for name in ("x", "y")}
    for p in paths.values():
        p.write_bytes(b"same-audio")
    fp_state = "pending" if fingerprinter else "unavailable"
    x, y = (add_track(db, p, identity={"fp_state": fp_state}) for p in paths.values())
    worker = make_worker(db, matcher_version=V1, fingerprinter=fingerprinter)
    _drain(worker)
    assert candidates(db)[pair(x, y)]["kind"] == "exact"
    # y re-encoded to MP3: new bytes in place, then the conversion writer's mark.
    paths["y"].write_bytes(b"mp3-of-the-same-audio")
    mark_stale(db, y, audio_unchanged=False)
    _drain(worker)
    return x, y


def test_converting_one_member_to_mp3_turns_the_exact_pair_into_a_fingerprint_pair(
    db: OwnedTestDatabase, music: Path
) -> None:
    x, y = _exact_pair_then_convert(db, music, FakeFingerprinter())

    row = candidates(db)[pair(x, y)]
    assert (row["kind"], row["band_rank"], row["sort_score"], row["status"]) == (
        "fingerprint",
        1,
        1.0,
        "open",
    )


def test_converting_one_member_to_mp3_without_a_fingerprinter_removes_the_pair(
    db: OwnedTestDatabase, music: Path
) -> None:
    _exact_pair_then_convert(db, music, None)

    assert candidates(db) == {}
