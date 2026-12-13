"""Durable job runtime.

A claim is a compare-and-swap ``pending -> running`` that stamps the claiming
process's boot id on the row (``lease_boot_id``). The single-process flock
guarantees that a lease carrying any other boot id belongs to a dead process.
These tests claim rows of a test table.
"""

import threading
import uuid
from collections.abc import Mapping
from pathlib import Path
from typing import Any

import pytest

from app.core.job_runtime import claim, register_job_table
from tests.queue_rig import (
    connect_job_table,
    create_job_table,
    insert_job,
    job_row,
    register_scratch_job_table,
)
from tests.rows import must

TABLE = "test_runtime_jobs"


@pytest.fixture(scope="module", autouse=True)
def registered() -> None:
    register_scratch_job_table(TABLE)


@pytest.fixture
def db_path(tmp_path: Path) -> Path:
    path = tmp_path / "jobs.sqlite"
    create_job_table(path, TABLE)
    return path


def _claim_and_commit(path: Path, key: Mapping[str, object], boot_id: str, **kwargs: str) -> bool:
    conn = connect_job_table(path)
    try:
        won = claim(conn, TABLE, key, boot_id=boot_id, **kwargs)
        conn.commit()
        return won
    finally:
        conn.close()


BOOT_A = str(uuid.uuid4())
BOOT_B = str(uuid.uuid4())
JOB = "6f1c0a7e-0000-4000-8000-000000000001"


# --- claim ----------------------------------------------------------------------------------------


def test_a_claim_moves_a_pending_row_to_running_and_stamps_the_boot_id(db_path: Path) -> None:
    insert_job(db_path, TABLE, 1, JOB)

    assert _claim_and_commit(db_path, {"owner_id": 1, "job_uuid": JOB}, BOOT_A) is True

    row = must(job_row(db_path, TABLE, 1, JOB))
    assert (row["state"], row["lease_boot_id"]) == ("running", BOOT_A)


def test_two_connections_claiming_the_same_row_only_one_wins(db_path: Path) -> None:
    insert_job(db_path, TABLE, 1, JOB)
    key = {"owner_id": 1, "job_uuid": JOB}

    first = _claim_and_commit(db_path, key, BOOT_A)
    second = _claim_and_commit(db_path, key, BOOT_B)

    assert (first, second) == (True, False)
    assert must(job_row(db_path, TABLE, 1, JOB))["lease_boot_id"] == BOOT_A


def test_concurrent_claims_from_threads_with_their_own_connections_have_one_winner(
    db_path: Path,
) -> None:
    jobs = [str(uuid.uuid4()) for _ in range(20)]
    for job in jobs:
        insert_job(db_path, TABLE, 1, job)
    barrier = threading.Barrier(2, timeout=10)  # a stuck worker breaks it: the test fails
    wins: dict[str, list] = {BOOT_A: [], BOOT_B: []}

    def worker(boot_id: str) -> None:
        conn = connect_job_table(db_path)
        try:
            for job in jobs:
                barrier.wait()
                conn.execute("BEGIN IMMEDIATE")
                won = claim(conn, TABLE, {"owner_id": 1, "job_uuid": job}, boot_id=boot_id)
                conn.commit()
                if won:
                    wins[boot_id].append(job)
        finally:
            conn.close()

    threads = [threading.Thread(target=worker, args=(b,)) for b in (BOOT_A, BOOT_B)]
    for t in threads:
        t.start()
    for t in threads:
        t.join(timeout=30)

    assert sorted(wins[BOOT_A] + wins[BOOT_B]) == sorted(jobs)
    assert not set(wins[BOOT_A]) & set(wins[BOOT_B])


@pytest.mark.parametrize("state", ["running", "done", "failed", "cancelled"])
def test_a_row_that_is_not_pending_is_not_claimed_and_keeps_its_lease(
    db_path: Path, state: str
) -> None:
    insert_job(db_path, TABLE, 1, JOB, state=state, lease=BOOT_A)

    assert _claim_and_commit(db_path, {"owner_id": 1, "job_uuid": JOB}, BOOT_B) is False

    row = must(job_row(db_path, TABLE, 1, JOB))
    assert (row["state"], row["lease_boot_id"]) == (state, BOOT_A)


def test_a_claim_names_the_whole_key_so_another_owners_row_is_untouched(db_path: Path) -> None:
    insert_job(db_path, TABLE, 1, JOB)
    insert_job(db_path, TABLE, 2, JOB)

    assert _claim_and_commit(db_path, {"owner_id": 2, "job_uuid": JOB}, BOOT_A) is True

    assert must(job_row(db_path, TABLE, 1, JOB))["state"] == "pending"
    assert must(job_row(db_path, TABLE, 2, JOB))["state"] == "running"


def test_a_missing_row_is_not_claimed(db_path: Path) -> None:
    assert _claim_and_commit(db_path, {"owner_id": 1, "job_uuid": JOB}, BOOT_A) is False


def test_a_claim_can_name_other_states_for_a_typed_lease(db_path: Path) -> None:
    insert_job(db_path, TABLE, 1, JOB, state="allocated")
    key = {"owner_id": 1, "job_uuid": JOB}

    assert _claim_and_commit(db_path, key, BOOT_A) is False  # not 'pending'
    assert (
        _claim_and_commit(db_path, key, BOOT_A, from_state="allocated", to_state="receiving")
        is True
    )

    row = must(job_row(db_path, TABLE, 1, JOB))
    assert (row["state"], row["lease_boot_id"]) == ("receiving", BOOT_A)


def test_key_values_are_bound_never_spliced_into_the_sql(db_path: Path) -> None:
    insert_job(db_path, TABLE, 1, JOB)
    hostile = f"{JOB}' OR '1'='1"

    assert _claim_and_commit(db_path, {"owner_id": 1, "job_uuid": hostile}, BOOT_A) is False
    assert must(job_row(db_path, TABLE, 1, JOB))["state"] == "pending"


def test_a_claim_does_not_commit_the_callers_transaction(db_path: Path) -> None:
    insert_job(db_path, TABLE, 1, JOB)
    conn = connect_job_table(db_path)
    try:
        assert claim(conn, TABLE, {"owner_id": 1, "job_uuid": JOB}, boot_id=BOOT_A) is True
        conn.rollback()
    finally:
        conn.close()

    assert must(job_row(db_path, TABLE, 1, JOB))["state"] == "pending"


def test_an_unregistered_table_is_refused(db_path: Path) -> None:
    conn = connect_job_table(db_path)
    try:
        with pytest.raises(ValueError):
            claim(conn, "tracks", {"uuid_id": JOB}, boot_id=BOOT_A)
        with pytest.raises(ValueError):
            claim(
                conn,
                f"{TABLE}; DROP TABLE {TABLE}",
                {"owner_id": 1, "job_uuid": JOB},
                boot_id=BOOT_A,
            )
    finally:
        conn.close()
    assert job_row(db_path, TABLE, 1, JOB) is None  # table still there, nothing written


@pytest.mark.parametrize(
    "key",
    [
        {"job_uuid": JOB},  # part of the key missing
        {"owner_id": 1, "job_uuid": JOB, "state": "pending"},  # an extra column
        {"owner_id": 1, "job_uuid = job_uuid OR 1": JOB},  # not a key column
    ],
)
def test_key_names_must_be_exactly_the_registered_key_columns(
    db_path: Path, key: dict[str, object]
) -> None:
    insert_job(db_path, TABLE, 1, JOB)
    conn = connect_job_table(db_path)
    try:
        with pytest.raises(ValueError):
            claim(conn, TABLE, key, boot_id=BOOT_A)
    finally:
        conn.close()
    assert must(job_row(db_path, TABLE, 1, JOB))["state"] == "pending"


@pytest.mark.parametrize(
    "kwargs",
    [
        {"name": "bad name"},
        {"name": "jobs;--"},
        {"key_columns": ("owner_id", "uuid id")},
        {"key_columns": ()},
        {"state_column": "state)"},
    ],
)
def test_registration_refuses_names_that_are_not_plain_identifiers(
    kwargs: dict[str, Any],
) -> None:
    args = {"name": "other_jobs", "key_columns": ("job_uuid",), "state_column": "state"} | kwargs
    with pytest.raises(ValueError):
        register_job_table(args.pop("name"), **args)


def test_registering_the_same_table_differently_is_refused() -> None:
    with pytest.raises(ValueError):
        register_job_table(TABLE, key_columns=("job_uuid",), state_column="state")


# --- leases across boots --------------------------------------------------------------------------


def test_a_lease_left_by_a_previous_process_reads_dead_after_a_restart(db_path: Path) -> None:
    insert_job(db_path, TABLE, 1, JOB)
    old_boot = str(uuid.uuid4())
    assert _claim_and_commit(db_path, {"owner_id": 1, "job_uuid": JOB}, old_boot)

    # The process dies; the next one starts with a fresh boot id.
    new_boot = str(uuid.uuid4())
    row = must(job_row(db_path, TABLE, 1, JOB))

    assert row["state"] == "running"
    assert row["lease_boot_id"] == old_boot != new_boot
    # The CAS never steals it: reclaiming a dead lease is the job type's own startup step.
    assert _claim_and_commit(db_path, {"owner_id": 1, "job_uuid": JOB}, new_boot) is False


# --- registration and claim edge cases ------------------------------------------------------------


@pytest.mark.parametrize(
    ("name", "kwargs"),
    [
        ("str_key_jobs", {"key_columns": "job_uuid"}),  # a str would register ('j', 'o', 'b', ...)
        (
            "str_terminal_jobs",
            {"terminal_states": "failed"},
        ),  # a str would register ('f', 'a', ...)
    ],
)
def test_registration_refuses_a_plain_string_where_a_sequence_of_names_is_expected(
    name: str, kwargs: dict[str, Any]
) -> None:
    args = {
        "key_columns": ("job_uuid",),
        "state_column": "state",
        "terminal_states": ("done",),
    } | kwargs
    with pytest.raises(ValueError):
        register_job_table(name, **args)


@pytest.mark.parametrize("name", ["jobs\n", "\njobs"])
def test_registration_refuses_names_with_a_trailing_or_leading_newline(name: str) -> None:
    with pytest.raises(ValueError):
        register_job_table(name, key_columns=("job_uuid",), state_column="state")


@pytest.mark.parametrize("state", ["done", "failed", "cancelled"])
def test_a_claim_never_reopens_a_terminal_row(db_path: Path, state: str) -> None:
    insert_job(db_path, TABLE, 1, JOB, state=state, lease=BOOT_A)
    conn = connect_job_table(db_path)
    try:
        with pytest.raises(ValueError):
            claim(conn, TABLE, {"owner_id": 1, "job_uuid": JOB}, boot_id=BOOT_B, from_state=state)
        conn.commit()
    finally:
        conn.close()
    row = must(job_row(db_path, TABLE, 1, JOB))
    assert (row["state"], row["lease_boot_id"]) == (state, BOOT_A)


def test_a_claim_whose_key_matches_more_than_one_row_is_an_error(tmp_path: Path) -> None:
    register_job_table("loose_jobs", key_columns=("job_uuid",), state_column="state")
    path = tmp_path / "loose.sqlite"
    conn = connect_job_table(path)
    try:
        conn.execute(
            "CREATE TABLE loose_jobs (job_uuid TEXT, state TEXT, lease_boot_id TEXT, "
            "cancel_requested INTEGER DEFAULT 0)"
        )
        conn.executemany(
            "INSERT INTO loose_jobs (job_uuid, state) VALUES (?, 'pending')", [(JOB,), (JOB,)]
        )
        conn.commit()
        with pytest.raises(RuntimeError):
            claim(conn, "loose_jobs", {"job_uuid": JOB}, boot_id=BOOT_A)
    finally:
        conn.close()
