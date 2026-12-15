"""The fingerprint layer of ``find_duplicates``.

- Candidates are the owner's live tracks with ``fp_state='current'`` whose
  stored fingerprint duration (``track_audio_fingerprint.duration_s``, never
  ``trackmetadata.duration``) is within max(3 s, 2%), via ``idx_taf_duration``.
  The window is symmetric: |d1 - d2| <= max(3 s, 2% of the longer).
- The blobs are fetched in one query and compared; every match at or above
  ``possible`` is returned with its band and score.
- Only the given owner's tracks; only prints of the same algorithm.

Prints are synthetic seeded uint32 arrays. Flipping the k low bits of every
item gives a bit error rate of exactly k/32, so the expected score is
1 - k/32 (random items are fully diverse, so no diversity penalty applies).

The tests pass explicit settings (``EXPLICIT``: strong 0.90, possible 0.80,
window max(3 s, 2%)), never the defaults by accident: k=2 -> 0.9375 strong,
k=4 -> 0.875 and k=6 -> 0.8125 possible, k=7 -> 0.78125 no match. The section
"at the defaults" names the shipped defaults (possible 0.70, window
max(7 s, 2%)) on purpose.
"""

import sqlite3
from collections.abc import Callable, Iterator, Sequence
from dataclasses import replace
from pathlib import Path
from types import EllipsisType, SimpleNamespace
from typing import TypedDict, Unpack

import pytest

from app.config import Settings
from app.core.upload_states import STAGED_MATCH_STATES
from app.services import duplicate_detection
from app.services.audio_identity import (
    KIND_PCM,
    AudioIdentity,
    ExactAudioHash,
    FingerprintIdentity,
    FingerprintUnavailable,
)
from app.services.duplicate_detection import (
    DuplicateMatch,
    DuplicateReport,
    MatcherParams,
    StagedIdentity,
    StagedRef,
    TrackRef,
    _close_helper_connection,
    _fingerprint_matches,
    find_duplicates,
    fingerprint_matches,
)
from app.services.fingerprinter import pack_fingerprint
from app.services.upload_validation import staged_identity_from_row
from tests.database_fixtures import OwnedTestDatabase
from tests.fingerprint_fixtures import (
    ALGO,
    BASE,
    EXPLICIT,
    fp_track,
    noisy,
    pin_matcher_settings,
    random_print,
)
from tests.identity_worker_fixtures import sql
from tests.owned_database import add_test_user
from tests.pending_deletion import mark_pending_deletion
from tests.upload_validation_fixtures import stage_item

T = 1_800_000_000
HelperView = Callable[..., list[DuplicateMatch]]


class _FindOptions(TypedDict, total=False):
    owner_id: int
    exclude: frozenset[str]
    extra_subjects: Sequence[StagedIdentity]
    params: MatcherParams | None


def subject(
    items: Sequence[int] = BASE,
    *,
    duration: float = 200.0,
    state: str = "current",
    algorithm: str = ALGO,
    fingerprint: FingerprintIdentity | FingerprintUnavailable | EllipsisType | None = ...,
) -> AudioIdentity:
    if fingerprint is ...:
        fingerprint = FingerprintIdentity(state, "fpcalc", algorithm, duration, tuple(items))
    exact = ExactAudioHash(KIND_PCM, "ff" * 32, 44100, 2, 16)
    return AudioIdentity(
        exact=exact, tool_versions="ffmpeg 9; fpcalc 1.6.2", computed_at=T, fingerprint=fingerprint
    )


def find(
    db: OwnedTestDatabase,
    conn: sqlite3.Connection,
    identity: AudioIdentity | None = None,
    **kwargs: Unpack[_FindOptions],
) -> DuplicateReport:
    kwargs.setdefault("owner_id", db.owner_id)
    kwargs.setdefault("params", EXPLICIT)
    return find_duplicates(conn, identity or subject(), **kwargs)


def fp_matches(report: DuplicateReport) -> dict[TrackRef | StagedRef, DuplicateMatch]:
    return {m.subject: m for m in report.matches if m.kind == "fingerprint"}


# --- comparison and bands ----------------------------------------------------------------------


def test_an_identical_print_is_a_strong_fingerprint_match(
    db: OwnedTestDatabase, conn: sqlite3.Connection
) -> None:
    twin = fp_track(db, "twin")

    report = find(db, conn)

    assert report.matches == (DuplicateMatch(TrackRef(twin), "fingerprint", "strong", 1.0),)


@pytest.mark.parametrize(
    "bits, band, score",
    [
        (2, "strong", 1 - 2 / 32),
        (4, "possible", 1 - 4 / 32),
        (6, "possible", 1 - 6 / 32),  # 0.8125: possible at 0.80
    ],
)
def test_a_close_print_is_banded_by_its_score(
    db: OwnedTestDatabase, conn: sqlite3.Connection, bits: int, band: str, score: float
) -> None:
    close = fp_track(db, "close", noisy(BASE, bits))

    match = fp_matches(find(db, conn))[TrackRef(close)]

    assert match.band == band
    assert match.score == pytest.approx(score)


def test_a_print_below_possible_and_an_unrelated_print_are_no_match(
    db: OwnedTestDatabase, conn: sqlite3.Connection
) -> None:
    # k=7 -> 0.78125, just below possible 0.80.
    fp_track(db, "far", noisy(BASE, 7))
    fp_track(db, "unrelated", random_print(2))

    assert find(db, conn).matches == ()


def test_every_match_is_returned_uncapped(db: OwnedTestDatabase, conn: sqlite3.Connection) -> None:
    copies = {fp_track(db, f"c{i}", noisy(BASE, i % 3)) for i in range(9)}

    assert set(fp_matches(find(db, conn))) == {TrackRef(u) for u in copies}


def test_a_lookup_prepares_the_subject_once_for_every_candidate(
    db: OwnedTestDatabase, conn: sqlite3.Connection, monkeypatch: pytest.MonkeyPatch
) -> None:
    # The subject is the same for the whole lookup, so its print is packed
    # and its diversity computed once, not once per candidate (library and staged).
    library = {fp_track(db, f"c{i}", noisy(BASE, 2 + i % 3)) for i in range(4)}
    fp_track(db, "unrelated", random_print(5))  # compared, below possible
    staged = StagedIdentity(
        StagedRef("item-1"),
        AudioIdentity(
            exact=ExactAudioHash(KIND_PCM, "ee" * 32, 44100, 2, 16),
            tool_versions="ffmpeg 9; fpcalc 1.6.2",
            computed_at=T,
            fingerprint=FingerprintIdentity("current", "fpcalc", ALGO, 200.0, noisy(BASE, 2)),
        ),
    )
    with_subject = {"diversity": 0, "pack": 0}
    real_diversity, real_pack = (
        duplicate_detection._penalty_diversity,
        duplicate_detection.struct.pack,
    )
    real_unpack = duplicate_detection.struct.unpack

    def diversity(items: Sequence[int]) -> float:
        with_subject["diversity"] += tuple(items) == BASE
        return real_diversity(items)

    def pack(fmt: str, *items: int) -> bytes:
        with_subject["pack"] += items == BASE
        return real_pack(fmt, *items)

    monkeypatch.setattr(duplicate_detection, "_penalty_diversity", diversity)
    monkeypatch.setattr(
        duplicate_detection, "struct", SimpleNamespace(pack=pack, unpack=real_unpack)
    )

    report = find(db, conn, extra_subjects=[staged])

    assert set(fp_matches(report)) == {TrackRef(u) for u in library} | {StagedRef("item-1")}
    assert with_subject == {"diversity": 1, "pack": 1}


# --- a lead-in beyond +-24 items inside the length window -------------
# fpcalc emits one item per 1365 samples at 11025 Hz, so k items are k * 1365 / 11025 s.
# A copy with k extra items of lead-in is that much longer; the finder passes both
# prints' stored durations to the comparator, which also searches around that offset.


def lead_in(k: int, items: Sequence[int] = BASE) -> tuple[int, ...]:
    return tuple(random_print(77, k)) + tuple(items)


def seconds(k: int) -> float:
    return k * 1365 / 11025


@pytest.mark.parametrize("k", [28, 32])  # 3.47 s and 3.96 s: inside 2% of ~204 s
def test_a_library_copy_with_a_longer_lead_in_is_found(
    db: OwnedTestDatabase, conn: sqlite3.Connection, k: int
) -> None:
    copy = fp_track(db, "lead-in", lead_in(k), duration=200.0 + seconds(k))

    assert find(db, conn).matches == (DuplicateMatch(TrackRef(copy), "fingerprint", "strong", 1.0),)


def test_a_subject_with_the_longer_lead_in_finds_the_shorter_copy(
    db: OwnedTestDatabase, conn: sqlite3.Connection
) -> None:
    plain = fp_track(db, "plain", BASE, duration=200.0)

    report = find(db, conn, subject(lead_in(30), duration=200.0 + seconds(30)))

    assert report.matches == (DuplicateMatch(TrackRef(plain), "fingerprint", "strong", 1.0),)


def test_a_lead_in_copy_outside_the_length_window_is_still_not_compared(
    db: OwnedTestDatabase, conn: sqlite3.Connection
) -> None:
    # 40 items = 4.95 s, beyond 2% of 204.95 s (4.10 s): the window is unchanged.
    fp_track(db, "far-lead-in", lead_in(40), duration=200.0 + seconds(40))

    assert find(db, conn).matches == ()


# --- at the defaults -------------------------------------------------------------------------
# possible 0.70 and a max(7 s, 2%) window.

DEFAULTS = MatcherParams.from_settings(Settings(_env_file=None))


def test_a_copy_5_s_longer_by_its_lead_in_is_compared_and_found_at_the_defaults(
    db: OwnedTestDatabase, conn: sqlite3.Connection
) -> None:
    # 41 items = 5.08 s: beyond max(3 s, 2% of 205 s = 4.1 s), inside max(7 s, 2%).
    copy = fp_track(db, "lead-in", lead_in(41), duration=200.0 + seconds(41))

    assert find(db, conn, params=DEFAULTS).matches == (
        DuplicateMatch(TrackRef(copy), "fingerprint", "strong", 1.0),
    )
    assert find(db, conn, params=EXPLICIT).matches == ()  # the 3 s window never compared it


def test_a_copy_7_5_s_longer_is_still_not_compared_at_the_defaults(
    db: OwnedTestDatabase, conn: sqlite3.Connection
) -> None:
    # 61 items = 7.55 s: beyond 7 s and beyond 2% of 207.55 s (4.15 s). Same audio.
    fp_track(db, "far-lead-in", lead_in(61), duration=200.0 + seconds(61))

    assert find(db, conn, params=DEFAULTS).matches == ()


@pytest.mark.parametrize(
    "subject_s, partner_s, expected",
    [
        (200.0, 206.9, True),  # the 7 s floor (2% of 206.9 is 4.14 s)
        (200.0, 193.1, True),
        (200.0, 207.1, False),
        (200.0, 192.9, False),
        (400.0, 407.9, True),  # 2% wins above 350 s: 8.158 s
        (400.0, 408.3, False),  # 8.3 > 2% of 408.3 = 8.166
    ],
)
def test_the_default_window_is_max_7s_or_2_percent(
    db: OwnedTestDatabase,
    conn: sqlite3.Connection,
    subject_s: float,
    partner_s: float,
    expected: bool,
) -> None:
    # Identical prints, so only the window (SQL prefilter and rule) decides.
    partner = fp_track(db, "p", duration=partner_s)

    report = find(db, conn, subject(duration=subject_s), params=DEFAULTS)

    assert (TrackRef(partner) in fp_matches(report)) is expected


@pytest.mark.parametrize(
    "bits, band",
    [
        (3, "strong"),  # 0.90625: strong stays at 0.90
        (4, "possible"),  # 0.875
        (8, "possible"),  # 0.75: below EXPLICIT's 0.80
        (9, "possible"),  # 0.71875
        (10, None),  # 0.6875: below 0.70
    ],
)
def test_the_default_bands_are_strong_090_and_possible_070(
    db: OwnedTestDatabase, conn: sqlite3.Connection, bits: int, band: str | None
) -> None:
    close = fp_track(db, "close", noisy(BASE, bits))

    match = fp_matches(find(db, conn, params=DEFAULTS)).get(TrackRef(close))

    assert (match.band if match else None) == band


def test_without_params_the_finder_reads_the_settings_at_call_time(
    db: OwnedTestDatabase, conn: sqlite3.Connection, monkeypatch: pytest.MonkeyPatch
) -> None:
    fp_track(db, "close", noisy(BASE, 2))  # 0.9375
    pin_matcher_settings(monkeypatch, replace(EXPLICIT, strong=0.99, possible=0.95))

    assert find(db, conn, params=None).matches == ()


# --- the duration prefilter --------------------------------------------------------------------


@pytest.mark.parametrize(
    "subject_s, partner_s, expected",
    [
        (100.0, 102.9, True),  # 3 s floor (2% of 102.9 is 2.06 s)
        (100.0, 97.1, True),
        (100.0, 103.1, False),
        (100.0, 96.9, False),
        (200.0, 203.9, True),  # 2% wins above 150 s
        (200.0, 196.1, True),
        (200.0, 204.2, False),  # 4.2 > 2% of 204.2 = 4.084
        (200.0, 195.8, False),  # 4.2 > 2% of 200 = 4.0
    ],
)
def test_candidates_must_be_within_max_3s_or_2_percent(
    db: OwnedTestDatabase,
    conn: sqlite3.Connection,
    subject_s: float,
    partner_s: float,
    expected: bool,
) -> None:
    partner = fp_track(db, "p", duration=partner_s)

    report = find(db, conn, subject(duration=subject_s))

    assert (TrackRef(partner) in fp_matches(report)) is expected


@pytest.mark.parametrize("a_s, b_s", [(200.0, 204.05), (300.0, 306.1)])
def test_the_duration_window_gives_the_same_answer_from_either_side(
    db: OwnedTestDatabase, conn: sqlite3.Connection, a_s: float, b_s: float
) -> None:
    # |a-b| is within 2% of the longer track but not 2% of the shorter one.
    a = fp_track(db, "a", duration=a_s)
    b = fp_track(db, "b", duration=b_s)

    from_a = find(db, conn, subject(duration=a_s), exclude=frozenset({a}))
    from_b = find(db, conn, subject(duration=b_s), exclude=frozenset({b}))

    assert TrackRef(b) in fp_matches(from_a)
    assert TrackRef(a) in fp_matches(from_b)


def test_the_window_uses_the_fingerprint_duration_never_trackmetadata(
    db: OwnedTestDatabase, conn: sqlite3.Connection
) -> None:
    # A file whose probe had no duration (NULL) is matched through its print's duration.
    no_probe = fp_track(db, "no_probe", duration=200.5, metadata_duration=None)
    # Metadata duration far off but the print's duration close: still matched.
    decoy_meta = fp_track(db, "decoy_meta", duration=199.0, metadata_duration=999.0)
    # Metadata duration equal to the subject's but the print's duration far off: no match.
    far_print = fp_track(db, "far_print", duration=260.0, metadata_duration=200.0)

    found = fp_matches(find(db, conn, subject(duration=200.0)))

    assert set(found) == {TrackRef(no_probe), TrackRef(decoy_meta)}
    assert TrackRef(far_print) not in found


# --- which prints are comparable ---------------------------------------------------------------


@pytest.mark.parametrize("state", ["low_information", "pending", "failed", "unavailable"])
def test_a_partner_whose_print_is_not_current_never_matches_even_with_a_stored_blob(
    db: OwnedTestDatabase, conn: sqlite3.Connection, state: str
) -> None:
    fp_track(db, "stale", state=state)

    assert find(db, conn).matches == ()


def test_a_too_short_partner_has_no_print_and_never_matches(
    db: OwnedTestDatabase, conn: sqlite3.Connection
) -> None:
    fp_track(db, "short", items=None, state="too_short")

    assert find(db, conn).matches == ()


@pytest.mark.parametrize(
    "fingerprint",
    [
        None,
        FingerprintUnavailable("timeout"),
        FingerprintIdentity("low_information", "fpcalc", ALGO, 200.0, BASE),
        FingerprintIdentity("too_short", "fpcalc", ALGO, None, ()),
    ],
)
def test_a_subject_without_a_current_print_gets_no_fingerprint_match(
    db: OwnedTestDatabase,
    conn: sqlite3.Connection,
    fingerprint: FingerprintIdentity | FingerprintUnavailable | None,
) -> None:
    fp_track(db, "twin")

    assert find(db, conn, subject(fingerprint=fingerprint)).matches == ()


def test_a_print_of_another_algorithm_is_not_compared(
    db: OwnedTestDatabase, conn: sqlite3.Connection
) -> None:
    fp_track(db, "other_algo", algorithm="chromaprint-1")

    assert find(db, conn).matches == ()


def test_another_users_identical_print_is_never_matched(
    db: OwnedTestDatabase, conn: sqlite3.Connection
) -> None:
    other_user = add_test_user(db, "other")
    theirs = fp_track(db, "theirs", owner_id=other_user)
    mine = fp_track(db, "mine")

    assert set(fp_matches(find(db, conn))) == {TrackRef(mine)}
    assert set(fp_matches(find(db, conn, owner_id=other_user))) == {TrackRef(theirs)}


def test_exclude_drops_those_tracks(db: OwnedTestDatabase, conn: sqlite3.Connection) -> None:
    me = fp_track(db, "me")
    twin = fp_track(db, "twin")

    report = find(db, conn, exclude=frozenset({me}))

    assert set(fp_matches(report)) == {TrackRef(twin)}


def test_a_track_the_live_tracks_view_leaves_out_is_never_matched(
    db: OwnedTestDatabase, conn: sqlite3.Connection
) -> None:
    hidden = fp_track(db, "hidden")
    shown = fp_track(db, "shown")
    mark_pending_deletion(db.context.database_path, hidden)

    assert set(fp_matches(find(db, conn))) == {TrackRef(shown)}


# --- the query ---------------------------------------------------------------------------------


def _traced(db: OwnedTestDatabase, conn: sqlite3.Connection, identity: AudioIdentity) -> list[str]:
    statements: list[str] = []
    conn.set_trace_callback(statements.append)
    try:
        find_duplicates(conn, identity, owner_id=db.owner_id)
    finally:
        conn.set_trace_callback(None)
    return [s for s in statements if "track_audio_fingerprint" in s]


def test_the_blobs_come_from_one_query_that_uses_the_duration_index(
    db: OwnedTestDatabase, conn: sqlite3.Connection
) -> None:
    other_user = add_test_user(db, "other")
    for i in range(40):
        fp_track(
            db,
            f"t{i}",
            random_print(100 + i),
            duration=120.0 + 7 * i,
            owner_id=other_user if i % 2 else None,
        )

    queries = _traced(db, conn, subject())

    assert len(queries) == 1, queries
    plan = " | ".join(row[3] for row in conn.execute("EXPLAIN QUERY PLAN " + queries[0]))
    assert "idx_taf_duration" in plan, plan


def test_no_fingerprint_query_runs_for_a_subject_without_a_current_print(
    db: OwnedTestDatabase, conn: sqlite3.Connection
) -> None:
    fp_track(db, "twin")

    assert _traced(db, conn, subject(fingerprint=None)) == []


# --- the finder the helper process runs (reads the owner's library and waiting prints itself) -----


@pytest.fixture
def helper_view(db: OwnedTestDatabase) -> Iterator[HelperView]:
    """``fingerprint_matches`` on the database's file, the way the helper's child
    calls it; its connection is closed after the test."""
    yield lambda **kwargs: fingerprint_matches(
        str(db.context.database_path),
        kwargs.pop("owner_id", db.owner_id),
        kwargs.pop("subject_print", subject().fingerprint),
        kwargs.pop("params", EXPLICIT),
        kwargs.pop("exclude", frozenset()),
        kwargs.pop("staged", None),
    )
    _close_helper_connection()


def waiting_print(
    db: OwnedTestDatabase,
    tmp_path: Path,
    items: Sequence[int] = BASE,
    *,
    owner_id: int | None = None,
    state: str = "review_ready",
    duration: float = 200.0,
    algorithm: str = ALGO,
) -> str:
    item = stage_item(db, tmp_path, owner_id=owner_id, state=state)
    sql(
        db,
        "INSERT INTO upload_item_audio_identity (owner_id, item_uuid, exact_state, exact_kind, "
        "exact_digest, sample_rate_hz, channels, bits_per_sample, computed_at, "
        "fp_state, fp_algorithm, fp_backend, fp_duration_s, fp_item_count, fp_data) "
        "VALUES (?, ?, 'current', ?, ?, 44100, 2, 16, ?, 'current', ?, 'fpcalc', ?, ?, ?)",
        (
            item["owner_id"],
            item["item_uuid"],
            KIND_PCM,
            "ee" * 32,
            T,
            algorithm,
            duration,
            len(items),
            pack_fingerprint(items),
        ),
    )
    return item["item_uuid"]


def waiting_identities(db: OwnedTestDatabase, owner_id: int | None = None) -> list[StagedIdentity]:
    rows = sql(
        db,
        "SELECT i.* FROM upload_item_audio_identity i JOIN upload_items u "
        "ON u.owner_id = i.owner_id AND u.item_uuid = i.item_uuid "
        "WHERE i.owner_id = ? AND u.state IN ({}) ORDER BY i.item_uuid".format(
            ", ".join("?" * len(STAGED_MATCH_STATES))
        ),
        (owner_id or db.owner_id, *STAGED_MATCH_STATES),
    )
    return [StagedIdentity(StagedRef(r["item_uuid"]), staged_identity_from_row(r)) for r in rows]


def test_the_helper_finder_gives_the_matches_of_the_in_process_finder_in_the_same_order(
    db: OwnedTestDatabase, conn: sqlite3.Connection, tmp_path: Path, helper_view: HelperView
) -> None:
    for i in range(5):
        fp_track(db, f"lib{i}", noisy(BASE, i % 4))
    fp_track(db, "unrelated", random_print(5))
    for bits in (0, 2, 4, 3):
        waiting_print(db, tmp_path, noisy(BASE, bits))
    expected = _fingerprint_matches(
        conn, subject().fingerprint, db.owner_id, frozenset(), waiting_identities(db), EXPLICIT
    )

    found = helper_view()

    assert len(expected) == 9
    assert found == expected


@pytest.mark.parametrize("state", ["review_ready", "committing", "duplicate_conflict"])
def test_it_reads_the_prints_of_items_in_the_waiting_states(
    db: OwnedTestDatabase, tmp_path: Path, helper_view: HelperView, state: str
) -> None:
    item = waiting_print(db, tmp_path, state=state)

    assert helper_view() == [DuplicateMatch(StagedRef(item), "fingerprint", "strong", 1.0)]


@pytest.mark.parametrize("state", ["validating", "cancelled", "expired"])
def test_it_leaves_out_the_prints_of_items_that_are_not_waiting(
    db: OwnedTestDatabase, tmp_path: Path, helper_view: HelperView, state: str
) -> None:
    waiting_print(db, tmp_path, state=state)

    assert helper_view() == []


def test_the_staged_item_is_left_out(
    db: OwnedTestDatabase, tmp_path: Path, helper_view: HelperView
) -> None:
    mine = waiting_print(db, tmp_path)
    other = waiting_print(db, tmp_path)

    assert helper_view(staged=mine) == [
        DuplicateMatch(StagedRef(other), "fingerprint", "strong", 1.0)
    ]


def test_another_owners_library_print_and_waiting_print_are_never_matched(
    db: OwnedTestDatabase, tmp_path: Path, helper_view: HelperView
) -> None:
    other_user = add_test_user(db, "other")
    theirs = fp_track(db, "theirs", owner_id=other_user)
    their_waiting = waiting_print(db, tmp_path, owner_id=other_user)
    mine = fp_track(db, "mine")
    my_waiting = waiting_print(db, tmp_path)

    found = helper_view()

    assert {m.subject for m in found} == {TrackRef(mine), StagedRef(my_waiting)}
    assert {m.subject for m in helper_view(owner_id=other_user)} == {
        TrackRef(theirs),
        StagedRef(their_waiting),
    }
    assert len(helper_view(owner_id=other_user)) == 2


def test_exclude_drops_the_library_tracks_it_names(
    db: OwnedTestDatabase, helper_view: HelperView
) -> None:
    me = fp_track(db, "me")
    twin = fp_track(db, "twin")

    assert [m.subject for m in helper_view(exclude=frozenset({me}))] == [TrackRef(twin)]


def test_a_subject_without_a_current_print_matches_nothing(
    db: OwnedTestDatabase, helper_view: HelperView
) -> None:
    fp_track(db, "twin")

    assert helper_view(subject_print=subject(state="too_short", items=()).fingerprint) == []
