"""Imported, cancelled and duplicate receipts remain 30 days for the UI;
idempotency receipts for commit are retained separately and never pruned. A
batch whose items have all ended, that nothing on disk or in the ledger still
depends on, and that has not changed for 30 days is pruned with its items
(identity and acknowledgement rows cascade). Operation receipts are never
pruned. Replaying the allocation of a pruned batch answers 410
``upload_batch_expired`` and never re-creates it."""

import sqlite3
from collections.abc import Callable
from contextlib import AbstractContextManager
from pathlib import Path

import pytest

from app.core import storage_purposes
from app.core.upload_states import CANCELLABLE
from app.database import core
from app.services.upload_janitor import UploadJanitor
from tests.conftest import AppClient
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_worker_fixtures import sql
from tests.owned_database import add_test_user
from tests.rows import must
from tests.sqlite_helpers import sql_dicts, trace_connections
from tests.upload_validation_fixtures import stage_item

DAY = 86_400
NOW = 2_000_000_000
OLD = NOW - 30 * DAY
YOUNG = OLD + 1
ENDED = {
    "imported": ", result_track_uuid = 't', result_revision = 1",
    "duplicate": ", result_track_uuid = 't', duplicate_kind = 'exact'",
    "expanded": ", kind = 'zip'",
    "cancelled": "",
    "expired": "",
}


def janitor(db: OwnedTestDatabase, music: Path, now: int = NOW) -> UploadJanitor:
    return UploadJanitor(
        db,
        uploads_root=music / ".uploads",
        music_library_dir=music,
        cover_art=None,
        clock=lambda: now,
    )


def ended_item(
    db: OwnedTestDatabase,
    music: Path,
    state: str = "imported",
    *,
    updated_at: int = OLD,
    owner_id: int | None = None,
    batch_uuid: str | None = None,
) -> dict:
    """An ended item whose files and quota row are already gone."""
    staged = stage_item(
        db,
        music / ".uploads",
        state="review_ready",
        owner_id=owner_id,
        batch_uuid=batch_uuid,
        progress_at=0,
    )
    owner, item = staged["owner_id"], staged["item_uuid"]
    staged["source"].unlink()
    staged["source"].parent.rmdir()
    sql(
        db,
        f"UPDATE upload_items SET state = ?{ENDED[state]}, source_path = NULL, updated_at = ?"
        " WHERE owner_id = ? AND item_uuid = ?",
        (state, updated_at, owner, item),
    )
    sql(
        db,
        "UPDATE upload_batches SET updated_at = ? WHERE owner_id = ? AND batch_uuid = ?",
        (updated_at, owner, staged["batch_uuid"]),
    )
    sql(
        db, "DELETE FROM storage_reservations WHERE owner_id = ? AND subject_ref = ?", (owner, item)
    )
    return staged


def batch_rows(db: OwnedTestDatabase, staged: dict) -> list[dict]:
    return sql(
        db,
        "SELECT batch_uuid FROM upload_batches WHERE owner_id = ? AND batch_uuid = ?",
        (staged["owner_id"], staged["batch_uuid"]),
    )


def item_rows(db: OwnedTestDatabase, staged: dict) -> list:
    return sql(
        db,
        "SELECT item_uuid FROM upload_items WHERE owner_id = ? AND batch_uuid = ?",
        (staged["owner_id"], staged["batch_uuid"]),
    )


def add_receipt(db: OwnedTestDatabase, staged: dict, op: str) -> None:
    sql(
        db,
        "INSERT INTO operation_receipts (owner_id, operation_uuid, kind, request_hash, created_at,"
        " result_ref) VALUES (?, ?, 'upload_commit', ?, 0, ?)",
        (staged["owner_id"], op, "a" * 64, staged["item_uuid"]),
    )


@pytest.mark.parametrize("state", sorted(ENDED))
def test_an_ended_batch_older_than_thirty_days_is_pruned_with_its_items(
    db: OwnedTestDatabase, music: Path, state: str
) -> None:
    staged = ended_item(db, music, state)
    op = "11111111-0000-4000-8000-000000000001"
    add_receipt(db, staged, op)
    sql(
        db,
        "INSERT INTO upload_item_acknowledgements (owner_id, item_uuid, subject_kind, subject_ref)"
        " VALUES (?, ?, 'library_track', 't')",
        (staged["owner_id"], staged["item_uuid"]),
    )

    janitor(db, music).run_once()

    assert batch_rows(db, staged) == []
    assert item_rows(db, staged) == []
    assert sql(db, "SELECT count(*) AS n FROM upload_item_acknowledgements")[0]["n"] == 0
    assert sql(db, "SELECT kind FROM operation_receipts WHERE operation_uuid = ?", (op,)) == [
        {"kind": "upload_commit"}
    ]  # receipts are never pruned
    assert not (music / ".uploads" / str(staged["owner_id"]) / staged["batch_uuid"]).exists()


def test_a_batch_changed_within_thirty_days_is_kept(db: OwnedTestDatabase, music: Path) -> None:
    staged = ended_item(db, music, updated_at=YOUNG)

    janitor(db, music).run_once()

    assert batch_rows(db, staged) != []


def test_a_batch_with_one_recent_item_is_kept(db: OwnedTestDatabase, music: Path) -> None:
    old = ended_item(db, music)
    ended_item(db, music, batch_uuid=old["batch_uuid"], updated_at=YOUNG)
    sql(
        db,
        "UPDATE upload_batches SET updated_at = ? WHERE batch_uuid = ?",
        (OLD, old["batch_uuid"]),
    )

    janitor(db, music).run_once()

    assert len(item_rows(db, old)) == 2


@pytest.mark.parametrize(
    "state",
    [
        "allocated",
        "review_ready",
        "failed",
        "duplicate_conflict",
        "receiving",
        "validating",
        "committing",
    ],
)
def test_a_batch_with_an_item_that_has_not_ended_is_kept(
    db: OwnedTestDatabase, music: Path, state: str
) -> None:
    done = ended_item(db, music)
    live = stage_item(
        db, music / ".uploads", state="review_ready", batch_uuid=done["batch_uuid"], progress_at=NOW
    )
    extra = ", error_code = 'x'" if state == "failed" else ""
    sql(
        db,
        f"UPDATE upload_items SET state = ?{extra}, updated_at = ? WHERE item_uuid = ?",
        (state, OLD, live["item_uuid"]),
    )

    janitor(db, music).run_once()

    assert len(item_rows(db, done)) == 2
    assert live["source"].exists()
    assert (music / ".uploads" / str(done["owner_id"]) / done["batch_uuid"]).exists()


def test_a_batch_whose_item_still_records_a_file_is_kept(
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    staged = ended_item(db, music, "cancelled")
    sql(
        db,
        "UPDATE upload_items SET part_path = ? WHERE item_uuid = ?",
        (str(music / "elsewhere.part"), staged["item_uuid"]),
    )  # outside the stage: never removed

    janitor(db, music).run_once()

    assert batch_rows(db, staged) != []


def test_a_batch_with_a_reservation_left_is_kept(db: OwnedTestDatabase, music: Path) -> None:
    staged = ended_item(db, music, "cancelled")
    sql(
        db,
        "INSERT INTO storage_reservations (owner_id, purpose, subject_ref, bytes, lease_boot_id,"
        " created_at) VALUES (?, 'upload_source', ?, 5, NULL, 0)",
        (staged["owner_id"], staged["item_uuid"]),
    )
    stray = music / ".uploads" / str(staged["owner_id"]) / staged["batch_uuid"] / "stray.bin"
    stray.write_bytes(b"?")

    janitor(db, music).run_once()

    assert batch_rows(db, staged) != []
    assert stray.exists()


def _every_purpose() -> list[str]:
    return sorted(storage_purposes.ALL_PURPOSES)


@pytest.mark.parametrize("purpose", _every_purpose())
def test_a_batch_whose_item_is_the_subject_of_a_reservation_of_any_purpose_is_kept(
    db: OwnedTestDatabase, music: Path, purpose: str
) -> None:
    staged = ended_item(db, music, "cancelled")
    sql(
        db,
        "INSERT INTO storage_reservations (owner_id, purpose, subject_ref, bytes, lease_boot_id,"
        " created_at) VALUES (?, ?, ?, 0, NULL, 0)",
        (staged["owner_id"], purpose, staged["item_uuid"]),
    )

    janitor(db, music).run_once()

    assert batch_rows(db, staged) != []


def test_a_batch_with_a_journal_row_left_is_kept(db: OwnedTestDatabase, music: Path) -> None:
    staged = ended_item(db, music, "imported")
    op = "22222222-0000-4000-8000-000000000002"
    add_receipt(db, staged, op)
    work = music / ".uploads" / "elsewhere"  # not in the owner's stage: the clean-up keeps the row
    sql(
        db,
        "INSERT INTO upload_commit_journal (owner_id, operation_uuid, item_uuid, state,"
        " base_review_version, reserved_track_uuid, edits, write_tags, acknowledged_duplicates,"
        " source_path, work_path, created_at, updated_at) VALUES (?, ?, ?, "
        "'imported', 0, 't', '{}', 0, '{}', ?, ?, 0, 0)",
        (staged["owner_id"], op, staged["item_uuid"], str(staged["source"]), str(work)),
    )
    work.write_bytes(b"?")
    sql(
        db,
        "INSERT INTO storage_reservations (owner_id, purpose, subject_ref, bytes, lease_boot_id,"
        " created_at) VALUES (?, 'upload_work', ?, 1, NULL, 0)",
        (staged["owner_id"], op),
    )
    stray = music / ".uploads" / str(staged["owner_id"]) / staged["batch_uuid"] / "stray.bin"
    stray.write_bytes(b"?")

    janitor(db, music).run_once()

    assert batch_rows(db, staged) != []
    assert stray.exists()


def test_a_batch_folder_holding_an_unknown_file_goes_with_the_batch(
    db: OwnedTestDatabase, music: Path
) -> None:
    staged = ended_item(db, music)
    stray = music / ".uploads" / str(staged["owner_id"]) / staged["batch_uuid"] / "stray.bin"
    stray.write_bytes(b"?")

    janitor(db, music).run_once()

    assert not stray.parent.exists()
    assert batch_rows(db, staged) == []


def test_only_the_old_batches_of_every_user_go(db: OwnedTestDatabase, music: Path) -> None:
    other = add_test_user(db, "other")
    mine_old = ended_item(db, music)
    theirs_old = ended_item(db, music, owner_id=other)
    theirs_young = ended_item(db, music, owner_id=other, updated_at=YOUNG)

    janitor(db, music).run_once()

    assert batch_rows(db, mine_old) == []
    assert batch_rows(db, theirs_old) == []
    assert batch_rows(db, theirs_young) != []


def test_an_expired_item_goes_thirty_days_after_it_expired(
    db: OwnedTestDatabase, music: Path
) -> None:
    staged = stage_item(db, music / ".uploads", state="review_ready", progress_at=NOW - 7 * DAY)
    janitor(db, music).run_once()  # expires now
    assert batch_rows(db, staged) != []

    janitor(db, music, now=NOW + 30 * DAY - 1).run_once()
    assert batch_rows(db, staged) != []

    janitor(db, music, now=NOW + 30 * DAY).run_once()
    assert batch_rows(db, staged) == []


# ── allocation replay after pruning (API) ────────────────────────────────


def test_replaying_the_allocation_of_a_pruned_batch_answers_410(app_client: AppClient) -> None:
    from app.routers.uploads import upload_clock

    app_client.app.dependency_overrides[upload_clock] = lambda: NOW
    body = {
        "batch_uuid": "33333333-0000-4000-8000-000000000003",
        "items": [
            {
                "item_uuid": "44444444-0000-4000-8000-000000000004",
                "filename": "a.flac",
                "byte_length": 3,
                "sha256": "b" * 64,
            }
        ],
    }
    assert app_client.post("/tracks/uploads", json=body).status_code == 201
    assert (
        app_client.delete(f"/tracks/uploads/items/{body['items'][0]['item_uuid']}").status_code
        == 200
    )
    db = app_client.app.state.database
    root = app_client.app.state.upload_receipt.uploads_root
    UploadJanitor(
        db,
        uploads_root=root,
        music_library_dir=root.parent,
        cover_art=None,
        clock=lambda: NOW + 30 * DAY,
    ).run_once()
    assert app_client.get(f"/tracks/uploads/{body['batch_uuid']}").status_code == 404

    response = app_client.post("/tracks/uploads", json=body)

    assert response.status_code == 410, response.text
    detail = response.json()["detail"]
    assert (detail["error"], detail["retryable"]) == ("upload_batch_expired", False)
    assert app_client.get(f"/tracks/uploads/{body['batch_uuid']}").status_code == 404
    changed = {**body, "label": "other"}
    assert app_client.post("/tracks/uploads", json=changed).status_code == 409


def test_the_retention_list_runs_one_statement_whatever_the_number_of_batches(
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    for _ in range(3):
        first = ended_item(db, music)
        ended_item(db, music, batch_uuid=first["batch_uuid"])
    statements: list[str] = []
    monkeypatch.setattr(
        core, "open_connection", trace_connections(core.open_connection, statements)
    )

    rows = db.list_upload_batches_for_retention(updated_before=NOW)

    assert len(rows) == 3
    assert len([s for s in statements if s.lstrip().upper().startswith("SELECT")]) == 1
    assert all(set(row) == {"owner_id", "batch_uuid"} for row in rows)


# A finished item's identity row is read by nothing: the staged match reads only the
# states that wait, and a retry writes a new row. It goes when the item ends.
def _identity_row(db: OwnedTestDatabase, staged: dict) -> None:
    sql(
        db,
        "INSERT INTO upload_item_audio_identity (owner_id, item_uuid, exact_state, computed_at,"
        " fp_state) VALUES (?, ?, 'failed', 1, 'unavailable')",
        (staged["owner_id"], staged["item_uuid"]),
    )


def _identity_rows(db: OwnedTestDatabase, staged: dict) -> list:
    return sql(
        db,
        "SELECT item_uuid FROM upload_item_audio_identity WHERE owner_id = ? AND item_uuid = ?",
        (staged["owner_id"], staged["item_uuid"]),
    )


def _review_item(db: OwnedTestDatabase, music: Path) -> dict:
    staged = stage_item(db, music / ".uploads", state="review_ready", progress_at=0)
    # No length: the end of an item remembers the file of a selected item by its digest and
    # length, which needs a library track this test does not make.
    sql(
        db, "UPDATE upload_items SET expected_bytes = 0 WHERE item_uuid = ?", (staged["item_uuid"],)
    )
    _identity_row(db, staged)
    return staged


def _end_through_the_transition(
    db: OwnedTestDatabase, staged: dict, state: str, fields: dict[str, object]
) -> None:
    with db._connection(commit=True, immediate=True) as conn:
        assert db._transition_upload_item_in(
            conn,
            owner_id=staged["owner_id"],
            item_uuid=staged["item_uuid"],
            from_states=("review_ready",),
            to_state=state,
            now=NOW,
            fields=fields,
        )


def test_an_item_that_ends_leaves_no_identity_row(db: OwnedTestDatabase, music: Path) -> None:
    imported, duplicate, cancelled, expired = (_review_item(db, music) for _ in range(4))
    _review_item(db, music)  # the newest row waits (an ended newest row is kept)
    _end_through_the_transition(
        db, imported, "imported", {"result_track_uuid": "t", "result_revision": 1}
    )
    with db._connection(commit=True, immediate=True) as conn:
        assert db._end_item_as_duplicate_in(
            conn,
            owner_id=duplicate["owner_id"],
            item_uuid=duplicate["item_uuid"],
            from_states=("review_ready",),
            track_uuid="t",
            kind="exact",
            now=NOW,
        )
    db.cancel_upload_item(
        cancelled["item_uuid"],
        owner_id=cancelled["owner_id"],
        from_states=["review_ready"],
        now=NOW,
    )
    assert db.expire_upload_item(
        expired["item_uuid"],
        owner_id=expired["owner_id"],
        from_state="review_ready",
        progress_before=NOW,
        now=NOW,
    )

    for staged in (imported, duplicate, cancelled, expired):
        assert _identity_rows(db, staged) == [], staged


def test_a_cancel_given_a_one_shot_iterator_of_states_still_cancels_the_item(
    db: OwnedTestDatabase, music: Path
) -> None:
    staged = _review_item(db, music)

    changed, _, _ = db.cancel_upload_item(
        staged["item_uuid"],
        owner_id=staged["owner_id"],
        from_states=iter(["review_ready"]),
        now=NOW,
    )

    assert changed
    assert (
        sql(db, "SELECT state FROM upload_items WHERE item_uuid = ?", (staged["item_uuid"],))[0][
            "state"
        ]
        == "cancelled"
    )


def test_the_children_of_a_cancelled_archive_leave_no_identity_row(
    db: OwnedTestDatabase, music: Path
) -> None:
    child = _review_item(db, music)
    _review_item(db, music)  # the newest row waits (an ended newest row is kept)
    parent = stage_item(
        db, music / ".uploads", state="review_ready", progress_at=0, batch_uuid=child["batch_uuid"]
    )
    sql(
        db,
        "UPDATE upload_items SET kind = 'zip', state = 'expanded' WHERE item_uuid = ?",
        (parent["item_uuid"],),
    )
    sql(
        db,
        "UPDATE upload_items SET parent_item_uuid = ?, member_order_key = 'a' WHERE item_uuid = ?",
        (parent["item_uuid"], child["item_uuid"]),
    )

    db.cancel_upload_item(
        parent["item_uuid"], owner_id=parent["owner_id"], from_states=sorted(CANCELLABLE), now=NOW
    )

    assert _identity_rows(db, child) == []


def test_only_the_newest_row_outlives_its_ended_item_so_the_watermark_never_falls(
    db: OwnedTestDatabase, music: Path
) -> None:
    first, second, newest = (_review_item(db, music) for _ in range(3))
    (top,) = sql(db, "SELECT MAX(rowid) AS top FROM upload_item_audio_identity")
    _end_through_the_transition(
        db, newest, "imported", {"result_track_uuid": "t", "result_revision": 1}
    )
    db.cancel_upload_item(
        second["item_uuid"], owner_id=second["owner_id"], from_states=["review_ready"], now=NOW
    )

    assert _identity_rows(db, second) == []
    assert len(_identity_rows(db, newest)) == 1
    assert len(_identity_rows(db, first)) == 1
    assert sql(db, "SELECT MAX(rowid) AS top FROM upload_item_audio_identity") == [top]


def test_an_item_that_has_not_ended_keeps_its_identity_row(
    db: OwnedTestDatabase, music: Path
) -> None:
    waiting, committing, validating = (_review_item(db, music) for _ in range(3))
    sql(
        db,
        "UPDATE upload_items SET state = 'committing' WHERE item_uuid = ?",
        (committing["item_uuid"],),
    )
    sql(
        db,
        "UPDATE upload_items SET state = 'validating' WHERE item_uuid = ?",
        (validating["item_uuid"],),
    )
    _end_through_the_transition(
        db, _review_item(db, music), "imported", {"result_track_uuid": "t", "result_revision": 1}
    )

    for staged in (waiting, committing, validating):
        assert len(_identity_rows(db, staged)) == 1, staged


def test_a_dry_run_prune_holds_no_write_lock(
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    staged = ended_item(db, music)
    statements: list[str] = []
    monkeypatch.setattr(
        core, "open_connection", trace_connections(core.open_connection, statements)
    )

    would = db.prune_upload_batch(
        owner_id=staged["owner_id"],
        batch_uuid=staged["batch_uuid"],
        updated_before=NOW,
        dry_run=True,
    )
    assert would is True
    assert not any("BEGIN" in s.upper() for s in statements), statements
    assert batch_rows(db, staged)

    statements.clear()
    assert (
        db.prune_upload_batch(
            owner_id=staged["owner_id"], batch_uuid=staged["batch_uuid"], updated_before=NOW
        )
        is True
    )
    assert "BEGIN IMMEDIATE" in statements
    assert not batch_rows(db, staged)


def test_a_traced_connector_records_what_the_connection_runs_and_hands_back_the_same_connection(
    tmp_path: Path,
) -> None:
    opened = []

    def connect(database: Path) -> sqlite3.Connection:
        conn = sqlite3.connect(database)
        opened.append(conn)
        return conn

    statements: list[str] = []
    conn = trace_connections(connect, statements)(tmp_path / "traced.sqlite")
    try:
        assert conn is opened[0]
        conn.execute("SELECT 1")
    finally:
        conn.close()

    assert statements == ["SELECT 1"]


def test_the_identity_helpers_see_what_a_fresh_connection_committed(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    from tests import identity_rows
    from tests import identity_worker_fixtures as fixtures

    assert fixtures.sql is sql_dicts
    uuid_id = fixtures.add_track(db, tmp_path / "a.flac")

    fixtures.set_identity(db, uuid_id, exact_state="failed")

    assert must(fixtures.identity(db, uuid_id))["exact_state"] == "failed"
    assert identity_rows._identity(db, uuid_id) == fixtures.identity(db, uuid_id)
    assert fixtures.identity(db, "no-such-track") is None


def _old_archive_batch(db: OwnedTestDatabase, music: Path, children: int = 5) -> dict:
    """An old batch of one ended archive parent and ended children: no path, no reservation."""
    parent = ended_item(db, music, "expanded")
    kids = [
        ended_item(db, music, "cancelled", batch_uuid=parent["batch_uuid"]) for _ in range(children)
    ]
    for number, kid in enumerate(kids):
        sql(
            db,
            "UPDATE upload_items SET parent_item_uuid = ?, member_order_key = ? "
            "WHERE item_uuid = ?",
            (parent["item_uuid"], f"k{number}", kid["item_uuid"]),
        )
    return parent


def _count_write_transactions(
    db: OwnedTestDatabase,
    monkeypatch: pytest.MonkeyPatch,
    *,
    fail_on: int | None = None,
    before: Callable[[int], object] | None = None,
) -> list[int]:
    writes: list[int] = []
    real = type(db)._connection

    def counting(
        self: OwnedTestDatabase, *args: object, **kwargs: object
    ) -> AbstractContextManager[sqlite3.Connection]:
        if kwargs.get("immediate"):
            writes.append(len(writes) + 1)
            if before is not None:
                before(writes[-1])
            if writes[-1] == fail_on:
                raise sqlite3.OperationalError("database is locked")
        return real(self, *args, **kwargs)

    monkeypatch.setattr(type(db), "_connection", counting)
    return writes


def test_pruning_a_batch_deletes_its_items_in_chunks_of_one_transaction_each(
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr("app.database.core.ROWS_PER_TRANSACTION", 2)
    parent = _old_archive_batch(db, music)
    writes = _count_write_transactions(db, monkeypatch)

    assert (
        db.prune_upload_batch(
            owner_id=parent["owner_id"], batch_uuid=parent["batch_uuid"], updated_before=NOW
        )
        is True
    )

    assert not item_rows(db, parent)
    assert not batch_rows(db, parent)
    assert len(writes) >= 4, writes


def test_a_prune_cut_between_chunks_leaves_only_ended_rows_and_the_next_pass_finishes(
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr("app.database.core.ROWS_PER_TRANSACTION", 2)
    parent = _old_archive_batch(db, music)
    _count_write_transactions(db, monkeypatch, fail_on=3)

    with pytest.raises(sqlite3.OperationalError):
        db.prune_upload_batch(
            owner_id=parent["owner_id"], batch_uuid=parent["batch_uuid"], updated_before=NOW
        )

    assert batch_rows(db, parent)
    left = sql(
        db,
        "SELECT state, source_path, part_path FROM upload_items WHERE owner_id = ? "
        "AND batch_uuid = ?",
        (parent["owner_id"], parent["batch_uuid"]),
    )
    assert left and all(
        row["state"] in ("expanded", "cancelled")
        and row["source_path"] is None
        and row["part_path"] is None
        for row in left
    ), left

    assert (
        db.prune_upload_batch(
            owner_id=parent["owner_id"], batch_uuid=parent["batch_uuid"], updated_before=NOW
        )
        is True
    )
    assert not item_rows(db, parent)
    assert not batch_rows(db, parent)


def _whole_batch_checks(statements: list[str]) -> list[str]:
    """The kept query over every remaining row of the batch, not over one chunk's rowids."""
    flat = [" ".join(s.split()) for s in statements]
    return [
        s
        for s in flat
        if "upload_items.item_uuid AND i.rowid = (SELECT MAX(rowid)" in s and "rowid IN" not in s
    ]


# Reason: the test name alone is over the line limit
def test_pruning_a_large_batch_checks_the_whole_batch_only_before_its_first_and_in_its_last_transaction(  # noqa: E501
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr("app.database.core.ROWS_PER_TRANSACTION", 2)
    parent = _old_archive_batch(db, music, children=6)
    writes = _count_write_transactions(db, monkeypatch)
    statements: list[str] = []
    monkeypatch.setattr(
        core, "open_connection", trace_connections(core.open_connection, statements)
    )

    assert (
        db.prune_upload_batch(
            owner_id=parent["owner_id"], batch_uuid=parent["batch_uuid"], updated_before=NOW
        )
        is True
    )

    assert not item_rows(db, parent)
    assert not batch_rows(db, parent)
    assert len(writes) >= 5, writes
    begins = [
        number for number, s in enumerate(statements) if s.strip().upper() == "BEGIN IMMEDIATE"
    ]
    first, last = begins[0], begins[-1]
    assert len(_whole_batch_checks(statements[:first])) == 1, statements
    assert _whole_batch_checks(statements[first:last]) == [], statements
    assert len(_whole_batch_checks(statements[last:])) == 1, statements


def test_a_child_made_live_between_chunks_stops_the_prune(
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr("app.database.core.ROWS_PER_TRANSACTION", 2)
    parent = _old_archive_batch(db, music, children=6)
    owner, batch = parent["owner_id"], parent["batch_uuid"]
    planted = {
        row["item_uuid"]: row["state"]
        for row in sql(
            db,
            "SELECT item_uuid, state FROM upload_items WHERE owner_id = ? AND batch_uuid = ?",
            (owner, batch),
        )
    }
    live: list[str] = []

    def make_one_child_live(write: int) -> None:
        if write != 3:
            return
        child = sql(
            db,
            "SELECT item_uuid FROM upload_items WHERE owner_id = ? AND batch_uuid = ?"
            " AND parent_item_uuid IS NOT NULL ORDER BY rowid LIMIT 1",
            (owner, batch),
        )
        live.append(child[0]["item_uuid"])
        sql(
            db,
            "UPDATE upload_items SET state = 'validating', updated_at = ? WHERE owner_id = "
            "? AND item_uuid = ?",
            (NOW + 1, owner, live[0]),
        )
        sql(
            db,
            "UPDATE upload_batches SET updated_at = ? WHERE owner_id = ? AND batch_uuid = ?",
            (NOW + 1, owner, batch),
        )

    _count_write_transactions(db, monkeypatch, before=make_one_child_live)

    assert db.prune_upload_batch(owner_id=owner, batch_uuid=batch, updated_before=NOW) is False

    assert live and batch_rows(db, parent)
    left = {row["item_uuid"] for row in item_rows(db, parent)}
    assert live[0] in left
    deleted = set(planted) - left
    assert deleted and all(planted[item] in ("expanded", "cancelled") for item in deleted), planted


def test_a_child_given_a_reservation_between_chunks_stops_the_prune_by_its_own_chunk_check(
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr("app.database.core.ROWS_PER_TRANSACTION", 2)
    parent = _old_archive_batch(db, music, children=6)
    owner, batch = parent["owner_id"], parent["batch_uuid"]
    planted = {
        row["item_uuid"]: row["state"]
        for row in sql(
            db,
            "SELECT item_uuid, state FROM upload_items WHERE owner_id = ? AND batch_uuid = ?",
            (owner, batch),
        )
    }
    reserved: list[str] = []

    def reserve_one_child(write: int) -> None:
        if write != 3:
            return
        child = sql(
            db,
            "SELECT item_uuid FROM upload_items WHERE owner_id = ? AND batch_uuid = ?"
            " AND parent_item_uuid IS NOT NULL ORDER BY rowid LIMIT 1",
            (owner, batch),
        )
        reserved.append(child[0]["item_uuid"])
        sql(
            db,
            "INSERT INTO storage_reservations (owner_id, purpose, subject_ref, "
            "bytes, lease_boot_id, created_at) VALUES (?, 'upload_source', ?, 5, NULL, 0)",
            (owner, reserved[0]),
        )

    _count_write_transactions(db, monkeypatch, before=reserve_one_child)

    assert db.prune_upload_batch(owner_id=owner, batch_uuid=batch, updated_before=NOW) is False

    assert reserved and batch_rows(db, parent)
    left = {row["item_uuid"] for row in item_rows(db, parent)}
    assert reserved[0] in left
    deleted = set(planted) - left
    assert deleted and all(planted[item] in ("expanded", "cancelled") for item in deleted), planted
