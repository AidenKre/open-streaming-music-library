"""No staged file is ever orphaned. After every
scenario each file under the uploads root is the recorded source_path of some
row, or does not exist."""

import errno
import time
from collections.abc import Callable
from pathlib import Path
from types import ModuleType
from typing import NoReturn

import pytest

from app.library import Library
from app.services import upload_validation
from app.services.upload_janitor import UploadJanitor
from app.services.upload_receipt import ReceiptFiles
from app.services.upload_validation import UploadValidationWorker, reconcile_upload_validation
from app.services.upload_zip import ArchiveLimits, reconcile_expanded_archives
from app.services.uploads import cancel
from app.services.uploads import retry as retry_item
from tests.conftest import ConfigureApp
from tests.crash import Crash
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_worker_fixtures import sql
from tests.upload_validation_fixtures import item_row, source_rows
from tests.upload_zip_fixtures import (
    BOOT2,
    CallbackFiles,
    Entry,
    FailingFiles,
    HookFiles,
    children_of,
    files_under,
    make_expander,
    make_ledger,
    many_entries,
    many_worker,
    stage_zip,
    tiny_limits,
    unrecorded_files,
    wrap,
    zip_worker,
)
from tests.upload_zip_fixtures import (
    stop_at as stop_call,
)

NOW = 1_700_000_000
DATA = [bytes([i + 1]) * (40 + i) for i in range(3)]


@pytest.fixture
def root(uploads_root: Path) -> Path:
    return uploads_root


@pytest.fixture
def staged(db: OwnedTestDatabase, root: Path, tmp_path: Path) -> dict:
    return stage_zip(db, root, tmp_path, [Entry(f"m{i}.flac", d) for i, d in enumerate(DATA)])


def lib(db: OwnedTestDatabase, staged: dict) -> Library:
    return Library(db, staged["owner_id"])


def first_worker(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, files: CallbackFiles | HookFiles
) -> UploadValidationWorker:
    return zip_worker(db, root, tmp_path, expander=make_expander(db, root, tmp_path, files=files))


def boot2(
    db: OwnedTestDatabase,
    root: Path,
    tmp_path: Path,
    *,
    free: int = 10**12,
    limits: ArchiveLimits | None = None,
    files: ReceiptFiles | None = None,
) -> UploadValidationWorker:
    expander = make_expander(
        db,
        root,
        tmp_path,
        ledger=make_ledger(db, tmp_path, free=free, boot_id=BOOT2),
        boot_id=BOOT2,
        archive_limits=limits,
        files=files,
    )
    return zip_worker(db, root, tmp_path, expander=expander, boot_id=BOOT2)


def stop_at(db: OwnedTestDatabase, root: Path, tmp_path: Path, nth: int) -> None:
    seam = CallbackFiles(nth=nth)
    worker = first_worker(db, root, tmp_path, seam)
    seam.callback = worker.request_stop
    assert worker.process_one() == "interrupted"


def by_name(db: OwnedTestDatabase, staged: dict) -> dict[str, dict]:
    return {c["member_order_key"]: c for c in children_of(db, staged)}


def cancel_child(db: OwnedTestDatabase, staged: dict, uid: str, root: Path) -> None:
    cancel(lib(db, staged), uid, now=NOW, uploads_root=root)


# ── a child cancelled while the parent is expanding ────────────────────


def test_f1a_child_cancelled_during_expansion(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, staged: dict
) -> None:
    def hook() -> None:
        third = by_name(db, staged)["m2.flac"]["item_uuid"]
        cancel_child(db, staged, third, root)

    seam = CallbackFiles(nth=2, callback=hook)
    assert first_worker(db, root, tmp_path, seam).process_one() == "expanded"
    assert by_name(db, staged)["m2.flac"]["state"] == "cancelled"
    assert unrecorded_files(db, root) == set()


def test_f1b_child_cancelled_between_a_stop_and_the_restart(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, staged: dict
) -> None:
    stop_at(db, root, tmp_path, 2)
    kids = by_name(db, staged)
    cancel_child(db, staged, kids["m0.flac"]["item_uuid"], root)
    assert boot2(db, root, tmp_path).process_one() == "expanded"
    assert by_name(db, staged)["m0.flac"]["state"] == "cancelled"
    assert unrecorded_files(db, root) == set()


# ── a re-run that fails before staging ─────────────────────────────────


def test_f2a_storage_refusal_after_a_stop_leaves_nothing_staged(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, staged: dict
) -> None:
    stop_at(db, root, tmp_path, 3)
    boot2(db, root, tmp_path, free=10).process_one()
    row = item_row(db, staged)
    assert (row["state"], row["error_code"], row["error_retryable"]) == (
        "failed",
        "insufficient_storage",
        1,
    )
    assert children_of(db, staged) == []
    assert unrecorded_files(db, root) == set()
    assert files_under(root) == {staged["source"]}


def test_f2b_inspection_failure_after_a_stop_leaves_nothing(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, staged: dict
) -> None:
    stop_at(db, root, tmp_path, 3)
    boot2(db, root, tmp_path, limits=tiny_limits(max_archive_entries=1)).process_one()
    row = item_row(db, staged)
    assert (row["state"], row["error_code"]) == ("failed", "upload_archive_too_many_members")
    assert children_of(db, staged) == []
    assert files_under(root) == set()


def test_f2c_a_failure_while_stopping_is_an_interruption(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, staged: dict
) -> None:
    holder = {}

    def hook(member: int, first: bool) -> None:
        if member == 2 and first:
            holder["worker"].request_stop()
            raise OSError(errno.ENOSPC, "No space")

    holder["worker"] = first_worker(db, root, tmp_path, HookFiles(write_hook=hook))
    assert holder["worker"].process_one() == "interrupted"
    row = item_row(db, staged)
    assert (row["state"], row["error_code"]) == ("validating", None)
    assert len(children_of(db, staged)) == 3
    assert boot2(db, root, tmp_path).process_one() == "expanded"
    assert unrecorded_files(db, root) == set()


# ── archive not removed after the flip ─────────────────────────────────


def _expanded_with_stuck_archive(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, staged: dict
) -> None:
    def refuse(path: Path) -> None:
        if Path(path) == staged["source"]:
            raise PermissionError(errno.EACCES, "denied")

    assert (
        first_worker(db, root, tmp_path, HookFiles(remove_hook=refuse)).process_one() == "expanded"
    )
    row = item_row(db, staged)
    assert row["state"] == "expanded" and row["source_path"] == str(staged["source"])


def _archive_released(db: OwnedTestDatabase, root: Path, staged: dict) -> None:
    row = item_row(db, staged)
    assert row["state"] == "expanded" and row["source_path"] is None
    assert not staged["source"].exists()
    assert source_rows(db, staged) == []


def test_f3a_cancel_removes_a_stuck_archive(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, staged: dict
) -> None:
    _expanded_with_stuck_archive(db, root, tmp_path, staged)
    cancel(lib(db, staged), staged["item_uuid"], now=NOW, uploads_root=root)
    _archive_released(db, root, staged)


def test_f3b_startup_cleanup_removes_a_stuck_archive(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, staged: dict
) -> None:
    _expanded_with_stuck_archive(db, root, tmp_path, staged)
    reconcile_expanded_archives(db, root)
    _archive_released(db, root, staged)
    reconcile_expanded_archives(db, root)
    _archive_released(db, root, staged)


def _stuck_archive_stays_recorded_and_counted(db: OwnedTestDatabase, staged: dict) -> None:
    row = item_row(db, staged)
    assert row["state"] == "expanded" and row["source_path"] == str(staged["source"])
    assert staged["source"].exists()
    assert [r["purpose"] for r in source_rows(db, staged)] == ["upload_source"]


def test_f3c_an_archive_that_cannot_be_removed_after_the_flip_keeps_its_path_and_quota_row(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, staged: dict
) -> None:
    """The expansion's own release: while the archive is still on disk, the
    parent keeps its recorded path and its quota row."""
    _expanded_with_stuck_archive(db, root, tmp_path, staged)
    _stuck_archive_stays_recorded_and_counted(db, staged)


def test_f3d_startup_cleanup_keeps_an_archive_it_cannot_remove_recorded_and_counted(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, staged: dict, monkeypatch: pytest.MonkeyPatch
) -> None:
    _expanded_with_stuck_archive(db, root, tmp_path, staged)
    real = ReceiptFiles.remove

    def refuse(self: ReceiptFiles, path: Path) -> None:
        if Path(path) == staged["source"]:
            raise PermissionError(errno.EACCES, "denied")
        return real(self, path)

    monkeypatch.setattr(ReceiptFiles, "remove", refuse)
    assert reconcile_expanded_archives(db, root) == 0
    _stuck_archive_stays_recorded_and_counted(db, staged)

    monkeypatch.setattr(ReceiptFiles, "remove", real)
    assert reconcile_expanded_archives(db, root) == 1
    _archive_released(db, root, staged)


def test_f3e_startup_cleanup_never_removes_an_archive_recorded_outside_the_owners_stage(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, staged: dict
) -> None:
    _expanded_with_stuck_archive(db, root, tmp_path, staged)
    foreign = tmp_path / "elsewhere.zip"
    foreign.write_bytes(b"not ours")
    sql(
        db,
        "UPDATE upload_items SET source_path = ? WHERE item_uuid = ?",
        (str(foreign), staged["item_uuid"]),
    )

    assert reconcile_expanded_archives(db, root) == 0

    assert foreign.read_bytes() == b"not ours"
    assert item_row(db, staged)["source_path"] == str(foreign)
    assert [r["purpose"] for r in source_rows(db, staged)] == ["upload_source"]


# ── crash between a cancel's transaction and its file removal ──────────


def test_f4_startup_cleanup_removes_files_of_cancelled_children(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, staged: dict
) -> None:
    assert zip_worker(db, root, tmp_path).process_one() == "expanded"
    kids = by_name(db, staged)
    folders = {n: Path(c["source_path"]).parent for n, c in kids.items()}
    for name, state in (("m0.flac", "cancelled"), ("m1.flac", "cancelled")):
        sql(
            db,
            "UPDATE upload_items SET state = ?, source_path = NULL WHERE item_uuid = ?",
            (state, kids[name]["item_uuid"]),
        )
        sql(
            db, "DELETE FROM storage_reservations WHERE subject_ref = ?", (kids[name]["item_uuid"],)
        )
    (folders["m1.flac"] / "source.part").write_bytes(b"part")
    assert len(unrecorded_files(db, root)) == 3
    keep = Path(kids["m2.flac"]["source_path"])

    reconcile_expanded_archives(db, root)
    assert files_under(root) == {keep}
    assert unrecorded_files(db, root) == set()
    reconcile_expanded_archives(db, root)
    assert files_under(root) == {keep} and keep.read_bytes() == DATA[2]


# ── cancelling the child being written ──────────────────────────────────────


@pytest.mark.parametrize("n", [1, 2])
def test_r1_cancelling_the_child_being_written_does_not_fail_the_archive(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, staged: dict, n: int
) -> None:
    seam = CallbackFiles(nth=n)
    seam.callback = lambda: cancel_child(
        db, staged, by_name(db, staged)[f"m{n - 1}.flac"]["item_uuid"], root
    )
    assert first_worker(db, root, tmp_path, seam).process_one() == "expanded"
    kids = by_name(db, staged)
    assert len(kids) == 3
    for name, kid in kids.items():
        if name == f"m{n - 1}.flac":
            assert kid["state"] == "cancelled"
        else:
            assert kid["state"] == "validating" and kid["source_path"] is not None
    assert unrecorded_files(db, root) == set()


def test_r2_lost_archive_after_a_stop_leaves_no_staged_files(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, staged: dict
) -> None:
    stop_at(db, root, tmp_path, 2)
    assert files_under(root) - {staged["source"]}  # member 1 is staged
    staged["source"].unlink()
    boot2(db, root, tmp_path).process_one()
    row = item_row(db, staged)
    assert (row["state"], row["error_code"]) == ("failed", "upload_source_missing")
    assert children_of(db, staged) == []
    assert unrecorded_files(db, root) == set()


def _app_with_spy(
    configure_app: ConfigureApp,
    monkeypatch: pytest.MonkeyPatch,
    calls: list[tuple[tuple[object, ...], dict[str, object]]],
) -> ModuleType:
    from app.services import upload_zip

    monkeypatch.setattr(
        upload_zip, "reconcile_expanded_archives", lambda *a, **k: calls.append((a, k))
    )
    return configure_app()


def test_r4_startup_runs_the_zip_cleanup_once(
    configure_app: ConfigureApp, monkeypatch: pytest.MonkeyPatch
) -> None:
    from fastapi.testclient import TestClient

    calls = []
    with TestClient(_app_with_spy(configure_app, monkeypatch, calls).app) as c:
        database = c.app.state.database
        expected = Path(c.app.state.settings.music_library_dir).resolve() / ".uploads"
    [(args, kwargs)] = calls
    values = list(args) + list(kwargs.values())
    assert values[0] is database and Path(values[1]) == expected


def test_r4_the_zip_cleanup_runs_even_if_the_validation_reclaim_raises(
    configure_app: ConfigureApp, monkeypatch: pytest.MonkeyPatch
) -> None:
    from fastapi.testclient import TestClient

    from app.services import upload_validation

    def boom(*a: object, **k: object) -> NoReturn:
        raise RuntimeError("reclaim failed")

    monkeypatch.setattr(upload_validation, "reconcile_upload_validation", boom)
    calls = []
    with TestClient(_app_with_spy(configure_app, monkeypatch, calls).app):
        pass
    assert len(calls) == 1


# ── A ZIP whose check fails after some of its children were published ──────


def archive_size(rows: int) -> int:
    """Two full chunks and a tail of two entries."""
    return 2 * rows + 2


def cut_then_failed(
    db: OwnedTestDatabase,
    root: Path,
    tmp_path: Path,
    rows: int,
    *,
    crash_after_fail: bool = False,
    before_failure: Callable[[dict[str, Path]], object] | None = None,
) -> tuple[dict, dict[str, Path]]:
    """A ZIP of two chunks and a two-entry tail whose publication was cut after its
    first chunk, then a second run whose staging fails: ``rows`` children were
    published before the failure. ``before_failure(published)`` runs between the
    two runs."""
    many = archive_size(rows)
    staged = stage_zip(db, root, tmp_path, many_entries(many))
    worker = many_worker(db, root, tmp_path, many)
    with wrap(db, "finish_upload_expansion", before=stop_call(worker, 1)):
        assert worker.process_one() == "interrupted"
    published = {
        c["item_uuid"]: Path(c["source_path"]) for c in children_of(db, staged) if c["source_path"]
    }
    assert len(published) == rows
    if before_failure is not None:
        before_failure(published)
    broken = FailingFiles("write_block", OSError(errno.EIO, "I/O error"), nth=1)
    failing = many_worker(db, root, tmp_path, many, boot_id=BOOT2, files=broken)
    if crash_after_fail:
        real: Callable[..., list[dict] | None] = db.fail_upload_validation

        def crash(**kwargs: object) -> NoReturn:
            real(**kwargs)
            raise Crash()

        db.fail_upload_validation = crash
        try:
            with pytest.raises(Crash):
                failing.process_one()
        finally:
            del db.fail_upload_validation
    else:
        assert failing.process_one() == "failed"
    return staged, published


def refuse_once(monkeypatch: pytest.MonkeyPatch, target: object) -> list[Path]:
    real, refused = upload_validation.remove_verified, []

    def remove(files: ReceiptFiles, path: Path) -> bool:
        if Path(path) == target and not refused:
            refused.append(path)
            return False  # the file is still there
        return real(files, path)

    monkeypatch.setattr(upload_validation, "remove_verified", remove)
    return refused


def janitor(db: OwnedTestDatabase, root: Path, tmp_path: Path, *, later: int = 0) -> UploadJanitor:
    return UploadJanitor(
        db,
        uploads_root=root,
        music_library_dir=tmp_path / "music",
        cover_art=None,
        clock=lambda: time.time() + later,
    )


WEEK_AND_A_DAY = 8 * 86_400


def child_quota(db: OwnedTestDatabase, staged: dict) -> list[str]:
    kids = {c["item_uuid"] for c in children_of(db, staged)}
    rows = sql(db, "SELECT subject_ref FROM storage_reservations WHERE purpose = 'upload_source'")
    return sorted(r["subject_ref"] for r in rows if r["subject_ref"] in kids)


def test_a_child_whose_removal_fails_after_the_archive_failed_stays_recorded_until_the_janitor(
    db: OwnedTestDatabase,
    root: Path,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    small_chunks: int,
) -> None:
    rows = small_chunks
    target = {}

    def refuse_the_first(published: dict[str, Path]) -> None:
        target["uid"], target["path"] = next(iter(published.items()))
        target["refused"] = refuse_once(monkeypatch, target["path"])

    staged, published = cut_then_failed(db, root, tmp_path, rows, before_failure=refuse_the_first)

    assert [Path(p) for p in target["refused"]] == [target["path"]]
    left = {c["item_uuid"]: c for c in children_of(db, staged)}
    assert len(left) == rows and all(c["state"] == "failed" for c in left.values())
    assert left[target["uid"]]["source_path"] == str(target["path"]) and target["path"].exists()
    assert child_quota(db, staged) == [target["uid"]]  # still counted for the owner
    assert all(not p.exists() for uid, p in published.items() if uid != target["uid"])
    assert unrecorded_files(db, root) == set()

    janitor(db, root, tmp_path).run_once()  # nothing has expired yet
    assert target["path"].exists() and child_quota(db, staged) == [target["uid"]]
    janitor(db, root, tmp_path, later=WEEK_AND_A_DAY).run_once()

    assert not target["path"].exists()
    assert child_quota(db, staged) == []
    assert all(c["source_path"] is None for c in children_of(db, staged))
    assert unrecorded_files(db, root) == set()


def test_a_crash_right_after_the_archive_failed_leaves_every_published_child_recorded(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, small_chunks: int
) -> None:
    staged, published = cut_then_failed(db, root, tmp_path, small_chunks, crash_after_fail=True)

    # The restart: the start-up steps, the janitor among them.
    reconcile_upload_validation(db, boot_id="boot-3")
    make_ledger(db, tmp_path, boot_id="boot-3").reconcile()
    reconcile_expanded_archives(db, root)
    janitor(db, root, tmp_path).run_once()

    kids = {c["item_uuid"]: c for c in children_of(db, staged)}
    assert set(kids) == set(published) and all(c["state"] == "failed" for c in kids.values())
    assert all(kids[uid]["source_path"] == str(p) and p.exists() for uid, p in published.items())
    assert child_quota(db, staged) == sorted(published)
    assert unrecorded_files(db, root) == set()

    janitor(db, root, tmp_path, later=WEEK_AND_A_DAY).run_once()

    assert all(not p.exists() for p in published.values())
    assert child_quota(db, staged) == []
    assert unrecorded_files(db, root) == set()


def test_a_retried_archive_never_forgets_a_child_that_still_holds_its_file(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, small_chunks: int
) -> None:
    many = archive_size(small_chunks)
    staged, published = cut_then_failed(db, root, tmp_path, small_chunks, crash_after_fail=True)
    held = next(iter(published.values()))

    def retry() -> None:
        row = item_row(db, staged)
        assert (
            retry_item(
                Library(db, staged["owner_id"]),
                staged["item_uuid"],
                row["review_version"],
                now=int(time.time()),
                uploads_root=root,
            ).state
            == "validating"
        )

    retry()

    # The Retry gave the children's files back first: only then are they forgotten.
    assert not held.exists() and child_quota(db, staged) == []
    assert unrecorded_files(db, root) == set()
    assert many_worker(db, root, tmp_path, many, boot_id="boot-3").process_one() == "expanded"
    after = children_of(db, staged)
    assert len(after) == many and all(c["source_path"] for c in after)
    assert files_under(root) == {Path(c["source_path"]) for c in after}


def refuse_staged_parts(monkeypatch: pytest.MonkeyPatch) -> list[Path]:
    """Every removal of a ``source.part`` that is still there fails, the file left."""
    from app.services import upload_receipt

    real, refused = upload_receipt.remove_verified, []

    def remove(files: ReceiptFiles, path: Path) -> bool:
        if Path(path).name == "source.part" and Path(path).exists():
            refused.append(Path(path))
            return False
        return real(files, path)

    monkeypatch.setattr(upload_receipt, "remove_verified", remove)
    return refused


def test_a_child_whose_two_removals_fail_goes_with_its_batch_folder(
    db: OwnedTestDatabase,
    root: Path,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    small_chunks: int,
) -> None:
    refused = []
    caplog.set_level("WARNING", logger="uvicorn.error")
    staged, _published = cut_then_failed(
        db,
        root,
        tmp_path,
        small_chunks,
        before_failure=lambda _: refused.extend([refuse_staged_parts(monkeypatch)]),
    )

    left = unrecorded_files(db, root)
    assert len(left) == 1 and next(iter(left)).name == "source.part"
    part = next(iter(left))
    assert refused[0] == [part, part]  # the step's failure handler, then the failed check
    assert part.parent.name not in {
        c["item_uuid"] for c in children_of(db, staged)
    }  # its row is gone
    assert [r.getMessage() for r in caplog.records if r.name == "uvicorn.error"] == [
        (
            "a failed archive's unpacked file could not be removed; it is removed when "
            "its upload is pruned"
        )
    ]
    assert child_quota(db, staged) == []  # on the disk, not counted for the owner

    batch = root / str(staged["owner_id"]) / staged["batch_uuid"]
    janitor(
        db, root, tmp_path, later=WEEK_AND_A_DAY
    ).run_once()  # the archive expires, its source goes
    assert part.exists()
    janitor(db, root, tmp_path, later=40 * 86_400).run_once()  # the batch is pruned

    assert not batch.exists()
    assert (
        sql(
            db,
            "SELECT batch_uuid FROM upload_batches WHERE batch_uuid = ?",
            (staged["batch_uuid"],),
        )
        == []
    )
    assert files_under(root) == set()


# ── start-up cleanup follows what is left, not the retained history ────────

import shutil  # noqa: E402
import sqlite3  # noqa: E402
from unittest.mock import patch  # noqa: E402

from tests.sqlite_helpers import trace_connections  # noqa: E402
from tests.upload_validation_fixtures import stage_item  # noqa: E402


def _cancelled_child_with_no_source(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, staged: dict
) -> Path:
    assert zip_worker(db, root, tmp_path).process_one() == "expanded"
    child = by_name(db, staged)["m0.flac"]
    folder = Path(child["source_path"]).parent
    sql(
        db,
        "UPDATE upload_items SET state = 'cancelled', source_path = NULL WHERE item_uuid = ?",
        (child["item_uuid"],),
    )
    sql(db, "DELETE FROM storage_reservations WHERE subject_ref = ?", (child["item_uuid"],))
    return folder


def _removals_in(folder: Path, monkeypatch: pytest.MonkeyPatch) -> list[str]:
    calls = []
    real = ReceiptFiles.remove

    def counting(self: ReceiptFiles, path: Path) -> None:
        if Path(path).parent == folder:
            calls.append(Path(path).name)
        return real(self, path)

    monkeypatch.setattr(ReceiptFiles, "remove", counting)
    return calls


def test_a_cancelled_child_whose_batch_folder_is_gone_costs_no_removal_at_start(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, staged: dict, monkeypatch: pytest.MonkeyPatch
) -> None:
    folder = _cancelled_child_with_no_source(db, root, tmp_path, staged)
    shutil.rmtree(folder.parent)
    calls = _removals_in(folder, monkeypatch)

    reconcile_expanded_archives(db, root)

    assert calls == []


def test_a_cancelled_child_whose_batch_folder_exists_is_still_cleaned_at_start(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, staged: dict, monkeypatch: pytest.MonkeyPatch
) -> None:
    folder = _cancelled_child_with_no_source(db, root, tmp_path, staged)
    (folder / "source.part").write_bytes(b"part")
    calls = _removals_in(folder, monkeypatch)

    reconcile_expanded_archives(db, root)

    assert sorted(calls) == ["source", "source.part"]
    assert not (folder / "source.part").exists()


def _receipt_reconcile_plan_and_rows(
    db: OwnedTestDatabase, boot: str
) -> tuple[list[str], list[dict]]:
    statements: list[str] = []
    real = sqlite3.connect
    with patch(
        "app.database.core.sqlite3.connect", side_effect=trace_connections(real, statements)
    ):
        rows = db.list_upload_receipts_to_reconcile(boot_id=boot)
    reads = [s for s in statements if "part_path IS NOT NULL" in s]
    assert len(reads) == 1, statements
    conn = real(db.context.database_path)
    try:
        plan = [row[3] for row in conn.execute("EXPLAIN QUERY PLAN " + reads[0])]
    finally:
        conn.close()
    return plan, rows


def test_the_start_up_read_of_receipts_to_reconcile_scans_no_table_and_answers_as_before(
    db: OwnedTestDatabase, root: Path
) -> None:
    receiving = stage_item(db, root, state="receiving", lease="old-boot")
    mine = stage_item(db, root, state="receiving", lease="this-boot")
    leftover = stage_item(db, root, state="cancelled", part_path="/p/source.part")
    stage_item(db, root, state="review_ready")
    stage_item(db, root, state="receiving", part_path="/p/other.part", lease="this-boot")

    plan, rows = _receipt_reconcile_plan_and_rows(db, "this-boot")

    wanted = sorted([receiving["item_uuid"], leftover["item_uuid"]])
    assert [r["item_uuid"] for r in rows] == wanted
    assert mine["item_uuid"] not in wanted
    # No walk of the whole table: the receiving arm seeks idx_upload_items_state, the other
    # arm reads only the rows the partial index holds (those naming a part file).
    assert any("SEARCH upload_items USING INDEX idx_upload_items_state" in step for step in plan), (
        plan
    )
    assert all(
        "USING INDEX idx_upload_items_part" in step
        for step in plan
        if step.startswith("SCAN upload_items")
    ), plan
    assert any(step.startswith("SCAN upload_items") for step in plan), plan
