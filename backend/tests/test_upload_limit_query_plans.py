"""The limit check at allocation reads through indexes only: the plan of each statement
that ``allocate_upload_batch`` runs for the limit is asserted, so a change that turns an
indexed sum into a scan of ``upload_items`` or ``tracks`` fails here."""

import re
import uuid
from collections.abc import Callable

from app.library import Library
from app.models.uploads import AllocationRequest
from tests.database_fixtures import OwnedTestDatabase
from tests.generated_rows import fill_user
from tests.owned_database import add_test_user
from tests.test_query_plans import _real_connect, _traced


def _allocation_reads(db: OwnedTestDatabase, owner_id: int) -> list[tuple[str, list[str]]]:
    """The SELECT statements one new allocation runs (values bound in), and the plan of
    each, taken from the statements the product code really sent."""
    request = AllocationRequest.model_validate(
        {
            "batch_uuid": str(uuid.uuid4()),
            "items": [
                {
                    "item_uuid": str(uuid.uuid4()),
                    "filename": "a.flac",
                    "byte_length": 10,
                    "sha256": "ab" * 32,
                }
            ],
        }
    )
    statements, tracing = _traced(db)
    with tracing:
        assert Library(db, owner_id).allocate_upload_batch(
            request,
            now=1,
            admit=lambda totals: None,
            default_limit_bytes=10**12,
        )
    reads = [s for s in statements if s.lstrip().upper().startswith("SELECT")]
    conn = _real_connect(db.context.database_path)
    try:
        return [
            (read, [row[3] for row in conn.execute("EXPLAIN QUERY PLAN " + read)]) for read in reads
        ]
    finally:
        conn.close()


def _plan_of(reads: list[tuple[str, list[str]]], *fragments: str) -> str:
    (plan,) = [
        "\n".join(plan)
        for read, plan in reads
        if all(fragment in re.sub(r"\s+", " ", read) for fragment in fragments)
    ]
    return plan


def test_the_limit_check_at_allocation_reads_through_indexes_and_scans_no_table(
    db: OwnedTestDatabase,
) -> None:
    sam, alex = add_test_user(db, "sam"), add_test_user(db, "alex")
    fill_user(db, owner_id=sam, tracks=50, items=50, reservations=50)
    fill_user(db, owner_id=alex, tracks=500, items=500, reservations=500)

    reads = _allocation_reads(db, sam)

    announced = _plan_of(reads, "SUM(expected_bytes)", "FROM upload_items")
    assert (
        "SEARCH upload_items USING INDEX idx_upload_items_owner_state (owner_id=? AND state=?)"
        in announced
    )
    library = _plan_of(reads, "SUM(file_size)", "FROM tracks")
    assert "SEARCH tracks USING COVERING INDEX idx_tracks_owner_size" in library
    counted = _plan_of(reads, "SUM(bytes)", "FROM storage_reservations")
    assert (
        "SEARCH storage_reservations USING COVERING INDEX idx_storage_reservations_owner" in counted
    )
    limit = _plan_of(reads, "SELECT storage_limit_kind, storage_limit_bytes", "FROM users")
    assert "SEARCH users USING INTEGER PRIMARY KEY" in limit

    for read, plan in reads:
        for line in plan:
            assert "SCAN upload_items" not in line and "SCAN tracks" not in line, (read, plan)


# The janitor's hourly reads: each plan is read from the statement the product sent.
def _janitor_read(db: OwnedTestDatabase, call: Callable[[], object]) -> list[tuple[str, str]]:
    statements, tracing = _traced(db)
    with tracing:
        call()
    reads = [s for s in statements if s.lstrip().upper().startswith("SELECT")]
    conn = _real_connect(db.context.database_path)
    try:
        return [
            (read, "\n".join(row[3] for row in conn.execute("EXPLAIN QUERY PLAN " + read)))
            for read in reads
        ]
    finally:
        conn.close()


def test_the_staged_ended_list_does_not_visit_rows_without_a_path(db: OwnedTestDatabase) -> None:
    sam = add_test_user(db, "sam")
    fill_user(db, owner_id=sam, tracks=5, items=50, reservations=5)

    ((_read, plan),) = _janitor_read(db, db.list_staged_ended_upload_items)

    # The partial index holds only the rows the list answers, so reading all of it is the list.
    assert plan == "SCAN upload_items USING INDEX idx_upload_items_ended_staged", plan


def test_the_ended_list_since_a_time_reads_the_ended_rows_by_their_update_time(
    db: OwnedTestDatabase,
) -> None:
    sam = add_test_user(db, "sam")
    fill_user(db, owner_id=sam, tracks=5, items=50, reservations=5)

    ((_read, plan),) = _janitor_read(db, lambda: db.list_ended_upload_items(updated_since=5))

    assert "idx_upload_items_ended_updated (updated_at>?)" in plan, plan
    assert "SCAN upload_items" not in plan, plan


def test_the_retention_list_reads_the_batches_by_their_update_time(db: OwnedTestDatabase) -> None:
    ((_read, plan),) = _janitor_read(
        db, lambda: db.list_upload_batches_for_retention(updated_before=5)
    )

    assert "idx_upload_batches_updated (updated_at<?)" in plan, plan
    assert "SCAN upload_batches" not in plan, plan
