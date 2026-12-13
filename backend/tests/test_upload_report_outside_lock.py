"""Finishing a check holds the database's write lock only for indexed lookups:
the duplicate report (the fingerprint layer and the coverage counts) is
computed on a read connection before ``finish_upload_validation`` opens its
write transaction, and a single check stores the report the finder gives."""

import json
import os
import re
import sqlite3
from collections.abc import Callable, Sequence
from dataclasses import replace
from pathlib import Path
from typing import NoReturn, Unpack

import pytest

from app.core.fast_upload import FastDecision
from app.database import core
from app.services.audio_identity import FingerprintIdentity
from app.services.duplicate_detection import (
    FingerprintBand,
    FingerprintComparison,
    MatcherParams,
    PreparedFingerprint,
    StagedIdentity,
    StagedRef,
    find_duplicates,
)
from app.services.upload_validation import (
    UploadValidationWorker,
    duplicate_report_to_json,
    staged_identity_from_row,
)
from tests.conftest import ConfigureApp, OpenAppClient, _OpenOptions
from tests.database_fixtures import OwnedTestDatabase
from tests.fingerprint_fixtures import EXPLICIT, fp_track, noisy, pin_matcher_settings, random_print
from tests.generated_rows import fill_user
from tests.identity_worker_fixtures import add_track, sql
from tests.owned_database import add_test_user
from tests.rows import must
from tests.sqlite_helpers import sql_rows
from tests.upload_validation_fixtures import (
    FINGERPRINTER,
    CheckPool,
    FakeCompute,
    exact_for,
    identity_row,
    item_row,
    make_worker,
    print_of,
    report_of,
    stage_item,
)

FINGERPRINT_LAYER = "track_audio_fingerprint"
COVERAGE = "LEFT JOIN track_audio_identity"


@pytest.fixture
def root(uploads_root: Path) -> Path:
    return uploads_root


@pytest.fixture(autouse=True)
def _explicit_matcher_settings(monkeypatch: pytest.MonkeyPatch) -> None:
    pin_matcher_settings(monkeypatch)


@pytest.fixture
def traced(monkeypatch: pytest.MonkeyPatch) -> list[list[str]]:
    """Every statement run on every connection the database opens, per connection."""
    statements: list[list[str]] = []
    real_open = core.open_connection

    def open_traced(
        path: str | os.PathLike[str], **kwargs: Unpack[_OpenOptions]
    ) -> sqlite3.Connection:
        conn = real_open(path, **kwargs)
        own: list[str] = []
        statements.append(own)
        conn.set_trace_callback(own.append)
        return conn

    monkeypatch.setattr(core, "open_connection", open_traced)
    return statements


def _world(
    db: OwnedTestDatabase, root: Path
) -> tuple[UploadValidationWorker, dict, dict, str, str]:
    """A library copy (exact), a library print match, an earlier staged print
    match, and the item to check."""
    items = random_print(5)
    exact_copy = add_track(
        db,
        "/m/copy.flac",
        identity={
            "exact_state": "current",
            "exact_kind": "pcm_sha256",
            "exact_digest": exact_for(b"later").digest,
            "sample_rate_hz": 44100,
            "channels": 2,
            "bits_per_sample": 16,
            "fp_state": "unavailable",
            "match_state": "current",
        },
    )
    print_copy = fp_track(db, "song", items=noisy(items, 1), duration=200.0)
    compute = FakeCompute()
    compute.prints[b"earlier"] = print_of(noisy(items, 2), 201.0)
    compute.prints[b"later"] = print_of(items, 200.0)
    earlier = stage_item(db, root, content=b"earlier", progress_at=1000)
    later = stage_item(db, root, content=b"later", progress_at=2000)
    worker = make_worker(db, root, compute=compute, fingerprinter=FINGERPRINTER)
    worker.process_one()
    return worker, earlier, later, exact_copy, print_copy


def _finish_transaction(statements: list[list[str]]) -> list[str]:
    """The statements between BEGIN IMMEDIATE and COMMIT on the connection that
    wrote the item's review_ready state."""
    [writer] = [s for s in statements if any("SET state = 'review_ready'" in line for line in s)]
    start = writer.index("BEGIN IMMEDIATE")
    end = writer.index("COMMIT", start)
    return writer[start : end + 1]


def test_no_fingerprint_comparison_and_no_coverage_runs_inside_the_write_transaction(
    db: OwnedTestDatabase, root: Path, traced: list[list[str]]
) -> None:
    worker, _earlier, _later, _, _ = _world(db, root)
    traced.clear()

    assert worker.process_one() == "review_ready"

    inside = _finish_transaction(traced)
    everything = [line for s in traced for line in s]
    assert any(FINGERPRINT_LAYER in line for line in everything)
    assert any(COVERAGE in line for line in everything)
    assert [line for line in inside if FINGERPRINT_LAYER in line] == []
    assert [line for line in inside if COVERAGE in line] == []


def test_a_single_check_stores_the_report_the_finder_gives(
    db: OwnedTestDatabase, root: Path
) -> None:
    worker, earlier, later, exact_copy, print_copy = _world(db, root)

    worker.process_one()

    stored = must(report_of(db, later))
    own = staged_identity_from_row(must(identity_row(db, later)))
    extra = [
        StagedIdentity(
            StagedRef(earlier["item_uuid"]),
            staged_identity_from_row(must(identity_row(db, earlier))),
        )
    ]
    with db._connection() as conn:
        expected = json.loads(
            duplicate_report_to_json(
                find_duplicates(
                    conn,
                    own,
                    owner_id=later["owner_id"],
                    extra_subjects=extra,
                    params=worker._params,
                )
            )
        )
    assert item_row(db, later)["state"] == "review_ready"
    assert stored == expected
    assert [(m["ref"], m["id"], m["kind"]) for m in stored["matches"]] == [
        ("library_track", exact_copy, "exact"),
        ("library_track", print_copy, "fingerprint"),
        ("staged_item", earlier["item_uuid"], "fingerprint"),
    ]


# ── the exact matches found under the lock win over the outside report ─────


def _between_report_and_finish(
    db: OwnedTestDatabase, monkeypatch: pytest.MonkeyPatch, change: Callable[[], object]
) -> None:
    """Run ``change`` after the report is computed outside and before the
    finish opens its write transaction."""
    real_finish: Callable[..., bool | FastDecision | None] = db.finish_upload_validation

    def finish(**kwargs: object) -> bool | FastDecision | None:
        change()
        return real_finish(**kwargs)

    monkeypatch.setattr(db, "finish_upload_validation", finish)


def _library_copy(db: OwnedTestDatabase, content: bytes) -> str:
    return add_track(
        db,
        f"/m/{content.decode()}-copy.flac",
        identity={
            "exact_state": "current",
            "exact_kind": "pcm_sha256",
            "exact_digest": exact_for(content).digest,
            "sample_rate_hz": 44100,
            "channels": 2,
            "bits_per_sample": 16,
            "fp_state": "unavailable",
            "match_state": "current",
        },
    )


def _matches(db: OwnedTestDatabase, staged: dict) -> list[tuple]:
    return [(m["ref"], m["id"], m["kind"]) for m in must(report_of(db, staged))["matches"]]


def test_a_library_copy_imported_between_the_report_and_the_finish_is_listed(
    db: OwnedTestDatabase, root: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    staged = stage_item(db, root, content=b"same")
    imported = []
    _between_report_and_finish(db, monkeypatch, lambda: imported.append(_library_copy(db, b"same")))

    assert make_worker(db, root).process_one() == "review_ready"

    assert _matches(db, staged) == [("library_track", imported[0], "exact")]


def test_a_library_copy_deleted_between_the_report_and_the_finish_is_not_listed(
    db: OwnedTestDatabase, root: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    copy = _library_copy(db, b"same")
    staged = stage_item(db, root, content=b"same")
    _between_report_and_finish(
        db, monkeypatch, lambda: sql(db, "DELETE FROM tracks WHERE uuid_id = ?", (copy,))
    )

    assert make_worker(db, root).process_one() == "review_ready"

    assert _matches(db, staged) == []


def test_a_waiting_item_that_arrived_between_the_report_and_the_finish_is_listed(
    db: OwnedTestDatabase, root: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    earlier = stage_item(db, root, content=b"same", progress_at=1000)
    later = stage_item(db, root, content=b"same", progress_at=2000)
    worker = make_worker(db, root)
    worker.process_one()
    sql(
        db,
        "UPDATE upload_items SET state = 'receiving' WHERE item_uuid = ?",
        (earlier["item_uuid"],),
    )
    _between_report_and_finish(
        db,
        monkeypatch,
        lambda: sql(
            db,
            "UPDATE upload_items SET state = 'review_ready' WHERE item_uuid = ?",
            (earlier["item_uuid"],),
        ),
    )

    assert worker.process_one() == "review_ready"

    assert _matches(db, later) == [("staged_item", earlier["item_uuid"], "exact")]


def test_a_waiting_item_that_left_between_the_report_and_the_finish_is_not_listed(
    db: OwnedTestDatabase, root: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    earlier = stage_item(db, root, content=b"same", progress_at=1000)
    later = stage_item(db, root, content=b"same", progress_at=2000)
    worker = make_worker(db, root)
    worker.process_one()
    _between_report_and_finish(
        db,
        monkeypatch,
        lambda: sql(
            db,
            "UPDATE upload_items SET state = 'cancelled' WHERE item_uuid = ?",
            (earlier["item_uuid"],),
        ),
    )

    assert worker.process_one() == "review_ready"

    assert _matches(db, later) == []


# ── the second look: items that finished while this check ran ──────────────


def _while_a_finishes(
    db: OwnedTestDatabase, monkeypatch: pytest.MonkeyPatch, other_worker: UploadValidationWorker
) -> None:
    """Let ``other_worker`` finish its item once, after the first check has read
    its watermark and computed its report outside, before that check's finish."""
    pending = [other_worker]

    def change() -> None:
        if pending:
            assert pending.pop().process_one() == "review_ready"

    _between_report_and_finish(db, monkeypatch, change)


def _two_checkers(
    db: OwnedTestDatabase, root: Path, items: tuple[int, ...], compute: FakeCompute | None = None
) -> tuple[dict, dict, UploadValidationWorker, UploadValidationWorker]:
    compute = compute or FakeCompute()
    compute.prints[b"first"] = print_of(items, 200.0)
    compute.prints[b"second"] = print_of(noisy(items, 2), 201.0)
    a = stage_item(db, root, content=b"first", progress_at=5000)
    b = stage_item(db, root, content=b"second", progress_at=6000)
    worker_a = make_worker(db, root, compute=compute, fingerprinter=FINGERPRINTER)
    worker_b = make_worker(db, root, compute=compute, fingerprinter=FINGERPRINTER)
    return a, b, worker_a, worker_b


def test_a_check_lists_a_waiting_item_that_finished_while_it_ran(
    db: OwnedTestDatabase, root: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    a, b, worker_a, worker_b = _two_checkers(db, root, random_print(7))
    _while_a_finishes(db, monkeypatch, worker_b)

    assert worker_a.process_one() == "review_ready"

    assert item_row(db, b)["state"] == "review_ready"
    assert ("staged_item", a["item_uuid"], "fingerprint") not in _matches(db, b)
    assert _matches(db, a) == [("staged_item", b["item_uuid"], "fingerprint")]


def test_the_second_look_compares_only_the_items_that_finished_after_the_watermark(
    db: OwnedTestDatabase, root: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    from app.services import upload_validation

    items = random_print(8)
    compute = FakeCompute()
    finished_before = []
    for n, duration in enumerate((202.0, 203.0, 204.0)):
        content = f"before-{n}".encode()
        compute.prints[content] = print_of(noisy(items, 3 + n), duration)
        finished_before.append(stage_item(db, root, content=content, progress_at=100 + n))
    a, b, worker_a, worker_b = _two_checkers(db, root, items, compute)
    for _ in finished_before:
        assert worker_b.process_one() == "review_ready"
    compared = []
    real_compare = upload_validation._compare_prints

    def counting(
        subject: FingerprintIdentity,
        prepared: PreparedFingerprint,
        algorithm: str | None,
        duration_s: float,
        other_items: bytes | Sequence[int],
        params: MatcherParams,
    ) -> tuple[FingerprintBand, float] | None:
        compared.append(duration_s)
        return real_compare(subject, prepared, algorithm, duration_s, other_items, params)

    monkeypatch.setattr(upload_validation, "_compare_prints", counting)
    _while_a_finishes(db, monkeypatch, worker_b)

    assert worker_a.process_one() == "review_ready"

    assert compared == [201.0]
    assert ("staged_item", b["item_uuid"], "fingerprint") in _matches(db, a)
    assert {m[1] for m in _matches(db, a)} >= {s["item_uuid"] for s in finished_before}


# ── matches from the report and the second look merge by subject ───────────


@pytest.mark.parametrize(
    "outside_band, second_band", [("possible", "strong"), ("strong", "possible")]
)
def test_an_item_seen_by_the_report_and_the_second_look_appears_once_with_the_stronger_band(
    db: OwnedTestDatabase,
    root: Path,
    monkeypatch: pytest.MonkeyPatch,
    outside_band: FingerprintBand,
    second_band: FingerprintBand,
) -> None:
    from app.services import upload_validation
    from app.services.duplicate_detection import DuplicateMatch

    score = {"strong": 0.95, "possible": 0.7}
    a, b, worker_a, _worker_b = _two_checkers(db, root, random_print(9))
    ref = StagedRef(b["item_uuid"])
    monkeypatch.setattr(
        upload_validation,
        "_fingerprint_matches",
        lambda *args: [DuplicateMatch(ref, "fingerprint", outside_band, score[outside_band])],
    )
    monkeypatch.setattr(
        upload_validation,
        "_fingerprint_second_look",
        lambda *args: [DuplicateMatch(ref, "fingerprint", second_band, score[second_band])],
    )

    assert worker_a.process_one() == "review_ready"

    assert [
        (m["ref"], m["id"], m["band"], m["score"]) for m in must(report_of(db, a))["matches"]
    ] == [("staged_item", b["item_uuid"], "strong", 0.95)]


# ── what finishing a check does inside the write lock does not grow with the library ──


def _waiting_items(db: OwnedTestDatabase, owner: int, tracks: int, waiting: int) -> None:
    """``tracks`` library tracks with prints and ``waiting`` items in review_ready
    with an identity row each, one of them holding the audio of b"same", plus one
    library copy of b"same"."""
    fill_user(db, owner_id=owner, tracks=tracks, items=waiting, prints=True)
    sql(db, "UPDATE upload_items SET state = 'review_ready' WHERE owner_id = ?", (owner,))
    sql(
        db,
        "INSERT INTO upload_item_audio_identity (owner_id, item_uuid, exact_state, exact_kind,"
        " exact_digest, sample_rate_hz, channels, bits_per_sample, computed_at, fp_state)"
        " SELECT owner_id, item_uuid, 'current', 'pcm_sha256', 'e' || substr(expected_sha256, 2),"
        " 44100, 2, 16, 0, 'unavailable' FROM upload_items WHERE owner_id = ?",
        (owner,),
    )
    sql(
        db,
        "UPDATE upload_item_audio_identity SET exact_digest = ? WHERE owner_id = ? AND item_uuid ="
        " (SELECT MIN(item_uuid) FROM upload_items WHERE owner_id = ?)",
        (exact_for(b"same").digest, owner, owner),
    )
    _library_copy_of(db, owner, b"same")


def _library_copy_of(db: OwnedTestDatabase, owner: int, content: bytes) -> str:
    return add_track(
        db,
        f"/m/{owner}/{content.decode()}-copy.flac",
        owner_id=owner,
        identity={
            "exact_state": "current",
            "exact_kind": "pcm_sha256",
            "exact_digest": exact_for(content).digest,
            "sample_rate_hz": 44100,
            "channels": 2,
            "bits_per_sample": 16,
            "fp_state": "unavailable",
            "match_state": "current",
        },
    )


def _finish_work(
    db: OwnedTestDatabase, root: Path, traced: list[list[str]], owner: int
) -> tuple[list[str], list[list[str]], list[tuple[str, str]]]:
    """Check one item of ``owner`` (an exact copy in the library and in the waiting
    items) and give what ran inside the finish's write transaction: its statements
    with the values left out, the query plan of each, and the matches the stored
    report lists."""
    staged = stage_item(db, root, owner_id=owner, content=b"same")
    traced.clear()
    assert make_worker(db, root).process_one() == "review_ready"
    inside = _finish_transaction(traced)[1:-1]
    plans = [[row[3] for row in sql_rows(db, "EXPLAIN QUERY PLAN " + line)] for line in inside]
    shapes = [re.sub(r"X'[0-9A-Fa-f]*'|'[^']*'|\b\d+(\.\d+)?\b", "?", line) for line in inside]
    return shapes, plans, [(m["ref"], m["kind"]) for m in must(report_of(db, staged))["matches"]]


def test_finishing_a_check_runs_the_same_indexed_statements_for_a_small_and_a_large_library(
    db: OwnedTestDatabase, root: Path, traced: list[list[str]]
) -> None:
    small, large = add_test_user(db, "small"), add_test_user(db, "large")
    _waiting_items(db, small, tracks=30, waiting=10)
    _waiting_items(db, large, tracks=1_000, waiting=200)

    small_shapes, small_plans, small_matches = _finish_work(db, root, traced, small)
    large_shapes, large_plans, large_matches = _finish_work(db, root, traced, large)

    expected = [("library_track", "exact"), ("staged_item", "exact")]
    assert small_matches == large_matches == expected
    assert large_shapes == small_shapes
    assert large_plans == small_plans
    for statement, plan in zip(large_shapes, large_plans, strict=False):
        assert not any(line.startswith("SCAN") for line in plan), (statement, plan)
        assert FINGERPRINT_LAYER not in statement and COVERAGE not in statement, statement
    [library_lookup] = [
        plan
        for statement, plan in zip(large_shapes, large_plans, strict=False)
        if statement.startswith("SELECT") and "FROM track_audio_identity" in statement
    ]
    [staged_lookup] = [
        plan
        for statement, plan in zip(large_shapes, large_plans, strict=False)
        if statement.startswith("SELECT")
        and "exact_digest" in statement
        and "FROM upload_item_audio_identity" in statement
    ]
    assert any("idx_tai_exact" in line for line in library_lookup), library_lookup
    assert any("idx_upload_identity_exact" in line for line in staged_lookup), staged_lookup


# ── a re-check that finishes beside a fresh check is seen by it ────────────


def _rowid(db: OwnedTestDatabase, staged: dict) -> int:
    [row] = sql(
        db,
        "SELECT rowid FROM upload_item_audio_identity WHERE owner_id = ? AND item_uuid = ?",
        (staged["owner_id"], staged["item_uuid"]),
    )
    return row["rowid"]


def _retried_conflict(db: OwnedTestDatabase, staged: dict, now: int) -> None:
    """Put a checked item into duplicate_conflict and retry it: it goes back to
    validating with its identity row kept, so its next check writes none."""
    sql(
        db,
        "UPDATE upload_items SET state = 'duplicate_conflict' WHERE owner_id = ? AND item_uuid = ?",
        (staged["owner_id"], staged["item_uuid"]),
    )
    outcome, _ = db.retry_upload_item(
        staged["item_uuid"],
        owner_id=staged["owner_id"],
        expected_review_version=item_row(db, staged)["review_version"],
        source_checked=(
            db.get_upload_item_source_path(staged["item_uuid"], owner_id=staged["owner_id"]),
            True,
        ),
        now=now,
    )
    assert outcome == "validating"


def _fresh_check_beside_a_recheck(
    db: OwnedTestDatabase, root: Path, monkeypatch: pytest.MonkeyPatch, *, recheck_newest: bool
) -> tuple[dict, dict]:
    """B is checked, then (unless ``recheck_newest``) an unrelated item C after
    it; B is retried from duplicate_conflict, and its re-check finishes while a
    fresh check A of a matching print is between its report and its finish."""
    items = random_print(12)
    compute = FakeCompute()
    compute.prints[b"recheck"] = print_of(noisy(items, 2), 201.0)
    compute.prints[b"unrelated"] = print_of(random_print(13), 260.0)
    compute.prints[b"fresh"] = print_of(items, 200.0)
    worker_a = make_worker(db, root, compute=compute, fingerprinter=FINGERPRINTER)
    worker_b = make_worker(db, root, compute=compute, fingerprinter=FINGERPRINTER)
    b = stage_item(db, root, content=b"recheck", progress_at=100)
    assert worker_b.process_one() == "review_ready"
    if not recheck_newest:
        stage_item(db, root, content=b"unrelated", progress_at=200)
        assert worker_b.process_one() == "review_ready"
    (top,) = sql(db, "SELECT MAX(rowid) AS top FROM upload_item_audio_identity")
    assert (top["top"] == _rowid(db, b)) is recheck_newest
    _retried_conflict(db, b, now=9000)
    a = stage_item(db, root, content=b"fresh", progress_at=5000)
    _while_a_finishes(db, monkeypatch, worker_b)

    assert worker_a.process_one() == "review_ready"

    assert item_row(db, b)["state"] == "review_ready"
    return a, b


def test_a_fresh_check_lists_a_recheck_that_finished_beside_it(
    db: OwnedTestDatabase, root: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    a, b = _fresh_check_beside_a_recheck(db, root, monkeypatch, recheck_newest=False)

    assert _matches(db, a) == [("staged_item", b["item_uuid"], "fingerprint")]


def test_a_fresh_check_lists_a_recheck_whose_identity_row_was_the_newest(
    db: OwnedTestDatabase, root: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    a, b = _fresh_check_beside_a_recheck(db, root, monkeypatch, recheck_newest=True)

    assert _matches(db, a) == [("staged_item", b["item_uuid"], "fingerprint")]


def test_a_recheck_keeps_its_identity_values_and_only_its_rowid_moves(
    db: OwnedTestDatabase, root: Path
) -> None:
    compute = FakeCompute()
    compute.prints[b"recheck"] = print_of(random_print(14), 201.0)
    worker = make_worker(db, root, compute=compute, fingerprinter=FINGERPRINTER)
    b = stage_item(db, root, content=b"recheck", progress_at=100)
    assert worker.process_one() == "review_ready"
    stage_item(db, root, content=b"other", progress_at=200)
    assert worker.process_one() == "review_ready"
    before, rowid_before = identity_row(db, b), _rowid(db, b)
    (top,) = sql(db, "SELECT MAX(rowid) AS top FROM upload_item_audio_identity")
    _retried_conflict(db, b, now=9000)

    assert worker.process_one() == "review_ready"

    assert identity_row(db, b) == before
    assert rowid_before < top["top"] < _rowid(db, b)


# ── an item that ends never lowers the watermark a running check read ──────


def _cancel(db: OwnedTestDatabase, staged: dict) -> None:
    changed, _, _ = db.cancel_upload_item(
        staged["item_uuid"], owner_id=staged["owner_id"], from_states=["review_ready"], now=9000
    )
    assert changed


def _identity_items(db: OwnedTestDatabase) -> list[str]:
    return [
        row["item_uuid"]
        for row in sql(db, "SELECT item_uuid FROM upload_item_audio_identity ORDER BY rowid")
    ]


def test_a_row_deleted_at_the_top_does_not_hide_the_item_that_finishes_next(
    db: OwnedTestDatabase, root: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    compute = FakeCompute()
    compute.prints[b"ended"] = print_of(random_print(15), 260.0)
    y = stage_item(db, root, content=b"ended", progress_at=100)
    assert (
        make_worker(db, root, compute=compute, fingerprinter=FINGERPRINTER).process_one()
        == "review_ready"
    )
    (top,) = sql(db, "SELECT MAX(rowid) AS top FROM upload_item_audio_identity")
    assert top["top"] == _rowid(db, y)
    a, b, worker_a, worker_b = _two_checkers(db, root, random_print(16), compute=compute)
    pending = [worker_b]

    def y_ends_then_b_finishes() -> None:
        if pending:
            _cancel(db, y)
            assert pending.pop().process_one() == "review_ready"

    _between_report_and_finish(db, monkeypatch, y_ends_then_b_finishes)

    assert worker_a.process_one() == "review_ready"

    assert _matches(db, a) == [("staged_item", b["item_uuid"], "fingerprint")]


def test_an_ended_items_kept_row_is_never_a_match_and_goes_once_a_newer_row_is_written(
    db: OwnedTestDatabase, root: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    compute = FakeCompute()
    compute.prints[b"same"] = print_of(random_print(17), 200.0)
    worker = make_worker(db, root, compute=compute, fingerprinter=FINGERPRINTER)
    before = stage_item(db, root, content=b"same", progress_at=100)
    assert worker.process_one() == "review_ready"
    _cancel(db, before)
    assert _identity_items(db) == [before["item_uuid"]]
    a = stage_item(db, root, content=b"same", progress_at=5000)
    during = stage_item(db, root, content=b"same", progress_at=6000)
    pending = [make_worker(db, root, compute=compute, fingerprinter=FINGERPRINTER)]
    seen = []

    def during_finishes_then_ends() -> None:
        if pending:
            seen.append(pending.pop().process_one())
            seen.append(_identity_items(db))
            _cancel(db, during)
            seen.append(_identity_items(db))

    _between_report_and_finish(db, monkeypatch, during_finishes_then_ends)

    assert worker.process_one() == "review_ready"

    assert seen == ["review_ready", [during["item_uuid"]], [during["item_uuid"]]]
    assert _matches(db, a) == []
    assert _identity_items(db) == [a["item_uuid"]]


def test_the_second_look_is_driven_by_the_rowid_range(
    db: OwnedTestDatabase, root: Path, traced: list[list[str]], monkeypatch: pytest.MonkeyPatch
) -> None:
    owner = add_test_user(db, "waiting")
    fill_user(db, owner_id=owner, items=200)
    sql(db, "UPDATE upload_items SET state = 'review_ready' WHERE owner_id = ?", (owner,))
    sql(
        db,
        "INSERT INTO upload_item_audio_identity (owner_id, item_uuid, exact_state, exact_kind,"
        " exact_digest, sample_rate_hz, channels, bits_per_sample, computed_at, fp_state)"
        " SELECT owner_id, item_uuid, 'current', 'pcm_sha256', 'e' || substr(expected_sha256, 2),"
        " 44100, 2, 16, 0, 'unavailable' FROM upload_items WHERE owner_id = ?",
        (owner,),
    )
    stage_item(db, root, owner_id=owner, content=b"same", progress_at=10)

    def two_finish() -> None:
        for n in range(2):
            later = stage_item(
                db, root, owner_id=owner, content=f"later-{n}".encode(), state="review_ready"
            )
            sql(
                db,
                "INSERT INTO upload_item_audio_identity (owner_id, item_uuid, "
                "exact_state, exact_kind, exact_digest, computed_at, fp_state) VALUES (?, ?, "
                "'current', 'pcm_sha256', ?, 0, 'unavailable')",
                (owner, later["item_uuid"], exact_for(later["source"].read_bytes()).digest),
            )

    _between_report_and_finish(db, monkeypatch, two_finish)
    traced.clear()
    assert make_worker(db, root).process_one() == "review_ready"
    [newer] = [
        line
        for line in _finish_transaction(traced)
        if line.startswith("SELECT") and "rowid >" in line
    ]
    conn = sqlite3.connect(db.context.database_path)
    try:
        plan = [row[3] for row in conn.execute("EXPLAIN QUERY PLAN " + newer)]
        (above,) = conn.execute("SELECT COUNT(*) FROM (" + newer + ")").fetchone()
    finally:
        conn.close()

    assert above == 2
    assert plan[0].startswith("SEARCH i USING INTEGER PRIMARY KEY (rowid>"), plan
    assert not any("sqlite_autoindex_upload_item_audio_identity" in line for line in plan), plan
    assert not any(line.startswith("SCAN") for line in plan), plan


def test_an_items_identity_row_is_read_for_its_owner_only(
    db: OwnedTestDatabase, root: Path
) -> None:
    staged = stage_item(db, root, content=b"own")
    make_worker(db, root, compute=FakeCompute(), fingerprinter=FINGERPRINTER).process_one()
    stored = identity_row(db, staged)
    assert stored is not None
    assert (
        db.upload_item_identity_row(owner_id=db.owner_id, item_uuid=staged["item_uuid"]) == stored
    )
    other = add_test_user(db, "other")
    assert db.upload_item_identity_row(owner_id=other, item_uuid=staged["item_uuid"]) is None


# ── the fingerprint layer is compared in the helper process ────────────────

from app.services import duplicate_detection  # noqa: E402
from app.services.duplicate_detection import DuplicateMatch, TrackRef  # noqa: E402
from app.services.matching_helper import MatchingHelper, MatchingUnavailable  # noqa: E402
from app.services.upload_validation import CheckOutcome, duplicate_report_from_json  # noqa: E402
from app.services.work_pool import MatcherToken, WorkLevel, WorkPool  # noqa: E402


class _FakeHelper:
    """A helper that records its requests and the token's state at each, and
    either answers with ``found`` or raises ``raises``."""

    def __init__(
        self,
        token: MatcherToken,
        *,
        found: Sequence[DuplicateMatch] = (),
        raises: BaseException | None = None,
    ) -> None:
        self._token = token
        self.found = list(found)
        self.raises = raises
        self.requests: list[dict[str, object]] = []
        self.token_held: list[bool] = []

    def match(self, **request: object) -> list[DuplicateMatch]:
        self.requests.append(request)
        self.token_held.append(self._token.held)
        if self.raises is not None:
            raise self.raises
        return self.found


def _checked_in_a_slot(
    worker: UploadValidationWorker, pool: WorkPool, level: WorkLevel = WorkLevel.INTERACTIVE
) -> object:
    slot = pool.acquire(level, source="upload_check", should_stop=lambda: False, timeout_s=10)
    assert slot is not None
    try:
        return worker.process_one(level=level, slot=slot)
    finally:
        slot.release(finished=True)


def _helper_world(
    db: OwnedTestDatabase,
    root: Path,
    setup: CheckPool,
    helper: _FakeHelper | MatchingHelper,
) -> tuple[UploadValidationWorker, dict, str, str]:
    items = random_print(11)
    exact_copy = add_track(
        db,
        "/m/copy.flac",
        identity={
            "exact_state": "current",
            "exact_kind": "pcm_sha256",
            "exact_digest": exact_for(b"checked").digest,
            "sample_rate_hz": 44100,
            "channels": 2,
            "bits_per_sample": 16,
            "fp_state": "unavailable",
            "match_state": "current",
        },
    )
    print_copy = fp_track(db, "song", items=noisy(items, 1), duration=200.0)
    compute = FakeCompute()
    compute.prints[b"checked"] = print_of(items, 200.0)
    staged = stage_item(db, root, content=b"checked", progress_at=2000)
    worker = setup.worker(
        db, root, compute=compute, fingerprinter=FINGERPRINTER, matching_helper=helper
    )
    return worker, staged, exact_copy, print_copy


def test_an_upload_whose_print_matches_a_library_track_is_matched_in_the_helper_not_in_the_server(
    db: OwnedTestDatabase, root: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    setup = CheckPool(db, hard_maximum=2)
    helper = _FakeHelper(setup.pool.matcher_token)

    def refuse(*args: object, **kwargs: object) -> NoReturn:
        raise AssertionError("a print was compared in the server process")

    try:
        worker, staged, exact_copy, print_copy = _helper_world(db, root, setup, helper)
        helper.found = [DuplicateMatch(TrackRef(print_copy), "fingerprint", "strong", 0.95)]
        monkeypatch.setattr(duplicate_detection, "compare_fingerprints", refuse)

        assert _checked_in_a_slot(worker, setup.pool) == "review_ready"
    finally:
        setup.close()

    [request] = helper.requests
    assert helper.token_held == [True]
    assert request["owner_id"] == staged["owner_id"]
    assert request["staged"] == staged["item_uuid"]
    assert request["subject_print"] == print_of(
        random_print(11), 200.0
    )  # b"checked" in _helper_world
    assert request["params"] == EXPLICIT
    assert request["exclude"] == frozenset()
    assert request.get("include_waiting", True) is True
    assert [(m["ref"], m["id"], m["kind"]) for m in must(report_of(db, staged))["matches"]] == [
        ("library_track", exact_copy, "exact"),
        ("library_track", print_copy, "fingerprint"),
    ]
    assert must(report_of(db, staged))["fingerprint"]["subject_state"] == "current"


def test_the_second_look_still_compares_in_the_server_when_a_waiting_item_is_newer(
    db: OwnedTestDatabase, root: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    setup = CheckPool(db, hard_maximum=2)
    helper = _FakeHelper(setup.pool.matcher_token)
    items = random_print(12)
    compute = FakeCompute()
    compute.prints[b"first"] = print_of(items, 200.0)
    compute.prints[b"second"] = print_of(noisy(items, 2), 201.0)
    a = stage_item(db, root, content=b"first", progress_at=5000)
    b = stage_item(db, root, content=b"second", progress_at=6000)
    worker_a = setup.worker(
        db, root, compute=compute, fingerprinter=FINGERPRINTER, matching_helper=helper
    )
    worker_b = make_worker(db, root, compute=compute, fingerprinter=FINGERPRINTER)
    compared = []
    real_compare: Callable[..., FingerprintComparison | None] = (
        duplicate_detection.compare_fingerprints
    )

    def counting(*args: object, **kwargs: object) -> FingerprintComparison | None:
        compared.append(1)
        return real_compare(*args, **kwargs)

    monkeypatch.setattr(duplicate_detection, "compare_fingerprints", counting)
    _while_a_finishes(db, monkeypatch, worker_b)
    try:
        assert _checked_in_a_slot(worker_a, setup.pool) == "review_ready"
    finally:
        setup.close()

    assert compared == [1]  # the second look's one comparison; the helper answered nothing
    assert ("staged_item", b["item_uuid"], "fingerprint") in _matches(db, a)


# Reason: the test name alone is over the line limit
def test_a_request_the_helper_cannot_serve_stores_the_fingerprint_layer_as_failed_and_keeps_the_exact_matches(  # noqa: E501
    db: OwnedTestDatabase, root: Path
) -> None:
    setup = CheckPool(db, hard_maximum=2)
    helper = _FakeHelper(
        setup.pool.matcher_token, raises=MatchingUnavailable("the helper is not running")
    )
    worker, staged, exact_copy, _print_copy = _helper_world(db, root, setup, helper)
    try:
        assert _checked_in_a_slot(worker, setup.pool) == "review_ready"
    finally:
        setup.close()

    assert len(helper.requests) == 1 and helper.token_held == [True]
    assert helper.requests[0]["staged"] == staged["item_uuid"]
    stored = must(report_of(db, staged))
    assert stored["fingerprint"]["subject_state"] == "failed"
    assert [(m["ref"], m["id"], m["kind"]) for m in stored["matches"]] == [
        ("library_track", exact_copy, "exact")
    ]
    report = must(duplicate_report_from_json(item_row(db, staged)["duplicate_report"]))
    assert report.no_duplicates_found(layers=("exact", "fingerprint")) is False
    assert setup.pool.matcher_token.try_take()  # the token was given back
    setup.pool.matcher_token.release()


def test_a_busy_database_in_the_helper_is_retried_never_stored_as_a_failed_layer(
    db: OwnedTestDatabase, root: Path
) -> None:
    setup = CheckPool(db, hard_maximum=2)
    busy = MatchingUnavailable("the matching helper request failed")
    busy.__cause__ = sqlite3.OperationalError("database is locked")
    helper = _FakeHelper(setup.pool.matcher_token, raises=busy)
    worker, staged, _exact_copy, _print_copy = _helper_world(db, root, setup, helper)
    try:
        assert worker.process_one() == "busy"
        row = item_row(db, staged)
        assert (row["state"], row["lease_boot_id"], row["duplicate_report"]) == (
            "validating",
            None,
            None,
        )
        helper.raises = None
        assert worker.process_one() == "review_ready"
    finally:
        setup.close()

    assert must(report_of(db, staged))["fingerprint"]["subject_state"] == "current"


class _StoppedDuringTheComparison(_FakeHelper):
    """A helper whose request ends because the server stops: the stop is asked
    for first, then the closed helper answers unavailable."""

    def __init__(self, token: MatcherToken) -> None:
        super().__init__(token, raises=MatchingUnavailable("the matching helper is not running"))
        self.worker: UploadValidationWorker | None = None

    def match(self, **request: object) -> list[DuplicateMatch]:
        must(self.worker).request_stop()
        return super().match(**request)


def test_a_comparison_cut_by_a_stop_writes_nothing_and_the_item_is_checked_again(
    db: OwnedTestDatabase, root: Path
) -> None:
    setup = CheckPool(db, hard_maximum=2)
    helper = _StoppedDuringTheComparison(setup.pool.matcher_token)
    worker, staged, _exact_copy, _print_copy = _helper_world(db, root, setup, helper)
    helper.worker = worker
    try:
        outcome = worker.process_one()
    finally:
        setup.close()

    assert len(helper.requests) == 1
    assert outcome == CheckOutcome.INTERRUPTED
    row = item_row(db, staged)
    assert (row["state"], row["lease_boot_id"], row["duplicate_report"]) == (
        "validating",
        None,
        None,
    )


def test_at_one_core_and_budget_zero_an_interactive_check_is_served_by_the_helper(
    db: OwnedTestDatabase, root: Path
) -> None:
    setup = CheckPool(db, hard_maximum=1, budget=0)
    assert (setup.pool.hard_maximum, setup.pool.budget) == (1, 0)
    helper = _FakeHelper(setup.pool.matcher_token)
    worker, staged, _exact_copy, _print_copy = _helper_world(db, root, setup, helper)
    try:
        assert _checked_in_a_slot(worker, setup.pool) == "review_ready"
    finally:
        setup.close()

    assert len(helper.requests) == 1
    assert item_row(db, staged)["state"] == "review_ready"


def test_every_upload_checker_the_app_builds_holds_the_matching_helper(
    open_app_client: OpenAppClient,
) -> None:
    with open_app_client(env={"ENABLE_UPLOAD_VALIDATION_WORKER": "true"}) as client:
        helper = client.app.state.matching_helper
        workers = client.app.state.upload_validation_worker
        assert helper is not None and workers
        assert all(w._matching_helper is helper for w in workers)


# ── the owner's waiting identity rows are read only for the finder that needs them ──


def _reads_of_waiting_identity_rows(statements: list[list[str]]) -> list[str]:
    """The statements that select the owner's other items' identity rows in the waiting states."""
    return [
        line
        for s in statements
        for line in s
        if "FROM upload_item_audio_identity i JOIN upload_items u" in line
        and "i.item_uuid <> " in line
    ]


def _review_ready_beside(db: OwnedTestDatabase, root: Path, count: int) -> None:
    plain = make_worker(db, root, fingerprinter=FINGERPRINTER)
    for n in range(count):
        stage_item(db, root, content=b"waiting-%d" % n, progress_at=100 + n)
        assert plain.process_one() == "review_ready"


def test_a_check_with_the_matching_helper_reads_no_waiting_identity_rows(
    db: OwnedTestDatabase, root: Path, traced: list[list[str]]
) -> None:
    _review_ready_beside(db, root, 5)
    helper = _FakeHelper(WorkPool(hard_maximum=1, base_budget=1).matcher_token)
    items = random_print(13)
    exact_copy = add_track(
        db,
        "/m/copy.flac",
        identity={
            "exact_state": "current",
            "exact_kind": "pcm_sha256",
            "exact_digest": exact_for(b"checked").digest,
            "sample_rate_hz": 44100,
            "channels": 2,
            "bits_per_sample": 16,
            "fp_state": "unavailable",
            "match_state": "current",
        },
    )
    compute = FakeCompute()
    compute.prints[b"checked"] = print_of(items, 200.0)
    staged = stage_item(db, root, content=b"checked", progress_at=2000)
    worker = make_worker(
        db, root, compute=compute, fingerprinter=FINGERPRINTER, matching_helper=helper
    )
    traced.clear()

    assert worker.process_one() == "review_ready"

    assert _reads_of_waiting_identity_rows(traced) == []
    assert len(helper.requests) == 1
    report = must(report_of(db, staged))
    assert [(m["ref"], m["id"], m["kind"]) for m in report["matches"]] == [
        ("library_track", exact_copy, "exact")
    ]
    assert report["fingerprint"]["subject_state"] == "current"


def test_a_fast_item_reads_no_waiting_identity_rows(
    db: OwnedTestDatabase, root: Path, traced: list[list[str]]
) -> None:
    _review_ready_beside(db, root, 5)
    staged = stage_item(db, root, content=b"fast", progress_at=2000)
    sql(
        db,
        "UPDATE upload_batches SET auto_import = 1 WHERE owner_id = ? AND batch_uuid = ?",
        (staged["owner_id"], staged["batch_uuid"]),
    )
    sql(
        db,
        "UPDATE upload_items SET auto_import = 1 WHERE owner_id = ? AND item_uuid = ?",
        (staged["owner_id"], staged["item_uuid"]),
    )
    worker = make_worker(db, root, fingerprinter=FINGERPRINTER)
    traced.clear()

    worker.process_one()

    assert _reads_of_waiting_identity_rows(traced) == []
    assert must(report_of(db, staged))["fingerprint"]["subject_state"] == "not_run"


def test_a_check_without_the_matching_helper_still_reads_the_waiting_identity_rows(
    db: OwnedTestDatabase, root: Path, traced: list[list[str]]
) -> None:
    _review_ready_beside(db, root, 2)
    items = random_print(14)
    compute = FakeCompute()
    compute.prints[b"waiting-0"] = print_of(items, 200.0)
    compute.prints[b"later"] = print_of(items, 200.0)
    earlier = stage_item(db, root, content=b"waiting-0", progress_at=50)
    staged = stage_item(db, root, content=b"later", progress_at=2000)
    worker = make_worker(db, root, compute=compute, fingerprinter=FINGERPRINTER)
    assert worker.process_one() == "review_ready"
    traced.clear()

    assert worker.process_one() == "review_ready"

    assert len(_reads_of_waiting_identity_rows(traced)) == 1
    assert [(m["ref"], m["id"]) for m in must(report_of(db, staged))["matches"]] == [
        ("staged_item", earlier["item_uuid"])
    ]


# The two cases below run in this order. Building an app imports a fresh
# settings module that reads its own matcher settings; a check in a later test
# must read the settings that test pins, so the fresh module must not outlive
# the test that built it.


def test_an_app_built_by_a_test_reads_its_own_matcher_settings(configure_app: ConfigureApp) -> None:
    app_main = configure_app(env={"FP_POSSIBLE": "0.6"})

    assert app_main.settings.fp_possible == 0.6


def test_a_check_after_an_app_was_built_reads_the_matcher_settings_this_test_pinned(
    db: OwnedTestDatabase, root: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    params = pin_matcher_settings(monkeypatch, replace(EXPLICIT, possible=0.75))

    assert make_worker(db, root)._params == params
