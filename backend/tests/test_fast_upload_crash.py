"""Crash and restart for a file of an Import without review upload: a crash
after the skip at the check, after the decision to import, after the skip at
import before its clean-up (before and after the move), and after the placed
file's removal before the staged source is given back. Each is followed by the
start-up recovery and the janitor, run twice: the first converges, the second
finds nothing left to do and changes nothing."""

import itertools
import logging
from collections.abc import Callable
from pathlib import Path
from typing import NoReturn

import pytest

from app.services import upload_publish, upload_validation
from app.services.upload_janitor import UploadJanitor
from app.services.upload_publish import SimulatedCrash
from app.services.upload_receipt import ReceiptFiles
from app.services.upload_receipt import remove_verified as upload_receipt_remove
from app.services.upload_recovery import reconcile_upload_commits
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_worker_fixtures import add_track, sql
from tests.rows import must
from tests.upload_commit_fixtures import (
    FakeArt,
    FakeCoverArt,
    FakeExact,
    import_without_review,
    make_commit_worker,
    make_ledger,
)
from tests.upload_publish_fixtures import make_publisher
from tests.upload_validation_fixtures import exact_for, item_row, make_worker, new_uuid, stage_item

_boots = itertools.count(1)
FAR = 10**10  # the janitor's expiry and retention: nothing here ages out


def _fast_item(db: OwnedTestDatabase, music: Path, content: bytes = b"fast") -> dict:
    """A staged item of an Import without review upload."""
    staged = stage_item(db, music / ".uploads", content=content)
    sql(
        db,
        "UPDATE upload_batches SET auto_import = 1 WHERE owner_id = ? AND batch_uuid = ?",
        (staged["owner_id"], staged["batch_uuid"]),
    )
    sql(
        db,
        "UPDATE upload_items SET auto_import = 1 WHERE owner_id = ? AND item_uuid = ?",
        (staged["owner_id"], staged["item_uuid"]),
    )
    return staged


def _library_copy(db: OwnedTestDatabase, content: bytes = b"fast") -> str:
    """A live library track with the same audio as ``content`` and the same tags."""
    track = add_track(
        db,
        f"/m/{new_uuid()}.flac",
        identity={
            "exact_state": "current",
            "exact_kind": "pcm_sha256",
            "exact_digest": exact_for(content).digest,
            "sample_rate_hz": 44100,
            "channels": 2,
            "bits_per_sample": 16,
            "fp_state": "unavailable",
            "match_state": "current",
        },
    )
    sql(
        db,
        "UPDATE trackmetadata SET title = 'Airbag', artist = 'Radiohead', album = 'OK Computer'"
        " WHERE uuid_id = ?",
        (track,),
    )
    return track


class _Seam:
    """The publisher's seam: runs ``effect`` once at one point, crashes at another."""

    def __init__(
        self,
        crash_at: str | None,
        *,
        effect_at: str | None = None,
        effect: Callable[[], object] | None = None,
    ) -> None:
        self.crash_at, self.effect_at, self.effect = crash_at, effect_at, effect
        self.points, self.seen = [], {}

    def __call__(self, name: str) -> None:
        self.points.append(name)
        if name == self.effect_at and "effect" not in self.seen:
            self.seen["effect"] = must(self.effect)()
        if name == self.crash_at:
            raise SimulatedCrash(name)


class _Source:
    """A work source whose ``refresh`` may stop the server dead."""

    def __init__(self, crash: bool = False) -> None:
        self.crash = crash

    def refresh(self) -> None:
        if self.crash:
            raise SimulatedCrash("after the decision's transaction")


def _restart(db: OwnedTestDatabase, music: Path) -> None:
    """One start: the upload commit journal step, the check queue's step, the
    storage reservations and the janitor's start-up pass (no grace), then the
    checker and the importer drain their queues under the new boot."""
    boot = f"boot-restart-{next(_boots)}"
    uploads = music / ".uploads"
    reconcile_upload_commits(
        db,
        publisher=make_publisher(db, music),
        uploads_root=uploads,
        music_library_dir=music,
        cover_art=FakeCoverArt(),
        compute_exact=FakeExact(),
        extract_art=FakeArt(None),
    )
    upload_validation.reconcile_upload_validation(db, boot_id=boot)
    make_ledger(db, music, boot_id=boot).reconcile()
    UploadJanitor(
        db,
        uploads_root=uploads,
        music_library_dir=music,
        cover_art=FakeCoverArt(),
        clock=lambda: 4_000_000_000,
        expiry_s=FAR,
        retention_s=FAR,
        journal_grace_s=0,
        expire=False,
    ).run_once()
    for worker in (
        make_worker(db, uploads, boot_id=boot),
        make_commit_worker(db, music, boot_id=boot, after_prepared=make_publisher(db, music)),
    ):
        for _ in range(10):
            if worker.process_one() == "idle":
                break
        else:
            raise AssertionError("a worker never went idle")


def _files(music: Path) -> set[Path]:
    return {p for p in music.rglob("*") if p.is_file() or p.is_symlink()}


def _snapshot(db: OwnedTestDatabase, music: Path) -> tuple[dict[str, list[dict]], set[Path]]:
    tables = (
        "upload_batches",
        "upload_items",
        "upload_commit_journal",
        "storage_reservations",
        "operation_receipts",
        "tracks",
        "trackmetadata",
    )
    return {t: sql(db, f"SELECT * FROM {t}") for t in tables}, _files(music)


def _restart_twice(db: OwnedTestDatabase, music: Path, settled: Callable[[], None]) -> None:
    """The first restart converges to ``settled``; the second changes nothing."""
    _restart(db, music)
    settled()
    before = _snapshot(db, music)
    _restart(db, music)
    settled()
    assert _snapshot(db, music) == before


def _reservations(db: OwnedTestDatabase, staged: dict, purpose: str) -> list[dict]:
    return sql(
        db,
        "SELECT * FROM storage_reservations WHERE owner_id = ? AND subject_ref = ? AND purpose = ?",
        (staged["owner_id"], staged["item_uuid"], purpose),
    )


def _journals(db: OwnedTestDatabase, staged: dict) -> list[dict]:
    return sql(
        db,
        "SELECT * FROM upload_commit_journal WHERE owner_id = ? AND item_uuid = ?",
        (staged["owner_id"], staged["item_uuid"]),
    )


def _skipped_and_released(db: OwnedTestDatabase, music: Path, staged: dict, track: str) -> None:
    row = item_row(db, staged)
    assert (row["state"], row["duplicate_kind"], row["result_track_uuid"]) == (
        "duplicate",
        "exact",
        track,
    )
    assert (row["source_path"], row["hold_reason"], row["conflict_track_uuids"]) == (
        None,
        None,
        None,
    )
    assert not staged["source"].exists()
    assert _reservations(db, staged, "upload_source") == []
    assert sql(db, "SELECT purpose FROM storage_reservations") == []
    assert _journals(db, staged) == []
    assert [t["uuid_id"] for t in sql(db, "SELECT uuid_id FROM tracks")] == [track]
    assert _files(music) == set()


# ── the skip at the check ──────────────────────────────────────────


def _crash_instead_of_removing(files: ReceiptFiles, path: Path) -> NoReturn:
    raise SimulatedCrash("before the removal")


def _crash_after_removing(files: ReceiptFiles, path: Path) -> NoReturn:
    upload_receipt_remove(files, path)
    raise SimulatedCrash("after the removal")


@pytest.mark.parametrize(
    "crash, source_left", [(_crash_instead_of_removing, True), (_crash_after_removing, False)]
)
def test_a_crash_after_the_skip_at_the_check_is_released_by_the_janitor(
    db: OwnedTestDatabase,
    music: Path,
    monkeypatch: pytest.MonkeyPatch,
    crash: Callable[[ReceiptFiles, Path], NoReturn],
    source_left: bool,
) -> None:
    track = _library_copy(db)
    staged = _fast_item(db, music)
    monkeypatch.setattr(upload_validation, "remove_verified", crash)

    with pytest.raises(SimulatedCrash):
        make_worker(db, music / ".uploads").process_one()

    monkeypatch.undo()
    row = item_row(db, staged)
    assert (row["state"], row["result_track_uuid"], row["source_path"]) == (
        "duplicate",
        track,
        str(staged["source"]),
    )
    assert staged["source"].exists() is source_left
    assert len(_reservations(db, staged, "upload_source")) == 1

    _restart_twice(db, music, lambda: _skipped_and_released(db, music, staged, track))


# ── the decision to import at once ─────────────────────────────────


def test_a_crash_after_the_decision_to_import_is_resumed_by_the_importer(
    db: OwnedTestDatabase, music: Path
) -> None:
    staged = _fast_item(db, music)
    checker = make_worker(
        db,
        music / ".uploads",
        sources={"upload_check": _Source(), "upload_import": _Source(crash=True)},
    )

    with pytest.raises(SimulatedCrash):
        checker.process_one()

    row = item_row(db, staged)
    assert (row["state"], row["hold_reason"]) == ("committing", None)
    [journal] = _journals(db, staged)
    assert (journal["state"], journal["decided_by"]) == ("committing", "server")
    reserved = journal["reserved_track_uuid"]
    op = journal["operation_uuid"]

    def imported() -> None:
        row = item_row(db, staged)
        assert (row["state"], row["result_track_uuid"], row["source_path"]) == (
            "imported",
            reserved,
            None,
        )
        assert not staged["source"].exists()
        assert sql(db, "SELECT purpose FROM storage_reservations") == []
        [track] = sql(db, "SELECT uuid_id, file_path FROM tracks")
        assert track["uuid_id"] == reserved
        assert _files(music) == {Path(track["file_path"])}
        assert Path(track["file_path"]).read_bytes() == b"fast"

    # The first start's importer imports it; its finished journal is the next pass's to clean.
    _restart(db, music)
    imported()
    assert [j["state"] for j in _journals(db, staged)] == ["imported"]
    tables, files = _snapshot(db, music)
    [receipt] = [r for r in tables["operation_receipts"] if r["operation_uuid"] == op]
    assert receipt["kind"] == "upload_auto_commit"

    _restart(db, music)

    imported()
    assert _journals(db, staged) == []
    again_tables, again_files = _snapshot(db, music)
    assert again_files == files
    cleaned = ("upload_commit_journal", "operation_receipts")
    assert {t: rows for t, rows in again_tables.items() if t not in cleaned} == {
        t: rows for t, rows in tables.items() if t not in cleaned
    }
    # the receipt went with the journal
    assert again_tables["operation_receipts"] == [
        r for r in tables["operation_receipts"] if r["operation_uuid"] != op
    ]

    _restart(db, music)  # nothing is left to do

    imported()
    assert _snapshot(db, music) == (again_tables, again_files)


# ── the skip at import, before and after the move ──────────────────────────


def _decided_to_import(db: OwnedTestDatabase, music: Path) -> dict:
    staged = _fast_item(db, music)
    assert make_worker(db, music / ".uploads").process_one() == "committing"
    return staged


def _import_until(db: OwnedTestDatabase, music: Path, seam: _Seam) -> None:
    importer = make_commit_worker(db, music, after_prepared=make_publisher(db, music, seam=seam))
    with pytest.raises(SimulatedCrash):
        importer.process_one()
    assert seam.points[-1] == seam.crash_at


@pytest.mark.parametrize("crash_at", [None, "after_moved_journal"])
def test_a_wanted_copy_is_imported_once_after_a_stop_between_its_check_and_its_import(
    db: OwnedTestDatabase, music: Path, crash_at: str | None
) -> None:
    track = _library_copy(db)
    staged = stage_item(db, music / ".uploads", content=b"fast")
    import_without_review(db, staged, import_duplicates=True)
    assert make_worker(db, music / ".uploads").process_one() == "committing"
    [journal] = _journals(db, staged)
    if crash_at is not None:
        _import_until(db, music, _Seam(crash_at))
    assert [t["uuid_id"] for t in sql(db, "SELECT uuid_id FROM tracks")] == [track]

    for _ in range(3):  # the first start imports it, the others find nothing to import
        _restart(db, music)

        row = item_row(db, staged)
        second = journal["reserved_track_uuid"]
        assert (row["state"], row["result_track_uuid"]) == ("imported", second)
        assert {t["uuid_id"] for t in sql(db, "SELECT uuid_id FROM tracks")} == {track, second}
        [placed] = _files(music)
        assert placed.read_bytes() == b"fast"
        [pair] = sql(db, "SELECT uuid_a, uuid_b, status FROM track_duplicate_candidates")
        assert {pair["uuid_a"], pair["uuid_b"]} == {track, second}
        assert pair["status"] == "dismissed"


@pytest.mark.parametrize("moved", [False, True], ids=["before the move", "after the move"])
def test_a_crash_after_the_skip_at_import_before_its_clean_up_is_finished_at_start(
    db: OwnedTestDatabase, music: Path, moved: bool
) -> None:
    staged = _decided_to_import(db, music)
    [journal] = _journals(db, staged)
    if moved:
        seam = _Seam(
            "after_conflict_journal",
            effect_at="before_insert_commit",
            effect=lambda: _library_copy(db),
        )
    else:
        seam = _Seam("after_conflict_journal")
        seam.seen["effect"] = _library_copy(db)
    _import_until(db, music, seam)
    track = seam.seen["effect"]

    row = item_row(db, staged)
    assert (row["state"], row["result_track_uuid"], row["source_path"]) == (
        "duplicate",
        track,
        str(staged["source"]),
    )
    [left] = _journals(db, staged)
    assert left["state"] == "duplicate_conflict"
    assert staged["source"].exists()
    if moved:
        final = Path(left["final_path"])
        assert final.read_bytes() == b"fast"  # the placed file, not yet removed
        assert not Path(journal["work_path"]).exists()  # gone with the move
    else:
        assert left["final_path"] is None
        assert Path(journal["work_path"]).read_bytes() == b"fast"  # the work copy, not yet removed

    _restart_twice(db, music, lambda: _skipped_and_released(db, music, staged, track))


def test_a_crash_after_the_placed_file_is_removed_before_the_source_goes_back(
    db: OwnedTestDatabase, music: Path
) -> None:
    staged = _decided_to_import(db, music)
    seam = _Seam(
        "after_conflict_cleanup", effect_at="before_insert_commit", effect=lambda: _library_copy(db)
    )
    _import_until(db, music, seam)
    track = seam.seen["effect"]

    row = item_row(db, staged)
    assert (row["state"], row["result_track_uuid"], row["source_path"]) == (
        "duplicate",
        track,
        str(staged["source"]),
    )
    [left] = _journals(db, staged)
    assert left["state"] == "duplicate_conflict"
    assert not Path(left["final_path"]).exists()
    assert staged["source"].exists()
    assert len(_reservations(db, staged, "upload_source")) == 1

    _restart_twice(db, music, lambda: _skipped_and_released(db, music, staged, track))


# ── the skip at import whose clean-up step fails ───────────────────────────


def _janitor(db: OwnedTestDatabase, music: Path) -> None:
    """The finisher: the janitor's pass, no grace."""
    UploadJanitor(
        db,
        uploads_root=music / ".uploads",
        music_library_dir=music,
        cover_art=FakeCoverArt(),
        clock=lambda: 4_000_000_000,
        expiry_s=FAR,
        retention_s=FAR,
        journal_grace_s=0,
        expire=False,
    ).run_once()


def _failing_once(monkeypatch: pytest.MonkeyPatch, which: Callable[[Path], bool]) -> list[Path]:
    """The publisher's removal raises ``OSError`` once for the path ``which(path)`` picks."""
    real, failed = upload_publish.remove_verified, []

    def remove(files: ReceiptFiles, path: Path) -> bool:
        if not failed and which(Path(path)):
            failed.append(Path(path))
            raise OSError("removal refused")
        return real(files, path)

    monkeypatch.setattr(upload_publish, "remove_verified", remove)
    return failed


@pytest.mark.parametrize("moved", [False, True], ids=["the work copy", "the placed file"])
def test_a_skip_whose_clean_up_step_fails_keeps_its_source_until_the_janitor_ran(
    db: OwnedTestDatabase,
    music: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    moved: bool,
) -> None:
    staged = _decided_to_import(db, music)
    [journal] = _journals(db, staged)
    if moved:
        seam = _Seam(None, effect_at="before_insert_commit", effect=lambda: _library_copy(db))
        failed = _failing_once(
            monkeypatch,
            lambda path: (
                path.parent.name != staged["item_uuid"] and path != Path(journal["work_path"])
            ),
        )
    else:
        seam = _Seam(None)
        seam.seen["effect"] = _library_copy(db)
        failed = _failing_once(monkeypatch, lambda path: path == Path(journal["work_path"]))
    importer = make_commit_worker(db, music, after_prepared=make_publisher(db, music, seam=seam))
    caplog.set_level(logging.WARNING, logger=upload_publish.__name__)

    importer.process_one()
    track = seam.seen["effect"]

    assert len(failed) == 1
    assert failed[0].exists()  # the step that failed left its file
    row = item_row(db, staged)
    assert (row["state"], row["result_track_uuid"], row["source_path"]) == (
        "duplicate",
        track,
        str(staged["source"]),
    )
    [left] = _journals(db, staged)
    assert left["state"] == "duplicate_conflict"
    assert staged["source"].exists()
    assert len(_reservations(db, staged, "upload_source")) == 1
    lines = [
        r
        for r in caplog.records
        if r.name == upload_publish.__name__ and r.levelno >= logging.WARNING
    ]
    assert len(lines) == 1
    assert str(music) not in lines[0].getMessage()

    _janitor(db, music)

    _skipped_and_released(db, music, staged, track)
