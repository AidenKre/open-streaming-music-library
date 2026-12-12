"""The fingerprint comparison reads a stored print's bytes as they are.

A library print is stored as little-endian uint32 bytes, which is what the
comparison needs. It is not unpacked and packed again for every candidate, and
the candidate's diversity (a pass over every item) is only worked out for a pair
that can still reach the lowest band, since the diversity only lowers a score.
"""

import random
import sqlite3
from collections.abc import Sequence

import pytest

from app.services import duplicate_detection
from app.services.audio_identity import FingerprintIdentity
from app.services.duplicate_detection import (
    _fingerprint_matches,
    band_for,
    compare_fingerprints,
    prepare_fingerprint,
)
from app.services.fingerprinter import pack_fingerprint
from tests.database_fixtures import OwnedTestDatabase
from tests.fingerprint_fixtures import ALGO, BASE, EXPLICIT, fp_track, noisy, random_print


def test_a_lookup_works_out_the_diversity_of_no_candidate_that_cannot_reach_possible(
    db: OwnedTestDatabase, conn: sqlite3.Connection, monkeypatch: pytest.MonkeyPatch
) -> None:
    for seed in (101, 102, 103):
        fp_track(db, f"unrelated-{seed}", random_print(seed))
    worked_out = []
    real = duplicate_detection._penalty_diversity

    def counting(items: Sequence[int]) -> float:
        worked_out.append(len(items))
        return real(items)

    monkeypatch.setattr(duplicate_detection, "_penalty_diversity", counting)
    subject = FingerprintIdentity("current", "fpcalc", ALGO, 200.0, tuple(BASE))

    found = _fingerprint_matches(conn, subject, db.owner_id, frozenset(), (), EXPLICIT)

    assert found == []
    assert len(worked_out) == 1  # the subject's own, once


def _pairs() -> list[tuple[tuple[int, ...], tuple[int, ...]]]:
    """200 seeded pairs: unrelated, near copies at every error rate, and prints
    of a few repeated keys (a low diversity, so the penalty applies)."""
    rng = random.Random(7)
    pairs = []
    for i in range(200):
        a = random_print(1000 + i)
        kind = i % 4
        if kind == 0:
            b = random_print(2000 + i)
        elif kind == 1:
            b = noisy(a, i % 9)
        elif kind == 2:
            keys = [rng.getrandbits(14) << 18 for _ in range(rng.choice([3, 20, 60]))]
            a = tuple(rng.choice(keys) | rng.getrandbits(18) for _ in range(300))
            b = noisy(a, i % 7)
        else:
            b = noisy(a, i % 5)[5:]  # shifted: another offset wins
        pairs.append((a, b))
    return pairs


def test_a_stored_print_compares_as_its_unpacked_items_do() -> None:
    for a, b in _pairs():
        by_items = compare_fingerprints(prepare_fingerprint(a), b, EXPLICIT)
        by_bytes = compare_fingerprints(prepare_fingerprint(a), pack_fingerprint(b), EXPLICIT)
        assert by_bytes == by_items


def test_a_pair_below_the_lowest_band_may_be_skipped_but_every_other_pair_is_unchanged() -> None:
    skipped = kept = 0
    for a, b in _pairs():
        old = compare_fingerprints(prepare_fingerprint(a), b, EXPLICIT)
        new = compare_fingerprints(
            prepare_fingerprint(a), pack_fingerprint(b), EXPLICIT, below=EXPLICIT.possible
        )
        if old is not None and band_for(old.score, EXPLICIT) is not None:
            assert new == old
            kept += 1
        else:
            assert new is None or band_for(new.score, EXPLICIT) is None
            skipped += 1
    assert kept > 20 and skipped > 20  # the pairs reach both sides of the band


def test_a_stored_print_of_a_wrong_length_is_refused() -> None:
    with pytest.raises(ValueError):
        compare_fingerprints(prepare_fingerprint(BASE), pack_fingerprint(BASE)[:-1], EXPLICIT)


def test_one_unreadable_stored_print_is_skipped_and_logged_and_the_good_match_is_found(
    db: OwnedTestDatabase, conn: sqlite3.Connection, caplog: pytest.LogCaptureFixture
) -> None:
    import logging

    from tests.fingerprint_fixtures import sql

    damaged = fp_track(db, "damaged", BASE)
    good = fp_track(db, "good", BASE)
    sql(
        db,
        "UPDATE track_audio_fingerprint SET data = ? WHERE uuid_id = ?",
        (b"\x00\x01\x02", damaged),
    )
    subject = FingerprintIdentity("current", "fpcalc", ALGO, 200.0, tuple(BASE))

    with caplog.at_level(logging.WARNING):
        found = _fingerprint_matches(conn, subject, db.owner_id, frozenset(), (), EXPLICIT)

    assert [m.subject.uuid_id for m in found] == [good]
    warnings = [r.getMessage() for r in caplog.records if r.levelno == logging.WARNING]
    assert warnings == ["stored print unreadable, skipped"]
