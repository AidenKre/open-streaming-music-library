"""Received upload bytes in the storage ledger.

While a file is being received, its reservation holds the expected bytes
against free space and the owner's storage limit (purpose ``upload_receive``,
leased by this boot). Once the file is fully received its bytes are on disk: the
row is *settled* into an on-disk purpose (``upload_source``) with no lease. It
keeps counting toward the owner's limit, across restarts, but no longer against
free space, because the filesystem's free count already excludes those bytes.
"""

import inspect
from pathlib import Path

import pytest

from app.library import Library
from app.services.storage_ledger import (
    CONVERSION,
    UPLOAD_RECEIVE,
    UPLOAD_SOURCE,
    InsufficientStorage,
    StorageLedger,
    StorageLimitExceeded,
)
from tests.database_fixtures import OwnedTestDatabase
from tests.test_query_plans import _traced
from tests.test_storage_ledger import FakeDisk, _rows

BOOT = "boot-current"
LIMIT = 1000


def _ledger(
    db: OwnedTestDatabase, library_dir: Path, free: int, *, floor: int = 100, boot_id: str = BOOT
) -> StorageLedger:
    return StorageLedger(
        db,
        path=library_dir,
        floor_bytes=floor,
        boot_id=boot_id,
        default_limit_bytes=LIMIT,
        disk_usage=FakeDisk(free),
    )


def _settle(db: OwnedTestDatabase, rid: int, purpose: str = UPLOAD_SOURCE) -> bool:
    """What the upload's receive step does in its own transaction: the reservation becomes a
    durable row of an on-disk purpose."""
    with db._connection(commit=True, immediate=True) as conn:
        return db._settle_reservation_in(conn, rid, purpose=purpose)


def _receive(
    ledger: StorageLedger, db: OwnedTestDatabase, nbytes: int, subject: str = "item-1"
) -> int:
    return ledger.reserve(
        owner_id=db.owner_id, purpose=UPLOAD_RECEIVE, nbytes=nbytes, subject_ref=subject
    )


def test_a_reservation_being_received_counts_against_free_space_and_the_limit(
    db: OwnedTestDatabase, library_dir: Path
) -> None:
    ledger = _ledger(db, library_dir, free=1000)
    _receive(ledger, db, 800)

    # 1000 free - 800 held - 100 floor = 100 left on disk.
    with pytest.raises(InsufficientStorage) as refused:
        ledger.reserve(owner_id=db.owner_id, purpose=CONVERSION, nbytes=101, subject_ref="7")
    assert (refused.value.code, refused.value.available) == ("insufficient_storage", 100)
    # ...and 1000 - 800 = 200 of my storage limit.
    with pytest.raises(InsufficientStorage) as refused:
        _receive(ledger, db, 201, subject="item-2")
    assert (refused.value.code, refused.value.available) == ("storage_limit_exceeded", 200)


def test_a_settled_row_is_a_durable_on_disk_row_of_the_same_size(
    db: OwnedTestDatabase, library_dir: Path
) -> None:
    ledger = _ledger(db, library_dir, free=1000)
    rid = _receive(ledger, db, 800)

    assert _settle(db, rid) is True

    [row] = _rows(db)
    assert row[:6] == (rid, db.owner_id, UPLOAD_SOURCE, "item-1", 800, None)


def test_settled_bytes_keep_counting_toward_the_limit_but_not_against_free_space(
    db: OwnedTestDatabase, library_dir: Path
) -> None:
    ledger = _ledger(db, library_dir, free=1000)
    rid = _receive(ledger, db, 800)
    _settle(db, rid)

    # Free space: the 800 bytes are already off the disk's free count, so they
    # are not subtracted again: of 1000 - 100 floor = 900, a 700-byte conversion
    # fits (it would not if the settled 800 still counted: 1000 - 800 - 100 = 100).
    ledger.reserve(owner_id=db.owner_id, purpose=CONVERSION, nbytes=700, subject_ref="7")
    # Limit: still 800 of my 1000 are counted.
    with pytest.raises(StorageLimitExceeded) as refused:
        _receive(ledger, db, 201, subject="item-2")
    assert (refused.value.code, refused.value.available, refused.value.limit) == (
        "storage_limit_exceeded",
        200,
        1000,
    )
    _receive(ledger, db, 200, subject="item-2")


def test_a_settled_row_survives_the_restart_reconcile(
    db: OwnedTestDatabase, library_dir: Path
) -> None:
    rid = _receive(_ledger(db, library_dir, free=1000, boot_id="boot-old"), db, 800)
    _settle(db, rid)
    _receive(_ledger(db, library_dir, free=10_000, boot_id="boot-old"), db, 50, subject="item-2")

    released = _ledger(db, library_dir, free=1000, boot_id="boot-new").reconcile()

    # The in-flight row of the dead boot goes; the received file's row stays.
    assert released == 1
    assert [(r[2], r[3], r[5]) for r in _rows(db)] == [(UPLOAD_SOURCE, "item-1", None)]


def test_settling_happens_once_and_an_unknown_id_settles_nothing(
    db: OwnedTestDatabase, library_dir: Path
) -> None:
    ledger = _ledger(db, library_dir, free=1000)
    rid = _receive(ledger, db, 800)

    assert _settle(db, rid) is True
    assert _settle(db, rid) is False
    assert _settle(db, rid + 1000) is False
    assert len(_rows(db)) == 1


def test_a_settled_row_is_released_like_any_other(db: OwnedTestDatabase, library_dir: Path) -> None:
    ledger = _ledger(db, library_dir, free=1000)
    rid = _receive(ledger, db, 800)
    _settle(db, rid)

    assert ledger.release(rid) is True
    assert _rows(db) == []


def test_the_ledger_and_the_database_keep_no_settle_method_nothing_calls() -> None:
    from app.database import Database
    from app.services.uploads import upload_usage

    assert not hasattr(StorageLedger, "settle")
    assert not hasattr(Database, "settle_storage")
    # the usage figures are read for the library the request is bound to
    assert "owner_id" not in inspect.signature(upload_usage).parameters


def test_the_on_disk_flag_follows_the_constant_and_a_name_outside_the_list_is_refused(
    db: OwnedTestDatabase, library_dir: Path
) -> None:
    from app.core.storage_purposes import ON_DISK

    assert UPLOAD_SOURCE in ON_DISK
    assert "test_on_disk" not in ON_DISK
    with pytest.raises(ValueError):
        _ledger(db, library_dir, 10_000).check(
            owner_id=db.owner_id, purpose="test_on_disk", nbytes=1
        )
    with pytest.raises(ValueError):
        _ledger(db, library_dir, 10_000).check(owner_id=db.owner_id, purpose="", nbytes=1)


def _receiving_item(db: OwnedTestDatabase, nbytes: int) -> tuple[Library, str]:
    """An upload item of ``nbytes`` claimed for receiving by this boot."""
    import uuid

    from app.library import Library
    from app.models.uploads import AllocationRequest

    item_uuid = str(uuid.uuid4())
    request = AllocationRequest.model_validate(
        {
            "batch_uuid": str(uuid.uuid4()),
            "items": [
                {
                    "item_uuid": item_uuid,
                    "filename": "a.flac",
                    "byte_length": nbytes,
                    "sha256": "ab" * 32,
                }
            ],
        }
    )
    library = Library(db, db.owner_id)
    assert library.allocate_upload_batch(
        request, now=1, admit=lambda totals: None, default_limit_bytes=None
    )
    assert library.begin_upload_receipt(item_uuid, boot_id=BOOT, part_path="item.part", now=1)
    return library, item_uuid


def test_a_receive_reservation_is_not_counted_again_for_its_written_bytes(
    db: OwnedTestDatabase, library_dir: Path
) -> None:
    disk = FakeDisk(1000)
    ledger = StorageLedger(
        db,
        path=library_dir,
        floor_bytes=100,
        boot_id=BOOT,
        default_limit_bytes=LIMIT,
        disk_usage=disk,
    )
    library, item_uuid = _receiving_item(db, 800)
    _receive(ledger, db, 800, subject=item_uuid)
    assert library.record_upload_progress(
        item_uuid, boot_id=BOOT, part_path="item.part", received_bytes=300, now=2
    )
    disk.free = 700  # the 300 written bytes are already off the disk's free count

    # 700 free - (800 - 300) still to come - 100 floor = 100 left on disk.
    ledger.reserve(owner_id=db.owner_id, purpose=CONVERSION, nbytes=100, subject_ref="7")
    with pytest.raises(InsufficientStorage) as refused:
        ledger.check(owner_id=db.owner_id, purpose=CONVERSION, nbytes=1)
    assert (refused.value.code, refused.value.available) == ("insufficient_storage", 0)
    # The owner's limit still counts the whole file: 1000 - 800 = 200.
    with pytest.raises(InsufficientStorage) as refused:
        _receive(ledger, db, 201, subject="item-2")
    assert (refused.value.code, refused.value.available) == ("storage_limit_exceeded", 200)


def _reserve_unchecked(db: OwnedTestDatabase, nbytes: int, subject: str) -> int:
    return db.reserve_storage(
        owner_id=db.owner_id,
        purpose=UPLOAD_RECEIVE,
        nbytes=nbytes,
        subject_ref=subject,
        lease_boot_id=BOOT,
        admit=lambda totals: None,
    )


def test_two_receive_reservations_on_one_receiving_item_are_credited_once(
    db: OwnedTestDatabase, library_dir: Path
) -> None:
    # A leftover kept after a part that could not be removed, and the retry's reservation.
    library, item_uuid = _receiving_item(db, 800)
    _reserve_unchecked(db, 800, item_uuid)
    _reserve_unchecked(db, 800, item_uuid)
    assert library.record_upload_progress(
        item_uuid, boot_id=BOOT, part_path="item.part", received_bytes=300, now=2
    )

    totals = db.storage_totals(owner_id=db.owner_id)
    # Only the 300 bytes written are off the free count, once: 1600 - 300.
    assert totals.reserved == 1300


def test_the_reserved_total_with_its_receive_credit_is_read_in_one_statement(
    db: OwnedTestDatabase, library_dir: Path
) -> None:
    library, item_uuid = _receiving_item(db, 800)
    _reserve_unchecked(db, 800, item_uuid)
    assert library.record_upload_progress(
        item_uuid, boot_id=BOOT, part_path="item.part", received_bytes=300, now=2
    )

    statements, tracing = _traced(db)
    with tracing:
        totals = db.storage_totals(owner_id=db.owner_id)
    reads = [s for s in statements if s.lstrip().upper().startswith("SELECT")]
    assert len(reads) == 1, reads
    assert totals.reserved == 500
