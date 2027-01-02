"""An archive-wide structural or quota failure marks the parent failed and
removes unpublished derived data; stream counters fail on CRC/corruption;
transport error, invalid audio, invalid archive, quota, probe-timeout and disk
failures are kept separate; ENOSPC is handled at every write. Any failure after
the manifest exists fails the parent, deletes the children rows and every
staged child file, and carries no path or member name in its message."""

import errno
import stat
import zipfile
from collections.abc import Sequence
from pathlib import Path
from typing import IO, Unpack

import pytest

from app.services.storage_ledger import StorageLedger
from app.services.upload_zip import ArchiveLimits
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_worker_fixtures import sql
from tests.sqlite_helpers import sqlite_error
from tests.upload_commit_fixtures import make_ledger
from tests.upload_validation_fixtures import item_row, source_rows
from tests.upload_zip_fixtures import (
    Entry,
    FailingFiles,
    ReserveArgs,
    children_of,
    corrupt_local_name,
    corrupt_member_data,
    files_under,
    make_expander,
    stage_zip,
    tiny_limits,
    zip_worker,
)

ONE, TWO = "one-secret.flac", "two-secret.flac"
DATA = bytes(range(60))


@pytest.fixture
def root(uploads_root: Path) -> Path:
    return uploads_root


def two(extra: Sequence[Entry] = ()) -> list[Entry]:
    return [Entry(ONE, DATA), Entry(TWO, DATA[::-1]), *extra]


def expect_failed(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, staged: dict, code: str, retryable: bool
) -> None:
    row = item_row(db, staged)
    assert (row["state"], row["error_code"], row["error_retryable"]) == (
        "failed",
        code,
        int(retryable),
    )
    assert row["skipped_members"] is None and row["lease_boot_id"] is None
    assert children_of(db, staged) == []
    assert sql(db, "SELECT * FROM storage_reservations WHERE purpose = 'upload_expand'") == []
    msg = row["error_message"] or ""
    assert "/" not in msg and str(tmp_path) not in msg and "secret" not in msg
    sources = source_rows(db, staged)
    if retryable:
        assert files_under(root) == {staged["source"]}
        assert row["source_path"] == str(staged["source"])
        assert [r["purpose"] for r in sources] == ["upload_source"]
    else:
        assert files_under(root) == set()
        assert row["source_path"] is None and sources == []


def run(
    db: OwnedTestDatabase,
    root: Path,
    tmp_path: Path,
    staged_entries: list[Entry] | None = None,
    *,
    limits: ArchiveLimits | None = None,
    ledger: StorageLedger | None = None,
    files: FailingFiles | None = None,
    staged: dict | None = None,
) -> dict:
    staged = staged or stage_zip(db, root, tmp_path, staged_entries)
    expander = make_expander(db, root, tmp_path, archive_limits=limits, ledger=ledger, files=files)
    zip_worker(db, root, tmp_path, expander=expander).process_one()
    return staged


@pytest.mark.parametrize(
    "entries,code",
    [
        ([Entry("../" + ONE, DATA)], "upload_archive_unsafe_path"),
        ([Entry(ONE, DATA), Entry("in-secret.zip", b"x")], "upload_archive_nested"),
        (
            [Entry(ONE, DATA, external_attr=(stat.S_IFLNK | 0o777) << 16)],
            "upload_archive_unsafe_member",
        ),
        ([Entry(ONE, DATA, flag_bits=1)], "upload_archive_encrypted"),
        ([Entry(ONE, DATA), Entry(ONE.upper(), DATA)], "upload_archive_duplicate_names"),
        ([Entry(f"{i}-secret.flac", DATA) for i in range(9)], "upload_archive_too_many_members"),
    ],
    ids=["traversal", "nested", "symlink", "encrypted", "duplicate", "too-many-entries"],
)
def test_inspection_rejections_end_to_end(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, entries: list[Entry], code: str
) -> None:
    staged = run(db, root, tmp_path, entries)
    expect_failed(db, root, tmp_path, staged, code, False)


def test_crc_failure_on_second_member(db: OwnedTestDatabase, root: Path, tmp_path: Path) -> None:
    staged = stage_zip(db, root, tmp_path, two())
    corrupt_member_data(staged["source"], TWO)
    run(db, root, tmp_path, staged=staged)
    expect_failed(db, root, tmp_path, staged, "upload_archive_corrupt", False)


def test_bad_zip_file_on_open_of_second_member(
    db: OwnedTestDatabase, root: Path, tmp_path: Path
) -> None:
    staged = stage_zip(db, root, tmp_path, two())
    corrupt_local_name(staged["source"], TWO)
    with pytest.raises(zipfile.BadZipFile), zipfile.ZipFile(staged["source"]) as zf:
        zf.open(TWO)
    run(db, root, tmp_path, staged=staged)
    expect_failed(db, root, tmp_path, staged, "upload_archive_corrupt", False)


def test_insufficient_free_space(db: OwnedTestDatabase, root: Path, tmp_path: Path) -> None:
    staged = run(db, root, tmp_path, two(), ledger=make_ledger(db, tmp_path, free=10))
    expect_failed(db, root, tmp_path, staged, "insufficient_storage", True)


def test_storage_limit(db: OwnedTestDatabase, root: Path, tmp_path: Path) -> None:
    from app.core.storage_limit import StorageLimitKind

    staged = stage_zip(db, root, tmp_path, two())
    assert staged["source"].is_file()
    db.set_storage_limit(StorageLimitKind.BYTES, 100, owner_id=db.owner_id)
    run(db, root, tmp_path, staged=staged)
    expect_failed(db, root, tmp_path, staged, "storage_limit_exceeded", False)


@pytest.mark.parametrize(
    "op,exc,code",
    [
        ("write_block", OSError(errno.ENOSPC, "No space"), "insufficient_storage"),
        ("write_block", OSError(errno.EDQUOT, "Quota"), "insufficient_storage"),
        ("rename", OSError(errno.EIO, "io"), "upload_write_failed"),
        ("write_block", RuntimeError("boom"), "upload_validation_failed"),
    ],
    ids=["enospc", "edquot", "eio-rename", "runtime"],
)
def test_write_failures(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, op: str, exc: BaseException, code: str
) -> None:
    staged = run(db, root, tmp_path, two(), files=FailingFiles(op, exc))
    expect_failed(db, root, tmp_path, staged, code, True)


def _two_archives(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, second: list[Entry]
) -> tuple[dict, dict, list[dict], set[Path]]:
    batch = "c3000000-0000-4000-8000-000000000001"
    first = stage_zip(
        db,
        root,
        tmp_path,
        [Entry(f"a{i}-secret.flac", bytes([i]) * 100) for i in range(3)],
        batch_uuid=batch,
    )
    second_item = stage_zip(db, root, tmp_path, second, batch_uuid=batch)
    worker = zip_worker(
        db, root, tmp_path, expander=make_expander(db, root, tmp_path, archive_limits=tiny_limits())
    )
    assert worker.process_one() == "expanded"
    kids = children_of(db, first)
    files = files_under(root)
    worker.process_one()
    return first, second_item, kids, files


@pytest.mark.parametrize(
    "second,code",
    [
        (
            [Entry(f"b{i}-secret.flac", bytes([9 - i]) * 100) for i in range(9)],
            "upload_archive_too_many_members",
        ),
        ([Entry("../b0-secret.flac", b"x" * 100)], "upload_archive_unsafe_path"),
    ],
    ids=["too-many-entries", "unsafe-path"],
)
def test_second_archive_fails_first_untouched(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, second: list[Entry], code: str
) -> None:
    first, second_item, kids, files_before = _two_archives(db, root, tmp_path, second)
    row = item_row(db, second_item)
    assert (row["state"], row["error_code"], row["error_retryable"]) == ("failed", code, 0)
    assert children_of(db, second_item) == [] and row["source_path"] is None
    assert children_of(db, first) == kids
    assert item_row(db, first)["state"] == "expanded"
    assert files_under(root) == files_before - {second_item["source"]}
    assert "/" not in row["error_message"] and "secret" not in row["error_message"]
    assert sql(db, "SELECT * FROM storage_reservations WHERE purpose = 'upload_expand'") == []


@pytest.mark.parametrize("outcome", ["stale", "raises"])
def test_a_flip_that_does_not_land_leaves_no_staged_child_file(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, outcome: str
) -> None:
    """The children's files are only trusted while their rows say so: if the
    publishing transaction does not commit (guard lost, or the database
    fails), the staged files are removed before the step ends."""
    staged = stage_zip(db, root, tmp_path, two())

    def flip(**kw: object) -> bool:
        if outcome == "raises":
            raise RuntimeError("database is locked")
        return False

    monkeypatch.setattr(db, "finish_upload_expansion", flip)
    run(db, root, tmp_path, staged=staged)
    assert files_under(root) == {staged["source"]}
    assert sql(db, "SELECT * FROM storage_reservations WHERE purpose = 'upload_expand'") == []


def test_a_passing_read_error_while_inspecting_keeps_the_upload_for_a_retry(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """An I/O error while reading the archive's directory is not a
    refusal of the archive: the item fails retryable and keeps its staged copy."""
    staged = stage_zip(db, root, tmp_path, two())
    real = zipfile._EndRecData
    failed = []

    def fails_once(fp: IO[bytes]) -> object:
        if not failed:
            failed.append(True)
            raise OSError(errno.EIO, "io")
        return real(fp)

    monkeypatch.setattr(zipfile, "_EndRecData", fails_once)
    run(db, root, tmp_path, staged=staged)

    assert failed
    expect_failed(db, root, tmp_path, staged, "upload_validation_failed", True)


def test_a_drive_that_drops_out_while_a_zip_is_opened_keeps_the_upload(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    staged = stage_zip(db, root, tmp_path, two())

    def stale(fp: IO[bytes]) -> object:
        raise OSError(errno.ESTALE, "Stale file handle")

    monkeypatch.setattr(zipfile, "_EndRecData", stale)
    run(db, root, tmp_path, staged=staged)

    expect_failed(db, root, tmp_path, staged, "upload_validation_failed", True)


def test_a_release_that_fails_still_releases_the_other_and_keeps_the_failure(
    db: OwnedTestDatabase, root: Path, tmp_path: Path
) -> None:
    """A busy database on the first release must not skip the second one or
    replace the ZIP's own content failure."""

    from tests.upload_zip_fixtures import LedgerSpy

    class BusyFirstRelease(LedgerSpy):
        def __init__(self, ledger: StorageLedger) -> None:
            super().__init__(ledger)
            self.released: list[int] = []
            self.made: list[int] = []

        def reserve(self, **kw: Unpack[ReserveArgs]) -> int:
            made = super().reserve(**kw)
            self.made.append(made)
            return made

        def release(self, reservation_id: int) -> bool:
            self.released.append(reservation_id)
            if len(self.released) == 1:
                raise sqlite_error("database is locked")
            return self._ledger.release(reservation_id)

    staged = stage_zip(db, root, tmp_path, two())
    corrupt_member_data(staged["source"], TWO)
    ledger = BusyFirstRelease(make_ledger(db, tmp_path))
    run(db, root, tmp_path, staged=staged, ledger=ledger)

    assert len(ledger.made) == 2
    assert ledger.released == ledger.made
    row = item_row(db, staged)
    assert (row["state"], row["error_code"]) == ("failed", "upload_archive_corrupt")
    assert sql(db, "SELECT * FROM storage_reservations WHERE purpose = 'import_unpack'") == []
