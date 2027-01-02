"""A conversion holds a storage reservation from job start to its end.

POST /jobs only checks the ledger (a queued job holds nothing). The worker
reserves when the job starts running and releases the reservation exactly
once, after its temps are gone, on every exit: success, every failure
(including the lossless audio check failing or being unable to verify), and
cancel. A reservation the worker never took is never released by it. A kill or
crash leaves the row to the startup reconcile.
"""

import inspect
import shutil
from collections.abc import Callable
from pathlib import Path
from types import SimpleNamespace
from typing import NoReturn, NotRequired, TypedDict, Unpack

import pytest

import app.services.conversion as conv_mod
import tests.conversion_fixtures as conv
from app.database.database import Database
from app.database.tracks import SIZE_UNCHANGED
from app.models import Track
from app.services import conversion_reservation, file_ops, master_replace
from app.services.audio_identity import compute_identity
from app.services.conversion import TRACK_CHANGED_ERROR, ConversionOrchestrator
from app.services.metadata import TagWriteError, write_metadata_tags
from app.services.storage_ledger import (
    CONVERSION,
    InsufficientStorage,
    StorageLedger,
)
from app.services.transcoder import TranscodeResult, transcode
from tests.conversion_fixtures import _FakeCoordinator
from tests.identity_conversion_fixtures import _ComputeSpy
from tests.owned_database import OwnedTestDatabase
from tests.recorded_conversion_tools import _RecordedTools
from tests.rows import must
from tests.sqlite_helpers import sql_rows, sqlite_error
from tests.test_conversion import _cancel_race_setup
from tests.test_identity_conversion import _failed, _mismatched, _recorded_world
from tests.test_identity_conversion_stale_digest import STALE, _failing_source_rehash
from tests.tool_call_capture import bound_to

BOOT = "boot-now"
MIB = 1024 * 1024


class _Reservation(TypedDict):
    owner_id: int
    purpose: str
    nbytes: int
    subject_ref: NotRequired[str | None]
    counts: NotRequired[int | None]
    credit: NotRequired[int]


class SpyLedger(StorageLedger):
    """The real ledger, recording each reserve and release and what staging
    held at release time."""

    def __init__(
        self,
        database: Database,
        *,
        path: Path,
        floor_bytes: int,
        boot_id: str,
        default_limit_bytes: int | None,
        disk_usage: Callable[[Path], object],
        staging_dir: Path,
    ) -> None:
        super().__init__(
            database,
            path=path,
            floor_bytes=floor_bytes,
            boot_id=boot_id,
            default_limit_bytes=default_limit_bytes,
            disk_usage=disk_usage,
        )
        self.staging_dir = staging_dir
        self.reserved, self.released, self.temps_at_release = [], [], []
        self.release_error: Exception | None = None

    def reserve(self, **kwargs: Unpack[_Reservation]) -> int:
        rid = super().reserve(**kwargs)
        self.reserved.append((rid, kwargs))
        return rid

    def release(self, reservation_id: int) -> bool:
        self.temps_at_release.append(
            sorted(p.name for p in self.staging_dir.iterdir()) if self.staging_dir.is_dir() else []
        )
        if self.release_error is not None:
            self.released.append((reservation_id, "error"))
            raise self.release_error
        ok = super().release(reservation_id)
        self.released.append((reservation_id, ok))
        return ok


def _rows(db: OwnedTestDatabase) -> list[tuple]:
    return sql_rows(
        db,
        "SELECT id, owner_id, purpose, subject_ref, bytes, lease_boot_id "
        "FROM storage_reservations ORDER BY id",
    )


def _spy(
    orch: ConversionOrchestrator,
    db: OwnedTestDatabase,
    tmp_path: Path,
    *,
    free: int | None = None,
    floor: int = 0,
) -> SpyLedger:
    disk = shutil.disk_usage if free is None else (lambda _p: SimpleNamespace(free=free))
    spy = SpyLedger(
        db,
        path=tmp_path,
        floor_bytes=floor,
        boot_id=BOOT,
        default_limit_bytes=None,
        disk_usage=disk,
        staging_dir=orch.staging_dir,
    )
    orch.storage_ledger = spy
    return spy


def _fake_world(
    tmp_path: Path, *, codec: str = "flac", target: str = "aac", bitrate: int = 192
) -> tuple[
    OwnedTestDatabase, ConversionOrchestrator, _FakeCoordinator, SpyLedger, Track, Path, int
]:
    db, orch, coordinator = conv._make_orchestrator(tmp_path)
    spy = _spy(orch, db, tmp_path)
    source = conv._root(tmp_path) / f"song.{ {'flac': 'flac', 'mp3': 'mp3'}[codec] }"
    source.write_bytes(b"fake")
    track = conv._add_track(db, source, codec=codec)
    job_id = orch.enqueue(conv._lib(orch), track.uuid_id, target, bitrate, track.revision)
    return db, orch, coordinator, spy, track, source, job_id


def _assert_held_once_and_released_once(spy: SpyLedger, db: OwnedTestDatabase) -> None:
    assert len(spy.reserved) == 1, spy.reserved
    rid = spy.reserved[0][0]
    assert spy.released == [(rid, True)]
    # Released only after the job's temps were removed.
    assert [n for n in spy.temps_at_release[0] if ".convert." in n or ".tagged." in n] == []
    assert _rows(db) == []


def _assert_never_held(spy: SpyLedger, db: OwnedTestDatabase) -> None:
    assert spy.reserved == [] and spy.released == []
    assert _rows(db) == []


# --- enqueue: an admission check, nothing held ------------------------------------------


def test_enqueue_holds_nothing(tmp_path: Path) -> None:
    db, _orch, _coordinator, spy, _track, _source, job_id = _fake_world(tmp_path)

    assert must(db.get_conversion_job(job_id))["status"] == "queued"
    _assert_never_held(spy, db)


def test_enqueue_is_refused_when_live_reservations_leave_too_little(tmp_path: Path) -> None:
    db, orch, _coordinator = conv._make_orchestrator(tmp_path)
    spy = _spy(orch, db, tmp_path, free=100 * MIB, floor=0)
    source = conv._root(tmp_path) / "song.flac"
    source.write_bytes(b"fake")
    track = conv._add_track(db, source, codec="flac")
    other = StorageLedger(
        db,
        path=tmp_path,
        floor_bytes=0,
        boot_id=BOOT,
        default_limit_bytes=None,
        disk_usage=lambda _p: SimpleNamespace(free=100 * MIB),
    )
    other.reserve(owner_id=db.owner_id, purpose=CONVERSION, nbytes=90 * MIB, subject_ref="x")

    with pytest.raises(conv_mod.InsufficientDiskSpace) as refused:
        orch.enqueue(conv._lib(orch), track.uuid_id, "aac", 192, track.revision)

    assert refused.value.code == "insufficient_storage"
    assert str(tmp_path) not in str(refused.value)
    assert db.list_conversion_jobs()[0] == []
    assert spy.reserved == [] and len(_rows(db)) == 1


# --- the worker: held from job start ----------------------------------------------------


def test_a_running_job_holds_its_estimate_for_its_owner_under_this_boot(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, _orch, coordinator, spy, _track, _source, job_id = _fake_world(tmp_path)
    seen = []

    @bound_to(transcode)
    def fake_transcode(src: Path, dest: Path, *args: object, **kwargs: object) -> TranscodeResult:
        seen.append(_rows(db))
        return TranscodeResult(ok=False, stderr="boom")

    monkeypatch.setattr(conv_mod, "transcode", fake_transcode)

    conv._run_submitted(coordinator)

    # 0.3 s of 192 kbps AAC = 7200 bytes (the estimate truncates the float
    # product to 7199); x2.2 for the two temps + 16 MiB headroom.
    expected = int(7199 * 2.2) + 16 * MIB
    [[row]] = seen
    assert row[1:] == (db.owner_id, "conversion", str(job_id), expected, BOOT)
    _assert_held_once_and_released_once(spy, db)


def test_a_job_the_ledger_refuses_at_start_fails_without_a_path_and_runs_nothing(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, _orch, coordinator, spy, track, source, job_id = _fake_world(tmp_path)
    # Free space shrank between enqueue and start.
    spy._disk_usage = lambda _p: SimpleNamespace(free=MIB)
    transcoded = []
    monkeypatch.setattr(
        conv_mod, "transcode", bound_to(transcode)(lambda *a, **k: transcoded.append(a))
    )

    conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert job["status"] == "failed"
    assert str(tmp_path) not in job["error_text"]
    # the ledger's own message (numbers only) is kept.
    assert job["error_text"].startswith("Not enough free disk space"), job["error_text"]
    assert transcoded == []
    conv._assert_track_untouched(db, track, source, b"fake")
    _assert_never_held(spy, db)


def test_a_job_refused_at_start_tells_no_figure_that_moves_with_other_users(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The ``GET /jobs`` text says what is needed, never the free room left after
    other users' reservations."""
    from tests.owned_database import add_test_user

    db, _orch, coordinator, spy, _track, _source, job_id = _fake_world(tmp_path)
    spy._disk_usage = lambda _p: SimpleNamespace(free=10 * MIB)  # some room, not enough
    other = add_test_user(db, "bob")
    spy.reserve(owner_id=other, purpose=CONVERSION, nbytes=3 * MIB, subject_ref="other")
    monkeypatch.setattr(
        conv_mod, "transcode", bound_to(transcode)(lambda *a, **k: pytest.fail("ran"))
    )

    conv._run_submitted(coordinator)

    text = must(db.get_conversion_job(job_id))["error_text"]
    assert text.startswith("Not enough free disk space"), text
    assert "available" not in text and str(7 * MIB) not in text and str(10 * MIB) not in text


# --- exits before the reservation: never held, never released ---------------------------


def _cancel_first(
    db: OwnedTestDatabase, orch: ConversionOrchestrator, track: Track, source: Path, job_id: int
) -> None:
    orch.cancel(conv._lib(orch), job_id)


def _bump_revision(
    db: OwnedTestDatabase, orch: ConversionOrchestrator, track: Track, source: Path, job_id: int
) -> None:
    db.apply_track_metadata_edit(
        track.uuid_id, {"title": "Edited"}, track.revision, file_size=SIZE_UNCHANGED
    )


def _remove_master(
    db: OwnedTestDatabase, orch: ConversionOrchestrator, track: Track, source: Path, job_id: int
) -> None:
    source.unlink()


def _squat_target(
    db: OwnedTestDatabase, orch: ConversionOrchestrator, track: Track, source: Path, job_id: int
) -> None:
    source.with_suffix(".m4a").write_bytes(b"someone else")


def _pending_recovery(
    db: OwnedTestDatabase, orch: ConversionOrchestrator, track: Track, source: Path, job_id: int
) -> None:
    # A row the running server cannot finish: a same-path conversion whose staged
    # copy still waits to be put in place (runtime never places converted bytes).
    # The job first finishes the rows runtime recovery can finish, so a bare row
    # does not stop it.
    staged = orch.staging_dir / f"{track.uuid_id}.999.tagged.flac"
    staged.parent.mkdir(parents=True, exist_ok=True)
    staged.write_bytes(b"owned")
    db.insert_journal_entry("convert", track.uuid_id, old_path=str(source), temp_path=str(staged))


@pytest.mark.parametrize(
    ("before_run", "status"),
    [
        (_cancel_first, "cancelled"),
        (_bump_revision, "failed"),
        (_remove_master, "failed"),
        (_squat_target, "failed"),
        (_pending_recovery, "failed"),
    ],
)
def test_an_exit_before_the_job_starts_its_work_never_holds_or_releases(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    before_run: Callable[[OwnedTestDatabase, ConversionOrchestrator, Track, Path, int], None],
    status: str,
) -> None:
    db, orch, coordinator, spy, track, source, job_id = _fake_world(tmp_path)
    before_run(db, orch, track, source, job_id)
    monkeypatch.setattr(
        conv_mod, "transcode", bound_to(transcode)(lambda *a, **k: TranscodeResult(ok=True))
    )

    conv._run_submitted(coordinator)

    assert must(db.get_conversion_job(job_id))["status"] == status
    _assert_never_held(spy, db)


# --- failures after the reservation (no ffmpeg) -----------------------------------------


def _transcode_fails(
    monkeypatch: pytest.MonkeyPatch, orch: ConversionOrchestrator, job_id: int
) -> None:
    monkeypatch.setattr(
        conv_mod,
        "transcode",
        bound_to(transcode)(lambda *a, **k: TranscodeResult(ok=False, stderr="boom")),
    )


def _cancel_mid_transcode(
    monkeypatch: pytest.MonkeyPatch, orch: ConversionOrchestrator, job_id: int
) -> None:
    @bound_to(transcode)
    def fake(src: Path, dest: Path, *args: object, **kwargs: object) -> TranscodeResult:
        dest.write_bytes(b"partial")
        orch.cancel(conv._lib(orch), job_id)
        return TranscodeResult(ok=True)

    monkeypatch.setattr(conv_mod, "transcode", fake)


@bound_to(transcode)
def _writes_temp(src: Path, dest: Path, *args: object, **kwargs: object) -> TranscodeResult:
    dest.write_bytes(b"transcoded")
    return TranscodeResult(ok=True)


def _tag_write_fails(
    monkeypatch: pytest.MonkeyPatch, orch: ConversionOrchestrator, job_id: int
) -> None:
    monkeypatch.setattr(conv_mod, "transcode", _writes_temp)

    @bound_to(write_metadata_tags)
    def fail(source: Path, dest: Path, *args: object, **kwargs: object) -> NoReturn:
        dest.write_bytes(b"half-tagged")
        raise TagWriteError("tag write failed")

    monkeypatch.setattr(conv_mod, "write_metadata_tags", fail)


def _tagged(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(conv_mod, "transcode", _writes_temp)

    @bound_to(write_metadata_tags)
    def tag(source: Path, dest: Path, *args: object, **kwargs: object) -> None:
        dest.write_bytes(b"tagged")

    monkeypatch.setattr(conv_mod, "write_metadata_tags", tag)


def _probe_fails(
    monkeypatch: pytest.MonkeyPatch, orch: ConversionOrchestrator, job_id: int
) -> None:
    _tagged(monkeypatch)

    def fail(path: Path, target_codec: str) -> NoReturn:
        raise conv_mod.ConversionFailed("post-conversion probe failed")

    monkeypatch.setattr(conv_mod, "_probe_intrinsic_fields", fail)


def _unexpected_error(
    monkeypatch: pytest.MonkeyPatch, orch: ConversionOrchestrator, job_id: int
) -> None:
    _tagged(monkeypatch)
    monkeypatch.setattr(
        conv_mod, "_probe_intrinsic_fields", lambda path, codec: ("aac", 192.0, 44100, 2)
    )

    @bound_to(compute_identity)
    def boom(*args: object, **kwargs: object) -> NoReturn:
        raise RuntimeError("unexpected")

    orch.compute_identity = boom


@pytest.mark.parametrize(
    ("inject", "status"),
    [
        (_transcode_fails, "failed"),
        (_cancel_mid_transcode, "cancelled"),
        (_tag_write_fails, "failed"),
        (_probe_fails, "failed"),
        (_unexpected_error, "failed"),
    ],
)
def test_every_failure_after_the_start_releases_the_reservation_exactly_once(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    inject: Callable[[pytest.MonkeyPatch, ConversionOrchestrator, int], None],
    status: str,
) -> None:
    db, orch, coordinator, spy, track, source, job_id = _fake_world(tmp_path)
    inject(monkeypatch, orch, job_id)

    conv._run_submitted(coordinator)

    assert must(db.get_conversion_job(job_id))["status"] == status
    conv._assert_track_untouched(db, track, source, b"fake")
    _assert_held_once_and_released_once(spy, db)


def test_a_release_that_fails_keeps_the_jobs_own_outcome_and_leaves_the_row(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, orch, coordinator, spy, _track, _source, job_id = _fake_world(tmp_path)
    _transcode_fails(monkeypatch, orch, job_id)
    spy.release_error = sqlite_error("database is locked")

    conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"]) == (
        "failed",
        "The conversion failed. The original was kept.",
    )
    # Left for the startup reconcile (a row of this boot is never released by it
    # while this process runs; it is a dead lease after a restart).
    assert [r[3] for r in _rows(db)] == [str(job_id)]


# --- success, commit refusals, the lossless check ---------------------------------------


def _real_world(
    tmp_path: Path, case: str, monkeypatch: pytest.MonkeyPatch
) -> tuple[
    OwnedTestDatabase, ConversionOrchestrator, _FakeCoordinator, SpyLedger, Track, Path, Path, int
]:
    db, orch, coordinator, track, source, dest, _original, target, bitrate = _cancel_race_setup(
        tmp_path, case, monkeypatch
    )
    spy = _spy(orch, db, tmp_path)
    job_id = orch.enqueue(conv._lib(orch), track.uuid_id, target, bitrate, track.revision)
    return db, orch, coordinator, spy, track, source, dest, job_id


@pytest.mark.parametrize("case", ["flac_to_aac", "mp3_to_mp3"])
def test_a_successful_conversion_releases_once(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, case: str
) -> None:
    db, _orch, coordinator, spy, _track, _source, dest, job_id = _real_world(
        tmp_path, case, monkeypatch
    )

    conv._run_submitted(coordinator)

    assert must(db.get_conversion_job(job_id))["status"] == "done"
    assert dest.exists()
    _assert_held_once_and_released_once(spy, db)


@pytest.mark.parametrize("case", ["flac_to_aac", "mp3_to_mp3"])
def test_a_commit_refused_by_a_cancel_releases_once(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, case: str
) -> None:
    db, orch, coordinator, spy, _track, _source, _dest, job_id = _real_world(
        tmp_path, case, monkeypatch
    )
    real_complete = db.complete_conversion_job

    def cancel_then_complete(*args: object, **kwargs: object) -> tuple[int, int | None]:
        assert orch.cancel(conv._lib(orch), job_id) is True
        return real_complete(*args, **kwargs)

    monkeypatch.setattr(db, "complete_conversion_job", cancel_then_complete)

    conv._run_submitted(coordinator)

    assert must(db.get_conversion_job(job_id))["status"] == "cancelled"
    _assert_held_once_and_released_once(spy, db)


def test_a_failed_move_releases_once(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    db, _orch, coordinator, spy, _track, _source, _dest, job_id = _real_world(
        tmp_path, "flac_to_aac", monkeypatch
    )
    refused = []

    def refuse(*args: object, **kwargs: object) -> file_ops.MoveResult:
        inspect.signature(file_ops.move_file).bind(*args, **kwargs)  # the real helper's signature
        refused.append(True)
        return file_ops.MoveResult(moved=False)

    monkeypatch.setattr(master_replace, "move_file", refuse)

    conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"]) == (
        "failed",
        "Conversion stopped: the converted file could not be put in place, "
        "so the original was kept.",
    )
    assert refused == [True]
    _assert_held_once_and_released_once(spy, db)


def test_a_track_change_under_the_lock_releases_once(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, _orch, coordinator, spy, track, _source, _dest, job_id = _real_world(
        tmp_path, "flac_to_aac", monkeypatch
    )
    real_probe = conv_mod._probe_intrinsic_fields

    def probe_then_edit(
        path: Path, target_codec: str
    ) -> tuple[str, float | None, int | None, int | None]:
        db.apply_track_metadata_edit(
            track.uuid_id, {"title": "Edited"}, track.revision, file_size=SIZE_UNCHANGED
        )
        return real_probe(path, target_codec)

    monkeypatch.setattr(conv_mod, "_probe_intrinsic_fields", probe_then_edit)

    conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"]) == ("failed", TRACK_CHANGED_ERROR)
    _assert_held_once_and_released_once(spy, db)


def test_an_in_place_identity_write_failure_keeps_the_job_done_and_releases_once(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, _orch, coordinator, spy, _track, _source, _dest, job_id = _real_world(
        tmp_path, "mp3_to_mp3", monkeypatch
    )

    def boom(*args: object, **kwargs: object) -> NoReturn:
        raise sqlite_error("database is locked")

    monkeypatch.setattr(db, "write_conversion_identity", boom)

    conv._run_submitted(coordinator)

    assert must(db.get_conversion_job(job_id))["status"] == "done"
    assert [e["intent"] for e in db.list_journal_entries()] == ["convert"]
    _assert_held_once_and_released_once(spy, db)


def _lossless_spy_world(
    tmp_path: Path, tools: _RecordedTools, *, stored: str | None = None
) -> tuple[
    OwnedTestDatabase, ConversionOrchestrator, _FakeCoordinator, SpyLedger, _ComputeSpy, int
]:
    db, orch, coordinator, _track, _source, _before, compute, _wakeup, job_id = _recorded_world(
        tmp_path, tools, "flac24.flac", "alac", stored=stored
    )
    spy = _spy(orch, db, tmp_path)
    return db, orch, coordinator, spy, compute, job_id


def test_an_audio_mismatch_releases_once(tmp_path: Path, tools: _RecordedTools) -> None:
    db, _orch, coordinator, spy, compute, job_id = _lossless_spy_world(tmp_path, tools)
    compute.rewrite_temp = _mismatched

    conv._run_submitted(coordinator)

    assert must(db.get_conversion_job(job_id))["error_text"] == conv_mod.AUDIO_MISMATCH_ERROR
    _assert_held_once_and_released_once(spy, db)


@pytest.mark.parametrize(
    "reason,error",
    [
        ("killed", conv_mod.AUDIO_CHECK_STOPPED_ERROR),
        ("decode_error", conv_mod.AUDIO_UNREADABLE_ERROR),
    ],
)
def test_an_audio_check_that_stops_or_cannot_read_back_releases_once(
    tmp_path: Path, tools: _RecordedTools, reason: str, error: str
) -> None:
    db, _orch, coordinator, spy, compute, job_id = _lossless_spy_world(tmp_path, tools)
    compute.rewrite_temp = _failed(reason)

    conv._run_submitted(coordinator)

    assert must(db.get_conversion_job(job_id))["error_text"] == error
    _assert_held_once_and_released_once(spy, db)


def test_a_conversion_that_could_not_be_verified_releases_once(
    tmp_path: Path, tools: _RecordedTools
) -> None:
    db, orch, coordinator, spy, compute, job_id = _lossless_spy_world(tmp_path, tools, stored=STALE)
    orch.compute_identity = _failing_source_rehash(compute, "timeout")

    conv._run_submitted(coordinator)

    assert must(db.get_conversion_job(job_id))["error_text"] == conv_mod.AUDIO_UNVERIFIED_ERROR
    _assert_held_once_and_released_once(spy, db)


def test_a_check_that_does_not_come_to_its_end_fails_the_job_and_releases_once(
    tmp_path: Path, tools: _RecordedTools
) -> None:
    db, _orch, coordinator, spy, compute, job_id = _lossless_spy_world(tmp_path, tools)
    compute.rewrite_temp = _failed("timeout")

    conv._run_submitted(coordinator)

    assert must(db.get_conversion_job(job_id))["error_text"] == conv_mod.AUDIO_CHECK_STOPPED_ERROR
    _assert_held_once_and_released_once(spy, db)


# --- a conversion and an "upload" competing for the same bytes ----------------

UPLOAD = "upload_work_reserve"  # an upload purpose: free-disk floor only, not counted for the owner


def _competing_world(
    tmp_path: Path, *, free: int, floor: int
) -> tuple[
    OwnedTestDatabase,
    ConversionOrchestrator,
    _FakeCoordinator,
    SpyLedger,
    Track,
    Path,
    int,
    StorageLedger,
]:
    db, orch, coordinator = conv._make_orchestrator(tmp_path)
    spy = _spy(orch, db, tmp_path, free=free, floor=floor)
    source = conv._root(tmp_path) / "song.flac"
    source.write_bytes(b"fake")
    track = conv._add_track(db, source, codec="flac")
    job_id = orch.enqueue(conv._lib(orch), track.uuid_id, "aac", 192, track.revision)
    # The upload side runs on its own Database (its own connections).
    upload = StorageLedger(
        OwnedTestDatabase(db.context),
        path=tmp_path,
        floor_bytes=floor,
        boot_id=BOOT,
        default_limit_bytes=None,
        disk_usage=lambda _p: SimpleNamespace(free=free),
    )
    return db, orch, coordinator, spy, track, source, job_id, upload


def test_an_upload_reservation_first_means_the_conversion_does_not_start(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, _orch, coordinator, spy, _track, _source, job_id, upload = _competing_world(
        tmp_path, free=40 * MIB, floor=10 * MIB
    )
    upload.reserve(owner_id=db.owner_id, purpose=UPLOAD, nbytes=20 * MIB, subject_ref="item")
    transcoded = []
    monkeypatch.setattr(
        conv_mod, "transcode", bound_to(transcode)(lambda *a, **k: transcoded.append(a))
    )

    conv._run_submitted(coordinator)

    assert must(db.get_conversion_job(job_id))["status"] == "failed" and transcoded == []
    assert [r[3] for r in _rows(db)] == ["item"]
    assert spy.reserved == [] and spy.released == []


def test_a_running_conversion_first_means_the_upload_reservation_is_refused(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, _orch, coordinator, spy, _track, _source, _job_id, upload = _competing_world(
        tmp_path, free=40 * MIB, floor=10 * MIB
    )
    refused = []

    @bound_to(transcode)
    def transcode_while_an_upload_tries(
        src: Path, dest: Path, *args: object, **kwargs: object
    ) -> TranscodeResult:
        try:
            upload.reserve(
                owner_id=db.owner_id, purpose=UPLOAD, nbytes=20 * MIB, subject_ref="item"
            )
        except InsufficientStorage as e:
            refused.append(e.code)
        return TranscodeResult(ok=False, stderr="boom")

    monkeypatch.setattr(conv_mod, "transcode", transcode_while_an_upload_tries)

    conv._run_submitted(coordinator)

    assert refused == ["insufficient_storage"]
    _assert_held_once_and_released_once(spy, db)


# --- the cover art counts in the figure -------------------------------------------------

TODAYS_FIGURE = int(7199 * 2.2) + 16 * MIB  # 0.3 s of 192 kbps AAC, no cover art


class _ArtWorld(TypedDict):
    has_art: bool
    art_size: NotRequired[int]
    stored_in: NotRequired[Path]


def _world_with_art(
    tmp_path: Path,
    *,
    has_art: bool,
    art_size: int | None = None,
    stored_in: Path | None = None,
    free: int | None = None,
) -> tuple[OwnedTestDatabase, ConversionOrchestrator, _FakeCoordinator, SpyLedger, Track | None]:
    """A flac track queued for AAC. ``art_size``: the stored cover's size on disk
    (None: no cover row, so the picture's size is not known). ``stored_in``: the folder
    its row names, when that is not the present folder of covers."""
    db, orch, coordinator = conv._make_orchestrator(tmp_path)
    spy = _spy(orch, db, tmp_path, free=free)
    source = conv._root(tmp_path) / "song.flac"
    source.write_bytes(b"fake")
    track = conv._add_track(db, source, codec="flac", has_album_art=has_art)
    if art_size is not None:
        cover = tmp_path / "cover_art" / "cover.jpg"
        cover.parent.mkdir()
        cover.write_bytes(b"x" * art_size)
        stored = (stored_in or cover.parent) / cover.name
        cover_id = db.insert_cover_art("sha", "phash", "ph", str(stored))
        assert db.update_track_cover_art_id(track.uuid_id, cover_id)
        track = db.get_track_by_uuid(track.uuid_id)
    return db, orch, coordinator, spy, track


def _figures(
    orch: ConversionOrchestrator, monkeypatch: pytest.MonkeyPatch
) -> list[tuple[str, int]]:
    """What enqueue checks and what the run reserves, in order of asking."""
    asked = []
    real_check = orch.storage_ledger.check
    monkeypatch.setattr(
        orch.storage_ledger,
        "check",
        lambda **kwargs: (asked.append(("check", kwargs["nbytes"])), real_check(**kwargs))[1],
    )
    real_reserve = orch.storage_ledger.reserve
    monkeypatch.setattr(
        orch.storage_ledger,
        "reserve",
        lambda **kwargs: (asked.append(("reserve", kwargs["nbytes"])), real_reserve(**kwargs))[1],
    )
    return asked


def _fail_the_transcode(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(
        conv_mod,
        "transcode",
        bound_to(transcode)(lambda *a, **k: TranscodeResult(ok=False, stderr="boom")),
    )


def _enqueue_and_run(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, **world: Unpack[_ArtWorld]
) -> list[tuple[str, int]]:
    _db, orch, coordinator, _, track = _world_with_art(tmp_path, **world)
    asked = _figures(orch, monkeypatch)
    _fail_the_transcode(monkeypatch)
    orch.enqueue(conv._lib(orch), must(track).uuid_id, "aac", 192, must(track).revision)
    conv._run_submitted(coordinator)
    return asked


def test_a_stored_cover_is_counted_once_per_temporary_file(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    asked = _enqueue_and_run(tmp_path, monkeypatch, has_art=True, art_size=10 * MIB)

    assert asked == [("check", TODAYS_FIGURE + 20 * MIB), ("reserve", TODAYS_FIGURE + 20 * MIB)]


def test_a_cover_whose_folder_has_moved_is_counted_by_its_size(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    asked = _enqueue_and_run(
        tmp_path, monkeypatch, has_art=True, art_size=10 * MIB, stored_in=tmp_path / "old"
    )

    assert asked == [("check", TODAYS_FIGURE + 20 * MIB), ("reserve", TODAYS_FIGURE + 20 * MIB)]


def test_a_track_without_a_cover_reserves_todays_figure(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    asked = _enqueue_and_run(tmp_path, monkeypatch, has_art=False)

    assert asked == [("check", TODAYS_FIGURE), ("reserve", TODAYS_FIGURE)]


def test_a_cover_whose_size_cannot_be_read_reserves_the_unknown_figure(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    asked = _enqueue_and_run(tmp_path, monkeypatch, has_art=True)

    assert conversion_reservation.ART_UNKNOWN_BYTES == 16 * MIB
    assert asked == [("check", TODAYS_FIGURE + 32 * MIB), ("reserve", TODAYS_FIGURE + 32 * MIB)]


def test_a_cover_file_that_is_gone_reserves_the_unknown_figure(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    _db, orch, coordinator, _, track = _world_with_art(tmp_path, has_art=True, art_size=1000)
    (tmp_path / "cover_art" / "cover.jpg").unlink()
    asked = _figures(orch, monkeypatch)
    _fail_the_transcode(monkeypatch)

    orch.enqueue(conv._lib(orch), must(track).uuid_id, "aac", 192, must(track).revision)
    conv._run_submitted(coordinator)

    assert asked == [("check", TODAYS_FIGURE + 32 * MIB), ("reserve", TODAYS_FIGURE + 32 * MIB)]


def test_near_the_floor_an_unknown_cover_is_refused_at_enqueue(tmp_path: Path) -> None:
    # Room for today's figure (16 MiB and a little) but not for two unknown covers.
    db, orch, _coordinator, _, track = _world_with_art(tmp_path, has_art=True, free=20 * MIB)

    with pytest.raises(conv_mod.InsufficientDiskSpace) as refused:
        orch.enqueue(conv._lib(orch), must(track).uuid_id, "aac", 192, must(track).revision)

    assert refused.value.code == "insufficient_storage"
    assert refused.value.message.startswith("Not enough free disk space on the server:")
    assert db.list_conversion_jobs()[0] == []


def test_the_same_track_without_a_cover_is_admitted_with_that_room(tmp_path: Path) -> None:
    _db, orch, _coordinator, _, track = _world_with_art(tmp_path, has_art=False, free=20 * MIB)

    assert orch.enqueue(conv._lib(orch), must(track).uuid_id, "aac", 192, must(track).revision)


def test_no_tool_is_started_to_learn_the_cover_size(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    _db, orch, _coordinator, _, track = _world_with_art(tmp_path, has_art=True, art_size=1000)

    def no_tool(*args: object, **kwargs: object) -> NoReturn:
        raise AssertionError("a tool was started")

    monkeypatch.setattr("subprocess.Popen", no_tool)
    monkeypatch.setattr(conv_mod, "ffprobe_for_metadata", no_tool)

    assert orch.enqueue(conv._lib(orch), must(track).uuid_id, "aac", 192, must(track).revision)
