"""A failed conversion job says whether trying it again can help: the
``retryable`` column (1 yes, 0 no, NULL unknown or not failed), written by
every failure the server stores and answered as ``retryable`` by ``/jobs``."""

import errno
import sqlite3
from collections.abc import Callable
from pathlib import Path
from typing import NoReturn

import pytest

from app.database import Database
from app.database.deletion import TrackPendingDeletion
from app.database.track_writes import AudioColumns, ConversionResult, ConversionUndo
from app.models import Track
from app.routers.jobs import _job_to_response
from app.services import conversion as conv_mod
from app.services import journal_settle
from app.services.audio_identity import KIND_PCM, AudioIdentity, ExactAudioHash
from app.services.conversion import (
    ConversionFailed,
    ConversionOrchestrator,
    InsufficientDiskSpace,
    MasterNotFound,
    NoOpConversion,
    PendingRecovery,
    TargetPathTaken,
    _KeptFailure,
    _SourceSide,
    reconcile_conversion_jobs,
)
from app.services.path_sanitize import PathEscapesRoot
from app.services.transcoder import TranscodeResult, transcode
from app.services.waiting_work import WaitingWork
from tests.conversion_fixtures import (
    _add_track,
    _FakeCoordinator,
    _lib,
    _make_orchestrator,
    _root,
    _run_submitted,
)
from tests.owned_database import OwnedTestDatabase
from tests.rows import must
from tests.test_conversion_queue import job, make, run, user
from tests.tool_call_capture import bound_to

PERMISSION_SENTENCE = (
    "The server doesn't have permission to read this music. The server's admin needs to fix it."
)


def _flag(db: Database, job_id: int) -> int | None:
    return run(db, "SELECT retryable FROM conversion_jobs WHERE id = ?", (job_id,))[0]["retryable"]


def _set_flag(db: Database, job_id: int, value: int | None) -> None:
    run(db, "UPDATE conversion_jobs SET retryable = ? WHERE id = ?", (value, job_id))


# ── the column ───────────────────────────────────────────────────────────────


@pytest.mark.parametrize("value", [0, 1, None])
def test_the_column_holds_yes_no_or_unknown(tmp_path: Path, value: int | None) -> None:
    db = make(tmp_path)
    job_id = job(db, user(db, "ann"))

    _set_flag(db, job_id, value)

    assert _flag(db, job_id) == value


def test_the_column_refuses_anything_but_yes_or_no(tmp_path: Path) -> None:
    db = make(tmp_path)
    job_id = job(db, user(db, "ann"))

    with pytest.raises(sqlite3.IntegrityError):
        _set_flag(db, job_id, 2)


def test_a_new_job_is_unknown_and_its_row_carries_the_flag(tmp_path: Path) -> None:
    db = make(tmp_path)
    ann = user(db, "ann")
    job_id = job(db, ann)

    row = must(db.get_conversion_job(job_id, owner_id=ann))

    assert row["retryable"] is None
    keys = list(row)
    assert keys[keys.index("error_text") + 1] == "retryable"


def test_the_claimed_row_carries_the_flag(tmp_path: Path) -> None:
    from app.services.work_pool import UserTurns

    db = make(tmp_path)
    ann = user(db, "ann")
    job(db, ann)

    got = must(db.claim_next_conversion(order=UserTurns().order, served=UserTurns().served, now=1))

    assert "retryable" in got and got["retryable"] is None


# ── the writers ──────────────────────────────────────────────────────────────


@pytest.mark.parametrize("given, stored", [(True, 1), (False, 0)])
def test_a_failure_stores_the_flag_it_is_given(tmp_path: Path, given: bool, stored: int) -> None:
    db = make(tmp_path)
    ann = user(db, "ann")
    job_id = job(db, ann, status="running")

    assert db.mark_conversion_job_failed(job_id, "x", owner_id=ann, retryable=given)

    assert _flag(db, job_id) == stored


def test_a_failure_without_a_flag_is_unknown(tmp_path: Path) -> None:
    db = make(tmp_path)
    ann = user(db, "ann")
    job_id = job(db, ann, status="running")
    _set_flag(db, job_id, 1)

    assert db.mark_conversion_job_failed(job_id, "x", owner_id=ann)

    assert _flag(db, job_id) is None


def test_a_job_put_back_in_the_queue_forgets_its_flag(tmp_path: Path) -> None:
    db = make(tmp_path)
    ann = user(db, "ann")
    job_id = job(db, ann, status="running")
    _set_flag(db, job_id, 0)

    assert db.requeue_conversion_job(job_id, owner_id=ann)

    assert _flag(db, job_id) is None


def test_a_settled_swap_stores_its_flag_and_a_done_one_clears_it(tmp_path: Path) -> None:
    db = make(tmp_path)
    ann = user(db, "ann")
    failed = job(db, ann, status="done")
    done = job(db, ann, status="failed")
    _set_flag(db, done, 1)
    uuid = run(db, "SELECT uuid_id FROM conversion_jobs WHERE id = ?", (failed,))[0]["uuid_id"]
    done_uuid = run(db, "SELECT uuid_id FROM conversion_jobs WHERE id = ?", (done,))[0]["uuid_id"]

    assert db.settle_swapped_conversion_job(
        failed, uuid, owner_id=ann, error_text="x", retryable=False
    )
    assert db.settle_swapped_conversion_job(done, done_uuid, owner_id=ann, retryable=True)

    assert _flag(db, failed) == 0
    assert _flag(db, done) is None


def _committed_in_place(tmp_path: Path) -> tuple[OwnedTestDatabase, Track, int, int | None]:
    db, orch, _ = _make_orchestrator(tmp_path)
    source = _root(tmp_path) / "song.mp3"
    source.write_bytes(b"x" * 700)
    track = _add_track(db, source, codec="mp3", bitrate_kbps=320.0)
    job_id = orch.enqueue(_lib(orch), track.uuid_id, "mp3", 128, track.revision)
    assert db.mark_conversion_job_running(job_id)
    journal = (str(source), str(tmp_path / ".staging" / "x.tagged.mp3"))
    result = ConversionResult(AudioColumns("mp3", 128.0, 22050, 1), inplace_journal=journal)
    _, journal_id = db.complete_conversion_job(job_id, track.uuid_id, result=result, file_size=333)
    return db, track, job_id, journal_id


def test_an_undone_swap_stores_its_flag(tmp_path: Path) -> None:
    db, track, job_id, journal_id = _committed_in_place(tmp_path)

    assert (
        db.undo_inplace_conversion(
            job_id,
            track.uuid_id,
            undo=ConversionUndo(
                must(journal_id), "the reason", AudioColumns("mp3", 320.0, 44100, 2), retryable=True
            ),
            file_size=700,
        )
        is not None
    )

    assert _flag(db, job_id) == 1


# ── which failures say a retry can help ──────────────────────────────────────


@pytest.mark.parametrize(
    "error, expected",
    [
        (lambda: OSError(28, "No space left on device"), True),
        (lambda: ConversionFailed(conv_mod.TRACK_CHANGED_ERROR), True),
        (lambda: ConversionFailed(conv_mod.TRACK_GONE_ERROR, retryable=False), False),
        (lambda: PendingRecovery("u", message=conv_mod.UNFINISHED_OPERATION_ERROR), True),
        (lambda: InsufficientDiskSpace("c", "m", needed=1, available=0), True),
        (lambda: TrackPendingDeletion("u"), False),
        (lambda: PathEscapesRoot("p"), False),
        (lambda: MasterNotFound("u"), False),
        (lambda: TargetPathTaken(taken_by=conv_mod.TAKEN_BY_FILE), False),
        (lambda: NoOpConversion("u"), False),
        (lambda: RuntimeError("anything else"), True),
    ],
)
def test_each_failure_says_whether_a_retry_can_help(
    error: Callable[[], Exception], expected: bool
) -> None:
    assert ConversionOrchestrator._job_failure_retryable(error()) is expected


def test_a_disk_full_conversion_failure_can_be_retried_whatever_it_says() -> None:
    error = ConversionFailed(conv_mod.TRACK_GONE_ERROR, retryable=False)
    error.__cause__ = OSError(28, "No space left on device")

    assert ConversionOrchestrator._job_failure_retryable(error) is True


def test_a_conversion_failure_can_be_retried_unless_it_says_otherwise() -> None:
    assert ConversionFailed("x").retryable is True
    assert ConversionFailed("x", retryable=False).retryable is False
    assert str(ConversionFailed("x", retryable=False)) == "x"


# ── what a run stores ────────────────────────────────────────────────────────


def _seeded(
    tmp_path: Path, codec: str = "flac"
) -> tuple[OwnedTestDatabase, ConversionOrchestrator, _FakeCoordinator, Path, Track]:
    db, orch, coordinator = _make_orchestrator(tmp_path)
    source = _root(tmp_path) / f"song.{codec}"
    source.write_bytes(b"fake")
    track = _add_track(db, source, codec=codec)
    return db, orch, coordinator, source, track


def _running_job(db: OwnedTestDatabase, uuid_id: str, target_codec: str = "aac") -> int:
    owner = db.owner_id
    job_id = db.insert_conversion_job(uuid_id, target_codec, "m4a", 192, owner_id=owner)
    assert db.mark_conversion_job_running(job_id)
    return job_id


def _run(orch: ConversionOrchestrator, db: OwnedTestDatabase, job_id: int) -> dict | None:
    orch._run_job(must(db.get_conversion_job(job_id)), object())
    return db.get_conversion_job(job_id)


def test_a_transcode_failure_can_be_retried(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, orch, coordinator, _, track = _seeded(tmp_path)
    job_id = orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision)
    monkeypatch.setattr(
        "app.services.conversion.transcode",
        bound_to(transcode)(lambda *a, **k: TranscodeResult(ok=False, stderr="boom")),
    )

    _run_submitted(coordinator)

    got = must(db.get_conversion_job(job_id))
    assert (got["status"], got["retryable"]) == ("failed", 1)


def test_a_job_whose_track_is_gone_cannot_be_retried(tmp_path: Path) -> None:
    db, orch, _, _, track = _seeded(tmp_path)
    job_id = _running_job(db, track.uuid_id)
    run(db, "DELETE FROM tracks WHERE uuid_id = ?", (track.uuid_id,))

    got = must(_run(orch, db, job_id))

    assert (got["status"], got["error_text"], got["retryable"]) == (
        "failed",
        conv_mod.TRACK_GONE_ERROR,
        0,
    )


def test_a_library_folder_that_cannot_be_entered_cannot_be_retried(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, orch, _, _, track = _seeded(tmp_path)
    job_id = _running_job(db, track.uuid_id)
    monkeypatch.setattr(
        "app.services.conversion.folder_entry_refusal",
        lambda root: PermissionError(errno.EACCES, "Permission denied"),
    )

    got = must(_run(orch, db, job_id))

    assert (got["error_text"], got["retryable"]) == (PERMISSION_SENTENCE, 0)


def test_a_library_folder_outside_the_music_folder_cannot_be_retried(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, orch, _, _, track = _seeded(tmp_path)
    job_id = _running_job(db, track.uuid_id)

    def escapes(*args: object, **kwargs: object) -> NoReturn:
        raise PathEscapesRoot("p")

    monkeypatch.setattr("app.services.conversion.library_root", escapes)

    got = must(_run(orch, db, job_id))

    assert (got["error_text"], got["retryable"]) == (conv_mod.LIBRARY_FOLDER_ERROR, 0)


def test_a_request_the_server_cannot_meet_cannot_be_retried(tmp_path: Path) -> None:
    db, orch, _, _, track = _seeded(tmp_path)
    job_id = _running_job(db, track.uuid_id)
    orch.available_encoders = frozenset({"mp3"})

    got = must(_run(orch, db, job_id))

    assert got["error_text"] == "The server cannot convert to aac, so the track was not converted."
    assert got["retryable"] == 0


def test_a_destination_outside_the_library_cannot_be_retried(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, orch, _, _source, track = _seeded(tmp_path)
    job_id = _running_job(db, track.uuid_id)
    monkeypatch.setattr(
        "app.services.conversion._resolve_dest", lambda *a, **k: tmp_path.parent / "elsewhere.m4a"
    )

    got = must(_run(orch, db, job_id))

    assert (got["error_text"], got["retryable"]) == (conv_mod.DESTINATION_OUTSIDE_ERROR, 0)


def test_a_missing_master_cannot_be_retried(tmp_path: Path) -> None:
    db, orch, _, source, track = _seeded(tmp_path)
    job_id = _running_job(db, track.uuid_id)
    source.unlink()

    got = must(_run(orch, db, job_id))

    assert (got["error_text"], got["retryable"]) == (conv_mod.MASTER_MISSING_ERROR, 0)


def test_a_damaged_original_cannot_be_retried(tmp_path: Path) -> None:
    _, orch, _, source, track = _seeded(tmp_path, codec="wav")
    orch.check_strict_decode = lambda *a, **k: conv_mod.audio_identity.REASON_DECODE_ERROR

    with pytest.raises(ConversionFailed) as failure:
        orch._check_source_decodes(_lib(orch), track.uuid_id, source, 1, "wav", object())

    assert str(failure.value) == conv_mod.SOURCE_DAMAGED_ERROR
    assert failure.value.retryable is False


def _exact(digest: str) -> ExactAudioHash:
    return ExactAudioHash(
        kind=KIND_PCM, digest=digest, sample_rate_hz=44100, channels=2, bits_per_sample=16
    )


@pytest.mark.parametrize("stored", [False, True])
def test_a_converted_copy_with_other_audio_cannot_be_retried(tmp_path: Path, stored: bool) -> None:
    _, orch, _, source, track = _seeded(tmp_path)
    orch.compute_identity = lambda *a, **k: AudioIdentity(
        exact=_exact("a"), tool_versions=None, computed_at=0
    )
    generation = orch._generation(_lib(orch), track.uuid_id)
    side = _SourceSide(_exact("a"), generation, stored, source, "flac")
    converted = AudioIdentity(exact=_exact("b"), tool_versions=None, computed_at=0)

    with pytest.raises(ConversionFailed) as failure:
        orch._verify_lossless(_lib(orch), track.uuid_id, 1, side, converted, object())

    assert str(failure.value) == conv_mod.AUDIO_MISMATCH_ERROR
    assert failure.value.retryable is False


class _RefusingDatabase:
    """Refuses every failure write and records what it was asked to store."""

    def __init__(self) -> None:
        self.calls = []

    def mark_conversion_job_failed(self, *args: object, **kwargs: object) -> NoReturn:
        self.calls.append((args, kwargs))
        raise sqlite3.OperationalError("refused")


@pytest.mark.parametrize(
    "kept, expected",
    [
        ((conv_mod.TRACK_GONE_ERROR, False), (conv_mod.TRACK_GONE_ERROR, False)),
        (None, (conv_mod.CONVERSION_FAILED_ERROR, True)),
    ],
)
def test_the_second_write_and_the_kept_failure_carry_the_first_flag(
    tmp_path: Path, kept: tuple[str, bool] | None, expected: tuple[str, bool]
) -> None:
    _, orch, _ = _make_orchestrator(tmp_path)
    refusing = _RefusingDatabase()
    orch.database = refusing
    kept_failures = []
    orch.waiting_work = type(
        "W",
        (),
        {
            "wait": lambda self, key, a, b, fn: kept_failures.append(fn),
            "forget": lambda self, key: None,
        },
    )()
    if kept is not None:
        orch._refused_texts[7] = kept

    orch._run_failed({"id": 7, "owner_id": 3}, RuntimeError("x"))

    ((args, kwargs),) = refusing.calls
    assert (args[1], kwargs["retryable"]) == expected
    [failure] = kept_failures
    failure()
    assert (refusing.calls[-1][0][1], refusing.calls[-1][1]["retryable"]) == expected


def test_a_kept_failure_writes_its_flag(tmp_path: Path) -> None:
    db = make(tmp_path)
    ann = user(db, "ann")
    job_id = job(db, ann, status="running")
    forgotten = []
    waiting = type("W", (WaitingWork,), {"forget": lambda self, key: forgotten.append(key)})()

    _KeptFailure(db, waiting, job_id, ann, "x", False)()

    assert _flag(db, job_id) == 0
    assert forgotten


class _RecordingLibrary:
    def __init__(self) -> None:
        self.calls = []

    def undo_inplace_conversion(self, *args: object, **kwargs: object) -> None:
        self.calls.append(("undo", args, kwargs))
        return

    def mark_conversion_job_failed(self, *args: object, **kwargs: object) -> bool:
        self.calls.append(("failed", args, kwargs))
        return True


def test_a_refused_swap_can_be_retried_and_one_kept_for_the_next_start_cannot(
    tmp_path: Path,
) -> None:
    _, orch, _, _, track = _seeded(tmp_path)
    staged = tmp_path / "staged.m4a"
    staged.write_bytes(b"s")
    library = _RecordingLibrary()

    orch._undo_refused_swap(
        library, 5, track.uuid_id, 9, track, staged, original_in_place=True, original_size=4
    )

    (_, _undo_args, undo_kw), (_, failed_args, failed_kw) = library.calls
    undo = undo_kw["undo"]
    assert (undo.error_text, undo.retryable) == (conv_mod.SWAP_REFUSED_ERROR, True)
    assert (failed_args[1], failed_kw["retryable"]) == (conv_mod.SWAP_PENDING_ERROR, False)


def test_a_job_interrupted_by_a_restart_can_be_retried(tmp_path: Path) -> None:
    db = make(tmp_path)
    ann = user(db, "ann")
    job_id = job(db, ann, status="running")

    reconcile_conversion_jobs(db, tmp_path / "staging")

    assert _flag(db, job_id) == 1


# ── start-up recovery's texts ────────────────────────────────────────────────


@pytest.mark.parametrize(
    "text, stored",
    [
        (journal_settle.TRACK_CHANGED_TEXT, 1),
        (journal_settle.SWAP_LOST_TEXT, 1),
        (journal_settle.SWAP_UNPROVEN_TEXT, 0),
        (None, None),
    ],
)
def test_a_settled_swap_says_whether_a_retry_can_help(
    tmp_path: Path, text: str | None, stored: int | None
) -> None:
    db = make(tmp_path)
    ann = user(db, "ann")
    job_id = job(db, ann, status="done")
    _set_flag(db, job_id, 1 if stored is None else 1 - stored)
    uuid = run(db, "SELECT uuid_id FROM conversion_jobs WHERE id = ?", (job_id,))[0]["uuid_id"]
    entry = {
        "intent": "convert",
        "uuid_id": uuid,
        "owner_id": ann,
        "temp_path": f"/staging/{uuid}.{job_id}.tagged.m4a",
    }

    journal_settle.end_swap_job(db, entry, text)

    assert _flag(db, job_id) == stored


def test_every_text_start_up_recovery_stores_has_a_flag() -> None:
    assert journal_settle.SWAP_TEXT_RETRYABLE == {
        journal_settle.TRACK_CHANGED_TEXT: True,
        journal_settle.SWAP_LOST_TEXT: True,
        journal_settle.SWAP_UNPROVEN_TEXT: False,
    }


# ── the answer ───────────────────────────────────────────────────────────────


@pytest.mark.parametrize("stored, answered", [(1, True), (0, False), (None, None)])
def test_the_answer_says_yes_no_or_unknown(
    tmp_path: Path, stored: int | None, answered: bool | None
) -> None:
    db = make(tmp_path)
    ann = user(db, "ann")
    job_id = job(db, ann, status="failed")
    _set_flag(db, job_id, stored)

    body = _job_to_response(must(db.get_conversion_job(job_id, owner_id=ann))).model_dump()

    assert body["retryable"] is answered
