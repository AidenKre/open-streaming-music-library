"""Every transition of an upload item, and every change of its error, moves its
batch's ``updated_at`` in the same write: the app reads a batch's items again
when the batch's summary changed, also when its state counts stayed the same
(one item forward while another goes back, an item that fails and returns, a
changed error in the same state). The cases are the item writers of
``app/database/uploads.py``, one per transition each of them makes.

Rows are seeded with plain SQL, which leaves the batch's ``updated_at`` at its
seeded value; each case then runs one writer at ``NOW``."""

import hashlib
import json
import uuid
from collections.abc import Callable
from pathlib import Path

import pytest

from app.core.storage_purposes import UPLOAD_RECEIVE, UPLOAD_SOURCE
from app.core.upload_check import UploadCheckResult
from app.library import Library
from app.models.uploads import CommitRequest, ResolveDuplicateOperation, ResolveDuplicateRequest
from app.services import upload_commit
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_worker_fixtures import sql
from tests.upload_commit_fixtures import accept, journal, library_root
from tests.upload_publish_fixtures import library_track, make_publisher, prepared_commit
from tests.upload_validation_fixtures import BOOT, DEAD_BOOT, detected, stage_item

SEEDED = 100
_Case = Callable[[OwnedTestDatabase, Path], tuple[dict, str]]
NOW = 1_700_000_000
REPORT = '{"v":1,"status":"failed","exact":null,"fingerprint":null,"matches":[]}'


def _item(db: OwnedTestDatabase, music: Path, state: str, **columns: object) -> dict:
    """A staged item in ``state`` (and its batch at ``SEEDED``), the given columns set."""
    # A failed row needs its error in the same write.
    seeded = "validating" if state == "failed" else state
    staged = stage_item(db, music / ".uploads", state=seeded, batch_created_at=SEEDED)
    if state == "failed":
        columns = {"state": "failed", "error_code": "probe_failed", **columns}
    if state == "review_ready":
        columns.setdefault("detected_metadata", json.dumps(detected()))
        columns.setdefault("kind", "audio")
        columns.setdefault("duplicate_report", REPORT)
    if columns:
        names = ", ".join(f"{k} = ?" for k in columns)
        sql(
            db,
            f"UPDATE upload_items SET {names} WHERE owner_id = ? AND item_uuid = ?",
            (*columns.values(), staged["owner_id"], staged["item_uuid"]),
        )
    return staged


def _batch_updated_at(db: OwnedTestDatabase, staged: dict) -> int:
    [row] = sql(
        db,
        "SELECT updated_at FROM upload_batches WHERE owner_id = ? AND batch_uuid = ?",
        (staged["owner_id"], staged["batch_uuid"]),
    )
    return row["updated_at"]


def _state(db: OwnedTestDatabase, staged: dict) -> str:
    [row] = sql(
        db,
        "SELECT state FROM upload_items WHERE owner_id = ? AND item_uuid = ?",
        (staged["owner_id"], staged["item_uuid"]),
    )
    return row["state"]


def _source_reservation(db: OwnedTestDatabase, staged: dict) -> int:
    [row] = sql(
        db,
        "SELECT id FROM storage_reservations WHERE owner_id = ? AND subject_ref = ?",
        (staged["owner_id"], staged["item_uuid"]),
    )
    return row["id"]


def _sha(staged: dict) -> str:
    return hashlib.sha256(staged["source"].read_bytes()).hexdigest()


# ── the validation worker ────────────────────────────────────────────────────


def _finish_validation(db: OwnedTestDatabase, music: Path) -> tuple[dict, str]:
    s = _item(db, music, "validating", lease_boot_id=BOOT)
    assert db.finish_upload_validation(
        owner_id=s["owner_id"],
        item_uuid=s["item_uuid"],
        boot_id=BOOT,
        review_version=0,
        detected_metadata=json.dumps(detected()),
        identity_columns=None,
        check=lambda conn, own, newer: UploadCheckResult(REPORT, complete=False, exact_copies=()),
        watermark=0,
        now=NOW,
    )
    return s, "review_ready"


def _fail_validation(db: OwnedTestDatabase, music: Path) -> tuple[dict, str]:
    s = _item(db, music, "validating", lease_boot_id=BOOT)
    assert (
        db.fail_upload_validation(
            owner_id=s["owner_id"],
            item_uuid=s["item_uuid"],
            boot_id=BOOT,
            review_version=0,
            error_code="probe_failed",
            error_message="x",
            error_retryable=False,
            now=NOW,
        )
        is not None
    )
    return s, "failed"


def _finish_expansion(db: OwnedTestDatabase, music: Path) -> tuple[dict, str]:
    s = _item(db, music, "validating", lease_boot_id=BOOT, kind="zip")
    assert (
        db.finish_upload_expansion(
            owner_id=s["owner_id"],
            item_uuid=s["item_uuid"],
            boot_id=BOOT,
            review_version=0,
            staged=[],
            reservation_id=_source_reservation(db, s),
            source_purpose=UPLOAD_SOURCE,
            now=NOW,
        )
        is not False
    )
    return s, "expanded"


# ── a transfer ───────────────────────────────────────────────────────────────


def _begin_receipt(db: OwnedTestDatabase, music: Path) -> tuple[dict, str]:
    s = _item(db, music, "allocated", source_path=None, received_bytes=0, received_sha256=None)
    assert db.begin_upload_receipt(
        s["item_uuid"], owner_id=s["owner_id"], boot_id=BOOT, part_path="part", now=NOW
    )
    return s, "receiving"


def _complete_receipt(db: OwnedTestDatabase, music: Path) -> tuple[dict, str]:
    s = _item(db, music, "receiving", lease_boot_id=BOOT, part_path="part", source_path=None)
    assert db.complete_upload_receipt(
        s["item_uuid"],
        owner_id=s["owner_id"],
        boot_id=BOOT,
        part_path="part",
        source_path=str(s["source"]),
        received_bytes=s["source"].stat().st_size,
        received_sha256=_sha(s),
        reservation_id=_source_reservation(db, s),
        settled_purpose=UPLOAD_SOURCE,
        now=NOW,
    )
    return s, "validating"


def _end_receipt(to_state: str) -> _Case:
    def run(db: OwnedTestDatabase, music: Path) -> tuple[dict, str]:
        s = _item(db, music, "receiving", lease_boot_id=BOOT, part_path="part", source_path=None)
        assert db.end_upload_receipt(
            s["item_uuid"],
            owner_id=s["owner_id"],
            boot_id=BOOT,
            part_path="part",
            to_state=to_state,
            error_code="upload_write_failed",
            error_message="x",
            error_retryable=to_state == "allocated",
            now=NOW,
        )
        return s, to_state

    return run


def _advance_dead_receipt(db: OwnedTestDatabase, music: Path) -> tuple[dict, str]:
    s = _item(db, music, "receiving", lease_boot_id=DEAD_BOOT, part_path="part", source_path=None)
    assert db.advance_dead_upload_receipt(
        owner_id=s["owner_id"],
        item_uuid=s["item_uuid"],
        boot_id=BOOT,
        source_path=str(s["source"]),
        received_bytes=s["source"].stat().st_size,
        received_sha256=_sha(s),
        receive_purpose=UPLOAD_RECEIVE,
        settled_purpose=UPLOAD_SOURCE,
        now=NOW,
    )
    return s, "validating"


def _return_dead_receipt(db: OwnedTestDatabase, music: Path) -> tuple[dict, str]:
    s = _item(db, music, "receiving", lease_boot_id=DEAD_BOOT, part_path="part", source_path=None)
    assert db.return_dead_upload_receipt(
        owner_id=s["owner_id"],
        item_uuid=s["item_uuid"],
        boot_id=BOOT,
        receive_purpose=UPLOAD_RECEIVE,
        error_code="upload_interrupted",
        error_message="x",
        now=NOW,
    )
    return s, "allocated"


def _fail_dead_receipt(db: OwnedTestDatabase, music: Path) -> tuple[dict, str]:
    s = _item(db, music, "receiving", lease_boot_id=DEAD_BOOT, part_path="part", source_path=None)
    assert db.fail_dead_upload_receipt(
        owner_id=s["owner_id"],
        item_uuid=s["item_uuid"],
        boot_id=BOOT,
        error_code="upload_cleanup_failed",
        error_message="x",
        now=NOW,
    )
    return s, "failed"


# ── the user's actions ───────────────────────────────────────────────────────


def _cancel(from_state: str) -> _Case:
    def run(db: OwnedTestDatabase, music: Path) -> tuple[dict, str]:
        columns = {"lease_boot_id": BOOT} if from_state in ("receiving", "validating") else {}
        s = _item(db, music, from_state, **columns)
        changed, _row, _children = db.cancel_upload_item(
            s["item_uuid"], owner_id=s["owner_id"], from_states=[from_state], now=NOW
        )
        assert changed
        return s, "cancelled"

    return run


def _retry(from_state: str, *, source_present: bool, to_state: str) -> _Case:
    def run(db: OwnedTestDatabase, music: Path) -> tuple[dict, str]:
        columns = {"error_retryable": 1} if from_state == "failed" else {}
        s = _item(db, music, from_state, **columns)
        outcome, _row = db.retry_upload_item(
            s["item_uuid"],
            owner_id=s["owner_id"],
            expected_review_version=0,
            source_checked=(
                db.get_upload_item_source_path(s["item_uuid"], owner_id=s["owner_id"]),
                source_present,
            ),
            now=NOW,
        )
        assert outcome == to_state
        return s, to_state

    return run


def _accept_commit(db: OwnedTestDatabase, music: Path) -> tuple[dict, str]:
    s = _item(db, music, "review_ready")
    request = CommitRequest.model_validate(
        {
            "operation_uuid": str(uuid.uuid4()),
            "base_review_version": 0,
            "edits": {},
            "write_tags": False,
            "acknowledged_duplicates": {"library_tracks": [], "staged_items": []},
        }
    )
    status, _row = upload_commit.accept(
        Library(db, s["owner_id"]),
        request,
        s["item_uuid"],
        uploads_root=music / ".uploads",
        now=NOW,
    )
    assert status == 202
    return s, "committing"


def _resolve(from_state: str) -> _Case:
    def run(db: OwnedTestDatabase, music: Path) -> tuple[dict, str]:
        s = _item(db, music, from_state)
        track = library_track(db, music, owner_id=s["owner_id"])
        request = ResolveDuplicateRequest(
            operation_uuid=uuid.uuid4(),
            expected_review_version=0,
            existing_track_uuid=uuid.UUID(track),
        )
        outcome, _row = db.resolve_upload_duplicate(
            s["item_uuid"],
            owner_id=s["owner_id"],
            request_model=ResolveDuplicateOperation(item_uuid=s["item_uuid"], request=request),
            decide=lambda row, is_live, imported_track_of: (track, "exact"),
            now=NOW,
        )
        assert outcome == "resolved"
        return s, "duplicate"

    return run


# ── the janitor ──────────────────────────────────────────────────────────────


def _expire(from_state: str) -> _Case:
    def run(db: OwnedTestDatabase, music: Path) -> tuple[dict, str]:
        columns = {"source_path": None} if from_state == "allocated" else {}
        s = _item(db, music, from_state, progress_at=1, **columns)
        assert db.expire_upload_item(
            s["item_uuid"],
            owner_id=s["owner_id"],
            from_state=from_state,
            progress_before=NOW,
            now=NOW,
        )
        return s, "expired"

    return run


# ── the commit worker and the publisher ──────────────────────────────────────


def _committing(db: OwnedTestDatabase, music: Path) -> dict:
    s = _item(db, music, "review_ready")
    return accept(db, s, lease=BOOT)


def _fail_commit(item_state: str) -> _Case:
    def run(db: OwnedTestDatabase, music: Path) -> tuple[dict, str]:
        c = _committing(db, music)
        assert db.fail_upload_commit(
            owner_id=c["owner_id"],
            operation_uuid=c["op"],
            boot_id=BOOT,
            error_code="upload_library_changed",
            error_message="x",
            item_state=item_state,
            reservation_id=None,
            now=NOW,
        )
        return c, item_state

    return run


def _prepared(db: OwnedTestDatabase, music: Path) -> dict:
    s = _item(db, music, "review_ready")
    return prepared_commit(db, music, staged=s)


def _record_conflict(db: OwnedTestDatabase, music: Path) -> tuple[dict, str]:
    c = _prepared(db, music)
    assert db.record_upload_commit_conflict(
        owner_id=c["owner_id"], operation_uuid=c["op"], track_uuids=[str(uuid.uuid4())], now=NOW
    )
    return c, "duplicate_conflict"


def _fail_publish(db: OwnedTestDatabase, music: Path) -> tuple[dict, str]:
    c = _prepared(db, music)
    assert db.fail_upload_publish(
        owner_id=c["owner_id"],
        operation_uuid=c["op"],
        error_code="upload_commit_failed",
        error_message="x",
        now=NOW,
    )
    return c, "review_ready"


def _publish(db: OwnedTestDatabase, music: Path) -> tuple[dict, str]:
    c = _prepared(db, music)
    final = library_root(db, music, c["owner_id"]) / f"{c['track']}.flac"
    sql(
        db,
        "UPDATE upload_commit_journal SET final_path = ? WHERE owner_id = ? AND operation_uuid = ?",
        (str(final), c["owner_id"], c["op"]),
    )
    c["work"].write_bytes(c["source"].read_bytes())
    outcome = make_publisher(db, music, clock=lambda: NOW)(journal(db, c))
    assert outcome == "imported", outcome
    return c, "imported"


CASES = {
    "validation: validating -> review_ready": _finish_validation,
    "validation: validating -> failed": _fail_validation,
    "expansion: validating -> expanded": _finish_expansion,
    "receipt: allocated -> receiving": _begin_receipt,
    "receipt: receiving -> validating": _complete_receipt,
    "receipt: receiving -> failed": _end_receipt("failed"),
    "receipt: receiving -> allocated": _end_receipt("allocated"),
    "dead receipt: receiving -> validating": _advance_dead_receipt,
    "dead receipt: receiving -> allocated": _return_dead_receipt,
    "dead receipt: receiving -> failed": _fail_dead_receipt,
    **{
        f"cancel: {s} -> cancelled": _cancel(s)
        for s in (
            "allocated",
            "receiving",
            "validating",
            "review_ready",
            "duplicate_conflict",
            "failed",
        )
    },
    "retry: failed -> validating": _retry("failed", source_present=True, to_state="validating"),
    "retry: failed -> allocated": _retry("failed", source_present=False, to_state="allocated"),
    "retry: duplicate_conflict -> validating": _retry(
        "duplicate_conflict", source_present=True, to_state="validating"
    ),
    "commit: review_ready -> committing": _accept_commit,
    "resolve: review_ready -> duplicate": _resolve("review_ready"),
    "resolve: duplicate_conflict -> duplicate": _resolve("duplicate_conflict"),
    **{
        f"janitor: {s} -> expired": _expire(s)
        for s in ("allocated", "review_ready", "duplicate_conflict", "failed")
    },
    "commit failed: committing -> review_ready": _fail_commit("review_ready"),
    "commit failed: committing -> failed": _fail_commit("failed"),
    "commit conflict: committing -> duplicate_conflict": _record_conflict,
    "publish failed: committing -> review_ready": _fail_publish,
    "publish: committing -> imported": _publish,
}


@pytest.mark.parametrize("case", list(CASES))
def test_every_item_transition_moves_its_batch(
    db: OwnedTestDatabase, music: Path, case: str
) -> None:
    staged, to_state = CASES[case](db, music)
    assert _state(db, staged) == to_state
    assert _batch_updated_at(db, staged) == NOW, case
