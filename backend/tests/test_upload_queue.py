"""The upload check queue's claim: users in turn, the oldest item of a user
first and a ZIP's files in ``member_order_key`` order, at the level the slot
was granted. A reviewed item is interactive while its owner has fewer than 20
reviewed items ready for review (files held from an Import without review upload do not count);
every other item is bulk. The claim lives in the
database layer and needs nothing from ``app.services``."""

import importlib
import sqlite3
import sys
import threading
from collections.abc import Callable, Collection, Iterator
from contextlib import AbstractContextManager, ExitStack
from pathlib import Path
from typing import TypedDict, Unpack
from unittest.mock import patch

import pytest

from app.database.core import open_connection
from app.database.database import Database, DatabaseContext
from app.database.upload_queue import _claim_upload_validation_in
from app.services.work_pool import WorkLevel
from tests.conftest import acquire_on_own_thread
from tests.database_fixtures import plain_database
from tests.generated_rows import fill_user
from tests.owned_database import add_test_user
from tests.pool_rig import spy_pool_condition
from tests.queue_rig import Turns
from tests.rows import must
from tests.schema_fixtures import INIT_SQL
from tests.sqlite_helpers import sql_dicts

BOOT = "this-boot"


class ItemOptions(TypedDict, total=False):
    progress_at: int
    auto_import: int
    batch: str
    uuid: str | None
    source: str | None
    parent: str | None
    key: str
    kind: str
    lease: str | None
    cancel: int
    hold: str | None


class _ConnectionOptions(TypedDict, total=False):
    timeout: float
    immediate: bool


class ClaimOptions(TypedDict, total=False):
    level: str | None
    turns: Callable[[list[int]], list[int]] | None
    served: Callable[[int], None] | None
    exclude: Collection[tuple[int, str]]


@pytest.fixture
def db(tmp_path: Path) -> Iterator[Database]:
    database = plain_database(tmp_path)
    database.hold_open()
    try:
        yield database
    finally:
        database.close()


def run(db: Database, statement: str, args: tuple[object, ...] = ()) -> list[dict]:
    return sql_dicts(db, statement, args)


def user(db: Database, name: str) -> int:
    return add_test_user(db, name)


_n = iter(range(1, 10_000_000))


def item(
    db: Database,
    owner: int,
    *,
    progress_at: int = 1000,
    state: str = "validating",
    auto_import: int = 0,
    batch: str = "b",
    uuid: str | None = None,
    source: str | None = "/staged/source",
    parent: str | None = None,
    key: str = "",
    kind: str = "audio",
    lease: str | None = None,
    cancel: int = 0,
    hold: str | None = None,
) -> str:
    n = next(_n)
    uuid = uuid or f"item-{n:07d}"
    run(
        db,
        "INSERT OR IGNORE INTO upload_batches (owner_id, batch_uuid, created_at, updated_at)"
        " VALUES (?, ?, 0, 0)",
        (owner, batch),
    )
    run(
        db,
        "INSERT INTO upload_items (owner_id, item_uuid, batch_uuid, "
        "parent_item_uuid, kind, filename, selection_index, member_order_key, expected_bytes, "
        "expected_sha256, source_path, state, lease_boot_id, cancel_requested, created_at, "
        "updated_at, progress_at, auto_import, hold_reason)"
        " VALUES (?, ?, ?, ?, ?, 'f', ?, ?, 1, ?, ?, ?, ?, ?, 0, 0, ?, ?, ?)",
        (
            owner,
            uuid,
            batch,
            parent,
            kind,
            n,
            key,
            f"{n:064x}",
            source,
            state,
            lease,
            cancel,
            progress_at,
            auto_import,
            hold,
        ),
    )
    return uuid


def ready(db: Database, owner: int, count: int, **kw: Unpack[ItemOptions]) -> None:
    for _ in range(count):
        item(db, owner, state="review_ready", **kw)


def claimed(db: Database, **kw: Unpack[ClaimOptions]) -> tuple[int, str] | None:
    got = db.claim_upload_validation(boot_id=BOOT, **kw)
    return None if got is None else (got["owner_id"], got["item_uuid"])


def test_an_interactive_claim_skips_bulk_items_and_a_bulk_claim_skips_reviewed_ones(
    db: Database,
) -> None:
    sam = user(db, "sam")
    auto = item(db, sam, auto_import=1, progress_at=1)
    reviewed = item(db, sam, auto_import=0, progress_at=2)

    assert claimed(db, level="interactive") == (sam, reviewed)
    assert claimed(db, level="interactive") is None
    assert claimed(db, level="bulk") == (sam, auto)
    assert claimed(db, level="bulk") is None


def test_users_take_turns(db: Database) -> None:
    sam, alex = user(db, "sam"), user(db, "alex")
    sams = [item(db, sam, progress_at=p) for p in (1, 2, 3)]
    alexs = [item(db, alex, progress_at=p) for p in (10, 11, 12)]
    turns = Turns()

    got = [
        claimed(db, level="interactive", turns=turns.order, served=turns.served) for _ in range(6)
    ]

    assert got == [
        (sam, sams[0]),
        (alex, alexs[0]),
        (sam, sams[1]),
        (alex, alexs[1]),
        (sam, sams[2]),
        (alex, alexs[2]),
    ]
    assert turns.calls == [sam, alex, sam, alex, sam, alex]


def test_served_is_told_the_owner_once_before_the_claim_commits(db: Database) -> None:
    sam = user(db, "sam")
    mine = item(db, sam)
    turns = Turns()
    seen = []

    def served(owner: int) -> None:
        seen.append(
            (
                owner,
                run(db, "SELECT lease_boot_id FROM upload_items WHERE item_uuid = ?", (mine,))[0][
                    "lease_boot_id"
                ],
            )
        )
        turns.served(owner)

    assert claimed(db, level="interactive", turns=turns.order, served=served) == (sam, mine)
    assert seen == [(sam, None)]
    assert (
        run(db, "SELECT lease_boot_id FROM upload_items WHERE item_uuid = ?", (mine,))[0][
            "lease_boot_id"
        ]
        == BOOT
    )

    assert claimed(db, level="interactive", turns=turns.order, served=served) is None
    assert seen == [(sam, None)]


def test_served_without_turns_is_refused(db: Database) -> None:
    sam = user(db, "sam")
    item(db, sam)
    with pytest.raises(ValueError):
        db.claim_upload_validation(boot_id=BOOT, level="interactive", served=lambda owner: None)
    assert run(db, "SELECT lease_boot_id FROM upload_items")[0]["lease_boot_id"] is None


def test_nineteen_ready_keeps_reviewed_items_interactive(db: Database) -> None:
    sam = user(db, "sam")
    ready(db, sam, 19)
    reviewed = item(db, sam)

    assert claimed(db, level="bulk") is None
    assert claimed(db, level="interactive") == (sam, reviewed)


def test_twenty_ready_makes_reviewed_items_bulk(db: Database) -> None:
    sam = user(db, "sam")
    ready(db, sam, 20)
    reviewed = item(db, sam)

    assert claimed(db, level="interactive") is None
    assert claimed(db, level="bulk") == (sam, reviewed)


def test_held_fast_upload_files_do_not_count_toward_the_twenty(db: Database) -> None:
    sam = user(db, "sam")
    ready(db, sam, 19)
    item(db, sam, state="review_ready", auto_import=1, hold="needs_tags")
    reviewed = item(db, sam)

    assert claimed(db, level="bulk") is None
    assert claimed(db, level="interactive") == (sam, reviewed)


def test_many_held_fast_upload_files_keep_reviewed_items_interactive(db: Database) -> None:
    sam = user(db, "sam")
    ready(db, sam, 25, auto_import=1, hold="needs_tags")
    reviewed = item(db, sam)

    assert claimed(db, level="bulk") is None
    assert claimed(db, level="interactive") == (sam, reviewed)


def test_the_bulk_claim_takes_the_older_of_its_two_probes(db: Database) -> None:
    sam = user(db, "sam")
    ready(db, sam, 20)
    auto_new = item(db, sam, auto_import=1, progress_at=9)
    reviewed_old = item(db, sam, auto_import=0, progress_at=5)
    auto_old = item(db, sam, auto_import=1, progress_at=1)

    assert claimed(db, level="bulk") == (sam, auto_old)
    assert claimed(db, level="bulk") == (sam, reviewed_old)
    assert claimed(db, level="bulk") == (sam, auto_new)


def test_a_zips_files_are_claimed_in_member_order(db: Database) -> None:
    sam = user(db, "sam")
    item(db, sam, uuid="zip", kind="zip", state="expanded", progress_at=1)
    # The item IDs sort against the member order.
    for uuid, key in (("m-a", "0003"), ("m-b", "0001"), ("m-c", "0002")):
        item(db, sam, uuid=uuid, parent="zip", key=key, progress_at=50)

    got = [claimed(db, level="interactive") for _ in range(3)]

    assert got == [(sam, "m-b"), (sam, "m-c"), (sam, "m-a")]


def test_a_user_being_deleted_gets_nothing(db: Database) -> None:
    sam, alex = user(db, "sam"), user(db, "alex")
    item(db, sam, progress_at=1)
    item(db, sam, progress_at=2, auto_import=1)
    theirs = item(db, alex, progress_at=3)
    run(db, "UPDATE users SET deleting_at = 5 WHERE id = ?", (sam,))

    assert claimed(db, level="interactive") == (alex, theirs)
    assert claimed(db, level="interactive") is None
    assert claimed(db, level="bulk") is None
    assert claimed(db) is None


def test_a_zips_file_is_claimed_only_once_published_under_an_expanded_parent(db: Database) -> None:
    sam = user(db, "sam")
    item(db, sam, uuid="open", kind="zip", state="validating", progress_at=1, auto_import=1)
    item(db, sam, uuid="done", kind="zip", state="expanded", progress_at=1)
    item(db, sam, uuid="early", parent="open", key="0001", progress_at=2)
    item(db, sam, uuid="unpublished", parent="done", key="0001", progress_at=3, source=None)
    published = item(db, sam, uuid="published", parent="done", key="0002", progress_at=4)

    assert claimed(db, level="interactive") == (sam, published)
    assert claimed(db, level="interactive") is None


def test_a_cancel_requested_item_is_not_claimed(db: Database) -> None:
    sam = user(db, "sam")
    item(db, sam, progress_at=1, cancel=1)
    later = item(db, sam, progress_at=2)

    assert claimed(db, level="interactive") == (sam, later)
    assert claimed(db, level="interactive") is None


def test_an_item_leased_by_this_boot_is_not_claimed(db: Database) -> None:
    sam = user(db, "sam")
    item(db, sam, progress_at=1, lease=BOOT)
    earlier_boot = item(db, sam, progress_at=2, lease="an-earlier-boot")

    assert claimed(db, level="interactive") == (sam, earlier_boot)
    assert claimed(db, level="interactive") is None


def test_the_claim_needs_nothing_from_the_services(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    # A fresh import of the module and everything it loads, in this process: the module
    # table is restored afterwards, so no other test sees the modules loaded here.
    with monkeypatch.context() as scoped, patch.dict(sys.modules):
        scoped.chdir(tmp_path)
        for name in [m for m in sys.modules if m == "app" or m.startswith("app.")]:
            del sys.modules[name]
        q = importlib.import_module("app.database.upload_queue")
        assert callable(q._claim_upload_validation_in)
        loaded = sorted(
            m for m in sys.modules if m == "app.services" or m.startswith("app.services.")
        )
        assert not loaded, loaded


def _measured_claim(
    db: Database, *, level: str
) -> tuple[dict | None, int, list[list[str]], list[list[str]]]:
    """Claim at ``level`` on a traced connection: the virtual machine steps it took and
    the query plan of every probe of the check queue."""
    conn = open_connection(db.context.database_path)
    statements: list[str] = []
    steps = [0]

    def step() -> int:
        steps[0] += 1
        return 0

    try:
        conn.set_trace_callback(statements.append)
        conn.set_progress_handler(step, 1)
        got = _claim_upload_validation_in(conn, boot_id=BOOT, level=level, turns=None)
        conn.set_progress_handler(None, 1)
        conn.set_trace_callback(None)
        probes = [s for s in statements if "FROM upload_items i" in s and "ORDER BY" in s]
        plans = [[row[3] for row in conn.execute(f"EXPLAIN QUERY PLAN {s}")] for s in probes]
        for s in statements:
            if s.startswith("SELECT"):
                plan = [row[3] for row in conn.execute(f"EXPLAIN QUERY PLAN {s}")]
                assert not any(d.startswith("SCAN upload_items") for d in plan), (s, plan)
        counts = [s for s in statements if "state = 'review_ready'" in s]
        count_plans = [[row[3] for row in conn.execute(f"EXPLAIN QUERY PLAN {s}")] for s in counts]
    finally:
        conn.close()
    return got, steps[0], plans, count_plans


def _world(tmp_path: Path, name: str, *, big: int, opened: ExitStack) -> tuple[Database, list[int]]:
    database = Database(
        DatabaseContext(database_path=tmp_path / f"{name}.sqlite", init_sql_path=INIT_SQL)
    )
    assert database.initialize()
    database.hold_open()
    opened.callback(database.close)
    owners = [user(database, f"u{n:02d}") for n in range(25)]
    fill_user(database, owner_id=owners[0], items=big)
    for owner in owners[1:]:
        fill_user(database, owner_id=owner, items=2)
    run(
        database,
        "UPDATE upload_items SET state = 'validating', source_path = '/staged/source',"
        " auto_import = 1",
    )
    return database, owners


def test_each_probe_is_an_index_search_and_a_large_queue_costs_no_more(tmp_path: Path) -> None:
    with ExitStack() as opened:
        small, _ = _world(tmp_path, "small", big=2, opened=opened)
        large, owners = _world(tmp_path, "large", big=2_000, opened=opened)
        _compare_worlds(small, large, owners)


def _compare_worlds(small: Database, large: Database, owners: list[int]) -> None:
    results = {}
    for name, database in (("small", small), ("large", large)):
        nothing, empty_steps, empty_plans, empty_counts = _measured_claim(
            database, level="interactive"
        )
        got, found_steps, found_plans, _ = _measured_claim(database, level="bulk")
        assert nothing is None
        assert got is not None and got["owner_id"] == owners[0]
        assert len(empty_plans) == 1  # one read of the users with work; nothing found takes no lock
        for plan in empty_plans + found_plans:
            assert any("USING INDEX idx_upload_items_check_queue" in d for d in plan), plan
            assert not any(d.startswith("SCAN upload_items") for d in plan), plan
        for plan in empty_counts:
            assert any("idx_upload_items_owner_state" in d for d in plan), plan
            assert not any(d.startswith("SCAN upload_items") for d in plan), plan
        results[name] = (empty_steps, found_steps)

    assert results["large"] == results["small"]


def _traced_claim(db: Database, **kw: Unpack[ClaimOptions]) -> tuple[dict | None, list[str]]:
    conn = open_connection(db.context.database_path)
    statements: list[str] = []
    try:
        conn.set_trace_callback(statements.append)
        got = _claim_upload_validation_in(conn, boot_id=BOOT, **kw)
    finally:
        conn.close()
    return got, statements


def test_the_ready_count_reads_the_widened_index(db: Database) -> None:
    sam = user(db, "sam")
    item(db, sam)
    item(db, sam, state="review_ready")

    _got, statements = _traced_claim(db, level="interactive", turns=None)

    counts = [s for s in statements if "state = 'review_ready'" in s]
    assert counts, statements
    conn = open_connection(db.context.database_path)
    try:
        plans = [[row[3] for row in conn.execute(f"EXPLAIN QUERY PLAN {s}")] for s in counts]
    finally:
        conn.close()
    for plan in plans:
        assert any(
            "idx_upload_items_owner_state (owner_id=? AND state=? AND auto_import=?)" in d
            for d in plan
        ), plan
        assert not any(d.startswith("SCAN upload_items") for d in plan), plan


def _lease(db: Database, uuid: str) -> str | None:
    return run(db, "SELECT lease_boot_id FROM upload_items WHERE item_uuid = ?", (uuid,))[0][
        "lease_boot_id"
    ]


def test_an_empty_claim_opens_no_write_transaction(db: Database) -> None:
    sam = user(db, "sam")
    item(db, sam, auto_import=1)

    got, statements = _traced_claim(db, level="interactive", turns=None)

    assert got is None
    assert statements[0] == "BEGIN"  # the probes share one read snapshot
    assert not any("IMMEDIATE" in s for s in statements)
    assert not any(s.startswith("UPDATE") for s in statements)


def test_a_found_row_is_selected_again_under_the_lock_and_stamped(db: Database) -> None:
    sam = user(db, "sam")
    mine = item(db, sam)

    got, statements = _traced_claim(db, level="interactive", turns=None)

    assert (must(got)["owner_id"], must(got)["item_uuid"]) == (sam, mine)
    locked = statements.index("BEGIN IMMEDIATE")
    assert statements.index("BEGIN") < locked
    assert any(s.startswith("SELECT") and mine in s for s in statements[locked:])
    assert _lease(db, mine) == BOOT


def _race(
    db: Database, *, second_reads_after_first_commits: bool
) -> tuple[int, str, dict[str, object]]:
    """Two claims on two threads for one item. The second reads while the first holds its
    write transaction; the first commits while the second waits for the lock (or, the
    other order, the second goes on to the lock only once the first has committed)."""
    sam = user(db, "sam")
    only = item(db, sam)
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
        except BaseException as e:  # noqa: BLE001
            errors.append(e)

    other = threading.Thread(target=second)

    def first_served(owner: int) -> None:
        other.start()
        assert second_read.wait(10)

    try:
        results["first"] = claimed(db, level="interactive", turns=list, served=first_served)
        first_committed.set()
        other.join(20)
        assert not other.is_alive()
    finally:
        first_committed.set()
        if other.is_alive():
            other.join(20)
    if errors:
        raise errors[0]
    return sam, only, results


def test_two_claims_racing_for_one_item_while_the_first_holds_the_lock(db: Database) -> None:
    sam, only, results = _race(db, second_reads_after_first_commits=False)

    assert results == {"first": (sam, only), "second": None}


def test_two_claims_racing_for_one_item_after_the_first_committed(db: Database) -> None:
    sam, only, results = _race(db, second_reads_after_first_commits=True)

    assert results == {"first": (sam, only), "second": None}


def test_a_claim_that_loses_an_item_to_another_takes_the_next_one(db: Database) -> None:
    sam = user(db, "sam")
    oldest = item(db, sam, progress_at=1)
    later = item(db, sam, progress_at=2)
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


def test_a_row_taken_by_another_boot_between_the_read_and_the_lock_is_not_stamped(
    db: Database,
) -> None:
    sam = user(db, "sam")
    only = item(db, sam)
    leases = []

    def turns(ids: list[int]) -> list[int]:
        leases.append(_lease(db, only))  # what each read of the claim starts from
        # The claim's read snapshot is open: this write is not in what it reads.
        run(
            db,
            "UPDATE upload_items SET lease_boot_id = 'another-boot' WHERE item_uuid = ?",
            (only,),
        )
        return list(ids)

    # The claim reads again; another boot's lease is work, so that read's claim takes it.
    assert claimed(db, level="interactive", turns=turns) == (sam, only)
    assert leases == [None, "another-boot"]  # the stale read stamped nothing
    assert _lease(db, only) == BOOT


def _agrees(db: Database) -> str | None:
    """The level the queue reports, checked against what a claim at each level would take
    (each claim is undone)."""
    level = db.check_queue_level(boot_id=BOOT)
    takes = {}
    for at in ("interactive", "bulk"):
        got = db.claim_upload_validation(boot_id=BOOT, level=at)
        takes[at] = got is not None
        if got is not None:
            run(
                db,
                "UPDATE upload_items SET lease_boot_id = NULL WHERE item_uuid = ?",
                (got["item_uuid"],),
            )
    expected = "interactive" if takes["interactive"] else "bulk" if takes["bulk"] else None
    assert level == expected, (level, takes)
    return level


def test_the_level_agrees_with_the_claim(db: Database) -> None:
    sam, alex = user(db, "sam"), user(db, "alex")
    assert _agrees(db) is None

    auto = item(db, sam, auto_import=1)
    assert _agrees(db) == "bulk"

    reviewed = item(db, sam)
    assert _agrees(db) == "interactive"

    ready(db, sam, 20)
    assert _agrees(db) == "bulk"  # twenty ready: the reviewed item is bulk now

    run(
        db,
        "UPDATE upload_items SET cancel_requested = 1 WHERE item_uuid IN (?, ?)",
        (auto, reviewed),
    )
    assert _agrees(db) is None

    item(db, alex, lease=BOOT)
    item(db, alex, uuid="open", kind="zip", state="validating", auto_import=0, source=None)
    item(db, alex, uuid="early", parent="open", key="0001")
    item(db, alex, uuid="done", kind="zip", state="expanded")
    item(db, alex, uuid="unpublished", parent="done", key="0001", source=None)
    assert _agrees(db) is None  # leased by this boot, under an open ZIP, or not yet published

    item(db, alex, lease="an-earlier-boot")
    assert _agrees(db) == "interactive"

    run(db, "UPDATE users SET deleting_at = 5 WHERE id = ?", (alex,))
    assert _agrees(db) is None


def test_an_emptied_queue_leaves_a_waiting_worker_idle(db: Database) -> None:
    from app.services.work_pool import SourceLevel, WorkPool

    sam = user(db, "sam")
    only = item(db, sam, auto_import=1)
    pool = WorkPool(hard_maximum=1, base_budget=1, stop_poll_s=0.05)
    queries, wakes = [], []

    def query() -> WorkLevel | None:
        queries.append(1)
        v = db.check_queue_level(boot_id=BOOT)
        return WorkLevel(v) if v else None

    source = SourceLevel("upload_check", query, pool=pool, wake=lambda: wakes.append(1))
    pool.register_source_level(source)
    source.refresh()
    assert source.current() == WorkLevel.BULK

    never = threading.Event()
    held = acquire_on_own_thread(pool, WorkLevel.BULK, source="identity", should_stop=never.is_set)
    assert held is not None  # the one slot is taken: a bulk request waits
    spy = spy_pool_condition(pool)
    got = {}

    def worker() -> None:
        got["slot"] = pool.acquire(source.current, source="upload_check", should_stop=never.is_set)

    waiting = threading.Thread(target=worker)
    waiting.start()
    try:
        assert spy.entered.wait(10)
        assert pool.snapshot().waiting.get((WorkLevel.BULK, "upload_check")) == 1

        assert claimed(db, level="bulk") == (sam, only)
        assert claimed(db, level="bulk") is None
        source.refresh()
        waiting.join(10)

        assert not waiting.is_alive()
        assert got["slot"] is None  # no work: the request is withdrawn, the worker goes idle
        assert source.current() is None
        assert (len(queries), len(wakes)) == (2, 2)  # the waiting read the stored level only
        assert pool.acquire(source.current, source="upload_check", should_stop=never.is_set) is None
        assert len(queries) == 2
    finally:
        held.release()
        pool.close()
        waiting.join(10)


def test_cancelling_an_expanded_archive_leaves_none_of_its_files_claimable_between_chunks(
    db: Database, monkeypatch: pytest.MonkeyPatch
) -> None:
    from contextlib import contextmanager

    from app.core.upload_states import CANCELLABLE

    monkeypatch.setattr("app.database.core.ROWS_PER_TRANSACTION", 1)
    sam = user(db, "sam")
    parent = "00000000-0000-4000-8000-00000000000a"
    children = [f"00000000-0000-4000-8000-00000000000{n}" for n in (1, 2, 3)]
    item(db, sam, uuid=parent, kind="zip", state="expanded", progress_at=1, auto_import=1)
    for n, child in enumerate(children, start=1):
        item(
            db,
            sam,
            uuid=child,
            parent=parent,
            key=f"{n:04d}",
            progress_at=1 + n,
            auto_import=1,
            lease="b" if n == 3 else None,
        )

    real: Callable[..., AbstractContextManager[sqlite3.Connection]] = db._connection
    writes: list[bool] = []
    seen: dict[str, object] = {}

    @contextmanager
    def counting(
        *, commit: bool = False, **kw: Unpack[_ConnectionOptions]
    ) -> Iterator[sqlite3.Connection]:
        if commit:
            writes.append(True)
            if len(writes) == 2:
                # Between the cancel's first and second transaction, a checker of another boot asks.
                seen["claim"] = db.claim_upload_validation(boot_id="other", level=None)
                seen["in_flight"] = run(
                    db, "SELECT state FROM upload_items WHERE item_uuid = ?", (children[2],)
                )[0]["state"]
        with real(commit=commit, **kw) as conn:
            yield conn

    monkeypatch.setattr(db, "_connection", counting)
    _, _, cancelled = db.cancel_upload_item(parent, owner_id=sam, from_states=CANCELLABLE, now=5)
    monkeypatch.undo()

    assert len(writes) >= 2
    assert seen["claim"] is None
    assert seen["in_flight"] == "cancelled"  # the check in flight is cancelled with the first chunk
    assert (
        run(db, "SELECT state FROM upload_items WHERE item_uuid = ?", (children[2],))[0]["state"]
        == "cancelled"
    )
    assert set(children) <= set(cancelled)
