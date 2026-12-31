"""An upload item's ``hold_reason`` means something only while it is
``review_ready``, and its ``conflict_track_uuids`` only while it is
``duplicate_conflict``: the one item transition and retry clear them when the
item leaves that state. Rows are set and read with plain SQL."""

import json
import sqlite3
from collections.abc import Iterator
from pathlib import Path

import pytest

from app.core.upload_states import HoldReason
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_worker_fixtures import sql
from tests.schema_fixtures import INIT_SQL
from tests.upload_commit_fixtures import ready_item
from tests.upload_validation_fixtures import item_row, new_uuid, stage_item

NOW = 1_700_000_000


def move(
    db: OwnedTestDatabase,
    staged: dict,
    *,
    from_state: str,
    to_state: str,
    fields: dict[str, str] | None = None,
) -> bool:
    with db._connection(commit=True, immediate=True) as conn:
        return db._transition_upload_item_in(
            conn,
            owner_id=staged["owner_id"],
            item_uuid=staged["item_uuid"],
            from_states=(from_state,),
            to_state=to_state,
            now=NOW,
            fields=fields,
        )


def held(db: OwnedTestDatabase, tmp_path: Path) -> dict:
    staged = ready_item(db, tmp_path)
    sql(
        db,
        "UPDATE upload_items SET hold_reason = 'needs_tags' WHERE item_uuid = ?",
        (staged["item_uuid"],),
    )
    return staged


def conflicting(db: OwnedTestDatabase, tmp_path: Path) -> dict:
    staged = stage_item(db, tmp_path, state="duplicate_conflict")
    sql(
        db,
        "UPDATE upload_items SET conflict_track_uuids = ? WHERE item_uuid = ?",
        ('["t"]', staged["item_uuid"]),
    )
    return staged


@pytest.mark.parametrize(
    "to_state, fields",
    [
        ("committing", None),
        ("cancelled", None),
        ("expired", None),
        (
            "duplicate",
            {
                "result_track_uuid": "11111111-1111-4111-8111-111111111111",
                "duplicate_kind": "exact",
            },
        ),
    ],
)
def test_leaving_review_clears_the_hold_reason(
    db: OwnedTestDatabase, tmp_path: Path, to_state: str, fields: dict[str, str] | None
) -> None:
    staged = held(db, tmp_path)

    assert move(db, staged, from_state="review_ready", to_state=to_state, fields=fields)

    row = item_row(db, staged)
    assert (row["state"], row["hold_reason"]) == (to_state, None)


@pytest.mark.parametrize(
    "to_state, fields",
    [
        (
            "duplicate",
            {
                "result_track_uuid": "11111111-1111-4111-8111-111111111111",
                "duplicate_kind": "exact",
            },
        ),
        ("cancelled", None),
        ("expired", None),
    ],
)
def test_leaving_a_conflict_clears_the_conflict_list(
    db: OwnedTestDatabase, tmp_path: Path, to_state: str, fields: dict[str, str] | None
) -> None:
    staged = conflicting(db, tmp_path)

    assert move(db, staged, from_state="duplicate_conflict", to_state=to_state, fields=fields)

    row = item_row(db, staged)
    assert (row["state"], row["conflict_track_uuids"]) == (to_state, None)


def test_entering_a_conflict_stores_the_given_list(db: OwnedTestDatabase, tmp_path: Path) -> None:
    staged = stage_item(db, tmp_path, state="committing")
    tracks = json.dumps([new_uuid(), new_uuid()])

    assert move(
        db,
        staged,
        from_state="committing",
        to_state="duplicate_conflict",
        fields={"conflict_track_uuids": tracks},
    )

    row = item_row(db, staged)
    assert (row["state"], row["conflict_track_uuids"]) == ("duplicate_conflict", tracks)


def test_no_transition_enters_review(db: OwnedTestDatabase, tmp_path: Path) -> None:
    staged = stage_item(db, tmp_path, state="validating")
    before = item_row(db, staged)

    with pytest.raises(
        ValueError, match="an item enters review_ready only through its three writers"
    ):
        move(db, staged, from_state="validating", to_state="review_ready")

    assert item_row(db, staged) == before


def test_a_caller_cannot_set_the_hold_reason(db: OwnedTestDatabase, tmp_path: Path) -> None:
    staged = held(db, tmp_path)
    before = item_row(db, staged)

    with pytest.raises(ValueError, match="unsupported transition fields"):
        move(
            db,
            staged,
            from_state="review_ready",
            to_state="committing",
            fields={"hold_reason": "needs_tags"},
        )

    assert item_row(db, staged) == before


def test_retrying_a_conflict_clears_the_conflict_list(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    staged = conflicting(db, tmp_path)

    outcome, _ = db.retry_upload_item(
        staged["item_uuid"],
        owner_id=staged["owner_id"],
        expected_review_version=0,
        now=NOW,
        source_checked=(
            db.get_upload_item_source_path(staged["item_uuid"], owner_id=staged["owner_id"]),
            True,
        ),
    )

    row = item_row(db, staged)
    assert (outcome, row["state"], row["conflict_track_uuids"]) == (
        "validating",
        "validating",
        None,
    )


ITEM_STATES = (
    "allocated",
    "receiving",
    "validating",
    "review_ready",
    "committing",
    "imported",
    "duplicate",
    "expanded",
    "failed",
    "duplicate_conflict",
    "expired",
    "cancelled",
)
_STATE_NEEDS = {
    "imported": {"result_track_uuid": "t", "result_revision": 1},
    "duplicate": {"result_track_uuid": "t", "duplicate_kind": "exact"},
    "expanded": {"kind": "zip"},
    "failed": {"error_code": "x"},
}


@pytest.fixture
def schema_conn() -> Iterator[sqlite3.Connection]:
    connection = sqlite3.connect(":memory:")
    connection.executescript(INIT_SQL.read_text())
    try:
        yield connection
    finally:
        connection.close()


def put_item(conn: sqlite3.Connection, state: str, **extra: object) -> str:
    values = {
        "owner_id": 1,
        "item_uuid": new_uuid(),
        "batch_uuid": "b",
        "filename": "a.flac",
        "selection_index": 0,
        "expected_bytes": 1,
        "expected_sha256": "0" * 64,
        "state": state,
        "created_at": 1,
        "updated_at": 1,
        "progress_at": 1,
        **_STATE_NEEDS.get(state, {}),
        **extra,
    }
    conn.execute(
        f"INSERT INTO upload_items ({', '.join(values)}) VALUES ({', '.join('?' * len(values))})",
        tuple(values.values()),
    )
    return str(values["item_uuid"])


def test_the_item_state_list_is_the_one_the_tests_walk(schema_conn: sqlite3.Connection) -> None:
    [(sql_text,)] = schema_conn.execute("SELECT sql FROM sqlite_master WHERE name = 'upload_items'")
    assert all(f"'{state}'" in sql_text for state in ITEM_STATES)
    assert len(ITEM_STATES) == 12


@pytest.mark.parametrize("state", [s for s in ITEM_STATES if s != "review_ready"])
def test_a_hold_reason_outside_review_is_refused(
    schema_conn: sqlite3.Connection, state: str
) -> None:
    with pytest.raises(sqlite3.IntegrityError, match="hold_reason IS NULL OR state"):
        put_item(schema_conn, state, hold_reason="needs_tags")


@pytest.mark.parametrize("reason", list(HoldReason))
def test_a_hold_reason_in_review_is_stored(
    schema_conn: sqlite3.Connection, reason: HoldReason
) -> None:
    item = put_item(schema_conn, "review_ready", hold_reason=reason.value)

    [(stored,)] = schema_conn.execute(
        "SELECT hold_reason FROM upload_items WHERE item_uuid = ?", (item,)
    )
    assert stored == reason.value


@pytest.mark.parametrize("state", [s for s in ITEM_STATES if s != "duplicate_conflict"])
def test_a_conflict_list_outside_a_conflict_is_refused(
    schema_conn: sqlite3.Connection, state: str
) -> None:
    with pytest.raises(sqlite3.IntegrityError):
        put_item(schema_conn, state, conflict_track_uuids='["t"]')


def test_a_conflict_list_in_a_conflict_is_stored(schema_conn: sqlite3.Connection) -> None:
    item = put_item(schema_conn, "duplicate_conflict", conflict_track_uuids='["t"]')

    [(stored,)] = schema_conn.execute(
        "SELECT conflict_track_uuids FROM upload_items WHERE item_uuid = ?", (item,)
    )
    assert stored == '["t"]'


def test_an_item_keeps_no_copy_of_the_journals_track_uuid_and_final_path(
    schema_conn: sqlite3.Connection,
) -> None:
    item_columns = {row[1] for row in schema_conn.execute("PRAGMA table_info(upload_items)")}
    journal_columns = {
        row[1] for row in schema_conn.execute("PRAGMA table_info(upload_commit_journal)")
    }

    assert not {"reserved_track_uuid", "final_path"} & item_columns
    assert {"reserved_track_uuid", "final_path"} <= journal_columns
