"""The finder is split into its parts: the library's exact matches, the staged
items' exact matches, and the coverage counts.

Rows are written with plain SQL; the expected matches come from how the rows
were built. The staged lookup runs through ``idx_upload_identity_exact``.
"""

import sqlite3
from collections.abc import Iterator
from dataclasses import replace
from pathlib import Path

import pytest

from app.core.upload_states import STAGED_MATCH_STATES
from app.services import duplicate_detection
from app.services.audio_identity import (
    KIND_PCM,
    AudioIdentity,
    ExactAudioHash,
    ExactUnavailable,
    FingerprintIdentity,
)
from app.services.duplicate_detection import (
    DuplicateMatch,
    DuplicateReport,
    StagedIdentity,
    StagedRef,
    TrackRef,
    coverage,
    exact_library_matches,
    exact_staged_matches,
    find_duplicates,
    find_matches,
)
from tests.database_fixtures import OwnedTestDatabase
from tests.fingerprint_fixtures import ALGO, BASE, EXPLICIT, fp_track, noisy
from tests.identity_worker_fixtures import DIGEST_A, DIGEST_B, add_track, sql
from tests.owned_database import add_test_user
from tests.upload_validation_fixtures import stage_item

T = 1_800_000_000


def pcm(digest: str = DIGEST_A, rate: int = 44100, channels: int = 2) -> ExactAudioHash:
    return ExactAudioHash(KIND_PCM, digest, rate, channels, 16)


def ident(exact: ExactAudioHash | ExactUnavailable) -> AudioIdentity:
    return AudioIdentity(exact=exact, tool_versions="ffmpeg 9", computed_at=T)


def track(
    db: OwnedTestDatabase,
    name: str,
    owner_id: int | None = None,
    digest: str = DIGEST_A,
    rate: int = 44100,
    channels: int = 2,
) -> str:
    return add_track(
        db,
        f"/music/{name}.flac",
        owner_id=owner_id,
        identity={
            "exact_state": "current",
            "exact_kind": KIND_PCM,
            "exact_digest": digest,
            "sample_rate_hz": rate,
            "channels": channels,
            "bits_per_sample": 16,
        },
    )


def staged(
    db: OwnedTestDatabase,
    tmp_path: Path,
    *,
    owner_id: int | None = None,
    state: str = "review_ready",
    digest: str = DIGEST_A,
    rate: int = 44100,
    channels: int = 2,
) -> str:
    item = stage_item(db, tmp_path, owner_id=owner_id, state=state)
    sql(
        db,
        "INSERT INTO upload_item_audio_identity (owner_id, item_uuid, exact_state, exact_kind, "
        "exact_digest, sample_rate_hz, channels, bits_per_sample, computed_at, fp_state) "
        "VALUES (?, ?, 'current', ?, ?, ?, ?, 16, ?, 'unavailable')",
        (item["owner_id"], item["item_uuid"], KIND_PCM, digest, rate, channels, T),
    )
    return item["item_uuid"]


# --- the library's exact matches -----------------------------------------------------------


def test_the_library_exact_matches_are_the_ones_the_report_lists(
    db: OwnedTestDatabase, conn: sqlite3.Connection
) -> None:
    a, b = track(db, "a"), track(db, "b")
    track(db, "other-audio", digest=DIGEST_B)
    track(db, "other-rate", rate=48000)

    found = exact_library_matches(conn, pcm(), db.owner_id, frozenset())

    report = find_duplicates(conn, ident(pcm()), owner_id=db.owner_id)
    assert found == tuple(
        m.subject.uuid_id for m in report.matches if isinstance(m.subject, TrackRef)
    )
    assert set(found) == {a, b}


def test_the_library_exact_matches_skip_the_excluded_tracks(
    db: OwnedTestDatabase, conn: sqlite3.Connection
) -> None:
    a, b = track(db, "a"), track(db, "b")

    assert exact_library_matches(conn, pcm(), db.owner_id, frozenset({a})) == (b,)


def test_the_library_exact_matches_are_the_owners_only(
    db: OwnedTestDatabase, conn: sqlite3.Connection
) -> None:
    bob = add_test_user(db, "bob")
    mine = track(db, "mine")
    track(db, "his", owner_id=bob)

    assert exact_library_matches(conn, pcm(), db.owner_id, frozenset()) == (mine,)


# --- the staged items' exact matches -------------------------------------------------------


def test_the_staged_exact_matches_list_only_waiting_states(
    db: OwnedTestDatabase, conn: sqlite3.Connection, tmp_path: Path
) -> None:
    waiting = {state: staged(db, tmp_path, state=state) for state in STAGED_MATCH_STATES}
    staged(db, tmp_path, state="cancelled")
    staged(db, tmp_path, state="expired")
    staged(db, tmp_path, digest=DIGEST_B)
    staged(db, tmp_path, rate=48000)

    found = exact_staged_matches(conn, pcm(), db.owner_id, None)

    assert set(found) == set(waiting.values())
    assert list(found) == sorted(found)


def test_the_staged_exact_matches_skip_the_item_itself(
    db: OwnedTestDatabase, conn: sqlite3.Connection, tmp_path: Path
) -> None:
    me, other = staged(db, tmp_path), staged(db, tmp_path)

    assert exact_staged_matches(conn, pcm(), db.owner_id, me) == (other,)


def test_the_staged_exact_matches_never_list_another_users_item(
    db: OwnedTestDatabase, conn: sqlite3.Connection, tmp_path: Path
) -> None:
    bob = add_test_user(db, "bob")
    mine = staged(db, tmp_path)
    staged(db, tmp_path, owner_id=bob)

    assert exact_staged_matches(conn, pcm(), db.owner_id, None) == (mine,)


def test_the_staged_exact_lookup_reads_through_the_exact_index(conn: sqlite3.Connection) -> None:
    plan = [
        r[3]
        for r in conn.execute(
            "EXPLAIN QUERY PLAN " + duplicate_detection._STAGED_EXACT_SQL,
            (1, KIND_PCM, DIGEST_A, None, *STAGED_MATCH_STATES),
        )
    ]

    uses_index = [line for line in plan if "idx_upload_identity_exact" in line]
    assert uses_index and all(line.startswith("SEARCH") for line in uses_index), plan
    assert not [
        line for line in plan if line.startswith("SCAN") and "upload_item_audio_identity" in line
    ], plan


# --- the coverage and the finders built on the parts ------------------------------------------


def test_the_coverage_is_the_reports_coverage(
    db: OwnedTestDatabase, conn: sqlite3.Connection
) -> None:
    track(db, "a")
    add_track(db, "/music/pending.flac")

    report = find_duplicates(conn, ident(pcm()), owner_id=db.owner_id)

    assert coverage(conn, ident(pcm()), db.owner_id, frozenset()) == (
        report.exact,
        report.fingerprint,
    )
    assert report.exact.library_pending == 1


def test_find_matches_returns_the_reports_matches(
    db: OwnedTestDatabase, conn: sqlite3.Connection
) -> None:
    def printed(digest: str, bits: int) -> AudioIdentity:
        items = noisy(BASE, bits)
        print_ = FingerprintIdentity("current", "fpcalc", ALGO, 200.0, items)
        return replace(ident(pcm(digest)), fingerprint=print_)

    track(db, "a")
    track(db, "b")
    # The library's print is compared before the staged one: the possible match is found first.
    possible = fp_track(db, "possible", noisy(BASE, 4))
    strong = StagedIdentity(StagedRef("strong"), printed(DIGEST_B, 2))

    matches = find_matches(
        conn, printed(DIGEST_A, 0), owner_id=db.owner_id, extra_subjects=[strong], params=EXPLICIT
    )

    report = find_duplicates(
        conn, printed(DIGEST_A, 0), owner_id=db.owner_id, extra_subjects=[strong], params=EXPLICIT
    )
    assert matches == report.matches
    assert [(m.band, m.subject) for m in matches[2:]] == [
        ("strong", strong.ref),
        ("possible", TrackRef(possible)),
    ]


# --- the helper's lookup of the waiting prints ---------------------------------------------------


@pytest.fixture
def helper_side(db: OwnedTestDatabase) -> Iterator[str]:
    from app.services.duplicate_detection import _close_helper_connection

    yield str(db.context.database_path)
    _close_helper_connection()


@pytest.mark.parametrize(
    "damage",
    [
        "UPDATE upload_item_audio_identity SET fp_backend = '' WHERE item_uuid = ?",
        "UPDATE upload_item_audio_identity SET fp_data = x'0102030405' WHERE item_uuid = ?",
    ],
    ids=["print without its backend", "print blob of the wrong length"],
)
def test_one_unreadable_waiting_row_among_three_is_logged_and_skipped(
    db: OwnedTestDatabase,
    tmp_path: Path,
    helper_side: str,
    damage: str,
    caplog: pytest.LogCaptureFixture,
) -> None:
    import logging

    from app.services.duplicate_detection import fingerprint_matches
    from tests.test_duplicate_finder_fingerprint import subject, waiting_print

    readable = [waiting_print(db, tmp_path, BASE) for _ in range(2)]
    unreadable = waiting_print(db, tmp_path, BASE)
    sql(db, damage, (unreadable,))

    with caplog.at_level(logging.WARNING):
        found = fingerprint_matches(
            helper_side, db.owner_id, subject().fingerprint, EXPLICIT, frozenset(), None
        )

    assert sorted(m.subject.item_uuid for m in found) == sorted(readable)
    warnings = [r.getMessage() for r in caplog.records if r.levelno == logging.WARNING]
    assert warnings == ["staged identity unreadable, skipped: ValueError"]


def test_a_request_without_waiting_prints_reads_no_upload_identity_row(
    db: OwnedTestDatabase, tmp_path: Path, helper_side: str
) -> None:
    from app.services.duplicate_detection import _helper_connection_to, fingerprint_matches
    from tests.test_duplicate_finder_fingerprint import subject, waiting_print

    library = fp_track(db, "lib", BASE)
    waiting = waiting_print(db, tmp_path, BASE)
    with_waiting = fingerprint_matches(
        helper_side, db.owner_id, subject().fingerprint, EXPLICIT, frozenset(), None
    )
    statements = []
    _helper_connection_to(helper_side).set_trace_callback(statements.append)

    found = fingerprint_matches(
        helper_side,
        db.owner_id,
        subject().fingerprint,
        EXPLICIT,
        frozenset(),
        None,
        include_waiting=False,
    )

    assert statements and not [s for s in statements if "upload_item_audio_identity" in s]
    assert {m.subject for m in with_waiting} == {TrackRef(library), StagedRef(waiting)}
    assert found == [m for m in with_waiting if isinstance(m.subject, TrackRef)]


def _report(*matches: DuplicateMatch) -> DuplicateReport:
    from app.services.duplicate_detection import DuplicateReport, LayerCoverage

    return DuplicateReport(
        exact=LayerCoverage("current", 0, 0, 0),
        fingerprint=LayerCoverage("current", 1, 0, 0),
        matches=tuple(matches),
    )


def test_the_merge_keeps_the_new_exact_matches_and_the_strongest_print_match_per_subject() -> None:
    from app.services.duplicate_detection import DuplicateMatch, merge_duplicate_report

    exact_now = DuplicateMatch(TrackRef("t-exact"), "exact", "exact", None)
    exact_gone = DuplicateMatch(TrackRef("t-gone"), "exact", "exact", None)
    print_of_exact = DuplicateMatch(TrackRef("t-exact"), "fingerprint", "strong", 0.9)
    weak = DuplicateMatch(StagedRef("s-1"), "fingerprint", "possible", 0.5)
    strong = DuplicateMatch(StagedRef("s-1"), "fingerprint", "strong", 0.8)
    other = DuplicateMatch(TrackRef("t-other"), "fingerprint", "possible", 0.6)
    outside = _report(exact_gone, print_of_exact, other, weak)

    merged = merge_duplicate_report(outside, [exact_now], [strong])

    assert merged.matches == (exact_now, strong, other)
    assert (merged.exact, merged.fingerprint) == (outside.exact, outside.fingerprint)


def test_the_merge_of_equal_matches_keeps_the_first() -> None:
    from app.services.duplicate_detection import DuplicateMatch, merge_duplicate_report

    first = DuplicateMatch(StagedRef("s-1"), "fingerprint", "strong", 0.8)
    again = DuplicateMatch(StagedRef("s-1"), "fingerprint", "strong", 0.8)

    assert merge_duplicate_report(_report(first), [], [again]).matches[0] is first
