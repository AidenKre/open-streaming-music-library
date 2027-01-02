"""The usage answer: one user's library bytes, waiting bytes, limit and the count of
files waiting to be checked, read in one snapshot."""

import json
import sqlite3
from pathlib import Path
from typing import Unpack

import pytest

from app.core.storage_limit import StorageLimitKind
from app.core.upload_states import tally
from app.database.core import OwnerUsage
from app.library import Library
from app.models.uploads import UploadUsageOut
from app.services.uploads import upload_usage
from tests.conftest import AppOverrides, OpenAppClient
from tests.database_fixtures import OwnedTestDatabase
from tests.generated_rows import fill_user
from tests.owned_database import add_test_user
from tests.sqlite_helpers import count_steps, sql_exec
from tests.test_query_plans import _real_connect, _traced

FIELDS = {
    "library_bytes",
    "library_sizes_unknown",
    "waiting_bytes",
    "queued_bytes",
    "limit_bytes",
    "waiting_to_check",
    "background_paused",
    "review_expires_at",
}


def _set_states(db: OwnedTestDatabase, owner_id: int, states: list[str]) -> None:
    """Give the owner's generated upload items these states, in order."""
    conn = sqlite3.connect(db.context.database_path)
    try:
        with conn:
            uuids = [
                row[0]
                for row in conn.execute(
                    "SELECT item_uuid FROM upload_items WHERE owner_id = ? ORDER BY item_uuid",
                    (owner_id,),
                )
            ]
            assert len(uuids) == len(states)
            for item_uuid, state in zip(uuids, states, strict=False):
                conn.execute(
                    "UPDATE upload_items SET state = ? WHERE item_uuid = ?", (state, item_uuid)
                )
    finally:
        conn.close()


def _unknown_sizes(db: OwnedTestDatabase, owner_id: int, count: int) -> None:
    sql_exec(
        db,
        "UPDATE tracks SET file_size = NULL WHERE uuid_id IN "
        "(SELECT uuid_id FROM tracks WHERE owner_id = ? LIMIT ?)",
        (owner_id, count),
    )


def test_a_user_with_tracks_waiting_files_and_unknown_sizes_gets_every_field(
    db: OwnedTestDatabase,
) -> None:
    sam = add_test_user(db, "sam")
    fill_user(db, owner_id=sam, tracks=5, items=4, reservations=3, size=100)
    _unknown_sizes(db, sam, 2)
    _set_states(db, sam, ["validating", "validating", "allocated", "cancelled"])

    answer = upload_usage(Library(db, sam), default_limit_bytes=10_000)

    assert isinstance(answer, UploadUsageOut)
    assert set(answer.model_dump()) == FIELDS
    assert answer.model_dump() == {
        "library_bytes": 300,
        "library_sizes_unknown": 2,
        "waiting_bytes": 300,
        "queued_bytes": 100,
        "limit_bytes": 10_000,
        "waiting_to_check": 2,
        "background_paused": False,
        "review_expires_at": None,
    }


def test_no_limit_is_a_present_key_with_null_and_not_zero(db: OwnedTestDatabase) -> None:
    sam = add_test_user(db, "sam")
    fill_user(db, owner_id=sam, tracks=1, size=10)

    answer = upload_usage(Library(db, sam), default_limit_bytes=None)

    assert "limit_bytes" in answer.model_dump()
    assert answer.model_dump()["limit_bytes"] is None
    assert "limit_bytes" in answer.model_dump(exclude_none=False)
    assert answer.model_dump_json().count('"limit_bytes":null') == 1


def test_waiting_to_check_is_the_validating_count_of_the_tally(db: OwnedTestDatabase) -> None:
    sam = add_test_user(db, "sam")
    fill_user(db, owner_id=sam, items=7)
    states = [
        "validating",
        "validating",
        "validating",
        "allocated",
        "receiving",
        "cancelled",
        "expired",
    ]
    _set_states(db, sam, states)

    answer = upload_usage(Library(db, sam), default_limit_bytes=None)

    counts = {state: states.count(state) for state in set(states)}
    assert answer.waiting_to_check == tally(counts)["waiting_to_check"] == 3


def test_queued_bytes_is_the_sum_of_the_files_announced_and_not_sent(db: OwnedTestDatabase) -> None:
    sam, alex = add_test_user(db, "sam"), add_test_user(db, "alex")
    fill_user(db, owner_id=sam, items=4, size=100)
    _set_states(db, sam, ["allocated", "allocated", "receiving", "validating"])
    fill_user(db, owner_id=alex, items=3, size=1000)

    assert upload_usage(Library(db, sam), default_limit_bytes=None).queued_bytes == 200
    assert upload_usage(Library(db, sam), default_limit_bytes=10_000).queued_bytes == 200


def test_background_paused_is_false_unless_given(db: OwnedTestDatabase) -> None:
    sam = add_test_user(db, "sam")

    library = Library(db, sam)
    assert upload_usage(library, default_limit_bytes=None).background_paused is False
    assert (
        upload_usage(library, default_limit_bytes=None, background_paused=True).background_paused
        is True
    )


def test_another_users_rows_never_count(db: OwnedTestDatabase) -> None:
    sam, alex = add_test_user(db, "sam"), add_test_user(db, "alex")
    fill_user(db, owner_id=sam, tracks=1, items=1, reservations=1, size=10)
    fill_user(db, owner_id=alex, tracks=4, items=3, reservations=2, size=1000)
    _set_states(db, alex, ["validating"] * 3)
    _set_states(db, sam, ["allocated"])

    answer = upload_usage(Library(db, sam), default_limit_bytes=None)

    assert (answer.library_bytes, answer.waiting_bytes, answer.waiting_to_check) == (10, 10, 0)


def _set_progress(db: OwnedTestDatabase, owner_id: int, times: list[int]) -> None:
    """Give the owner's generated upload items these progress times, in the order of
    ``_set_states``."""
    conn = sqlite3.connect(db.context.database_path)
    try:
        with conn:
            uuids = conn.execute(
                "SELECT item_uuid FROM upload_items WHERE owner_id = ? ORDER BY item_uuid",
                (owner_id,),
            ).fetchall()
            conn.executemany(
                "UPDATE upload_items SET progress_at = ? WHERE item_uuid = ?",
                [(at, row[0]) for at, row in zip(times, uuids, strict=True)],
            )
    finally:
        conn.close()


def test_the_review_deadline_is_that_of_the_callers_oldest_file_waiting_for_review(
    db: OwnedTestDatabase,
) -> None:
    sam, alex = add_test_user(db, "sam"), add_test_user(db, "alex")
    fill_user(db, owner_id=sam, items=5)
    sql_exec(db, "UPDATE upload_items SET error_code = 'x' WHERE owner_id = ?", (sam,))
    _set_states(
        db, sam, ["failed", "allocated", "review_ready", "duplicate_conflict", "validating"]
    )
    _set_progress(db, sam, [100, 200, 900, 500, 50])
    fill_user(db, owner_id=alex, items=1)
    _set_states(db, alex, ["review_ready"])
    _set_progress(db, alex, [1])
    library = Library(db, sam)

    answer = upload_usage(library, default_limit_bytes=None, expiry_s=1_000)
    never = upload_usage(library, default_limit_bytes=None, expiry_s=None)
    _set_states(db, sam, ["failed", "allocated", "expired", "cancelled", "validating"])
    nothing = upload_usage(library, default_limit_bytes=None, expiry_s=1_000)

    assert (answer.review_expires_at, never.review_expires_at, nothing.review_expires_at) == (
        1_500,
        None,
        None,
    )


@pytest.mark.parametrize(("janitor", "expected"), [("true", 1_500), ("false", None)])
def test_the_route_tells_a_deadline_only_while_the_server_expires_files(
    open_app_client: OpenAppClient, janitor: str, expected: int | None
) -> None:
    env = {"ENABLE_UPLOAD_JANITOR": janitor, "UPLOAD_STAGE_EXPIRY_S": "1000"}
    with open_app_client(env=env) as client:
        database = client.app.state.database
        caller = client.get("/auth/me").json()["user"]["id"]
        fill_user(database, owner_id=caller, items=1)
        _set_states(database, caller, ["review_ready"])
        _set_progress(database, caller, [500])

        body = client.get("/tracks/uploads/usage").json()

    assert body["review_expires_at"] == expected


def test_the_answer_reads_the_database_once() -> None:
    class OneLibrary:
        calls = 0

        def upload_usage_figures(
            self, *, default_limit_bytes: int | None
        ) -> tuple[OwnerUsage, int, int, int | None]:
            self.calls += 1
            return (
                OwnerUsage(
                    library_known=1,
                    sizes_unknown=0,
                    counted=2,
                    limit_bytes=3,
                    limit_kind=StorageLimitKind.BYTES,
                ),
                4,
                5,
                1_000,
            )

    library = OneLibrary()
    answer = upload_usage(library, default_limit_bytes=3, expiry_s=60)

    assert library.calls == 1
    assert answer.model_dump() == {
        "library_bytes": 1,
        "library_sizes_unknown": 0,
        "waiting_bytes": 2,
        "queued_bytes": 5,
        "limit_bytes": 3,
        "waiting_to_check": 4,
        "background_paused": False,
        "review_expires_at": 1_060,
    }


def _plans_and_steps(db: OwnedTestDatabase, owner_id: int) -> tuple[list[list[str]], int]:
    library = Library(db, owner_id)
    statements, tracing = _traced(db)
    with tracing:
        library.upload_usage_figures(default_limit_bytes=None)
    reads = [s for s in statements if s.lstrip().upper().startswith("SELECT")]
    conn = _real_connect(db.context.database_path)
    try:
        plans = [[row[3] for row in conn.execute("EXPLAIN QUERY PLAN " + s)] for s in reads]
    finally:
        conn.close()
    steps, _ = count_steps(lambda: library.upload_usage_figures(default_limit_bytes=None))
    return plans, steps


def test_the_reads_search_indexes_and_cost_the_same_whatever_other_users_hold(
    db: OwnedTestDatabase,
) -> None:
    sam, alex = add_test_user(db, "sam"), add_test_user(db, "alex")
    fill_user(db, owner_id=sam, tracks=3, items=3, reservations=3)
    small_plans, small_steps = _plans_and_steps(db, sam)

    fill_user(db, owner_id=alex, tracks=200, items=200, reservations=200)
    _set_states(db, alex, ["validating"] * 200)
    large_plans, large_steps = _plans_and_steps(db, sam)

    assert large_plans == small_plans
    assert large_steps == small_steps
    assert len(large_plans) == 6, large_plans
    for plan in large_plans:
        text = "\n".join(plan)
        assert "SEARCH" in text and "SCAN" not in text
    waiting = "\n".join(large_plans[-2])
    assert "idx_upload_items_owner_state" in waiting
    queued = "\n".join(large_plans[-1])
    assert "idx_upload_items_owner_state" in queued


def test_a_large_user_is_read_through_the_same_plans_as_a_small_one(db: OwnedTestDatabase) -> None:
    small, large = add_test_user(db, "small"), add_test_user(db, "large")
    fill_user(db, owner_id=small, tracks=3, items=3, reservations=3)
    fill_user(db, owner_id=large, tracks=300, items=300, reservations=300)

    small_plans, _ = _plans_and_steps(db, small)
    large_plans, _ = _plans_and_steps(db, large)

    assert large_plans == small_plans


# ── the route ──────────────────────────────────────────────────────────────


def test_the_route_answers_every_field_of_the_caller_with_the_default_limit(
    open_app_client: OpenAppClient,
) -> None:
    with open_app_client() as client:
        response = client.get("/tracks/uploads/usage")

    assert response.status_code == 200
    assert response.json() == {
        "library_bytes": 0,
        "library_sizes_unknown": 0,
        "waiting_bytes": 0,
        "queued_bytes": 0,
        "limit_bytes": 107374182400,
        "waiting_to_check": 0,
        "background_paused": False,
        "review_expires_at": None,
    }


def test_the_route_answers_a_null_limit_when_the_operator_chose_none(
    open_app_client: OpenAppClient,
) -> None:
    with open_app_client(env={"STORAGE_LIMIT_DEFAULT_BYTES": "none"}) as client:
        body = client.get("/tracks/uploads/usage").json()

    assert "limit_bytes" in body and body["limit_bytes"] is None


def test_the_route_answers_the_chosen_default_limit(open_app_client: OpenAppClient) -> None:
    with open_app_client(env={"STORAGE_LIMIT_DEFAULT_BYTES": "2K"}) as client:
        body = client.get("/tracks/uploads/usage").json()

    assert body["limit_bytes"] == 2048


def test_the_route_refuses_a_caller_without_a_token(open_app_client: OpenAppClient) -> None:
    with open_app_client() as client:
        client.headers.pop("Authorization")
        response = client.get("/tracks/uploads/usage")

    assert response.status_code == 401


def _usage_with_budgets(
    open_app_client: OpenAppClient,
    budgets: tuple[int, int] | tuple[int],
    **overrides: Unpack[AppOverrides],
) -> list[dict]:
    with open_app_client(**overrides) as client:
        # The pool's clock reads the machine's real load at each tick; with it
        # stopped no tick happens, so the budget is exactly what the test sets.
        clock = client.app.state.work_pool_clock
        clock.request_stop()
        assert clock.join(timeout=5)
        answers = []
        for budget in budgets:
            client.app.state.work_pool.set_budget(budget)
            answers.append(client.get("/tracks/uploads/usage").json())
        return answers


def test_the_route_says_paused_exactly_when_the_budget_is_zero_and_the_pool_adapts(
    open_app_client: OpenAppClient,
) -> None:
    paused, running = _usage_with_budgets(
        open_app_client, (0, 1), env={"WORK_POOL_ADAPTIVE": "true"}
    )
    [fixed] = _usage_with_budgets(open_app_client, (0,), env={"WORK_POOL_ADAPTIVE": "false"})

    assert paused["background_paused"] is True
    assert fixed["background_paused"] is False
    assert running["background_paused"] is False


def test_the_route_answers_only_the_callers_own_counts_while_paused(
    open_app_client: OpenAppClient,
) -> None:
    with open_app_client(env={"WORK_POOL_ADAPTIVE": "true"}) as client:
        database = client.app.state.database
        other = add_test_user(database, "bob")
        fill_user(database, owner_id=other, tracks=4, items=3, reservations=2, size=1000)
        _set_states(database, other, ["validating"] * 3)
        clock = client.app.state.work_pool_clock
        clock.request_stop()
        assert clock.join(timeout=5)
        client.app.state.work_pool.set_budget(0)

        body = client.get("/tracks/uploads/usage").json()

    assert body["background_paused"] is True
    assert (body["library_bytes"], body["waiting_bytes"], body["waiting_to_check"]) == (0, 0, 0)


def test_the_route_answers_the_keys_of_the_answer_keys_file(open_app_client: OpenAppClient) -> None:
    expected = json.loads(
        (Path(__file__).parent / "contracts" / "answer_keys.json").read_text(encoding="utf-8")
    )["UploadUsageOut"]

    with open_app_client() as client:
        body = client.get("/tracks/uploads/usage").json()

    assert sorted(body) == expected
