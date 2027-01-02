"""The fingerprint layer in the identity queue.

Layer ownership of the row's single attempts / next_attempt_at columns:
while the exact layer is pending they are the exact layer's; once it is
settled (current or unsupported) they are the fingerprint layer's. So:

- fingerprint work is queued only when the worker has a fingerprinter
  (``fingerprint=True``), the exact layer is current or unsupported, and the
  row is due;
- a failed exact layer (the file could not be read) holds its own failure
  in those columns, and the fingerprint waits for the exact layer to be
  revived; it is never queued (no spin);
- matching is never held back by a fingerprint backoff.
"""

from pathlib import Path

import pytest

from app.database import ANY_OWNER
from app.services.fingerprinter import RawFingerprint, pack_fingerprint
from tests.database_fixtures import OwnedTestDatabase
from tests.fingerprint_fixtures import ALGO, BASE, noisy, pin_matcher_settings
from tests.identity_worker_fakes import FakeFingerprinter, make_worker
from tests.identity_worker_fixtures import add_journal, add_track, sql
from tests.rows import must
from tests.upload_commit_fixtures import make_commit_worker
from tests.upload_publish_fixtures import identity_of, library_track, make_publisher
from tests.upload_validation_fixtures import make_worker as make_checker
from tests.upload_validation_fixtures import stage_item

NOW = 1_800_000_000


def _next(
    db: OwnedTestDatabase,
    now: int = NOW,
    *,
    fingerprint: bool = True,
    skip: dict[str, int] | None = None,
) -> str | None:
    return db.next_identity_work(now, skip=skip or {}, owner_id=ANY_OWNER, fingerprint=fingerprint)


@pytest.mark.parametrize("exact", ["current", "unsupported"])
def test_a_pending_fingerprint_of_a_settled_track_is_work_with_a_fingerprinter(
    db: OwnedTestDatabase, exact: str
) -> None:
    uuid_id = add_track(
        db,
        "/m/1.flac",
        identity={"exact_state": exact, "fp_state": "pending", "match_state": "current"},
    )
    assert _next(db) == uuid_id


def test_without_a_fingerprinter_a_pending_fingerprint_is_not_work(db: OwnedTestDatabase) -> None:
    add_track(
        db,
        "/m/1.flac",
        identity={"exact_state": "current", "fp_state": "pending", "match_state": "current"},
    )
    assert _next(db, fingerprint=False) is None


def test_a_pending_fingerprint_waits_for_its_exact_layer_to_be_settled(
    db: OwnedTestDatabase,
) -> None:
    add_track(
        db,
        "/m/1.flac",
        identity={
            "exact_state": "pending",
            "fp_state": "pending",
            "match_state": "pending",
            "next_attempt_at": NOW + 60,
            "attempts": 1,
        },
    )
    assert _next(db) is None


def test_a_failed_exact_layer_never_queues_its_fingerprint(db: OwnedTestDatabase) -> None:
    add_track(
        db,
        "/m/1.flac",
        identity={
            "exact_state": "failed",
            "fp_state": "pending",
            "match_state": "current",
            "attempts": 3,
            "failure_reason": "decode_error",
        },
    )
    assert _next(db) is None
    assert _next(db, NOW + 10**7) is None


def test_a_fingerprint_in_backoff_waits_until_it_is_due(db: OwnedTestDatabase) -> None:
    uuid_id = add_track(
        db,
        "/m/1.flac",
        identity={
            "exact_state": "current",
            "fp_state": "pending",
            "match_state": "current",
            "attempts": 1,
            "next_attempt_at": NOW + 60,
        },
    )
    assert _next(db, NOW + 59) is None
    assert _next(db, NOW + 60) == uuid_id


@pytest.mark.parametrize("fingerprint", [True, False])
def test_a_fingerprint_backoff_never_holds_back_matching(
    db: OwnedTestDatabase, fingerprint: bool
) -> None:
    uuid_id = add_track(
        db,
        "/m/1.flac",
        identity={
            "exact_state": "current",
            "fp_state": "pending",
            "match_state": "pending",
            "attempts": 2,
            "next_attempt_at": NOW + 3600,
        },
    )
    assert _next(db, fingerprint=fingerprint) == uuid_id


def test_an_exact_backoff_still_holds_back_its_match(db: OwnedTestDatabase) -> None:
    add_track(
        db,
        "/m/1.flac",
        identity={
            "exact_state": "pending",
            "fp_state": "unavailable",
            "match_state": "pending",
            "attempts": 1,
            "next_attempt_at": NOW + 60,
        },
    )
    assert _next(db) is None


@pytest.mark.parametrize(
    "fp_state", ["current", "too_short", "low_information", "failed", "unavailable"]
)
def test_a_settled_fingerprint_is_not_work(db: OwnedTestDatabase, fp_state: str) -> None:
    add_track(
        db,
        "/m/1.flac",
        identity={"exact_state": "current", "fp_state": fp_state, "match_state": "current"},
    )
    assert _next(db) is None


def test_fingerprint_work_with_a_file_operation_in_flight_is_skipped(db: OwnedTestDatabase) -> None:
    uuid_id = add_track(
        db,
        "/m/1.flac",
        identity={"exact_state": "current", "fp_state": "pending", "match_state": "current"},
    )
    add_journal(db, uuid_id)
    assert _next(db) is None


def test_fingerprint_work_follows_priority_then_row_order(db: OwnedTestDatabase) -> None:
    backfill = add_track(
        db,
        "/m/1.flac",
        identity={
            "exact_state": "current",
            "fp_state": "pending",
            "match_state": "current",
            "priority": 1,
        },
    )
    new = add_track(db, "/m/2.flac", identity={"priority": 0})
    assert _next(db) == new
    sql(
        db,
        "UPDATE track_audio_identity SET exact_state = 'current', match_state = 'current', "
        "fp_state = 'too_short' WHERE uuid_id = ?",
        (new,),
    )
    assert _next(db) == backfill


# --- the subject read gives the fingerprint step what it needs ----------------------------------


def test_the_subject_read_has_the_fingerprint_columns_and_the_known_duration(
    db: OwnedTestDatabase,
) -> None:
    uuid_id = add_track(
        db,
        "/m/1.flac",
        identity={
            "exact_state": "current",
            "fp_state": "pending",
            "fp_algorithm": "chromaprint-1",
            "next_attempt_at": NOW - 5,
        },
    )
    sql(db, "UPDATE trackmetadata SET duration = 183.5 WHERE uuid_id = ?", (uuid_id,))
    subject = must(db.get_identity_subject(uuid_id, owner_id=ANY_OWNER))
    assert (
        subject["fp_state"],
        subject["fp_algorithm"],
        subject["next_attempt_at"],
        subject["duration"],
    ) == ("pending", "chromaprint-1", NOW - 5, 183.5)


def test_an_unknown_duration_reads_as_none(db: OwnedTestDatabase) -> None:
    uuid_id = add_track(db, "/m/1.flac")
    assert must(db.get_identity_subject(uuid_id, owner_id=ANY_OWNER))["duration"] is None


# --- a near copy imported without review is found by the worker after the import -----------------


def test_the_worker_pairs_a_fast_imports_near_copy_with_the_library_track_after_the_import(
    db: OwnedTestDatabase, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    pin_matcher_settings(monkeypatch)
    music = tmp_path / "music"
    (music / ".uploads").mkdir(parents=True)
    # A library track with other audio bytes and a stored print: only the
    # fingerprint layer can pair it with the imported file.
    library = library_track(
        db,
        music,
        b"other audio",
        identity={"exact_state": "current", "fp_state": "current", "fp_algorithm": ALGO},
    )
    sql(
        db,
        "INSERT INTO track_audio_fingerprint (uuid_id, backend, algorithm, "
        "duration_s, item_count, data) VALUES (?, 'fpcalc', ?, 200.0, ?, ?)",
        (library, ALGO, len(BASE), pack_fingerprint(BASE)),
    )
    sql(
        db,
        "UPDATE trackmetadata SET title = 'Other', artist = 'Someone' WHERE uuid_id = ?",
        (library,),
    )

    # An auto import item as the real path makes it: the checker computes no print, so the
    # staged row says "unavailable"; the importer then publishes it as a library track.
    staged = stage_item(db, music / ".uploads", content=b"fast")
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
    assert make_checker(db, music / ".uploads").process_one() == "committing"
    [staged_identity] = sql(
        db,
        "SELECT fp_state FROM upload_item_audio_identity WHERE item_uuid = ?",
        (staged["item_uuid"],),
    )
    assert staged_identity["fp_state"] == "unavailable"
    importer = make_commit_worker(
        db, music, after_prepared=make_publisher(db, music, fingerprinter_present=True)
    )
    for _ in range(10):
        if importer.process_one() == "idle":
            break
    [item] = sql(
        db,
        "SELECT state, result_track_uuid FROM upload_items WHERE item_uuid = ?",
        (staged["item_uuid"],),
    )
    assert item["state"] == "imported"
    track = item["result_track_uuid"]

    assert identity_of(db, track)["fp_state"] == "pending"
    assert _next(db) == track
    assert sql(db, "SELECT * FROM track_duplicate_candidates") == []

    near_copy = RawFingerprint(noisy(BASE, 4), 200.0)
    fingerprinter = FakeFingerprinter()
    fingerprinter.results = [near_copy]
    worker = make_worker(db, fingerprinter=fingerprinter, matcher_version="matcher-v1")
    for _ in range(10):
        if worker.process_one().outcome == "idle":
            break

    [pair] = sql(db, "SELECT * FROM track_duplicate_candidates")
    assert {pair["uuid_a"], pair["uuid_b"]} == {track, library}
    assert (pair["kind"], pair["status"]) == ("fingerprint", "open")
