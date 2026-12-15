"""An uploaded ZIP that finds both shared unpack slots taken does not keep its
checker waiting: the claim is given back and the check queue passes the ZIP
over, so other users' uploads go on being checked; once an unpack slot is
released the ZIP is claimable again."""

import uuid
from collections.abc import Callable
from pathlib import Path

import pytest

from app.database.core import open_connection
from app.database.upload_queue import _next_row
from app.services import upload_zip
from app.services.upload_validation import CheckOutcome, UploadValidationWorker
from tests.database_fixtures import OwnedTestDatabase
from tests.owned_database import add_test_user
from tests.upload_validation_fixtures import (
    BOOT,
    FakeProbe,
    detected,
    item_row,
    make_worker,
    stage_item,
)

ZIP_BYTES = b"PK\x03\x04 an uploaded archive"


@pytest.fixture
def root(uploads_root: Path) -> Path:
    return uploads_root


class FullSlots:
    """Stands in for the semaphore of ``upload_zip.unpack_slots`` with no free place: records
    every acquire. Its second call sets the worker's stop, so a checker that
    waits for a place ends its wait, and a later waiting call raises.
    ``release`` frees one place."""

    def __init__(self) -> None:
        self.calls: list[dict[str, object]] = []
        self.free = 0
        self.on_second_call: Callable[[], object] | None = None

    def acquire(self, blocking: bool = True, timeout: float | None = None) -> bool:
        self.calls.append({"blocking": blocking, "timeout": timeout})
        if len(self.calls) == 2 and self.on_second_call is not None:
            self.on_second_call()
        if blocking and len(self.calls) > 2:
            raise AssertionError("a checker waits for an unpack slot")  # ends a waiting loop
        if self.free:
            self.free -= 1
            return True
        return False

    def release(self) -> None:
        self.free += 1


class Expansion:
    """The checker's ``zip_handler`` stand-in: records the items it unpacks."""

    def __init__(self) -> None:
        self.items: list[str] = []

    def __call__(self, claimed: dict, *, token: object, stopping: object) -> CheckOutcome:
        self.items.append(claimed["item_uuid"])
        return CheckOutcome.EXPANDED


@pytest.fixture
def full_slots(monkeypatch: pytest.MonkeyPatch) -> FullSlots:
    slots = FullSlots()
    monkeypatch.setattr(upload_zip, "unpack_slots", upload_zip.UnpackSlots(slots))
    return slots


def _queue(
    db: OwnedTestDatabase, root: Path
) -> tuple[dict, dict, Expansion, UploadValidationWorker]:
    owner_b = add_test_user(db, "owner-b")
    archive = stage_item(db, root, content=ZIP_BYTES, filename="album.zip", progress_at=1000)
    audio = stage_item(
        db, root, owner_id=owner_b, content=b"audio-B", filename="b.mp3", progress_at=2000
    )
    expand = Expansion()
    worker = make_worker(
        db,
        root,
        zip_handler=expand,
        probe=FakeProbe(detected("mp3", mime="audio/mpeg", container="mp3")),
    )
    return archive, audio, expand, worker


def test_a_zip_with_no_free_unpack_slot_is_given_back_and_another_users_file_is_checked(
    db: OwnedTestDatabase, root: Path, full_slots: FullSlots
) -> None:
    archive, audio, expand, worker = _queue(db, root)
    full_slots.on_second_call = worker.request_stop

    worker.process_one()

    assert [c for c in full_slots.calls if c["blocking"] is not False] == []
    row = item_row(db, archive)
    assert (row["state"], row["lease_boot_id"]) == ("validating", None)

    worker.process_one()

    assert item_row(db, audio)["state"] == "review_ready"
    assert expand.items == []
    assert item_row(db, archive)["state"] == "validating"


def test_the_waiting_zip_is_claimed_again_once_an_unpack_slot_is_released(
    db: OwnedTestDatabase, root: Path, full_slots: FullSlots
) -> None:
    archive, audio, expand, worker = _queue(db, root)
    worker.process_one()
    worker.process_one()
    assert item_row(db, audio)["state"] == "review_ready"

    upload_zip.unpack_slots.release()  # another archive's unpack ended
    worker.process_one()

    assert expand.items == [archive["item_uuid"]]
    assert full_slots.free == 1  # the ZIP's own unpack slot was released when its step ended


def _same_uuid_queue(db: OwnedTestDatabase, root: Path) -> tuple[dict, dict]:
    owner_b = add_test_user(db, "owner-b")
    shared = str(uuid.uuid4())
    archive = stage_item(
        db, root, item_uuid=shared, content=ZIP_BYTES, filename="album.zip", progress_at=1000
    )
    audio = stage_item(
        db,
        root,
        owner_id=owner_b,
        item_uuid=shared,
        content=b"audio-B",
        filename="b.mp3",
        progress_at=2000,
    )
    return archive, audio


def test_a_waiting_zip_does_not_pass_over_another_users_item_with_the_same_uuid(
    db: OwnedTestDatabase, root: Path, full_slots: FullSlots
) -> None:
    archive, audio = _same_uuid_queue(db, root)
    worker = make_worker(
        db,
        root,
        zip_handler=Expansion(),
        probe=FakeProbe(detected("mp3", mime="audio/mpeg", container="mp3")),
    )

    worker.process_one()
    assert item_row(db, archive)["lease_boot_id"] is None

    worker.process_one()
    assert item_row(db, audio)["state"] == "review_ready"
    assert item_row(db, archive)["state"] == "validating"


def test_the_claim_passing_over_a_waiting_zip_stays_on_the_check_queue_index(
    db: OwnedTestDatabase, root: Path, full_slots: FullSlots
) -> None:
    archive, _ = _same_uuid_queue(db, root)
    conn = open_connection(db.context.database_path)
    statements: list[str] = []
    try:
        conn.set_trace_callback(statements.append)
        _next_row(
            conn,
            boot_id=BOOT,
            level=None,
            turns=None,
            exclude={(archive["owner_id"], archive["item_uuid"])},
        )
        conn.set_trace_callback(None)
        probes = [s for s in statements if "FROM upload_items i" in s and "NOT IN" in s]
        plans = [[row[3] for row in conn.execute(f"EXPLAIN QUERY PLAN {s}")] for s in probes]
    finally:
        conn.close()

    assert plans
    for plan in plans:
        assert any("USING INDEX idx_upload_items_check_queue" in d for d in plan), plan
