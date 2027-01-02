"""Restart mid-expansion reuses child UUIDs: the manifest has stable item UUIDs
and restart or re-extraction reuses those IDs. A stop during staging leaves the
manifest, releases the parent and its reservation; the next boot re-runs the
expansion with the same child ids."""

import errno
import os
from pathlib import Path

import pytest

from app.core.disk_blocks import block_size, disk_cost
from app.services.upload_receipt import owner_dir
from app.services.upload_validation import UploadValidationWorker, reconcile_upload_validation
from app.services.upload_zip import reconcile_expanded_archives
from tests.crash import Crash
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_worker_fixtures import sql
from tests.upload_commit_fixtures import make_ledger
from tests.upload_validation_fixtures import BOOT, FakeProbe, item_row
from tests.upload_zip_fixtures import (
    BOOT2,
    CallbackFiles,
    DeadLedger,
    Entry,
    FailingFiles,
    LedgerSpy,
    children_of,
    crash_at,
    files_under,
    make_expander,
    many_entries,
    many_worker,
    stage_zip,
    stop_at,
    wrap,
    zip_worker,
)

ONE, TWO = "disc1/one.flac", "disc1/two.flac"
DATA = {ONE: bytes(range(60)), TWO: bytes(range(60))[::-1]}


@pytest.fixture
def root(uploads_root: Path) -> Path:
    return uploads_root


@pytest.fixture
def stopped(db: OwnedTestDatabase, root: Path, tmp_path: Path) -> tuple[dict, dict[str, dict]]:
    """(staged, children-by-name before restart) after a stop during the 2nd
    member's first write."""
    staged = stage_zip(db, root, tmp_path, [Entry(n, d) for n, d in DATA.items()])
    seam = CallbackFiles()
    worker = zip_worker(db, root, tmp_path, expander=make_expander(db, root, tmp_path, files=seam))
    seam.callback = worker.request_stop
    assert worker.process_one() == "interrupted"
    return staged, {c["member_order_key"]: c for c in children_of(db, staged)}


def second_worker(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, probe: FakeProbe | None = None
) -> UploadValidationWorker:
    expander = make_expander(
        db, root, tmp_path, ledger=make_ledger(db, tmp_path, boot_id=BOOT2), boot_id=BOOT2
    )
    return zip_worker(db, root, tmp_path, expander=expander, boot_id=BOOT2, probe=probe)


def test_stop_mid_expansion_leaves_manifest_and_releases_parent(
    db: OwnedTestDatabase, root: Path, stopped: tuple[dict, dict[str, dict]]
) -> None:
    staged, kids = stopped
    row = item_row(db, staged)
    assert (row["state"], row["kind"], row["lease_boot_id"]) == ("validating", "zip", None)
    assert set(kids) == {ONE, TWO}
    assert all(c["source_path"] is None and c["state"] == "validating" for c in kids.values())
    assert sql(db, "SELECT * FROM storage_reservations WHERE purpose = 'upload_expand'") == []
    assert staged["source"].exists()


def test_restart_reuses_child_uuids(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, stopped: tuple[dict, dict[str, dict]]
) -> None:
    staged, kids = stopped
    assert second_worker(db, root, tmp_path).process_one() == "expanded"
    after = children_of(db, staged)
    assert {c["member_order_key"]: c["item_uuid"] for c in after} == {
        k: v["item_uuid"] for k, v in kids.items()
    }
    assert item_row(db, staged)["state"] == "expanded"
    sources = {Path(c["source_path"]) for c in after}
    assert files_under(root) == sources
    for c in after:
        assert Path(c["source_path"]).read_bytes() == DATA[c["member_order_key"]]


def test_leftover_parts_and_stale_source_are_overwritten(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, stopped: tuple[dict, dict[str, dict]]
) -> None:
    staged, kids = stopped
    folders = {
        n: root / str(staged["owner_id"]) / staged["batch_uuid"] / c["item_uuid"]
        for n, c in kids.items()
    }
    for folder in folders.values():
        folder.mkdir(parents=True, exist_ok=True)
        (folder / "source.part").write_bytes(b"junk")
    (folders[ONE] / "source").write_bytes(b"stale junk")
    assert second_worker(db, root, tmp_path).process_one() == "expanded"
    assert not [p for p in root.rglob("*") if p.name.endswith(".part")]
    for c in children_of(db, staged):
        assert Path(c["source_path"]).read_bytes() == DATA[c["member_order_key"]]
    assert len(files_under(root)) == 2


def test_children_are_never_claimed_before_the_parent_expands(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, stopped: tuple[dict, dict[str, dict]]
) -> None:
    staged, _kids = stopped
    sql(
        db,
        "UPDATE upload_items SET progress_at = 0 WHERE parent_item_uuid = ?",
        (staged["item_uuid"],),
    )
    probe = FakeProbe()
    worker = second_worker(db, root, tmp_path, probe=probe)
    assert worker.process_one() == "expanded"
    assert probe.calls == []
    assert item_row(db, staged)["state"] == "expanded"


def test_dead_lease_is_reconciled_then_expanded_with_same_ids(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, stopped: tuple[dict, dict[str, dict]]
) -> None:
    staged, kids = stopped
    sql(
        db,
        "UPDATE upload_items SET lease_boot_id = 'boot-dead' WHERE item_uuid = ?",
        (staged["item_uuid"],),
    )
    reconcile_upload_validation(db, boot_id=BOOT2)
    assert item_row(db, staged)["lease_boot_id"] is None
    assert second_worker(db, root, tmp_path).process_one() == "expanded"
    after = {c["member_order_key"]: c["item_uuid"] for c in children_of(db, staged)}
    assert after == {k: v["item_uuid"] for k, v in kids.items()}


# A ZIP larger than one transaction's rows: two full chunks and a tail of two
# entries, in the chunks the ``small_chunks`` fixture sets.


def expand_cost(root: Path, staged: dict) -> int:
    return disk_cost(1, block_size(owner_dir(root, staged["owner_id"])))


def test_a_large_manifest_is_written_in_three_chunks_and_complete_only_with_the_last(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, small_chunks: int
) -> None:
    rows = small_chunks
    many = 2 * rows + 2
    staged = stage_zip(db, root, tmp_path, many_entries(many))
    seen = []
    with wrap(
        db,
        "ensure_upload_manifest",
        after=lambda n, result: seen.append(
            (item_row(db, staged)["kind"], len(children_of(db, staged)), len(result))
        ),
    ):
        assert many_worker(db, root, tmp_path, many).process_one() == "expanded"

    assert seen == [(None, rows, 0), (None, 2 * rows, 0), ("zip", many, many)]


def test_a_manifest_cut_between_its_chunks_is_written_again_at_restart(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, small_chunks: int
) -> None:
    rows = small_chunks
    many = 2 * rows + 2
    staged = stage_zip(db, root, tmp_path, many_entries(many))
    worker = many_worker(db, root, tmp_path, many)
    with wrap(db, "ensure_upload_manifest", before=stop_at(worker, 1)):
        assert worker.process_one() == "interrupted"
    row, cut = item_row(db, staged), children_of(db, staged)
    assert (row["state"], row["kind"], len(cut)) == ("validating", None, rows)
    assert files_under(root) == {staged["source"]}

    assert many_worker(db, root, tmp_path, many, boot_id=BOOT2).process_one() == "expanded"

    after = children_of(db, staged)
    assert len(after) == many and item_row(db, staged)["kind"] == "zip"
    assert not {c["item_uuid"] for c in cut} & {c["item_uuid"] for c in after}
    assert files_under(root) == {Path(c["source_path"]) for c in after}
    for n, c in enumerate(after):
        assert Path(c["source_path"]).read_bytes() == bytes([n % 251])


def test_a_publication_cut_between_its_chunks_continues_at_restart(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, small_chunks: int
) -> None:
    rows = small_chunks
    many = 2 * rows + 2
    staged = stage_zip(db, root, tmp_path, many_entries(many))
    worker = many_worker(db, root, tmp_path, many)
    with wrap(db, "finish_upload_expansion", before=stop_at(worker, 1)):
        assert worker.process_one() == "interrupted"
    assert item_row(db, staged)["state"] == "validating"
    first = {
        c["item_uuid"]: os.stat(c["source_path"]).st_ino
        for c in children_of(db, staged)
        if c["source_path"] is not None
    }
    assert len(first) == rows
    spy = LedgerSpy(make_ledger(db, tmp_path, boot_id=BOOT2))

    assert (
        many_worker(db, root, tmp_path, many, boot_id=BOOT2, ledger=spy).process_one() == "expanded"
    )

    # Only what the first run did not publish is reserved again.
    assert sum(r["nbytes"] for r in spy.reserves) == (many - rows) * expand_cost(root, staged)
    after = children_of(db, staged)
    assert all(c["source_path"] is not None for c in after)
    assert {
        c["item_uuid"]: os.stat(c["source_path"]).st_ino for c in after if c["item_uuid"] in first
    } == first
    quota = sql(db, "SELECT subject_ref FROM storage_reservations WHERE purpose = 'upload_source'")
    assert sorted(r["subject_ref"] for r in quota) == sorted(c["item_uuid"] for c in after)
    assert sql(db, "SELECT * FROM storage_reservations WHERE purpose = 'upload_expand'") == []
    assert files_under(root) == {Path(c["source_path"]) for c in after}
    for n, c in enumerate(after):
        assert Path(c["source_path"]).read_bytes() == bytes([n % 251])


def test_each_published_chunk_lowers_the_reservation_and_only_the_last_expands(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, small_chunks: int
) -> None:
    rows = small_chunks
    many = 2 * rows + 2
    staged = stage_zip(db, root, tmp_path, many_entries(many))
    expand_rows = (
        "SELECT SUM(bytes) AS bytes FROM storage_reservations"
        " WHERE purpose IN ('upload_expand', 'import_unpack') HAVING COUNT(*) > 0"
    )
    reserved, seen = [], []
    with wrap(
        db,
        "finish_upload_expansion",
        before=lambda n: (
            reserved.extend(r["bytes"] for r in sql(db, expand_rows)) if n == 0 else None
        ),
        after=lambda n, result: seen.append(
            ([r["bytes"] for r in sql(db, expand_rows)], item_row(db, staged)["state"], len(result))
        ),
    ):
        assert many_worker(db, root, tmp_path, many).process_one() == "expanded"

    cost = expand_cost(root, staged)
    assert reserved == [many * cost]
    assert seen == [
        ([(many - rows) * cost], "validating", rows),
        ([(many - 2 * rows) * cost], "validating", rows),
        ([], "expanded", many - 2 * rows),
    ]


def test_a_failure_after_a_cut_publication_leaves_no_child_quota_row_or_file(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, small_chunks: int
) -> None:
    rows = small_chunks
    many = 2 * rows + 2
    staged = stage_zip(db, root, tmp_path, many_entries(many))
    worker = many_worker(db, root, tmp_path, many)
    with wrap(db, "finish_upload_expansion", before=stop_at(worker, 1)):
        assert worker.process_one() == "interrupted"
    broken = FailingFiles("write_block", OSError(errno.EIO, "I/O error"), nth=1)

    assert (
        many_worker(db, root, tmp_path, many, boot_id=BOOT2, files=broken).process_one() == "failed"
    )

    kids = children_of(db, staged)
    assert len(kids) == rows and all(
        c["state"] == "failed" and c["source_path"] is None for c in kids
    )
    quota = sql(db, "SELECT subject_ref FROM storage_reservations WHERE purpose = 'upload_source'")
    assert [r["subject_ref"] for r in quota] == [staged["item_uuid"]]
    assert files_under(root) == {staged["source"]}


def test_a_crash_between_publication_chunks_is_finished_at_restart_with_nothing_counted_twice(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, small_chunks: int
) -> None:
    rows = small_chunks
    many = 2 * rows + 2
    staged = stage_zip(db, root, tmp_path, many_entries(many))
    worker = many_worker(db, root, tmp_path, many, ledger=DeadLedger(make_ledger(db, tmp_path)))
    with wrap(db, "finish_upload_expansion", before=crash_at(1)), pytest.raises(Crash):
        worker.process_one()
    cost = expand_cost(root, staged)
    # The first chunk's children are published and counted by their own rows; the
    # dead run's reservation holds only what it had not published.
    first = {
        c["item_uuid"]: os.stat(c["source_path"]).st_ino
        for c in children_of(db, staged)
        if c["source_path"] is not None
    }
    assert len(first) == rows and item_row(db, staged)["lease_boot_id"] == BOOT
    held = sql(
        db,
        "SELECT SUM(bytes) AS bytes, MIN(lease_boot_id) AS boot FROM storage_reservations"
        " WHERE purpose IN ('upload_expand', 'import_unpack')",
    )
    assert held == [{"bytes": (many - rows) * cost, "boot": BOOT}]

    # The restart: the start-up steps, then the next checker.
    reconcile_upload_validation(db, boot_id=BOOT2)
    make_ledger(db, tmp_path, boot_id=BOOT2).reconcile()
    reconcile_expanded_archives(db, root)
    assert (
        sql(
            db,
            "SELECT * FROM storage_reservations WHERE purpose IN "
            "('upload_expand', 'import_unpack')",
        )
        == []
    )
    spy = LedgerSpy(make_ledger(db, tmp_path, boot_id=BOOT2))
    assert (
        many_worker(db, root, tmp_path, many, boot_id=BOOT2, ledger=spy).process_one() == "expanded"
    )

    assert sum(r["nbytes"] for r in spy.reserves) == (many - rows) * cost
    after = children_of(db, staged)
    assert {
        c["item_uuid"]: os.stat(c["source_path"]).st_ino for c in after if c["item_uuid"] in first
    } == first
    quota = sql(db, "SELECT subject_ref FROM storage_reservations WHERE purpose = 'upload_source'")
    assert sorted(r["subject_ref"] for r in quota) == sorted(c["item_uuid"] for c in after)
    assert (
        sql(
            db,
            "SELECT * FROM storage_reservations WHERE purpose IN "
            "('upload_expand', 'import_unpack')",
        )
        == []
    )
    assert files_under(root) == {Path(c["source_path"]) for c in after}
