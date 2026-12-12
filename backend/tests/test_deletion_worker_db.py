"""The deletion worker's queue.

``Database.claim_next_deletion_item(*, boot_id)`` claims one pending item of
any owner (the worker is server-wide; every later write names the owner read
from the claimed row) by a pending -> running compare-and-swap stamping the
boot id. Order: oldest job first (``created_at``, then ``operation_uuid``),
then the request order (``position``).

``Database.finish_deletion_item(...)`` writes a terminal outcome only while the
item is still ``running`` under this boot id (terminal states are immutable),
and marks the job ``completed`` once every item is terminal.

Expected values are written out or read with plain SQL.
"""

import json
from typing import NotRequired, TypedDict, Unpack

import pytest

from app.database.deletion import DeletionRecheckFailed
from app.library import Library
from app.models import Track, TrackMetaData
from app.models.deletions import DeletionJobRequest
from tests.database_fixtures import OwnedTestDatabase
from tests.owned_database import add_test_user
from tests.rows import must
from tests.sqlite_helpers import sql_rows
from tests.test_query_plans import _real_connect, _traced

OP1 = "11111111-1111-4111-8111-111111111111"
OP2 = "22222222-2222-4222-8222-222222222222"
OP3 = "33333333-3333-4333-8333-333333333333"
A = "aaaaaaaa-0000-4000-8000-000000000001"
B = "bbbbbbbb-0000-4000-8000-000000000002"
C = "cccccccc-0000-4000-8000-000000000003"
BOOT = "boot-1"


class _Outcome(TypedDict):
    status: str
    boot_id: NotRequired[str]
    error_code: NotRequired[str | None]
    tombstone_revision: NotRequired[int | None]
    details: NotRequired[tuple[str, ...]]


@pytest.fixture
def sam_id(db: OwnedTestDatabase) -> int:
    return add_test_user(db, "sam")


def _job(
    db: OwnedTestDatabase, owner: int, op: str, *targets: tuple[str, int], now: int = 500
) -> None:
    request = DeletionJobRequest.model_validate(
        {
            "operation_uuid": op,
            "targets": [{"uuid_id": u, "base_revision": r} for u, r in targets],
            "confirmed_count": len(targets),
        }
    )
    assert Library(db, owner).create_deletion_job(request, now=now)


def _items(db: OwnedTestDatabase) -> list[tuple]:
    return sql_rows(
        db,
        "SELECT owner_id, operation_uuid, uuid_id, status, lease_boot_id, error_code,"
        " tombstone_revision, detail_json FROM deletion_job_items"
        " ORDER BY owner_id, operation_uuid, position",
    )


def _claimed(item: dict) -> tuple[int, str, str, int]:
    return (item["owner_id"], item["operation_uuid"], item["uuid_id"], item["base_revision"])


# ── claim ──────────────────────────────────────────────────────────────────


def test_nothing_pending_claims_nothing(db: OwnedTestDatabase) -> None:
    assert db.claim_next_deletion_item(boot_id=BOOT) is None


def test_a_claim_takes_the_oldest_job_first_then_the_request_order(
    db: OwnedTestDatabase, sam_id: int
) -> None:
    _job(db, sam_id, OP2, (C, 7), now=600)
    _job(db, db.owner_id, OP3, (B, 2), (A, 1), now=500)
    _job(db, db.owner_id, OP1, (C, 9), now=500)

    order = []
    while (item := db.claim_next_deletion_item(boot_id=BOOT)) is not None:
        order.append(_claimed(item))

    assert order == [
        (db.owner_id, OP1, C, 9),
        (db.owner_id, OP3, B, 2),
        (db.owner_id, OP3, A, 1),
        (sam_id, OP2, C, 7),
    ]


def test_a_claim_stamps_running_with_the_boot_id_and_touches_nothing_else(
    db: OwnedTestDatabase,
) -> None:
    _job(db, db.owner_id, OP1, (A, 1), (B, 2))

    item = db.claim_next_deletion_item(boot_id=BOOT)

    assert _claimed(must(item)) == (db.owner_id, OP1, A, 1)
    assert _items(db) == [
        (db.owner_id, OP1, A, "running", BOOT, None, None, None),
        (db.owner_id, OP1, B, "pending", None, None, None, None),
    ]
    assert sql_rows(db, "SELECT status FROM deletion_jobs") == [("accepted",)]


def test_a_running_or_terminal_item_is_never_claimed_again(db: OwnedTestDatabase) -> None:
    _job(db, db.owner_id, OP1, (A, 1))
    sql_rows(db, "UPDATE deletion_job_items SET status = 'running', lease_boot_id = 'old'")
    assert db.claim_next_deletion_item(boot_id=BOOT) is None

    sql_rows(db, "UPDATE deletion_job_items SET status = 'conflict', error_code = 'conflict'")
    assert db.claim_next_deletion_item(boot_id=BOOT) is None


def test_an_owner_being_deleted_is_skipped_and_keeps_its_items_pending(
    db: OwnedTestDatabase, sam_id: int
) -> None:
    """Like recovery, the janitor and the conversion worker,
    the claim never takes an item of a user whose deletion has begun."""
    _job(db, sam_id, OP1, (A, 1), now=400)
    _job(db, db.owner_id, OP2, (B, 2), now=500)
    sql_rows(db, "UPDATE users SET deleting_at = 1 WHERE id = ?", (sam_id,))

    first = db.claim_next_deletion_item(boot_id=BOOT)

    assert _claimed(must(first)) == (db.owner_id, OP2, B, 2)
    assert db.claim_next_deletion_item(boot_id=BOOT) is None
    assert sql_rows(
        db, "SELECT status, lease_boot_id FROM deletion_job_items WHERE owner_id = ?", (sam_id,)
    ) == [("pending", None)]


def test_two_claims_never_take_the_same_item(db: OwnedTestDatabase) -> None:
    _job(db, db.owner_id, OP1, (A, 1))

    first = db.claim_next_deletion_item(boot_id=BOOT)
    second = db.claim_next_deletion_item(boot_id="boot-2")

    assert first is not None and second is None
    assert _items(db)[0][3:5] == ("running", BOOT)


def test_a_claim_reads_without_sorting_every_pending_item(
    db: OwnedTestDatabase, sam_id: int
) -> None:
    """With thousands of pending items a claim must not sort all of them: every
    read the claim runs is walked in order through an index."""
    _job(db, sam_id, OP2, (C, 7), now=600)
    _job(db, db.owner_id, OP1, (A, 1), (B, 2), now=500)

    statements, tracing = _traced(db)
    with tracing:
        assert _claimed(must(db.claim_next_deletion_item(boot_id=BOOT))) == (db.owner_id, OP1, A, 1)

    reads = [s for s in statements if s.lstrip().upper().startswith("SELECT")]
    assert reads
    conn = _real_connect(db.context.database_path)
    try:
        plans = {
            read: [row[3] for row in conn.execute("EXPLAIN QUERY PLAN " + read)] for read in reads
        }
    finally:
        conn.close()
    for read, plan in plans.items():
        assert not [step for step in plan if "TEMP B-TREE" in step], (read, plan)


# ── outcome ────────────────────────────────────────────────────────────────


def _finish(
    db: OwnedTestDatabase, owner: int, op: str, uuid_id: str, **kwargs: Unpack[_Outcome]
) -> bool:
    kwargs.setdefault("boot_id", BOOT)
    return db.finish_deletion_item(owner_id=owner, operation_uuid=op, uuid_id=uuid_id, **kwargs)


@pytest.mark.parametrize(
    "outcome, stored",
    [
        ({"status": "deleted", "tombstone_revision": 42}, ("deleted", None, 42, "[]")),
        (
            {
                "status": "deleted",
                "tombstone_revision": 42,
                "details": ("master_missing", "storage_cleanup_pending"),
            },
            ("deleted", None, 42, '["master_missing", "storage_cleanup_pending"]'),
        ),
        (
            {"status": "already_deleted", "tombstone_revision": 7},
            ("already_deleted", None, 7, "[]"),
        ),
        ({"status": "conflict", "error_code": "conflict"}, ("conflict", "conflict", None, "[]")),
        ({"status": "busy", "error_code": "busy"}, ("busy", "busy", None, "[]")),
        (
            {"status": "failed", "error_code": "path_rejected"},
            ("failed", "path_rejected", None, "[]"),
        ),
    ],
)
def test_an_outcome_is_written_for_the_running_item(
    db: OwnedTestDatabase, outcome: _Outcome, stored: tuple[str, str | None, int | None, str]
) -> None:
    _job(db, db.owner_id, OP1, (A, 1))
    db.claim_next_deletion_item(boot_id=BOOT)

    assert _finish(db, db.owner_id, OP1, A, **outcome) is True

    status, code, revision, detail = _items(db)[0][3], *_items(db)[0][5:8]
    assert (status, code, revision) == stored[:3]
    assert json.loads(detail) == json.loads(stored[3])


def test_an_outcome_needs_this_boot_ids_running_item(db: OwnedTestDatabase) -> None:
    _job(db, db.owner_id, OP1, (A, 1), (B, 2))
    db.claim_next_deletion_item(boot_id="old-boot")

    # Another boot's lease, and a pending item, are both refused untouched.
    assert _finish(db, db.owner_id, OP1, A, status="busy", error_code="busy") is False
    assert _finish(db, db.owner_id, OP1, B, status="busy", error_code="busy") is False
    assert [r[3] for r in _items(db)] == ["running", "pending"]


def test_a_terminal_outcome_is_immutable(db: OwnedTestDatabase) -> None:
    _job(db, db.owner_id, OP1, (A, 1))
    db.claim_next_deletion_item(boot_id=BOOT)
    assert _finish(db, db.owner_id, OP1, A, status="deleted", tombstone_revision=5)

    assert _finish(db, db.owner_id, OP1, A, status="conflict", error_code="conflict") is False
    assert _items(db)[0][3] == "deleted" and _items(db)[0][6] == 5


def test_an_outcome_names_its_owner(db: OwnedTestDatabase, sam_id: int) -> None:
    # Two owners may hold the same operation uuid and the same target uuid.
    _job(db, db.owner_id, OP1, (A, 1))
    _job(db, sam_id, OP1, (A, 1))
    db.claim_next_deletion_item(boot_id=BOOT)
    db.claim_next_deletion_item(boot_id=BOOT)

    assert _finish(db, sam_id, OP1, A, status="busy", error_code="busy")

    assert [(r[0], r[3]) for r in _items(db)] == [(db.owner_id, "running"), (sam_id, "busy")]


def test_the_job_completes_when_its_last_item_ends(db: OwnedTestDatabase) -> None:
    _job(db, db.owner_id, OP1, (A, 1), (B, 2))
    db.claim_next_deletion_item(boot_id=BOOT)
    db.claim_next_deletion_item(boot_id=BOOT)

    _finish(db, db.owner_id, OP1, A, status="deleted", tombstone_revision=3)
    assert sql_rows(db, "SELECT status FROM deletion_jobs") == [("accepted",)]

    _finish(db, db.owner_id, OP1, B, status="conflict", error_code="conflict")
    assert sql_rows(db, "SELECT status FROM deletion_jobs") == [("completed",)]


def test_an_unknown_detail_code_is_refused_before_any_write(db: OwnedTestDatabase) -> None:
    _job(db, db.owner_id, OP1, (A, 1))
    db.claim_next_deletion_item(boot_id=BOOT)

    with pytest.raises(ValueError):
        _finish(
            db,
            db.owner_id,
            OP1,
            A,
            status="deleted",
            tombstone_revision=3,
            details=("/music/owner/a.flac",),
        )

    assert _items(db)[0][3] == "running"


# ── the recheck before the journal and at the commit ──────────────────────


def _running_track(db: OwnedTestDatabase, path: str = "/music/a.flac") -> tuple[str, int]:
    track = Track(file_path=path, metadata=TrackMetaData(codec="flac", duration=1.0))
    assert Library(db, db.owner_id).add_track(track=track)
    uuid_id = str(track.uuid_id)
    ((revision,),) = sql_rows(db, "SELECT revision FROM tracks WHERE uuid_id = ?", (uuid_id,))
    _job(db, db.owner_id, OP1, (uuid_id, revision))
    assert db.claim_next_deletion_item(boot_id=BOOT) is not None
    return uuid_id, revision


def _begin(db: OwnedTestDatabase, uuid_id: str, revision: int, path: str) -> str:
    return db.begin_track_deletion(
        owner_id=db.owner_id,
        operation_uuid=OP1,
        uuid_id=uuid_id,
        boot_id=BOOT,
        base_revision=revision,
        original_path=path,
        quarantine_path=None,
        identity=None,
        cover_art_id=None,
        master_missing=True,
        now=600,
    )


def _commit(db: OwnedTestDatabase, uuid_id: str, revision: int, path: str) -> int:
    return db.commit_track_deletion(
        owner_id=db.owner_id,
        operation_uuid=OP1,
        uuid_id=uuid_id,
        boot_id=BOOT,
        base_revision=revision,
        original_path=path,
        details=(),
        now=600,
    )


@pytest.mark.parametrize("changed", ["revision", "path"])
def test_a_changed_track_is_a_conflict_before_the_journal(
    db: OwnedTestDatabase, changed: str
) -> None:
    uuid_id, revision = _running_track(db)
    if changed == "revision":
        revision += 1
    path = "/music/other.flac" if changed == "path" else "/music/a.flac"

    assert _begin(db, uuid_id, revision, path) == "conflict"
    assert sql_rows(db, "SELECT COUNT(*) FROM deletion_journal") == [(0,)]


@pytest.mark.parametrize("changed", ["revision", "path"])
def test_a_changed_track_refuses_the_commit_and_keeps_the_track(
    db: OwnedTestDatabase, changed: str
) -> None:
    uuid_id, revision = _running_track(db)
    assert _begin(db, uuid_id, revision, "/music/a.flac") == "ok"
    if changed == "revision":
        revision += 1
    path = "/music/other.flac" if changed == "path" else "/music/a.flac"

    with pytest.raises(DeletionRecheckFailed):
        _commit(db, uuid_id, revision, path)
    assert sql_rows(db, "SELECT COUNT(*) FROM tracks WHERE uuid_id = ?", (uuid_id,)) == [(1,)]
    assert sql_rows(db, "SELECT status FROM deletion_job_items") == [("running",)]


def test_an_unchanged_track_passes_both_rechecks(db: OwnedTestDatabase) -> None:
    uuid_id, revision = _running_track(db)

    assert _begin(db, uuid_id, revision, "/music/a.flac") == "ok"
    assert isinstance(_commit(db, uuid_id, revision, "/music/a.flac"), int)
    assert sql_rows(db, "SELECT status FROM deletion_job_items") == [("deleted",)]


# ── the journal listing ────────────────────────────────────────────────────


def test_listing_journals_of_an_unknown_stage_is_refused(db: OwnedTestDatabase) -> None:
    """A misspelt stage would read as "no such journal", and recovery would
    skip rows it must judge; the listing refuses it instead, even beside a
    known stage."""
    for stages in (("done",), ("intent", "commited"), ("",)):
        with pytest.raises(ValueError) as refused:
            db.list_deletion_journals(stages=stages)

        assert str(refused.value) == "unknown deletion journal stage"
