"""Free disk space is reserved and checked before transfer, extraction and
commit, with a configurable floor.

A commit's work copy is a second copy of a counted file: it does not count
toward the owner's limit, and the commit itself is admitted against the
free-disk floor only, so a limit filled by received files does not refuse an
import."""

from pathlib import Path

import pytest

from app.core.storage_limit import StorageLimitKind
from app.services.storage_ledger import (
    UPLOAD_RECEIVE,
    UPLOAD_SOURCE,
    UPLOAD_WORK_RESERVE,
    InsufficientStorage,
    StorageLedger,
)
from app.services.upload_commit import IMPORT_TAG_WRITE_HEADROOM_BYTES, UploadCommitWorker
from tests.database_fixtures import OwnedTestDatabase
from tests.owned_database import add_test_user
from tests.upload_commit_fixtures import (
    accept,
    make_commit_worker,
    make_ledger,
    ready_item,
    reservations,
)
from tests.upload_publish_fixtures import make_publisher
from tests.upload_validation_fixtures import item_row

SIZE = 100


def _limit(db: OwnedTestDatabase, owner_id: int, nbytes: int) -> None:
    """The user's own storage limit."""
    db.set_storage_limit(StorageLimitKind.BYTES, nbytes, owner_id=owner_id)


def _received(
    db: OwnedTestDatabase, music: Path, n: int, *, owner_id: int | None = None, first: int = 0
) -> list[dict]:
    """``n`` received files of SIZE bytes each (distinct content), counted as upload_source."""
    return [
        ready_item(
            db, music / ".uploads", owner_id=owner_id, content=bytes([65 + first + i]) * SIZE
        )
        for i in range(n)
    ]


def _next_receipt_refused(ledger: StorageLedger, owner_id: int) -> str:
    with pytest.raises(InsufficientStorage) as refused:
        ledger.check(owner_id=owner_id, purpose=UPLOAD_RECEIVE, nbytes=SIZE)
    return refused.value.code


def _next_receipt_refused_by(ledger: StorageLedger, owner_id: int, nbytes: int) -> str:
    with pytest.raises(InsufficientStorage) as refused:
        ledger.check(owner_id=owner_id, purpose=UPLOAD_RECEIVE, nbytes=nbytes)
    return refused.value.code


def _worker(db: OwnedTestDatabase, music: Path, ledger: StorageLedger) -> UploadCommitWorker:
    return make_commit_worker(db, music, ledger=ledger, after_prepared=make_publisher(db, music))


def test_a_full_storage_limit_still_lets_a_received_file_be_imported(
    db: OwnedTestDatabase, music: Path
) -> None:
    _limit(db, db.owner_id, 3 * SIZE + SIZE // 2)
    ledger = make_ledger(db, music)
    staged = _received(db, music, 3)
    assert _next_receipt_refused(ledger, db.owner_id) == "storage_limit_exceeded"

    commit = accept(db, staged[0])
    assert _worker(db, music, ledger).process_one() == "imported"

    assert item_row(db, commit)["state"] == "imported"
    # Published: the source and the work copy are gone; the waiting bytes are the other two.
    purposes = [r["purpose"] for r in reservations(db, db.owner_id)]
    assert purposes.count(UPLOAD_SOURCE) == 2 and "upload_work" not in purposes
    assert db.owner_usage(owner_id=db.owner_id, default_limit_bytes=None).counted == 2 * SIZE


def test_two_users_who_each_fill_their_own_limit_can_each_import(
    db: OwnedTestDatabase, music: Path
) -> None:
    sam = add_test_user(db, "sam")
    for owner in (db.owner_id, sam):
        _limit(db, owner, 2 * SIZE)
    mine = _received(db, music, 2)
    theirs = _received(db, music, 2, owner_id=sam, first=10)
    ledger = make_ledger(db, music)
    for owner in (db.owner_id, sam):
        assert _next_receipt_refused(ledger, owner) == "storage_limit_exceeded"

    commits = [accept(db, mine[0]), accept(db, theirs[0])]
    worker = _worker(db, music, ledger)
    assert [worker.process_one(), worker.process_one()] == ["imported", "imported"]

    assert [item_row(db, c)["state"] for c in commits] == ["imported", "imported"]


def test_the_disk_floor_still_refuses_a_commit_with_its_fixed_text(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit = accept(db, _received(db, music, 1)[0])
    ledger = make_ledger(db, music, free=SIZE - 1)  # floor 0: one byte short of the work copy

    _worker(db, music, ledger).process_one()

    item = item_row(db, commit)
    assert (item["state"], item["error_code"], item["error_retryable"]) == (
        "review_ready",
        "insufficient_storage",
        1,
    )
    # The free room moves with other users' uploads; no figure is shown.
    assert item["error_message"] and not any(ch.isdigit() for ch in item["error_message"])
    assert not commit["work"].exists()
    assert commit["source"].read_bytes() == commit["content"]


def test_the_disk_check_still_reserves_the_worst_case_tag_output(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit = accept(db, _received(db, music, 1)[0], edits={"title": "New"}, write_tags=True)
    ledger = make_ledger(
        db, music, free=SIZE + IMPORT_TAG_WRITE_HEADROOM_BYTES
    )  # short of the edits' share

    _worker(db, music, ledger).process_one()

    assert item_row(db, commit)["error_code"] == "insufficient_storage"


def test_the_work_copy_never_counts_against_new_receipts(
    db: OwnedTestDatabase, music: Path
) -> None:
    _limit(db, db.owner_id, 2 * SIZE)
    ledger = make_ledger(db, music)
    commit = accept(db, _received(db, music, 1)[0])
    ledger.check(owner_id=db.owner_id, purpose=UPLOAD_RECEIVE, nbytes=SIZE)  # fits before

    assert (
        make_commit_worker(db, music, ledger=ledger).process_one() == "prepared"
    )  # work copy made

    assert commit["work"].exists()
    assert {r["purpose"] for r in reservations(db, db.owner_id)} >= {UPLOAD_SOURCE}
    ledger.check(owner_id=db.owner_id, purpose=UPLOAD_RECEIVE, nbytes=SIZE)  # still fits
    assert _next_receipt_refused_by(ledger, db.owner_id, SIZE + 1) == "storage_limit_exceeded"


def test_only_the_commit_reservation_is_admitted_without_the_limit_check(
    db: OwnedTestDatabase, music: Path
) -> None:
    """The ledger rule itself: the commit's work reservation counts no bytes for
    the owner and is never refused for the limit; a receipt still is."""
    _limit(db, db.owner_id, SIZE)
    ledger = make_ledger(db, music)
    _received(db, music, 1)  # the limit is now full

    ledger.reserve(owner_id=db.owner_id, purpose=UPLOAD_WORK_RESERVE, nbytes=SIZE)

    assert _next_receipt_refused(ledger, db.owner_id) == "storage_limit_exceeded"
    with pytest.raises(InsufficientStorage):
        ledger.reserve(owner_id=db.owner_id, purpose=UPLOAD_RECEIVE, nbytes=1)
    with pytest.raises(ValueError):  # a work reservation cannot be made to count
        ledger.reserve(owner_id=db.owner_id, purpose=UPLOAD_WORK_RESERVE, nbytes=SIZE, counts=SIZE)
