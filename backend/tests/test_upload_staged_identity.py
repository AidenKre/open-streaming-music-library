"""``upload_item_audio_identity`` uses the audio identity column set and
serializer verbatim, plus a fingerprint blob column: the staged identity is
stored through that serializer and read back through ``identity_from_columns``
before use, and the duplicate report is stored as versioned JSON of refs
only."""

import json
from collections.abc import Callable
from pathlib import Path

import pytest

from app.database.core import FINGERPRINT_COLUMNS, IDENTITY_COLUMNS
from app.services.audio_identity import (
    AudioIdentity,
    ExactAudioHash,
    ExactUnavailable,
    FingerprintIdentity,
    FingerprintUnavailable,
)
from app.services.duplicate_detection import (
    DuplicateMatch,
    DuplicateReport,
    LayerCoverage,
    StagedRef,
    TrackRef,
)
from app.services.fingerprinter import pack_fingerprint
from app.services.upload_validation import (
    duplicate_report_from_json,
    duplicate_report_to_json,
    staged_identity_columns,
    staged_identity_from_row,
)
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_worker_fixtures import sql
from tests.rows import must
from tests.upload_validation_fixtures import (
    BOOT,
    detected,
    exact_for,
    identity_row,
    item_row,
    make_worker,
    report_of,
    stage_item,
)

ALL_COLUMNS = set(IDENTITY_COLUMNS) | set(FINGERPRINT_COLUMNS) | {"fp_failure_reason"}
EXACT = ExactAudioHash("pcm_sha256", "ab" * 32, 44100, 2, 16)
PRINT = FingerprintIdentity("current", "fpcalc", "chromaprint-2", 31.5, (1, 2, 3, 2**32 - 1))


def _identity(
    exact: ExactAudioHash | ExactUnavailable = EXACT,
    fingerprint: FingerprintUnavailable | FingerprintIdentity | None = None,
) -> AudioIdentity:
    return AudioIdentity(
        exact=exact, tool_versions="ffmpeg 8.1", computed_at=1700, fingerprint=fingerprint
    )


def test_without_a_fingerprinter_the_print_layer_is_stored_unavailable() -> None:
    columns = staged_identity_columns(_identity())

    assert set(columns) == ALL_COLUMNS
    assert columns["exact_state"] == "current"
    assert columns["exact_digest"] == "ab" * 32
    assert columns["fp_state"] == "unavailable"
    assert {k: columns[k] for k in FINGERPRINT_COLUMNS if k != "fp_state"} == dict.fromkeys(
        set(FINGERPRINT_COLUMNS) - {"fp_state"}
    )
    assert columns["fp_failure_reason"] is None


def test_a_print_that_could_not_be_made_is_stored_failed_with_its_reason() -> None:
    columns = staged_identity_columns(_identity(fingerprint=FingerprintUnavailable("timeout")))

    assert (columns["fp_state"], columns["fp_failure_reason"]) == ("failed", "timeout")
    assert columns["fp_data"] is None


def test_a_computed_print_is_stored_with_its_blob() -> None:
    columns = staged_identity_columns(_identity(fingerprint=PRINT))

    assert columns["fp_state"] == "current"
    assert columns["fp_data"] == pack_fingerprint(PRINT.items)
    assert (columns["fp_duration_s"], columns["fp_item_count"]) == (31.5, 4)
    assert columns["fp_failure_reason"] is None


@pytest.mark.parametrize(
    "identity, present",
    [
        (_identity(fingerprint=PRINT), True),
        (_identity(exact=ExactUnavailable("failed", "decode_error"), fingerprint=PRINT), True),
        (_identity(exact=ExactUnavailable("unsupported", None)), False),
        (
            _identity(
                fingerprint=FingerprintIdentity("too_short", "fpcalc", "chromaprint-2", None, ())
            ),
            True,
        ),
        (
            _identity(
                fingerprint=FingerprintIdentity(
                    "low_information", "fpcalc", "chromaprint-2", 9.0, (5,) * 4
                )
            ),
            True,
        ),
    ],
    ids=["current", "exact-failed", "unsupported", "too-short", "low-information"],
)
def test_the_stored_columns_read_back_to_the_same_identity(
    identity: AudioIdentity, present: bool
) -> None:
    assert staged_identity_from_row(staged_identity_columns(identity)) == identity


def test_a_stored_failed_print_reads_back_as_failed_not_unavailable() -> None:
    row = staged_identity_columns(_identity(fingerprint=FingerprintUnavailable("killed")))

    assert staged_identity_from_row(row).fingerprint == FingerprintUnavailable("killed")


def test_a_stored_unavailable_print_reads_back_as_not_computed() -> None:
    row = staged_identity_columns(_identity())

    assert staged_identity_from_row(row).fingerprint is None


@pytest.mark.parametrize(
    "damage",
    [
        {"fp_data": b"\x01\x02\x03"},  # not whole uint32 items (a malformed carried print)
        {"fp_duration_s": None},  # a current print without a duration
        {"fp_duration_s": 0.0},
        {"fp_backend": None},
    ],
    ids=["bad-blob", "no-duration", "zero-duration", "no-backend"],
)
def test_a_malformed_stored_print_reads_back_as_a_failed_print_not_an_error(
    damage: dict[str, object],
) -> None:
    row = {**staged_identity_columns(_identity(fingerprint=PRINT)), **damage}

    identity = staged_identity_from_row(row)

    assert identity.exact == EXACT
    assert identity.fingerprint == FingerprintUnavailable("output_error")


def test_a_malformed_exact_layer_is_an_error_the_caller_must_handle() -> None:
    row = {**staged_identity_columns(_identity()), "exact_digest": None}

    with pytest.raises(ValueError):
        staged_identity_from_row(row)


def _report() -> DuplicateReport:
    return DuplicateReport(
        exact=LayerCoverage("current", 2, 1, 3),
        fingerprint=LayerCoverage("unavailable", 0, 0, 0),
        matches=(
            DuplicateMatch(
                TrackRef("11111111-1111-4111-8111-111111111111"), "exact", "exact", None
            ),
            DuplicateMatch(
                StagedRef("22222222-2222-4222-8222-222222222222"), "fingerprint", "strong", 0.93
            ),
        ),
    )


def test_the_report_is_stored_as_versioned_json_of_refs_only() -> None:
    stored = json.loads(duplicate_report_to_json(_report()))

    assert stored == {
        "v": 1,
        "status": "complete",
        "exact": {
            "subject_state": "current",
            "library_pending": 2,
            "library_failed": 1,
            "library_not_comparable": 3,
        },
        "fingerprint": {
            "subject_state": "unavailable",
            "library_pending": 0,
            "library_failed": 0,
            "library_not_comparable": 0,
        },
        "matches": [
            {
                "ref": "library_track",
                "id": "11111111-1111-4111-8111-111111111111",
                "kind": "exact",
                "band": "exact",
                "score": None,
            },
            {
                "ref": "staged_item",
                "id": "22222222-2222-4222-8222-222222222222",
                "kind": "fingerprint",
                "band": "strong",
                "score": 0.93,
            },
        ],
    }


def test_the_stored_report_reads_back_to_the_same_report() -> None:
    assert duplicate_report_from_json(duplicate_report_to_json(_report())) == _report()


def test_a_check_that_failed_is_stored_as_failed_and_reads_back_as_none() -> None:
    stored = duplicate_report_to_json(None)

    assert json.loads(stored) == {
        "v": 1,
        "status": "failed",
        "exact": None,
        "fingerprint": None,
        "matches": [],
    }
    assert duplicate_report_from_json(stored) is None


def _stored(**changes: object) -> str:
    return json.dumps({**json.loads(duplicate_report_to_json(_report())), **changes})


@pytest.mark.parametrize(
    "make_text",
    [
        lambda: "not json",
        lambda: json.dumps({"v": 2, "status": "complete"}),
        lambda: _stored(
            matches=[
                {"ref": "elsewhere", "id": "x", "kind": "exact", "band": "exact", "score": None}
            ]
        ),
        lambda: _stored(status="maybe"),
    ],
    ids=["not-json", "unknown-version", "unknown-ref", "unknown-status"],
)
def test_a_report_in_an_unknown_shape_is_refused(make_text: Callable[[], str]) -> None:
    text = make_text()
    with pytest.raises(ValueError):
        duplicate_report_from_json(text)


# ── the newest identity row is never removed, so a running check's watermark holds ──

DAY = 86_400
NOW = 2_000_000_000
OLD = NOW - 30 * DAY
REPORT = '{"v":1,"status":"failed","exact":null,"fingerprint":null,"matches":[]}'
ROW_COLUMNS = {"exact_state": "failed", "computed_at": 1, "fp_state": "unavailable"}


def _plant_identity(db: OwnedTestDatabase, staged: dict, rowid: int) -> None:
    sql(
        db,
        "INSERT INTO upload_item_audio_identity (rowid, owner_id, item_uuid, "
        "exact_state, computed_at, fp_state) VALUES (?, ?, ?, 'failed', 1, 'unavailable')",
        (rowid, staged["owner_id"], staged["item_uuid"]),
    )


@pytest.mark.parametrize("source_present", [True, False])
def test_retrying_a_failed_item_that_holds_the_newest_identity_row_keeps_the_watermark(
    db: OwnedTestDatabase, music: Path, source_present: bool
) -> None:
    conflict = stage_item(db, music / ".uploads", state="duplicate_conflict")
    failed = stage_item(db, music / ".uploads", state="validating")
    sql(
        db,
        "UPDATE upload_items SET state = 'failed', error_code = 'probe_timeout', "
        "error_message = 'x', error_retryable = 1 WHERE owner_id = ? AND item_uuid = ?",
        (failed["owner_id"], failed["item_uuid"]),
    )
    _plant_identity(db, conflict, 50)
    _plant_identity(db, failed, 100)
    assert db.upload_identity_watermark() == 100

    outcome, _ = db.retry_upload_item(
        failed["item_uuid"],
        owner_id=failed["owner_id"],
        expected_review_version=0,
        source_checked=(str(failed["source"]), source_present),
        now=NOW,
    )

    assert outcome == ("validating" if source_present else "allocated")
    assert db.upload_identity_watermark() >= 100


def _retryable_failed_item(db: OwnedTestDatabase, music: Path) -> dict:
    failed = stage_item(db, music / ".uploads", state="validating")
    sql(
        db,
        "UPDATE upload_items SET state = 'failed', error_code = 'probe_timeout', "
        "error_message = 'x', error_retryable = 1 WHERE owner_id = ? AND item_uuid = ?",
        (failed["owner_id"], failed["item_uuid"]),
    )
    return failed


def _plant_exact_identity(db: OwnedTestDatabase, staged: dict, rowid: int, content: bytes) -> None:
    exact = exact_for(content)
    sql(
        db,
        "INSERT INTO upload_item_audio_identity (rowid, owner_id, item_uuid, "
        "exact_state, exact_kind, exact_digest, sample_rate_hz, channels, bits_per_sample, "
        "computed_at, tool_versions, fp_state) VALUES (?, ?, ?, 'current', ?, ?, ?, ?, ?, 1, "
        "'ffmpeg 8.1', 'unavailable')",
        (
            rowid,
            staged["owner_id"],
            staged["item_uuid"],
            exact.kind,
            exact.digest,
            exact.sample_rate_hz,
            exact.channels,
            exact.bits_per_sample,
        ),
    )


@pytest.mark.parametrize(
    "source_present, retried_state", [(True, "validating"), (False, "allocated")]
)
def test_the_kept_identity_row_of_a_retried_item_is_never_a_match_for_another_check(
    db: OwnedTestDatabase, music: Path, source_present: bool, retried_state: str
) -> None:
    waiting = stage_item(db, music / ".uploads", state="review_ready")
    checked = stage_item(db, music / ".uploads", state="validating")
    retried = _retryable_failed_item(db, music)
    _plant_exact_identity(db, waiting, 50, b"audio-A")
    _plant_exact_identity(db, retried, 100, b"audio-A")

    outcome, _ = db.retry_upload_item(
        retried["item_uuid"],
        owner_id=retried["owner_id"],
        expected_review_version=0,
        source_checked=(str(retried["source"]), source_present),
        now=NOW,
    )
    assert outcome == retried_state
    assert identity_row(db, retried) is not None  # the newest row is kept

    make_worker(db, music / ".uploads").process_one()

    assert item_row(db, checked)["state"] == "review_ready"
    staged = [m["id"] for m in must(report_of(db, checked))["matches"] if m["ref"] == "staged_item"]
    assert staged == [waiting["item_uuid"]]


def test_a_retry_with_no_look_at_the_file_of_a_failed_item_is_a_conflict(
    db: OwnedTestDatabase, music: Path
) -> None:
    failed = _retryable_failed_item(db, music)

    outcome, _ = db.retry_upload_item(
        failed["item_uuid"],
        owner_id=failed["owner_id"],
        expected_review_version=0,
        source_checked=None,
        now=NOW,
    )

    assert outcome == "version_conflict"
    row = item_row(db, failed)
    assert (row["state"], row["review_version"]) == ("failed", 0)


def _old_ended_item(db: OwnedTestDatabase, music: Path) -> dict:
    staged = stage_item(db, music / ".uploads", state="review_ready", progress_at=0)
    owner, item = staged["owner_id"], staged["item_uuid"]
    staged["source"].unlink()
    staged["source"].parent.rmdir()
    sql(
        db,
        "UPDATE upload_items SET state = 'cancelled', source_path = NULL, updated_at = ?"
        " WHERE owner_id = ? AND item_uuid = ?",
        (OLD, owner, item),
    )
    sql(
        db,
        "UPDATE upload_batches SET updated_at = ? WHERE owner_id = ? AND batch_uuid = ?",
        (OLD, owner, staged["batch_uuid"]),
    )
    sql(
        db, "DELETE FROM storage_reservations WHERE owner_id = ? AND subject_ref = ?", (owner, item)
    )
    return staged


def test_a_batch_holding_the_newest_identity_row_is_pruned_only_after_a_later_check_finishes(
    db: OwnedTestDatabase, music: Path
) -> None:
    waiting = stage_item(db, music / ".uploads", state="review_ready")
    ended = _old_ended_item(db, music)
    _plant_identity(db, waiting, 50)
    _plant_identity(db, ended, 100)
    prune = {
        "owner_id": ended["owner_id"],
        "batch_uuid": ended["batch_uuid"],
        "updated_before": OLD,
    }

    assert db.prune_upload_batch(**prune) is False
    assert db.upload_identity_watermark() == 100

    checked = stage_item(db, music / ".uploads", state="validating", lease=BOOT)
    assert db.finish_upload_validation(
        owner_id=checked["owner_id"],
        item_uuid=checked["item_uuid"],
        boot_id=BOOT,
        review_version=0,
        detected_metadata=json.dumps(detected()),
        identity_columns=ROW_COLUMNS,
        check=lambda conn, own, newer: REPORT,
        watermark=100,
        now=NOW,
    )

    assert db.upload_identity_watermark() > 100
    assert db.prune_upload_batch(**prune) is True
    assert (
        sql(
            db,
            "SELECT 1 FROM upload_batches WHERE owner_id = ? AND batch_uuid = ?",
            (ended["owner_id"], ended["batch_uuid"]),
        )
        == []
    )
