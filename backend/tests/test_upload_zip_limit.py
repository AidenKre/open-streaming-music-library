"""An uploaded ZIP is checked against its owner's storage limit before it is
unpacked: the library's known bytes, plus the uploads waiting less the ZIP's
own source, plus the declared bytes of its audio entries. A ZIP that does not
fit fails before its manifest is written, not retryable, with its fixed
sentence and its source given back."""

import errno
from collections.abc import Callable
from pathlib import Path
from types import SimpleNamespace

import pytest

from app.core.byte_sizes import format_bytes
from app.core.disk_blocks import block_size, disk_cost
from app.core.job_runtime import CancelTokens
from app.core.storage_limit import StorageLimitKind
from app.core.storage_purposes import UPLOAD_RECEIVE
from app.library import Library
from app.services.storage_ledger import InsufficientStorage, StorageLedger
from app.services.upload_janitor import UploadJanitor
from app.services.upload_receipt import owner_dir
from app.services.upload_validation import UploadValidationWorker
from app.services.upload_zip import ArchiveLimits
from app.services.uploads import cancel
from tests.database_fixtures import OwnedTestDatabase
from tests.generated_rows import fill_user
from tests.identity_worker_fixtures import sql
from tests.rows import must
from tests.upload_commit_fixtures import make_ledger
from tests.upload_validation_fixtures import BOOT, item_row, source_rows
from tests.upload_zip_fixtures import (
    CallbackFiles,
    Entry,
    FailingFiles,
    LedgerSpy,
    children_of,
    files_under,
    make_expander,
    stage_zip,
    tiny_limits,
    zip_worker,
)

NOW = 1_700_000_000
MEMBER = 50 * 1024
UNPACKED = 2 * MEMBER
LIMIT = 150 * 1024
LIBRARY = 100 * 1024


@pytest.fixture
def root(uploads_root: Path) -> Path:
    return uploads_root


def roomy() -> ArchiveLimits:
    return tiny_limits()


def two() -> list[Entry]:
    return [Entry("one.flac", b"\x01" * MEMBER), Entry("two.flac", b"\x02" * MEMBER)]


def run(
    db: OwnedTestDatabase,
    root: Path,
    tmp_path: Path,
    staged: dict,
    *,
    ledger: StorageLedger | None = None,
) -> LedgerSpy:
    spy = LedgerSpy(ledger or make_ledger(db, tmp_path))
    expander = make_expander(db, root, tmp_path, archive_limits=roomy(), ledger=spy)
    zip_worker(db, root, tmp_path, expander=expander).process_one()
    return spy


def no_expand_rows(db: OwnedTestDatabase) -> bool:
    return sql(db, "SELECT * FROM storage_reservations WHERE purpose = 'upload_expand'") == []


def test_a_zip_that_does_not_fit_fails_before_its_manifest(
    db: OwnedTestDatabase, root: Path, tmp_path: Path
) -> None:
    staged = stage_zip(db, root, tmp_path, two())
    source_bytes = staged["source"].stat().st_size
    fill_user(db, owner_id=db.owner_id, tracks=1, size=LIBRARY)
    db.set_storage_limit(StorageLimitKind.BYTES, LIMIT, owner_id=db.owner_id)

    spy = run(db, root, tmp_path, staged)

    [reserved] = spy.reserves
    assert (reserved.get("counts"), reserved.get("credit")) == (UNPACKED, source_bytes)
    row = item_row(db, staged)
    assert (row["state"], row["error_code"], row["error_retryable"]) == (
        "failed",
        "storage_limit_exceeded",
        0,
    )
    # The ZIP's own source is not counted against it: M is the limit less the library alone.
    left = LIMIT - LIBRARY
    assert row["error_message"] == (
        "This archive would take your library past its storage limit "
        f"({format_bytes(UNPACKED)} unpacked, {format_bytes(left)} left of {format_bytes(LIMIT)})."
        " Nothing was unpacked. Delete tracks or ask the server's admin to raise the limit."
    )
    assert row["error_message"] == (
        "This archive would take your library past its storage limit "
        "(100.0 KB unpacked, 50.0 KB left of 150.0 KB)."
        " Nothing was unpacked. Delete tracks or ask the server's admin to raise the limit."
    )
    assert row["skipped_members"] is None and children_of(db, staged) == []
    assert no_expand_rows(db)
    assert files_under(root) == set() and not staged["source"].exists()
    assert row["source_path"] is None and source_rows(db, staged) == []


def test_a_zip_that_fits_only_because_its_source_is_credited_unpacks(
    db: OwnedTestDatabase, root: Path, tmp_path: Path
) -> None:
    staged = stage_zip(db, root, tmp_path, two())
    source_bytes = staged["source"].stat().st_size
    assert UNPACKED <= LIMIT < UNPACKED + source_bytes
    db.set_storage_limit(StorageLimitKind.BYTES, LIMIT, owner_id=db.owner_id)

    run(db, root, tmp_path, staged)

    row = item_row(db, staged)
    assert (row["state"], row["error_code"]) == ("expanded", None)
    assert len(children_of(db, staged)) == 2


def test_a_zip_refused_for_free_disk_space_keeps_todays_answer(
    db: OwnedTestDatabase, root: Path, tmp_path: Path
) -> None:
    staged = stage_zip(db, root, tmp_path, two())

    run(db, root, tmp_path, staged, ledger=make_ledger(db, tmp_path, free=10))

    row = item_row(db, staged)
    assert (row["state"], row["error_code"], row["error_retryable"]) == (
        "failed",
        "insufficient_storage",
        1,
    )
    assert row["error_message"] == "The server cannot store this upload right now. Try again later."
    assert children_of(db, staged) == [] and no_expand_rows(db)
    assert files_under(root) == {staged["source"]}
    assert [r["purpose"] for r in source_rows(db, staged)] == ["upload_source"]


def test_a_cancelled_zips_children_hold_no_counted_bytes(
    db: OwnedTestDatabase, root: Path, tmp_path: Path
) -> None:
    staged = stage_zip(db, root, tmp_path, two())
    db.set_storage_limit(StorageLimitKind.BYTES, LIMIT, owner_id=db.owner_id)
    run(db, root, tmp_path, staged)
    assert len(children_of(db, staged)) == 2
    assert db.owner_usage(owner_id=db.owner_id, default_limit_bytes=None).counted == UNPACKED

    cancel(
        Library(db, staged["owner_id"]),
        staged["item_uuid"],
        now=NOW,
        tokens=CancelTokens(),
        uploads_root=root,
    )
    UploadJanitor(
        db, uploads_root=root, music_library_dir=root.parent, cover_art=None, clock=lambda: NOW
    ).run_once()  # the janitor gives the children's sources back

    assert all(k["state"] == "cancelled" for k in children_of(db, staged))
    usage = db.owner_usage(owner_id=db.owner_id, default_limit_bytes=None)
    assert (usage.library_known, usage.counted) == (0, 0)


# While a ZIP unpacks, the ledger holds its declared bytes for the owner's limit
# and its full disk cost (each entry rounded up to blocks) against the free-disk floor.
SMALL = 100
ENTRIES = 40


def small_entries() -> list[Entry]:
    return [Entry(f"{i:02d}.flac", bytes([i + 1]) * SMALL) for i in range(ENTRIES)]


def disk_of(root: Path, staged: dict, entries: list[Entry]) -> int:
    block = block_size(owner_dir(root, staged["owner_id"]))
    return sum(disk_cost(len(e.data), block) for e in entries)


class Disk:
    """A fake disk whose free space the test sets."""

    def __init__(self, free: int = 10**12) -> None:
        self.free = free

    def usage(self, path: object) -> SimpleNamespace:
        return SimpleNamespace(free=self.free)


def ledger_on(
    db: OwnedTestDatabase, tmp_path: Path, disk: Disk, *, boot_id: str = BOOT
) -> StorageLedger:
    return StorageLedger(
        db,
        path=tmp_path,
        floor_bytes=0,
        boot_id=boot_id,
        default_limit_bytes=None,
        disk_usage=disk.usage,
    )


def unpack_rows(db: OwnedTestDatabase) -> list[dict]:
    return sql(
        db,
        "SELECT purpose, bytes, lease_boot_id FROM storage_reservations"
        " WHERE purpose IN ('upload_expand', 'import_unpack') ORDER BY purpose",
    )


def counted(db: OwnedTestDatabase) -> int:
    usage = db.owner_usage(owner_id=db.owner_id, default_limit_bytes=None)
    return must(usage.library_known) + must(usage.counted)


def held_run(
    db: OwnedTestDatabase,
    root: Path,
    tmp_path: Path,
    at_first_member: Callable[[UploadValidationWorker], object] | None,
    *,
    ledger: StorageLedger,
    tokens: CancelTokens | None = None,
    files: FailingFiles | None = None,
) -> object:
    """One worker step on the queued ZIP; ``at_first_member(worker)`` runs at the
    first write of its first member, while the unpack holds its reservations."""
    seam = files or CallbackFiles(nth=1)
    expander = make_expander(
        db,
        root,
        tmp_path,
        archive_limits=tiny_limits(max_archive_entries=ENTRIES),
        ledger=ledger,
        files=seam,
    )
    worker = zip_worker(db, root, tmp_path, expander=expander, tokens=tokens)
    if at_first_member is not None:
        assert isinstance(seam, CallbackFiles)
        seam.callback = lambda: at_first_member(worker)
    return worker.process_one()


def test_an_unpacking_zip_counts_its_declared_bytes_and_reserves_its_disk_cost(
    db: OwnedTestDatabase, root: Path, tmp_path: Path
) -> None:
    entries = small_entries()
    staged = stage_zip(db, root, tmp_path, entries)
    fill_user(db, owner_id=db.owner_id, tracks=1, size=LIBRARY)
    declared, cost = ENTRIES * SMALL, disk_of(root, staged, entries)
    other = counted(db)
    upload = 2 * SMALL  # fits by the declared bytes, not by the disk cost
    assert upload < cost - declared
    disk = Disk()
    ledger = ledger_on(db, tmp_path, disk)
    seen = {}

    def at_first_member(worker: object) -> None:
        seen["counted"] = counted(db)
        seen["reserved"] = db.storage_totals(owner_id=db.owner_id).reserved
        late = stage_zip(db, root, tmp_path, [Entry("late.flac", b"\x07" * SMALL)])
        db.set_storage_limit(StorageLimitKind.BYTES, counted(db) + upload, owner_id=db.owner_id)
        disk.free = cost + upload
        try:
            ledger.release(
                ledger.reserve(owner_id=db.owner_id, purpose=UPLOAD_RECEIVE, nbytes=upload)
            )
            seen["upload"] = "admitted"
        except InsufficientStorage as exc:
            seen["upload"] = exc.code
        # The late ZIP fits the limit by its declared bytes, the disk only without its overhead.
        seen["late"] = zip_worker(
            db,
            root,
            tmp_path,
            expander=make_expander(db, root, tmp_path, archive_limits=tiny_limits(), ledger=ledger),
        ).process_one()
        seen["row"] = item_row(db, late)

    assert held_run(db, root, tmp_path, at_first_member, ledger=ledger) == "expanded"

    assert seen["counted"] == other + declared
    assert seen["upload"] == "admitted"
    assert seen["reserved"] == cost
    assert seen["late"] == "failed"
    row = seen["row"]
    assert (row["state"], row["error_code"], row["error_retryable"]) == (
        "failed",
        "insufficient_storage",
        1,
    )
    assert row["error_message"] == "The server cannot store this upload right now. Try again later."
    assert item_row(db, staged)["state"] == "expanded"
    assert unpack_rows(db) == []


@pytest.mark.parametrize("why", ["limit", "disk"])
def test_a_refused_unpack_leaves_no_reservation_of_either_kind(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, why: str
) -> None:
    entries = small_entries()
    staged = stage_zip(db, root, tmp_path, entries)
    if why == "limit":
        db.set_storage_limit(StorageLimitKind.BYTES, ENTRIES * SMALL - 1, owner_id=db.owner_id)
    # The declared bytes fit on the disk, the overhead does not.
    disk = Disk(ENTRIES * SMALL if why == "disk" else 10**12)

    assert held_run(db, root, tmp_path, None, ledger=ledger_on(db, tmp_path, disk)) == "failed"

    expected = "storage_limit_exceeded" if why == "limit" else "insufficient_storage"
    assert item_row(db, staged)["error_code"] == expected
    assert unpack_rows(db) == []


def test_a_failed_unpack_leaves_no_reservation_of_either_kind(
    db: OwnedTestDatabase, root: Path, tmp_path: Path
) -> None:
    stage_zip(db, root, tmp_path, small_entries())
    broken = FailingFiles("write_block", OSError(errno.EIO, "I/O error"), nth=1)

    assert (
        held_run(db, root, tmp_path, None, ledger=ledger_on(db, tmp_path, Disk()), files=broken)
        == "failed"
    )

    assert unpack_rows(db) == []


def test_a_cancelled_unpack_leaves_no_reservation_of_either_kind(
    db: OwnedTestDatabase, root: Path, tmp_path: Path
) -> None:
    staged = stage_zip(db, root, tmp_path, small_entries())
    tokens = CancelTokens()

    held = []

    def at_first_member(worker: object) -> None:
        held.extend(r["purpose"] for r in unpack_rows(db))
        cancel(
            Library(db, staged["owner_id"]),
            staged["item_uuid"],
            now=NOW,
            tokens=tokens,
            uploads_root=root,
        )

    assert (
        held_run(
            db,
            root,
            tmp_path,
            at_first_member,
            ledger=ledger_on(db, tmp_path, Disk()),
            tokens=tokens,
        )
        == "cancelled"
    )

    assert held == ["import_unpack", "upload_expand"]
    assert unpack_rows(db) == []


def test_a_dead_boots_unpack_reservations_are_released_at_the_next_start(
    db: OwnedTestDatabase, root: Path, tmp_path: Path
) -> None:
    staged = stage_zip(db, root, tmp_path, small_entries())
    seen = {}

    def at_first_member(worker: object) -> None:
        # What a server that dies here leaves: both rows leased by its boot.
        seen["held"] = unpack_rows(db)
        ledger_on(db, tmp_path, Disk(), boot_id="boot-next").reconcile()
        seen["after"] = unpack_rows(db)

    held_run(db, root, tmp_path, at_first_member, ledger=ledger_on(db, tmp_path, Disk()))

    assert [(r["purpose"], r["lease_boot_id"]) for r in seen["held"]] == [
        ("import_unpack", BOOT),
        ("upload_expand", BOOT),
    ]
    assert seen["after"] == []
    assert item_row(db, staged)["state"] == "expanded"
