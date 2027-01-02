"""An uploaded ZIP at the entry limit:
100,000 tiny audio entries go through the inspection, the manifest, the
unpack and the publication (the children's checks are not run). Each child
lives in a folder of its own under the owner's folder; the test records that
layout. The write transactions (the manifest, the publication, the clean-up of a
failed check) each change at most one chunk of 1,000 rows of the archive's
children and have let go of the write lock when they end.

The tests that build 100,000 entries carry the ``large_archive`` marker and run
only with ``OSML_LARGE_ARCHIVE=1`` (tests/conftest.py); each has a sibling of
five chunks of four rows (the ``small_chunks`` fixture) that is always on and
holds the same proof."""

import contextlib
import errno
import json
import sqlite3
from collections.abc import Callable, Iterator, Sequence
from dataclasses import dataclass
from pathlib import Path

import pytest

from app.core.upload_states import CANCELLABLE
from app.database import core
from app.library import Library
from app.services.upload_receipt import _item_dir
from app.services.upload_validation import reconcile_upload_validation, validation_token_key
from app.services.upload_zip import ArchiveLimits, reconcile_expanded_archives
from app.services.uploads import cancel
from tests import conftest
from tests.crash import Crash
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_worker_fixtures import sql
from tests.rows import must
from tests.sqlite_helpers import database_path, trace_connections
from tests.test_fast_upload_decision import _janitor_pass
from tests.upload_commit_fixtures import make_ledger
from tests.upload_validation_fixtures import BOOT, item_row, stage_item
from tests.upload_zip_fixtures import (
    BOOT2,
    DeadLedger,
    Entry,
    FailingFiles,
    children_of,
    files_under,
    make_expander,
    many_worker,
    stage_zip,
    stop_at,
    wrap,
    zip_worker,
)

ENTRIES = 100_000
LIMITS = ArchiveLimits(max_archive_entries=ENTRIES, max_compression_ratio=100)
large_archive = pytest.mark.large_archive


@pytest.fixture
def root(uploads_root: Path) -> Path:
    return uploads_root


class _Item:
    """A collected test as the collection hook sees it: its markers, and what it adds."""

    def __init__(self, *names: str) -> None:
        self.markers: list[pytest.Mark] = [getattr(pytest.mark, name).mark for name in names]
        self.added: list[pytest.MarkDecorator] = []

    def iter_markers(self) -> Iterator[pytest.Mark]:
        return iter(self.markers)

    def add_marker(self, marker: pytest.MarkDecorator) -> None:
        self.added.append(marker)


def _skips(item: _Item) -> list[str]:
    return [m.kwargs["reason"] for m in item.added if m.name == "skip"]


def test_the_large_archive_marker_is_registered_and_skips_unless_the_variable_asks(
    request: pytest.FixtureRequest, monkeypatch: pytest.MonkeyPatch
) -> None:
    assert any(line.startswith("large_archive:") for line in request.config.getini("markers"))
    large, ordinary = _Item("large_archive"), _Item("integration")

    monkeypatch.delenv("OSML_LARGE_ARCHIVE", raising=False)
    conftest.pytest_collection_modifyitems(request.config, [large, ordinary])
    assert len(_skips(large)) == 1 and "OSML_LARGE_ARCHIVE" in _skips(large)[0]
    assert _skips(ordinary) == []

    asked = _Item("large_archive")
    monkeypatch.setenv("OSML_LARGE_ARCHIVE", "1")
    conftest.pytest_collection_modifyitems(request.config, [asked])
    assert _skips(asked) == []


def tiny_entries(count: int = ENTRIES) -> list[Entry]:
    return [Entry(f"{n:06d}.mp3", bytes([n % 251])) for n in range(count)]


def five_chunks(rows: int) -> int:
    """An archive of five full chunks: the last one ends exactly on the boundary."""
    return 5 * rows


def chunks_of(count: int, rows: int) -> list[int]:
    """The rows of each chunk an archive of ``count`` children is written in."""
    return [rows] * (count // rows) + ([count % rows] if count % rows else [])


def child_rows(db: OwnedTestDatabase, staged: dict) -> int:
    """The archive's child rows (the parent's own row is not one of them)."""
    return sql(
        db,
        "SELECT count(*) AS n FROM upload_items WHERE owner_id = ? AND parent_item_uuid = ?",
        (staged["owner_id"], staged["item_uuid"]),
    )[0]["n"]


def child_sources(db: OwnedTestDatabase, staged: dict) -> int:
    """The archive's children that record a published source."""
    return sql(
        db,
        "SELECT count(*) AS n FROM upload_items WHERE owner_id = ? AND parent_item_uuid = ?"
        " AND source_path IS NOT NULL",
        (staged["owner_id"], staged["item_uuid"]),
    )[0]["n"]


@dataclass
class Transaction:
    """One write transaction a call ended: how many child rows it changed (the
    ``measure`` after minus before: inserted, published or, negative, deleted),
    the parent's (kind, state) right after it, and whether another connection
    could take the write lock at once."""

    children: int
    parent: tuple
    lock_free: bool


def lock_is_free(db: OwnedTestDatabase) -> bool:
    conn = sqlite3.connect(database_path(db), timeout=0, isolation_level=None)
    try:
        conn.execute("BEGIN IMMEDIATE")
        conn.execute("ROLLBACK")
        return True
    except sqlite3.OperationalError:
        return False
    finally:
        conn.close()


@contextlib.contextmanager
def patched(db: OwnedTestDatabase, name: str, value: object) -> Iterator[None]:
    """Sets one attribute of the database object for the ``with`` block only."""
    missing = object()
    previous = vars(db).get(name, missing)
    setattr(db, name, value)
    try:
        yield
    finally:
        if previous is missing:
            vars(db).pop(name, None)
        else:
            setattr(db, name, previous)


@contextlib.contextmanager
def transactions(
    db: OwnedTestDatabase,
    name: str,
    staged: dict,
    measure: Callable[[OwnedTestDatabase, dict], int],
    *,
    crash_at: int | None = None,
) -> Iterator[list[Transaction]]:
    """Records each write transaction the method ``name`` opens, in order, as a
    ``Transaction`` (the list is yielded); with ``crash_at``, the process dies as
    that one (0-based) is opened. It only reads, before and after a transaction."""
    real_connection, real_method = db._connection, getattr(db, name)
    seen: list[Transaction] = []
    inside: list[bool] = []

    @contextlib.contextmanager
    def connection(
        *, commit: bool = False, timeout: float = 5, immediate: bool = False
    ) -> Iterator[sqlite3.Connection]:
        if not (inside and immediate):
            with real_connection(commit=commit, timeout=timeout, immediate=immediate) as conn:
                yield conn
            return
        if crash_at is not None and len(seen) == crash_at:
            raise Crash()
        before = measure(db, staged)
        try:
            with real_connection(commit=commit, timeout=timeout, immediate=immediate) as conn:
                yield conn
        finally:
            parent = item_row(db, staged)
            seen.append(
                Transaction(
                    measure(db, staged) - before,
                    (parent["kind"], parent["state"]),
                    lock_is_free(db),
                )
            )

    def call(*args: object, **kwargs: object) -> object:
        inside.append(True)
        try:
            return real_method(*args, **kwargs)
        finally:
            inside.pop()

    with patched(db, "_connection", connection), patched(db, name, call):
        yield seen


def expand(
    db: OwnedTestDatabase,
    root: Path,
    tmp_path: Path,
    count: int = ENTRIES,
    *,
    staged: dict | None = None,
) -> dict:
    staged = staged or stage_zip(db, root, tmp_path, tiny_entries(count))
    expander = make_expander(db, root, tmp_path, archive_limits=LIMITS, chunk_size=1024 * 1024)
    assert zip_worker(db, root, tmp_path, expander=expander).process_one() == "expanded"
    return staged


def unpack_and_publish(db: OwnedTestDatabase, root: Path, tmp_path: Path, count: int) -> None:
    staged = expand(db, root, tmp_path, count)

    row = item_row(db, staged)
    assert (row["state"], row["kind"]) == ("expanded", "zip")
    assert not staged["source"].exists()
    kids = children_of(db, staged)
    assert len(kids) == count
    assert {k["state"] for k in kids} == {"validating"}
    owner = staged["owner_id"]
    for n, kid in enumerate(kids):
        source = _item_dir(root, owner, kid) / "source"
        assert kid["source_path"] == str(source)
        assert source.read_bytes() == bytes([n % 251])
    batch = root / str(owner) / staged["batch_uuid"]
    folders = [p for p in batch.iterdir() if p.is_dir()]
    # The layout: one folder per child in the batch's folder (ext2 and ext3 hold
    # fewer than about 32,000), beside the ZIP's own folder.
    assert {p.name for p in folders} >= {k["item_uuid"] for k in kids}
    assert len(folders) - count in (0, 1)


@large_archive
def test_a_zip_of_100000_tiny_entries_is_unpacked_and_published_one_folder_per_child(
    db: OwnedTestDatabase, root: Path, tmp_path: Path
) -> None:
    unpack_and_publish(db, root, tmp_path, ENTRIES)


def test_a_zip_of_five_chunks_is_unpacked_and_published_one_folder_per_child(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, small_chunks: int
) -> None:
    unpack_and_publish(db, root, tmp_path, five_chunks(small_chunks))


def test_a_chunk_is_a_thousand_rows_unless_a_test_sets_it_smaller() -> None:
    assert core.ROWS_PER_TRANSACTION == 1_000


def assert_written_in_chunks(
    db: OwnedTestDatabase,
    staged: dict,
    manifest: list[Transaction],
    published: list[Transaction],
    count: int,
    rows: int,
) -> None:
    """The manifest and the publication each ran one transaction per chunk, none
    over ``rows`` child rows, the parent changing only with the last of each, and
    every one had let go of the write lock when it ended."""
    chunks = chunks_of(count, rows)
    last = len(chunks) - 1
    assert [t.children for t in manifest] == chunks
    assert [t.children for t in published] == chunks
    assert [t.parent for t in manifest] == [(None, "validating")] * last + [("zip", "validating")]
    assert [t.parent for t in published] == [("zip", "validating")] * last + [("zip", "expanded")]
    assert all(t.lock_free for t in manifest + published), (manifest, published)
    assert max(t.children for t in manifest + published) <= rows
    assert (item_row(db, staged)["kind"], item_row(db, staged)["state"]) == ("zip", "expanded")
    assert len(children_of(db, staged)) == count


def expand_in_chunks(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, count: int, rows: int
) -> None:
    staged = stage_zip(db, root, tmp_path, tiny_entries(count))
    with (
        transactions(db, "ensure_upload_manifest", staged, child_rows) as manifest,
        transactions(db, "finish_upload_expansion", staged, child_sources) as published,
    ):
        expand(db, root, tmp_path, count, staged=staged)
    assert_written_in_chunks(db, staged, manifest, published, count, rows)


@large_archive
# Reason: the test name alone is over the line limit
def test_the_manifest_and_the_publication_of_100000_entries_each_hold_the_lock_for_one_chunk_at_a_time(  # noqa: E501
    db: OwnedTestDatabase, root: Path, tmp_path: Path
) -> None:
    expand_in_chunks(db, root, tmp_path, ENTRIES, core.ROWS_PER_TRANSACTION)


def test_the_manifest_and_the_publication_of_five_chunks_are_written_one_chunk_per_transaction(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, small_chunks: int
) -> None:
    expand_in_chunks(db, root, tmp_path, five_chunks(small_chunks), small_chunks)


# The clean-up of a large ZIP: a failed check's deletion of its children, and a
# manifest written again from the start, delete in chunks of the same size too.


def limits(count: int) -> ArchiveLimits:
    return ArchiveLimits(max_archive_entries=count, max_compression_ratio=100)


def broken_files() -> FailingFiles:
    return FailingFiles("write_block", OSError(errno.EIO, "I/O error"), nth=1)


def assert_cleaned_up(db: OwnedTestDatabase, root: Path, staged: dict) -> None:
    """The check failed: no child row, no reservation but the ZIP's own source,
    no file but the ZIP."""
    assert item_row(db, staged)["state"] == "failed"
    assert children_of(db, staged) == []
    assert [
        (r["purpose"], r["subject_ref"]) for r in sql(db, "SELECT * FROM storage_reservations")
    ] == [("upload_source", staged["item_uuid"])]
    assert files_under(root) == {staged["source"]}


def fail_cleanup(db: OwnedTestDatabase, root: Path, tmp_path: Path, count: int, rows: int) -> None:
    """A check that fails with every child still unstaged: its deletion of the
    ``count`` children is one transaction per chunk, the last with the failure,
    and the parent's manifest is marked incomplete from the first."""
    staged = stage_zip(db, root, tmp_path, tiny_entries(count))
    with transactions(db, "fail_upload_validation", staged, child_rows) as spent:
        assert (
            many_worker(db, root, tmp_path, count, files=broken_files()).process_one() == "failed"
        )
    assert_cleaned_up(db, root, staged)
    chunks = chunks_of(count, rows)
    assert [-t.children for t in spent] == chunks
    assert [t.parent for t in spent[:-1]] == [(None, "validating")] * (len(chunks) - 1)
    assert spent[-1].parent[1] == "failed"
    assert all(t.lock_free for t in spent), spent


def test_a_failed_check_of_a_zip_of_five_chunks_deletes_its_children_one_chunk_per_transaction(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, small_chunks: int
) -> None:
    fail_cleanup(db, root, tmp_path, five_chunks(small_chunks), small_chunks)


@large_archive
def test_each_transaction_of_a_failed_check_s_clean_up_of_100000_entries_deletes_one_chunk(
    db: OwnedTestDatabase, root: Path, tmp_path: Path
) -> None:
    fail_cleanup(db, root, tmp_path, ENTRIES, core.ROWS_PER_TRANSACTION)


def rewrite_manifest(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, count: int, rows: int
) -> None:
    """A run stopped before the manifest's last chunk, then the next run writes
    it again from the start: the part-written rows go in chunks."""
    staged = stage_zip(db, root, tmp_path, tiny_entries(count))
    worker = many_worker(db, root, tmp_path, count)
    with wrap(db, "ensure_upload_manifest", before=stop_at(worker, count // rows - 1)):
        assert worker.process_one() == "interrupted"
    assert item_row(db, staged)["kind"] is None and len(children_of(db, staged)) == count - rows

    with transactions(db, "ensure_upload_manifest", staged, child_rows) as spent:
        assert many_worker(db, root, tmp_path, count, boot_id=BOOT2).process_one() == "expanded"
    kids = children_of(db, staged)
    assert len(kids) == count and all(k["source_path"] is not None for k in kids)
    assert (item_row(db, staged)["kind"], item_row(db, staged)["state"]) == ("zip", "expanded")
    # One transaction per chunk of the old rows, then one per chunk of the new.
    chunks = count // rows
    assert [t.children for t in spent] == [-rows] * (chunks - 1) + [rows] * chunks
    assert [t.parent for t in spent] == [(None, "validating")] * (2 * chunks - 2) + [
        ("zip", "validating")
    ]
    assert all(t.lock_free for t in spent), spent


def test_a_manifest_written_again_deletes_the_part_written_rows_one_chunk_per_transaction(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, small_chunks: int
) -> None:
    rewrite_manifest(db, root, tmp_path, five_chunks(small_chunks), small_chunks)


@large_archive
def test_each_transaction_of_a_manifest_of_100000_entries_written_again_changes_one_chunk(
    db: OwnedTestDatabase, root: Path, tmp_path: Path
) -> None:
    rewrite_manifest(db, root, tmp_path, ENTRIES, core.ROWS_PER_TRANSACTION)


def test_a_crash_between_two_delete_chunks_is_finished_by_the_next_attempt(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, small_chunks: int
) -> None:
    rows, count = small_chunks, five_chunks(small_chunks)
    staged = stage_zip(db, root, tmp_path, tiny_entries(count))
    with transactions(db, "fail_upload_validation", staged, child_rows, crash_at=2):
        dead = many_worker(
            db,
            root,
            tmp_path,
            count,
            files=broken_files(),
            ledger=DeadLedger(make_ledger(db, tmp_path)),
        )
        with pytest.raises(Crash):
            dead.process_one()
    # Two chunks are gone; the parent says its manifest is no longer complete.
    row = item_row(db, staged)
    assert (row["state"], row["kind"]) == ("validating", None)
    assert len(children_of(db, staged)) == count - 2 * rows

    # The restart: the start-up steps, then the next attempt, which fails again.
    reconcile_upload_validation(db, boot_id=BOOT2)
    make_ledger(db, tmp_path, boot_id=BOOT2).reconcile()
    reconcile_expanded_archives(db, root)
    assert (
        many_worker(db, root, tmp_path, count, boot_id=BOOT2, files=broken_files()).process_one()
        == "failed"
    )

    assert_cleaned_up(db, root, staged)


# Cancelling a large expanded ZIP: its children are cancelled by set statements,
# a chunk of 1,000 rows per transaction, and their files are left to the janitor.

NOW = 1_700_000_000


def traced(monkeypatch: pytest.MonkeyPatch) -> list[str]:
    """Every statement run on a connection opened from here on, in order."""
    statements: list[str] = []
    monkeypatch.setattr(
        core, "open_connection", trace_connections(core.open_connection, statements)
    )
    return statements


def set_children(
    db: OwnedTestDatabase, uuids: list[str], assignments: str, values: Sequence[object] = ()
) -> None:
    sql(
        db,
        f"UPDATE upload_items SET {assignments} WHERE item_uuid IN (SELECT value "
        "FROM json_each(?))",
        (*values, json.dumps(uuids)),
    )


def test_cancelling_an_archive_of_five_chunks_runs_a_bounded_number_of_statements(
    db: OwnedTestDatabase,
    root: Path,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    small_chunks: int,
) -> None:
    rows = small_chunks
    staged = expand(db, root, tmp_path, five_chunks(rows))
    # In the order the cancel chunks them, so that every chunk, the last too,
    # holds a child of each kind.
    kids = sorted(k["item_uuid"] for k in children_of(db, staged))
    leased, ready, imported, failed = (kids[n::4] for n in range(4))
    set_children(db, leased, "lease_boot_id = ?", (BOOT,))
    set_children(db, ready, "state = 'review_ready', kind = 'audio', hold_reason = 'needs_tags'")
    set_children(
        db,
        imported,
        "state = 'imported', kind = 'audio', result_track_uuid = item_uuid, result_revision = 1",
    )
    set_children(db, failed, "state = 'failed', error_code = 'upload_invalid_audio'")
    before = {k["item_uuid"]: k for k in children_of(db, staged)}
    statements = traced(monkeypatch)

    changed, row, cancelled = db.cancel_upload_item(
        staged["item_uuid"], owner_id=staged["owner_id"], from_states=sorted(CANCELLABLE), now=NOW
    )

    monkeypatch.undo()
    assert len(statements) <= 40, len(statements)
    assert statements.count("BEGIN IMMEDIATE") == 5  # a chunk of four rows per transaction
    assert (changed, must(row)["state"]) == (False, "expanded")
    assert cancelled == sorted(leased + ready + failed)
    assert set(kids[-rows:]) & set(cancelled) and set(kids[-rows:]) & set(
        imported
    )  # the last chunk too
    after = {k["item_uuid"]: k for k in children_of(db, staged)}
    for uid in cancelled:
        assert (after[uid]["state"], after[uid]["updated_at"], after[uid]["hold_reason"]) == (
            "cancelled",
            NOW,
            None,
        )
        assert after[uid]["cancel_requested"] == (1 if uid in leased else 0)
    for uid in imported:
        assert after[uid] == before[uid]


def test_cancelling_an_archive_leaves_its_childrens_files_to_the_janitor(
    db: OwnedTestDatabase, root: Path, tmp_path: Path
) -> None:
    staged = expand(db, root, tmp_path, 5)
    kids = children_of(db, staged)
    sources = {Path(k["source_path"]) for k in kids}
    uuids = [k["item_uuid"] for k in kids]
    cancelled_keys = []

    class Tokens:
        def cancel(self, key: object) -> None:
            cancelled_keys.append(key)

    out = cancel(
        Library(db, staged["owner_id"]),
        staged["item_uuid"],
        now=NOW,
        tokens=Tokens(),
        uploads_root=root,
    )

    assert (out.item_uuid, out.state) == (staged["item_uuid"], "expanded")
    owner = staged["owner_id"]
    assert set(cancelled_keys) >= {
        key for uid in uuids for key in ((owner, uid), validation_token_key(owner, uid))
    }
    after = children_of(db, staged)
    assert [k["state"] for k in after] == ["cancelled"] * 5
    assert [k["source_path"] for k in after] == [k["source_path"] for k in kids]
    assert files_under(root) == sources
    assert (
        len(
            sql(
                db,
                "SELECT * FROM storage_reservations WHERE subject_ref IN"
                " (SELECT value FROM json_each(?))",
                (json.dumps(uuids),),
            )
        )
        == 5
    )

    _janitor_pass(db, root)

    assert files_under(root) == set()
    assert [k["source_path"] for k in children_of(db, staged)] == [None] * 5
    assert (
        sql(
            db,
            "SELECT * FROM storage_reservations WHERE subject_ref IN"
            " (SELECT value FROM json_each(?))",
            (json.dumps(uuids),),
        )
        == []
    )


# The children's bytes still count against the owner's limit until the janitor
# gives them back: a cancel that cancelled children wakes it, so a pass runs now.


def test_cancelling_an_expanded_archive_wakes_the_janitor_once(
    db: OwnedTestDatabase, root: Path, tmp_path: Path
) -> None:
    staged = expand(db, root, tmp_path, 5)
    wakes = []

    out = cancel(
        Library(db, staged["owner_id"]),
        staged["item_uuid"],
        now=NOW,
        uploads_root=root,
        wake_janitor=lambda: wakes.append(1),
    )

    assert out.state == "expanded"
    assert [k["state"] for k in children_of(db, staged)] == ["cancelled"] * 5
    assert wakes == [1]


def test_cancelling_a_single_file_does_not_wake_the_janitor(
    db: OwnedTestDatabase, root: Path
) -> None:
    staged = stage_item(db, root)
    wakes = []

    out = cancel(
        Library(db, staged["owner_id"]),
        staged["item_uuid"],
        now=NOW,
        uploads_root=root,
        wake_janitor=lambda: wakes.append(1),
    )

    assert out.state == "cancelled"
    assert not staged["source"].exists()  # its own source goes in the request
    assert wakes == []


def test_cancelling_an_archive_with_no_children_yet_does_not_wake_the_janitor(
    db: OwnedTestDatabase, root: Path, tmp_path: Path
) -> None:
    staged = stage_zip(db, root, tmp_path, tiny_entries(5))
    wakes = []

    out = cancel(
        Library(db, staged["owner_id"]),
        staged["item_uuid"],
        now=NOW,
        uploads_root=root,
        wake_janitor=lambda: wakes.append(1),
    )

    assert out.state == "cancelled"
    assert children_of(db, staged) == []
    assert wakes == []


def test_cancelling_an_archive_whose_children_all_moved_on_does_not_wake_the_janitor(
    db: OwnedTestDatabase, root: Path, tmp_path: Path
) -> None:
    staged = expand(db, root, tmp_path, 3)
    set_children(
        db,
        [k["item_uuid"] for k in children_of(db, staged)],
        "state = 'imported', kind = 'audio', result_track_uuid = item_uuid, result_revision = 1",
    )
    wakes = []

    cancel(
        Library(db, staged["owner_id"]),
        staged["item_uuid"],
        now=NOW,
        uploads_root=root,
        wake_janitor=lambda: wakes.append(1),
    )

    assert wakes == []


def test_an_items_page_runs_no_count_over_the_batch(
    db: OwnedTestDatabase, root: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    from app.services.uploads import list_items

    staged = stage_item(db, root, state="review_ready", progress_at=0)
    library = Library(db, staged["owner_id"])
    statements = traced(monkeypatch)

    page = list_items(library, staged["batch_uuid"], None, 10)

    monkeypatch.undo()
    assert [i.item_uuid for i in page.items] == [staged["item_uuid"]]
    assert not [s for s in statements if "GROUP BY" in s.upper()], statements


def test_an_items_page_of_an_unknown_or_foreign_batch_is_not_found(
    db: OwnedTestDatabase, root: Path
) -> None:
    from app.services.uploads import list_items
    from tests.owned_database import add_test_user

    staged = stage_item(db, root, state="review_ready", progress_at=0)
    other = add_test_user(db, "other")

    for library, batch in (
        (Library(db, other), staged["batch_uuid"]),
        (Library(db, staged["owner_id"]), "00000000-0000-4000-8000-000000000000"),
    ):
        with pytest.raises(Exception) as refused:
            list_items(library, batch, None, 10)
        assert getattr(refused.value, "status", None) == 404, refused.value
