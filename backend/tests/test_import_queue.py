"""The import queue's claim: confirmed imports (``committing`` journals) taken by
level, users in turn, and never one journal by two claimers. A user's commit is
interactive and a server-made one is bulk (``decided_by``)."""

import sqlite3
import threading
import time
from collections.abc import Callable, Iterator
from pathlib import Path
from typing import TypedDict, Unpack

import pytest

from app.database.core import open_connection
from app.database.database import Database, DatabaseContext
from tests.database_fixtures import plain_database
from tests.owned_database import add_test_user
from tests.queue_rig import Turns
from tests.rows import must
from tests.sqlite_helpers import sql_dicts

BOOT = "this-boot"
INIT_SQL = Path(__file__).parent.parent / "app" / "database" / "init.sql"
SHA = "ab" * 32

_n = iter(range(1, 10_000_000))


@pytest.fixture
def db(tmp_path: Path) -> Iterator[Database]:
    database = plain_database(tmp_path)
    database.hold_open()
    try:
        yield database
    finally:
        database.close()


def commit(
    db: Database,
    owner: int,
    *,
    decided_by: str = "user",
    created_at: int = 1000,
    lease: str | None = None,
    item_state: str = "committing",
    sha: str | None = SHA,
) -> str:
    """A ``committing`` journal and its item; returns the operation UUID."""
    n = next(_n)
    op, item = f"op-{n:07d}", f"item-{n:07d}"
    sql_dicts(
        db,
        "INSERT OR IGNORE INTO upload_batches (owner_id, batch_uuid, created_at, updated_at)"
        " VALUES (?, 'b', 0, 0)",
        (owner,),
    )
    sql_dicts(
        db,
        "INSERT INTO upload_items (owner_id, item_uuid, batch_uuid, kind, "
        "filename, selection_index, expected_bytes, expected_sha256, received_sha256, "
        "source_path, detected_metadata, state, created_at, updated_at, progress_at) VALUES (?, "
        "?, 'b', 'audio', 'f.flac', ?, 1, ?, ?, '/staged/source', '{}', ?, 0, 0, 0)",
        (owner, item, n, f"{n:064x}", sha, item_state),
    )
    sql_dicts(
        db,
        "INSERT INTO upload_commit_journal (owner_id, operation_uuid, item_uuid, state,"
        " base_review_version, reserved_track_uuid, edits, write_tags, acknowledged_duplicates,"
        " source_path, lease_boot_id, created_at, updated_at, decided_by)"
        " VALUES (?, ?, ?, 'committing', 0, ?, '{}', 0, '[]', '/staged/source', ?, ?, ?, ?)",
        (owner, op, item, f"track-{n}", lease, created_at, created_at, decided_by),
    )
    return op


class _ClaimOptions(TypedDict, total=False):
    level: str | None
    turns: Callable[[list[int]], list[int]] | None
    served: Callable[[int], None] | None


class _TracedOptions(TypedDict):
    level: str | None
    turns: Callable[[list[int]], list[int]] | None


def claimed(db: Database, **kw: Unpack[_ClaimOptions]) -> tuple[int, str] | None:
    got = db.claim_upload_commit(boot_id=BOOT, **kw)
    return None if got is None else (got["owner_id"], got["operation_uuid"])


def journal_lease(db: Database, op: str) -> str | None:
    return sql_dicts(
        db, "SELECT lease_boot_id FROM upload_commit_journal WHERE operation_uuid = ?", (op,)
    )[0]["lease_boot_id"]


def test_an_interactive_claim_takes_only_a_users_commit_and_a_bulk_claim_only_a_server_made_one(
    db: Database,
) -> None:
    sam = add_test_user(db, "sam")
    server = commit(db, sam, decided_by="server", created_at=1)  # the older
    mine = commit(db, sam, decided_by="user", created_at=2)

    assert claimed(db, level="interactive") == (sam, mine)
    assert claimed(db, level="interactive") is None
    assert claimed(db, level="bulk") == (sam, server)
    assert claimed(db, level="bulk") is None


def test_the_queue_level_is_interactive_then_bulk_then_none(db: Database) -> None:
    sam = add_test_user(db, "sam")
    assert db.import_queue_level(boot_id=BOOT) is None

    server = commit(db, sam, decided_by="server")
    assert db.import_queue_level(boot_id=BOOT) == "bulk"

    commit(db, sam, decided_by="user")
    assert db.import_queue_level(boot_id=BOOT) == "interactive"

    claimed(db, level="interactive")
    assert db.import_queue_level(boot_id=BOOT) == "bulk"

    claimed(db, level="bulk")
    assert journal_lease(db, server) == BOOT
    assert db.import_queue_level(boot_id=BOOT) is None


def test_users_take_turns_and_a_user_never_served_comes_first(db: Database) -> None:
    sam, alex, kim = add_test_user(db, "sam"), add_test_user(db, "alex"), add_test_user(db, "kim")
    for owner in (sam, alex, kim):
        for n in range(3):
            commit(db, owner, created_at=n)
    turns = Turns()
    turns.served(sam)  # sam was served before this run: alex and kim have not been

    order = [
        must(claimed(db, level="interactive", turns=turns.order, served=turns.served))[0]
        for _ in range(6)
    ]

    assert order[:2] == [alex, kim]  # never served first, in ID order
    assert order == [alex, kim, sam, alex, kim, sam]
    assert turns.calls == [sam, *order]


def test_a_user_without_work_is_passed_over_and_served_is_not_called_for_an_empty_claim(
    db: Database,
) -> None:
    sam, alex = add_test_user(db, "sam"), add_test_user(db, "alex")
    commit(db, alex)
    turns = Turns()

    assert must(claimed(db, level="interactive", turns=turns.order, served=turns.served))[0] == alex
    assert turns.calls == [alex]
    assert claimed(db, level="interactive", turns=turns.order, served=turns.served) is None
    assert turns.calls == [alex]
    assert sam not in turns.calls


def test_served_without_turns_is_refused(db: Database) -> None:
    sam = add_test_user(db, "sam")
    commit(db, sam)

    with pytest.raises(ValueError):
        db.claim_upload_commit(boot_id=BOOT, level="interactive", served=lambda owner: None)


def test_a_claimed_journal_is_stamped_and_not_claimed_again_by_this_boot(db: Database) -> None:
    sam = add_test_user(db, "sam")
    only = commit(db, sam)
    item_uuid = sql_dicts(
        db, "SELECT item_uuid FROM upload_commit_journal WHERE operation_uuid = ?", (only,)
    )[0]["item_uuid"]

    assert claimed(db, level="interactive") == (sam, only)
    assert journal_lease(db, only) == BOOT
    assert (
        sql_dicts(db, "SELECT lease_boot_id FROM upload_items WHERE item_uuid = ?", (item_uuid,))[
            0
        ]["lease_boot_id"]
        == BOOT
    )
    assert claimed(db, level="interactive") is None
    assert claimed(db) is None


def test_a_journal_leased_by_this_boot_is_not_claimed_but_another_boots_is(db: Database) -> None:
    sam = add_test_user(db, "sam")
    commit(db, sam, lease=BOOT)
    older_boot = commit(db, sam, lease="an-earlier-boot", created_at=5)

    assert claimed(db, level="interactive") == (sam, older_boot)
    assert journal_lease(db, older_boot) == BOOT


def test_a_user_being_deleted_and_an_item_not_committing_are_not_claimed(db: Database) -> None:
    sam, alex = add_test_user(db, "sam"), add_test_user(db, "alex")
    commit(db, sam, created_at=1)
    commit(db, alex, created_at=2, item_state="review_ready")
    sql_dicts(db, "UPDATE users SET deleting_at = 5 WHERE id = ?", (sam,))

    assert claimed(db) is None
    assert db.import_queue_level(boot_id=BOOT) is None


def _race(
    db: Database, *, second_reads_after_first_commits: bool
) -> tuple[int, str, dict[str, object]]:
    """Two claims on two threads for one journal. The second reads while the first holds
    its write transaction; it then asks for the write lock while the first still holds it
    (or, the other order, only once the first has committed)."""
    sam = add_test_user(db, "sam")
    only = commit(db, sam)
    second_read = threading.Event()
    first_committed = threading.Event()
    results: dict[str, object] = {}
    errors: list[BaseException] = []

    def second_turns(ids: list[int]) -> list[int]:
        second_read.set()
        if second_reads_after_first_commits:
            assert first_committed.wait(10)
        return list(ids)

    def second() -> None:
        try:
            results["second"] = claimed(db, level="interactive", turns=second_turns)
        # Reason: a thread's failure is kept for the test thread
        except BaseException as error:  # noqa: BLE001
            errors.append(error)

    other = threading.Thread(target=second)

    def first_served(owner: int) -> None:
        other.start()
        assert second_read.wait(10)

    try:
        results["first"] = claimed(db, level="interactive", turns=list, served=first_served)
        first_committed.set()
    finally:
        first_committed.set()
        if other.ident is not None:
            other.join(20)
    assert not other.is_alive()
    if errors:
        raise errors[0]
    return sam, only, results


def test_two_claimers_never_take_one_journal_while_the_first_holds_the_lock(db: Database) -> None:
    sam, only, results = _race(db, second_reads_after_first_commits=False)

    assert results == {"first": (sam, only), "second": None}


def test_two_claimers_never_take_one_journal_after_the_first_committed(db: Database) -> None:
    sam, only, results = _race(db, second_reads_after_first_commits=True)

    assert results == {"first": (sam, only), "second": None}


def test_a_claimer_that_loses_a_journal_to_another_takes_the_next_one(db: Database) -> None:
    sam = add_test_user(db, "sam")
    oldest = commit(db, sam, created_at=1000)
    later = commit(db, sam, created_at=2000)
    second_read = threading.Event()
    results: dict[str, object] = {}

    def second_turns(ids: list[int]) -> list[int]:
        second_read.set()  # its read is made while the first still holds the oldest uncommitted
        return list(ids)

    def second() -> None:
        results["second"] = claimed(db, level="interactive", turns=second_turns)

    other = threading.Thread(target=second)

    def first_served(owner: int) -> None:
        other.start()
        assert second_read.wait(10)

    results["first"] = claimed(db, level="interactive", turns=list, served=first_served)
    other.join(20)
    assert not other.is_alive()

    assert results == {"first": (sam, oldest), "second": (sam, later)}


def test_a_journal_taken_by_another_boot_between_the_read_and_the_lock_is_not_stamped(
    db: Database,
) -> None:
    sam = add_test_user(db, "sam")
    only = commit(db, sam)
    leases = []

    def turns(ids: list[int]) -> list[int]:
        leases.append(journal_lease(db, only))  # what each read of the claim starts from
        # The claim's read snapshot is open: this write is not in what it reads.
        sql_dicts(
            db,
            "UPDATE upload_commit_journal SET lease_boot_id = 'another-boot' WHERE "
            "operation_uuid = ?",
            (only,),
        )
        return list(ids)

    # The claim reads again; another boot's lease is work, so that read's claim takes it.
    assert claimed(db, level="interactive", turns=turns) == (sam, only)
    assert leases == [None, "another-boot"]  # the stale read stamped nothing
    assert journal_lease(db, only) == BOOT


def _traced_claim(db: Database, **kw: Unpack[_TracedOptions]) -> tuple[dict | None, list[str]]:
    from app.database.import_queue import _claim_upload_commit_in

    conn = open_connection(db.context.database_path)
    statements: list[str] = []
    try:
        conn.set_trace_callback(statements.append)
        got = _claim_upload_commit_in(conn, boot_id=BOOT, **kw)
    finally:
        conn.close()
    return got, statements


def test_an_empty_claim_opens_no_write_transaction(db: Database) -> None:
    sam = add_test_user(db, "sam")
    commit(db, sam, decided_by="server")

    got, statements = _traced_claim(db, level="interactive", turns=None)

    assert got is None
    assert statements[0] == "BEGIN"  # the probes share one read snapshot
    assert not any("IMMEDIATE" in s for s in statements)
    assert not any(s.startswith(("UPDATE", "INSERT", "DELETE")) for s in statements)


def test_a_found_journal_is_selected_again_under_the_lock_and_stamped(db: Database) -> None:
    sam = add_test_user(db, "sam")
    mine = commit(db, sam)

    got, statements = _traced_claim(db, level="interactive", turns=None)

    assert (must(got)["owner_id"], must(got)["operation_uuid"]) == (sam, mine)
    locked = statements.index("BEGIN IMMEDIATE")
    assert statements.index("BEGIN") < locked
    assert any(s.startswith("SELECT") and mine in s for s in statements[locked:])
    assert journal_lease(db, mine) == BOOT


def test_the_dict_holds_the_received_digest_and_the_staged_identity_key(db: Database) -> None:
    sam = add_test_user(db, "sam")
    only = commit(db, sam, sha=SHA)

    got = must(db.claim_upload_commit(boot_id=BOOT, level="interactive"))

    assert got["operation_uuid"] == only
    assert got["received_sha256"] == SHA
    assert got["lease_boot_id"] == BOOT
    assert got["identity"] is None
    assert {"batch_uuid", "filename", "detected_metadata", "decided_by"} <= set(got)


def test_a_received_digest_that_is_unknown_stays_none(db: Database) -> None:
    sam = add_test_user(db, "sam")
    commit(db, sam, sha=None)

    assert must(db.claim_upload_commit(boot_id=BOOT))["received_sha256"] is None


def test_the_dict_holds_the_staged_identity_row_with_its_state(db: Database) -> None:
    sam = add_test_user(db, "sam")
    only = commit(db, sam)
    item_uuid = sql_dicts(
        db, "SELECT item_uuid FROM upload_commit_journal WHERE operation_uuid = ?", (only,)
    )[0]["item_uuid"]
    sql_dicts(
        db,
        "INSERT INTO upload_item_audio_identity (owner_id, item_uuid, exact_state, "
        "computed_at, fp_state) VALUES (?, ?, 'unsupported', 1, 'unavailable')",
        (sam, item_uuid),
    )

    got = must(db.claim_upload_commit(boot_id=BOOT))

    assert got["identity"]["exact_state"] == "unsupported"


def test_with_no_level_and_no_turns_the_claim_takes_the_oldest_journal_of_any_level_and_owner(
    db: Database,
) -> None:
    sam, alex = add_test_user(db, "sam"), add_test_user(db, "alex")
    commit(db, sam, decided_by="user", created_at=30)
    oldest = commit(db, alex, decided_by="server", created_at=10)
    middle = commit(db, sam, decided_by="server", created_at=20)

    assert claimed(db) == (alex, oldest)
    assert claimed(db) == (sam, middle)
    assert must(claimed(db))[0] == sam
    assert claimed(db) is None


def _world(tmp_path: Path, name: str, *, big: int) -> tuple[Database, list[int]]:
    """25 users; the first has ``big`` server-made commits, the others two each."""
    database = Database(
        DatabaseContext(database_path=tmp_path / f"{name}.sqlite", init_sql_path=INIT_SQL)
    )
    assert database.initialize()
    owners = [add_test_user(database, f"u{n:02d}") for n in range(25)]
    conn = sqlite3.connect(database.context.database_path)
    try:
        with conn:
            for position, owner in enumerate(owners):
                count = big if position == 0 else 2
                conn.execute(
                    "INSERT INTO upload_batches (owner_id, batch_uuid, created_at, updated_at)"
                    " VALUES (?, 'b', 0, 0)",
                    (owner,),
                )
                conn.executemany(
                    "INSERT INTO upload_items (owner_id, item_uuid, batch_uuid, kind, filename,"
                    " selection_index, expected_bytes, expected_sha256, "
                    "received_sha256, source_path, state, created_at, updated_at, "
                    "progress_at) VALUES (?, ?, 'b', 'audio', 'f.flac', ?, 1, ?, ?, "
                    "'/staged/source', 'committing', 0, 0, 0)",
                    [(owner, f"i{owner}-{i}", i, f"{i:064x}", SHA) for i in range(count)],
                )
                conn.executemany(
                    "INSERT INTO upload_commit_journal (owner_id, operation_uuid, item_uuid, state,"
                    " base_review_version, reserved_track_uuid, edits, write_tags, "
                    "acknowledged_duplicates, source_path, created_at, updated_at, "
                    "decided_by) VALUES (?, ?, ?, 'committing', 0, ?, '{}', 0, '[]', "
                    "'/staged/source', ?, ?, 'server')",
                    [
                        (owner, f"o{owner}-{i}", f"i{owner}-{i}", f"t{owner}-{i}", i, i)
                        for i in range(count)
                    ],
                )
    finally:
        conn.close()
    return database, owners


def _measured_claim(
    db: Database, *, level: str | None, turns: Callable[[list[int]], list[int]] | None = None
) -> tuple[dict | None, int, list[str], dict[str, list[str]], float]:
    """Claim at ``level`` on a traced connection: the virtual machine steps it took, the
    statements it ran and the query plan of every one that reads the queue."""
    from app.database.import_queue import _claim_upload_commit_in

    conn = open_connection(db.context.database_path)
    statements: list[str] = []
    steps = [0]

    def step() -> int:
        steps[0] += 1
        return 0

    started = time.perf_counter()
    try:
        conn.set_trace_callback(statements.append)
        conn.set_progress_handler(step, 1)
        got = _claim_upload_commit_in(conn, boot_id=BOOT, level=level, turns=turns)
        conn.set_progress_handler(None, 1)
        conn.set_trace_callback(None)
        elapsed_ms = (time.perf_counter() - started) * 1000
        plans = {
            s: [row[3] for row in conn.execute(f"EXPLAIN QUERY PLAN {s}")]
            for s in statements
            if s.startswith("SELECT") and "upload_commit_journal" in s
        }
    finally:
        conn.close()
    return got, steps[0], statements, plans, elapsed_ms


def test_each_probe_is_an_index_search_and_a_large_queue_costs_no_more(
    tmp_path: Path, record_property: Callable[[str, object], None]
) -> None:
    small, _ = _world(tmp_path, "small", big=2)
    large, owners = _world(tmp_path, "large", big=1_000)
    small.hold_open()
    large.hold_open()
    try:
        results = _measure_both(small, large, owners, record_property)
    finally:
        small.close()
        large.close()

    assert results["large"] == results["small"]


def _measure_both(
    small: Database,
    large: Database,
    owners: list[int],
    record_property: Callable[[str, object], None],
) -> dict[str, tuple[int, int, int, int]]:
    results = {}
    for name, database in (("small", small), ("large", large)):
        nothing, empty_steps, empty_statements, empty_plans, empty_ms = _measured_claim(
            database, level="interactive"
        )
        got, found_steps, found_statements, found_plans, found_ms = _measured_claim(
            database, level="bulk"
        )
        assert nothing is None
        assert got is not None and got["owner_id"] == owners[0]
        probes = [s for s in empty_statements if "FROM upload_commit_journal j" in s]
        assert len(probes) == 1  # one read of the users with work; nothing found takes no lock
        for plan in [*empty_plans.values(), *found_plans.values()]:
            # The users are read in the statement that finds those with work; the queue never.
            assert not any(d.startswith("SCAN") and d != "SCAN users" for d in plan), plan
        for s in probes:
            assert any(
                "SEARCH j USING INDEX idx_upload_journal_queue" in d for d in empty_plans[s]
            ), s
        results[name] = (empty_steps, found_steps, len(empty_statements), len(found_statements))
        record_property(f"{name}_empty_claim_ms", round(empty_ms, 2))
        record_property(f"{name}_found_claim_ms", round(found_ms, 2))
    return results


def test_the_check_claim_and_the_import_claim_share_one_skeleton() -> None:
    """The read, the write lock, the re-select by the lease seen, the loop to the next
    candidate and the commit are written once, in ``job_runtime``; a fix to one claim is a
    fix to both, and a second copy in either queue module fails here."""
    import ast
    import inspect

    from app.core import job_runtime
    from app.database import import_queue, upload_queue

    for module, claim in (
        (upload_queue, "_claim_upload_validation_in"),
        (import_queue, "_claim_upload_commit_in"),
    ):
        source = inspect.getsource(module)
        assert '"BEGIN IMMEDIATE"' not in source, module.__name__
        assert ".commit(" not in source, module.__name__
        [function] = [
            node
            for node in ast.parse(source).body
            if isinstance(node, ast.FunctionDef) and node.name == claim
        ]
        calls = {
            ast.unparse(node.func) for node in ast.walk(function) if isinstance(node, ast.Call)
        }
        assert "job_runtime.claim_next" in calls, claim
    assert inspect.getsource(job_runtime).count('"BEGIN IMMEDIATE"') == 1
