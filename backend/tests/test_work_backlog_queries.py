"""The counting queries of the work monitor: what waits in the check, import and identity
queues, and how old the oldest is. Run on a real database, and each query's plan is
asserted to use its index."""

import sqlite3
from collections.abc import Iterator, Sequence
from pathlib import Path
from typing import Any

import pytest

from app.database.core import open_connection
from app.database.database import Database
from app.database.identity import IdentityPart
from app.database.import_queue import ImportQueuePart
from app.database.upload_queue import INTERACTIVE_READY_LIMIT, UploadQueuePart
from tests.database_fixtures import plain_database
from tests.pending_deletion import mark_pending_deletion
from tests.schema_fixtures import connect

SHA = "a" * 64


@pytest.fixture
def db(tmp_path: Path) -> Iterator[Database]:
    database = plain_database(tmp_path)
    database.hold_open()
    try:
        yield database
    finally:
        database.close()


_n = iter(range(1, 10_000_000))


def run(
    db: Database,
    statement: str,
    args: Sequence[object] = (),
    *,
    conn: sqlite3.Connection | None = None,
) -> list[dict[str, Any]]:
    """One statement with owner foreign keys enforced: on its own connection, committed and
    closed, or on the caller's ``conn``, which the caller commits and closes."""
    owned = conn is None
    if owned:
        conn = connect(db.context.database_path)
    conn.row_factory = sqlite3.Row
    try:
        rows = [dict(r) for r in conn.execute(statement, args)]
        if owned:
            conn.commit()
        return rows
    finally:
        if owned:
            conn.close()


def user(
    db: Database,
    name: str,
    *,
    deleting_at: int | None = None,
    conn: sqlite3.Connection | None = None,
) -> int:
    run(
        db,
        "INSERT INTO users (username, username_key, password_hash, library_folder, created_at,"
        " deleting_at) VALUES (?, ?, 'unused', ?, 0, ?)",
        (name, name, name, deleting_at),
        conn=conn,
    )
    return run(db, "SELECT id FROM users WHERE username = ?", (name,), conn=conn)[0]["id"]


def check_item(
    db: Database,
    owner: int,
    *,
    progress_at: int = 1000,
    auto_import: int = 0,
    state: str = "validating",
    source: str | None = "/staged/source",
    batch: str = "b",
    parent: str | None = None,
    key: str = "",
    kind: str = "audio",
) -> str:
    n = next(_n)
    item = f"item-{n:07d}"
    run(
        db,
        "INSERT OR IGNORE INTO upload_batches (owner_id, batch_uuid, created_at, updated_at,"
        " auto_import) VALUES (?, ?, 0, 0, ?)",
        (owner, batch, auto_import),
    )
    run(
        db,
        "INSERT INTO upload_items (owner_id, item_uuid, batch_uuid, parent_item_uuid, kind,"
        " filename, selection_index, member_order_key, expected_bytes, expected_sha256,"
        " source_path, state, created_at, updated_at, progress_at, auto_import)"
        " VALUES (?, ?, ?, ?, ?, 'f', ?, ?, 1, ?, ?, ?, 0, 0, ?, ?)",
        (
            owner,
            item,
            batch,
            parent,
            kind,
            n,
            key,
            f"{n:064x}",
            source,
            state,
            progress_at,
            auto_import,
        ),
    )
    return item


def journal(
    db: Database,
    owner: int,
    *,
    created_at: int = 1000,
    state: str = "committing",
    decided_by: str = "user",
) -> str:
    n = next(_n)
    op, item = f"op-{n:07d}", f"item-{n:07d}"
    run(
        db,
        "INSERT OR IGNORE INTO upload_batches (owner_id, batch_uuid, created_at, updated_at)"
        " VALUES (?, 'b', 0, 0)",
        (owner,),
    )
    run(
        db,
        "INSERT INTO upload_items (owner_id, item_uuid, batch_uuid, kind, filename,"
        " selection_index, expected_bytes, expected_sha256, received_sha256, source_path,"
        " detected_metadata, state, created_at, updated_at, progress_at)"
        " VALUES (?, ?, 'b', 'audio', 'f.flac', ?, 1, ?, ?, '/staged/source', '{}',"
        " 'committing', 0, 0, 0)",
        (owner, item, n, f"{n:064x}", SHA),
    )
    run(
        db,
        "INSERT INTO operation_receipts (owner_id, operation_uuid, kind, request_hash,"
        " created_at) VALUES (?, ?, 'upload_commit', ?, 0)",
        (owner, op, SHA),
    )
    run(
        db,
        "INSERT INTO upload_commit_journal (owner_id, operation_uuid, item_uuid, state,"
        " base_review_version, reserved_track_uuid, edits, write_tags,"
        " acknowledged_duplicates, source_path, created_at, updated_at, decided_by)"
        " VALUES (?, ?, ?, ?, 0, ?, '{}', 0, '[]', '/staged/source', ?, ?, ?)",
        (owner, op, item, state, f"track-{n}", created_at, created_at, decided_by),
    )
    return op


def track(
    db: Database,
    owner: int,
    *,
    exact: str = "current",
    fp: str = "current",
    match: str = "current",
    next_attempt_at: int | None = None,
    conn: sqlite3.Connection | None = None,
) -> str:
    """A track with an identity row whose three layers are in the given states."""
    n = next(_n)
    uuid_id = f"track-{n:07d}"
    run(
        db,
        "INSERT INTO tracks (uuid_id, file_path, file_path_fold, file_folder_fold, file_size,"
        " owner_id) VALUES (?, ?, ?, '/lib', 1, ?)",
        (uuid_id, f"/lib/{uuid_id}.flac", f"/lib/{uuid_id}.flac", owner),
        conn=conn,
    )
    run(
        db,
        "INSERT INTO track_audio_identity (uuid_id, exact_state, fp_state, match_state,"
        " next_attempt_at) VALUES (?, ?, ?, ?, ?)",
        (uuid_id, exact, fp, match, next_attempt_at),
        conn=conn,
    )
    return uuid_id


def plan(db: Database, statement: str, args: Sequence[object] = ()) -> str:
    conn = open_connection(db.context.database_path)
    try:
        return " | ".join(r[3] for r in conn.execute("EXPLAIN QUERY PLAN " + statement, args))
    finally:
        conn.close()


# ---- the check queue -------------------------------------------------------------------


def test_check_backlog_of_an_empty_queue_is_zero_and_has_no_age(db: Database) -> None:
    assert db.upload_check_backlog(5000, "boot") == {"interactive": (0, None), "bulk": (0, None)}


def test_check_backlog_splits_interactive_and_bulk_by_the_batch_and_ages_the_oldest(
    db: Database,
) -> None:
    a, b = user(db, "a"), user(db, "b")
    check_item(db, a, progress_at=4000, auto_import=0, batch="r")
    check_item(db, a, progress_at=3000, auto_import=0, batch="r")
    check_item(db, b, progress_at=1000, auto_import=0, batch="r2")
    check_item(db, a, progress_at=2500, auto_import=1, batch="bulk")
    check_item(db, b, progress_at=500, auto_import=1, batch="bulk2")
    # not waiting for a checker: other states
    check_item(db, a, progress_at=1, auto_import=1, batch="bulk", state="review_ready")
    check_item(db, a, progress_at=1, auto_import=0, batch="r", state="receiving")
    assert db.upload_check_backlog(5000, "boot") == {"interactive": (3, 4000), "bulk": (2, 4500)}


def test_check_backlog_counts_a_reviewed_upload_as_bulk_once_its_owner_is_at_the_ready_limit(
    db: Database,
) -> None:
    a, b = user(db, "a"), user(db, "b")
    for _ in range(INTERACTIVE_READY_LIMIT):
        check_item(db, a, progress_at=1, auto_import=0, batch="r", state="review_ready")
    for _ in range(5):
        check_item(db, a, progress_at=1000, auto_import=0, batch="r")
    assert db.upload_check_backlog(5000, "boot") == {"interactive": (0, None), "bulk": (5, 4000)}
    # another user below the limit is still interactive
    check_item(db, b, progress_at=2000, auto_import=0, batch="r2")
    assert db.upload_check_backlog(5000, "boot") == {"interactive": (1, 3000), "bulk": (5, 4000)}


def test_check_backlog_leaves_held_fast_upload_files_out_of_the_ready_limit(db: Database) -> None:
    a = user(db, "a")
    for _ in range(INTERACTIVE_READY_LIMIT):
        check_item(db, a, progress_at=1, auto_import=1, batch="bulk", state="review_ready")
    for _ in range(5):
        check_item(db, a, progress_at=1000, auto_import=0, batch="r")
    assert db.upload_check_backlog(5000, "boot") == {"interactive": (5, 4000), "bulk": (0, None)}
    # the monitor and the queue agree
    assert db.check_queue_level(boot_id="boot") == "interactive"


def test_the_monitors_ready_limit_count_reads_the_owner_state_index(db: Database) -> None:
    from app.database import upload_queue

    text = plan(db, upload_queue._READY_LIMIT_COUNT_SQL, (1, INTERACTIVE_READY_LIMIT))
    assert "idx_upload_items_owner_state" in text


def test_check_backlog_counts_a_zip_child_with_its_parents_batch(db: Database) -> None:
    owner = user(db, "a")
    # published child of a bulk batch's ZIP
    zip_item = check_item(
        db, owner, progress_at=2000, auto_import=1, batch="z", kind="zip", state="expanded"
    )
    check_item(db, owner, progress_at=3000, auto_import=1, batch="z", parent=zip_item, key="0001")
    assert db.upload_check_backlog(5000, "boot") == {"interactive": (0, None), "bulk": (1, 2000)}


def test_check_backlog_leaves_out_a_zip_child_until_its_parent_is_expanded(db: Database) -> None:
    owner = user(db, "a")
    parent = check_item(db, owner, auto_import=0, batch="z", kind="zip")
    run(db, "UPDATE upload_items SET lease_boot_id = 'boot' WHERE item_uuid = ?", (parent,))
    check_item(db, owner, progress_at=1000, auto_import=0, batch="z", parent=parent, key="0001")
    assert db.upload_check_backlog(5000, "boot") == {"interactive": (0, None), "bulk": (0, None)}
    run(
        db,
        "UPDATE upload_items SET state = 'expanded', lease_boot_id = NULL WHERE item_uuid = ?",
        (parent,),
    )
    assert db.upload_check_backlog(5000, "boot") == {"interactive": (1, 4000), "bulk": (0, None)}


def test_check_backlog_leaves_out_the_files_of_an_archive_being_cancelled(db: Database) -> None:
    owner = user(db, "a")
    parent = check_item(db, owner, auto_import=0, batch="z", kind="zip", state="expanded")
    run(db, "UPDATE upload_items SET cancel_requested = 1 WHERE item_uuid = ?", (parent,))
    check_item(db, owner, progress_at=1000, auto_import=0, batch="z", parent=parent, key="0001")
    assert db.upload_check_backlog(5000, "boot") == {"interactive": (0, None), "bulk": (0, None)}
    run(db, "UPDATE upload_items SET cancel_requested = 0 WHERE item_uuid = ?", (parent,))
    assert db.upload_check_backlog(5000, "boot") == {"interactive": (1, 4000), "bulk": (0, None)}


def test_check_backlog_equals_the_number_of_successive_claims_over_every_row_kind(
    db: Database,
) -> None:
    a = user(db, "a")
    gone = user(db, "gone", deleting_at=1)
    check_item(db, a, auto_import=0, batch="r")
    check_item(db, a, auto_import=1, batch="bulk")
    leased = check_item(db, a, auto_import=0, batch="r")
    run(db, "UPDATE upload_items SET lease_boot_id = 'other' WHERE item_uuid = ?", (leased,))
    # rows no checker takes
    this_boot = check_item(db, a, auto_import=0, batch="r")
    run(db, "UPDATE upload_items SET lease_boot_id = 'boot' WHERE item_uuid = ?", (this_boot,))
    cancelled = check_item(db, a, auto_import=0, batch="r")
    run(db, "UPDATE upload_items SET cancel_requested = 1 WHERE item_uuid = ?", (cancelled,))
    check_item(db, a, auto_import=0, batch="r", source=None)
    check_item(db, gone, auto_import=0, batch="g")
    waiting_zip = check_item(db, a, auto_import=1, batch="z", kind="zip")
    run(db, "UPDATE upload_items SET lease_boot_id = 'boot' WHERE item_uuid = ?", (waiting_zip,))
    check_item(db, a, auto_import=1, batch="z", parent=waiting_zip, key="0001")
    counted = db.upload_check_backlog(5000, "boot")
    claims = 0
    while db.claim_upload_validation(boot_id="boot") is not None:
        claims += 1
    assert counted["interactive"][0] + counted["bulk"][0] == claims == 3


def test_check_backlog_leaves_out_a_child_that_has_no_path_yet(db: Database) -> None:
    owner = user(db, "a")
    parent = check_item(db, owner, auto_import=1, batch="z", kind="zip", state="expanded")
    check_item(db, owner, auto_import=1, batch="z", parent=parent, key="0001", source=None)
    assert db.upload_check_backlog(5000, "boot") == {"interactive": (0, None), "bulk": (0, None)}


def test_check_backlog_reads_the_check_queue_index(db: Database) -> None:
    text = plan(db, UploadQueuePart._UPLOAD_CHECK_BACKLOG_SQL, ("boot",))
    assert "idx_upload_items_check_queue" in text


# ---- the import queue ------------------------------------------------------------------


def test_import_backlog_of_an_empty_queue_is_zero_and_has_no_age(db: Database) -> None:
    assert db.upload_import_backlog(5000, "boot") == (0, None)


def test_import_backlog_counts_committing_journals_of_both_levels_and_ages_the_oldest(
    db: Database,
) -> None:
    a, b = user(db, "a"), user(db, "b")
    journal(db, a, created_at=4000, decided_by="user")
    journal(db, b, created_at=1500, decided_by="server")
    journal(db, a, created_at=100, state="imported")
    assert db.upload_import_backlog(5000, "boot") == (2, 3500)


def test_import_backlog_leaves_out_a_journal_whose_item_is_no_longer_committing(
    db: Database,
) -> None:
    owner = user(db, "a")
    op = journal(db, owner, created_at=1000)
    run(
        db,
        "UPDATE upload_items SET state = 'failed', error_code = 'x' WHERE item_uuid ="
        " (SELECT item_uuid FROM upload_commit_journal WHERE operation_uuid = ?)",
        (op,),
    )
    assert db.upload_import_backlog(5000, "boot") == (0, None)
    assert db.claim_upload_commit(boot_id="boot") is None


def test_import_backlog_equals_the_number_of_successive_claims_over_every_row_kind(
    db: Database,
) -> None:
    a, b = user(db, "a"), user(db, "b")
    gone = user(db, "gone", deleting_at=1)
    journal(db, a, created_at=1000, decided_by="user")
    journal(db, a, created_at=1100, decided_by="server")
    journal(db, b, created_at=1200, decided_by="user")
    other_boot = journal(db, b, created_at=1300, decided_by="server")
    run(
        db,
        "UPDATE upload_commit_journal SET lease_boot_id = 'other' WHERE operation_uuid = ?",
        (other_boot,),
    )
    # rows no importer takes
    this_boot = journal(db, a, created_at=1400)
    run(
        db,
        "UPDATE upload_commit_journal SET lease_boot_id = 'boot' WHERE operation_uuid = ?",
        (this_boot,),
    )
    journal(db, a, created_at=1500, state="imported")
    journal(db, gone, created_at=1600)
    not_committing = journal(db, b, created_at=1700)
    run(
        db,
        "UPDATE upload_items SET state = 'failed', error_code = 'x' WHERE item_uuid ="
        " (SELECT item_uuid FROM upload_commit_journal WHERE operation_uuid = ?)",
        (not_committing,),
    )
    waiting, _ = db.upload_import_backlog(5000, "boot")
    claims = 0
    while db.claim_upload_commit(boot_id="boot") is not None:
        claims += 1
    assert waiting == claims == 4


def test_import_backlog_reads_the_import_queue_index(db: Database) -> None:
    assert "idx_upload_journal_queue" in plan(
        db, ImportQueuePart._UPLOAD_IMPORT_BACKLOG_SQL, ("boot",)
    )


# ---- the identity queue ----------------------------------------------------------------


def test_identity_backlog_of_nothing_is_all_zero(db: Database) -> None:
    user(db, "a")
    assert db.identity_backlog() == {"pending": 0, "exact": 0, "fingerprint": 0, "match": 0}


def test_identity_backlog_counts_a_row_pending_on_two_layers_once(db: Database) -> None:
    owner = user(db, "a")
    track(db, owner, exact="pending", fp="pending", match="pending")
    track(db, owner, exact="current", fp="pending", match="current")
    track(db, owner, exact="current", fp="current", match="pending")
    track(db, owner, exact="current", fp="current", match="current")
    # The first row's print and match wait for its hash, and are counted in their layers.
    assert db.identity_backlog() == {"pending": 3, "exact": 1, "fingerprint": 2, "match": 2}


def test_identity_backlog_counts_every_pending_layer_of_a_first_scan(db: Database) -> None:
    owner = user(db, "a")
    tracks = [track(db, owner, exact="pending", fp="pending", match="pending") for _ in range(10)]
    # The exact hash failed for good: the queue never takes this row's fingerprint.
    track(db, owner, exact="failed", fp="pending", match="current")
    assert db.identity_backlog() == {"pending": 10, "exact": 10, "fingerprint": 10, "match": 10}
    for uuid_id in tracks:
        run(
            db,
            "UPDATE track_audio_identity SET exact_state = 'current' WHERE uuid_id = ?",
            (uuid_id,),
        )
    assert db.identity_backlog() == {"pending": 10, "exact": 0, "fingerprint": 10, "match": 10}


def test_identity_backlog_counts_a_track_waiting_only_for_its_match(db: Database) -> None:
    owner = user(db, "a")
    track(db, owner, exact="current", fp="current", match="pending")
    assert db.identity_backlog() == {"pending": 1, "exact": 0, "fingerprint": 0, "match": 1}


def test_identity_backlog_skips_what_the_identity_queue_skips(db: Database) -> None:
    owner = user(db, "a")
    leaving = user(db, "gone", deleting_at=10)
    counted = track(db, owner, exact="pending")
    journalled = track(db, owner, exact="pending")
    run(
        db,
        "INSERT INTO edit_journal (intent, uuid_id, created_at, owner_id)"
        " VALUES ('inplace', ?, 0, ?)",
        (journalled, owner),
    )
    deleted = track(db, owner, exact="pending", fp="pending")
    mark_pending_deletion(db.context.database_path, deleted)
    track(db, leaving, exact="pending", fp="pending", match="pending")
    assert counted
    assert db.identity_backlog() == {"pending": 1, "exact": 1, "fingerprint": 0, "match": 0}


def test_identity_backlog_leaves_out_a_print_the_queue_never_takes(db: Database) -> None:
    owner = user(db, "a")
    # The exact hash failed for good: the queue never takes this row's fingerprint.
    track(db, owner, exact="failed", fp="pending", match="current")
    assert db.identity_backlog() == {"pending": 0, "exact": 0, "fingerprint": 0, "match": 0}


def test_identity_backlog_counts_a_row_waiting_for_its_retry_time(db: Database) -> None:
    owner = user(db, "a")
    future = 4_000_000_000
    track(db, owner, exact="pending", next_attempt_at=future)
    track(db, owner, exact="current", fp="pending", next_attempt_at=future)
    assert db.identity_backlog() == {"pending": 2, "exact": 1, "fingerprint": 1, "match": 0}


def test_identity_backlog_reads_the_identity_work_index(db: Database) -> None:
    assert "idx_tai_work" in plan(db, IdentityPart._IDENTITY_BACKLOG_SQL)


def test_identity_backlog_reads_the_identity_work_index_with_a_print_never_taken(
    db: Database,
) -> None:
    owner = user(db, "a")
    track(db, owner, exact="failed", fp="pending", match="current")
    track(db, owner, exact="pending", next_attempt_at=4_000_000_000)
    assert "idx_tai_work" in plan(db, IdentityPart._IDENTITY_BACKLOG_SQL)


# Over every kind of row, the count is what the queue takes in time.
_ROW_KINDS = [
    {"exact": "pending"},
    {"exact": "current", "fp": "pending"},
    {"exact": "unsupported", "fp": "pending"},
    {"match": "pending"},
    {"exact": "pending", "fp": "pending", "match": "pending"},
    {"exact": "pending", "next_attempt_at": 4_000_000_000},
    {"exact": "current", "fp": "pending", "next_attempt_at": 4_000_000_000},
    {"match": "pending", "next_attempt_at": 4_000_000_000},
    {"exact": "failed"},
    {"exact": "current", "fp": "failed"},
    {"exact": "failed", "fp": "pending"},
    {"exact": "failed", "fp": "pending", "match": "pending"},
    {"exact": "current", "fp": "current", "match": "current"},
]


def test_identity_backlog_counts_what_the_identity_queue_takes_over_every_row_kind(
    db: Database,
) -> None:
    from app.core.owner import ANY_OWNER

    setup = connect(db.context.database_path)
    try:
        owner = user(db, "a", conn=setup)
        leaving = user(db, "gone", deleting_at=10, conn=setup)
        for kind in _ROW_KINDS:
            track(db, owner, **kind, conn=setup)
            journalled = track(db, owner, **kind, conn=setup)
            run(
                db,
                "INSERT INTO edit_journal (intent, uuid_id, created_at, owner_id)"
                " VALUES ('inplace', ?, 0, ?)",
                (journalled, owner),
                conn=setup,
            )
            pending = track(db, owner, **kind, conn=setup)
            setup.commit()  # the marker is written by a separate writer
            mark_pending_deletion(db.context.database_path, pending)
            track(db, leaving, **kind, conn=setup)
        setup.commit()
    finally:
        setup.close()

    counted = db.identity_backlog()["pending"]
    taken = 0
    updates = connect(db.context.database_path)
    try:
        while (
            uuid_id := db.next_identity_work(
                8_000_000_000, skip={}, owner_id=ANY_OWNER, fingerprint=True
            )
        ) is not None:
            taken += 1
            assert taken <= len(_ROW_KINDS) * 4
            run(
                db,
                "UPDATE track_audio_identity SET exact_state = 'current', fp_state = 'current',"
                " match_state = 'current' WHERE uuid_id = ?",
                (uuid_id,),
                conn=updates,
            )
            updates.commit()  # before the next read of the queue
    finally:
        updates.close()
    assert taken > 0
    assert counted == taken
