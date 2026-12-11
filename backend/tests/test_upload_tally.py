"""The upload tally: states grouped once, in ``app/core/upload_states.py``."""

from collections.abc import Callable
from contextlib import AbstractContextManager
from pathlib import Path

from app.core.upload_states import TALLY_GROUPS, tally
from app.services.upload_errors import UploadError
from tests.database_fixtures import OwnedTestDatabase
from tests.rows import must
from tests.schema_fixtures import allowed_upload_item_states

KEYS = {
    "imported",
    "skipped",
    "need_review",
    "failed",
    "waiting_to_check",
    "queued",
    "uploading",
    "importing",
    "cancelled",
    "expired",
}


def test_the_groups_are_the_ten_keys() -> None:
    assert set(TALLY_GROUPS) == KEYS


def test_every_state_is_in_exactly_one_group_except_expanded_which_is_in_none() -> None:
    for state in allowed_upload_item_states():
        holders = [key for key, states in TALLY_GROUPS.items() if state in states]
        if state == "expanded":
            assert holders == [], holders
        else:
            assert len(holders) == 1, (state, holders)


def test_a_group_names_only_states_the_schema_allows() -> None:
    named = set().union(*TALLY_GROUPS.values())
    assert named <= allowed_upload_item_states(), named - allowed_upload_item_states()


def test_the_groups_hold_the_states_of_the_table() -> None:
    assert TALLY_GROUPS["skipped"] == {"duplicate"}
    assert TALLY_GROUPS["need_review"] == {"review_ready", "duplicate_conflict"}
    assert TALLY_GROUPS["waiting_to_check"] == {"validating"}
    assert TALLY_GROUPS["queued"] == {"allocated"}
    assert TALLY_GROUPS["uploading"] == {"receiving"}
    assert TALLY_GROUPS["importing"] == {"committing"}


def test_an_empty_count_gives_all_ten_keys_at_zero() -> None:
    assert tally({}) == dict.fromkeys(KEYS, 0)


def test_a_state_count_is_added_to_its_group_only() -> None:
    result = tally({"receiving": 4, "allocated": 220})
    assert result["uploading"] == 4
    assert result["queued"] == 220
    assert sum(result.values()) == 224


def test_two_states_of_one_group_add_up_and_expanded_counts_nowhere() -> None:
    result = tally({"review_ready": 30, "duplicate_conflict": 11, "expanded": 5})
    assert result["need_review"] == 41
    assert sum(result.values()) == 41


# ── The batch answer counts its items held because their import failed ──

import sqlite3  # noqa: E402
from unittest.mock import patch  # noqa: E402

from app.services.upload_errors import upload_commit_failed, upload_library_changed  # noqa: E402
from app.services.uploads import _batch_out  # noqa: E402
from tests.identity_worker_fixtures import sql  # noqa: E402
from tests.owned_database import add_test_user  # noqa: E402
from tests.upload_validation_fixtures import new_uuid, stage_item  # noqa: E402

_real_connect: Callable[..., sqlite3.Connection] = sqlite3.connect


def _traced() -> tuple[list[str], AbstractContextManager[object]]:
    statements: list[str] = []

    def tracing_connect(*args: object, **kwargs: object) -> sqlite3.Connection:
        conn = _real_connect(*args, **kwargs)
        conn.set_trace_callback(statements.append)
        return conn

    return statements, patch("app.database.core.sqlite3.connect", side_effect=tracing_connect)


def _plant(
    db: OwnedTestDatabase,
    root: Path,
    batch: str,
    state: str,
    *,
    owner_id: int | None = None,
    hold_reason: str | None = None,
    error: UploadError | None = None,
) -> dict:
    planted = "validating" if state == "imported" else state
    staged = stage_item(db, root, owner_id=owner_id, batch_uuid=batch, state=planted)
    if hold_reason is not None:
        sql(
            db,
            "UPDATE upload_items SET hold_reason = ? WHERE owner_id = ? AND item_uuid = ?",
            (hold_reason, staged["owner_id"], staged["item_uuid"]),
        )
    if hold_reason == "import_failed":
        # A failed import's error, stored as the commit worker stores it.
        error = error or upload_commit_failed()
        sql(
            db,
            "UPDATE upload_items SET error_code = ?, error_message = ?, error_retryable = ?"
            " WHERE owner_id = ? AND item_uuid = ?",
            (
                error.code,
                error.message,
                1 if error.retryable else 0,
                staged["owner_id"],
                staged["item_uuid"],
            ),
        )
    if state == "imported":
        sql(
            db,
            "UPDATE upload_items SET state = 'imported', result_track_uuid = ?, result_revision = 1"
            " WHERE owner_id = ? AND item_uuid = ?",
            (new_uuid(), staged["owner_id"], staged["item_uuid"]),
        )
    return staged


def test_a_batch_answers_its_items_held_with_import_failed_beside_need_review(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    owner = db.owner_id
    other = add_test_user(db, "someone-else")
    batch = new_uuid()
    _plant(db, tmp_path, batch, "review_ready", hold_reason="import_failed")
    _plant(db, tmp_path, batch, "review_ready", hold_reason="import_failed")
    _plant(db, tmp_path, batch, "review_ready", hold_reason="needs_tags")
    _plant(db, tmp_path, batch, "review_ready")
    _plant(db, tmp_path, batch, "duplicate_conflict")
    _plant(db, tmp_path, batch, "imported")
    # Another user's batch under the same id, with items of its own held the same way.
    for _ in range(3):
        _plant(db, tmp_path, batch, "review_ready", owner_id=other, hold_reason="import_failed")

    one = _batch_out(must(db.get_upload_batch(batch, owner_id=owner)))
    [listed] = [_batch_out(b) for b in db.list_upload_batches(owner_id=owner, after=None, limit=10)]

    for answer in (one, listed):
        assert answer.failed_imports == 2
        # Four items held for review and one met a conflict: the tally counts all five.
        assert answer.tally.need_review == 5
        assert answer.item_count == 6
    assert _batch_out(must(db.get_upload_batch(batch, owner_id=other))).failed_imports == 3


def test_an_import_the_server_calls_not_retryable_is_left_out_of_the_failed_imports(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    owner = db.owner_id
    batch = new_uuid()
    _plant(db, tmp_path, batch, "review_ready", hold_reason="import_failed")
    refused = _plant(
        db,
        tmp_path,
        batch,
        "review_ready",
        hold_reason="import_failed",
        error=upload_library_changed(),
    )

    one = _batch_out(must(db.get_upload_batch(batch, owner_id=owner)))
    [listed] = [_batch_out(b) for b in db.list_upload_batches(owner_id=owner, after=None, limit=10)]

    for answer in (one, listed):
        # Trying the library-changed import again cannot help: only the other is offered.
        assert answer.failed_imports == 1
        assert answer.tally.need_review == 2
    [item] = [
        i
        for i in db.list_upload_items(batch, owner_id=owner)
        if i["item_uuid"] == refused["item_uuid"]
    ]
    assert item["hold_reason"] == "import_failed"
    assert item["error_code"] == "upload_library_changed"


def test_a_batch_without_items_to_review_answers_zero_and_runs_no_second_statement(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    owner = db.owner_id
    batch = new_uuid()
    _plant(db, tmp_path, batch, "validating")
    _plant(db, tmp_path, batch, "imported")

    statements, tracing = _traced()
    with tracing:
        one = db.get_upload_batch(batch, owner_id=owner)
        listed = db.list_upload_batches(owner_id=owner, after=None, limit=10)

    assert _batch_out(must(one)).failed_imports == 0
    assert [_batch_out(b).failed_imports for b in listed] == [0]
    assert [s for s in statements if "hold_reason" in s] == []
