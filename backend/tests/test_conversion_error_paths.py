"""A conversion job's ``error_text`` is read by clients (``GET /jobs``) and never
carries a server path. The conversion's log lines carry none either (no path, no
ffmpeg error text, which names files and tags); the job and the codec say what
failed."""

import contextlib
import errno
import inspect
import logging
import os
import pathlib
import sqlite3
from collections.abc import Callable, Hashable, Iterable, Iterator
from pathlib import Path
from types import SimpleNamespace
from typing import Any, NoReturn

import httpx
import pytest

import app.services.conversion as conv_mod
import tests.conversion_fixtures as conv
from app.core import permission_refusal
from app.core.disk_full import DISK_FULL_CATEGORY
from app.database import ANY_OWNER
from app.database.deletion import TrackPendingDeletion
from app.library import Library
from app.models import Track, TrackMetaData
from app.services import file_ops, master_replace, transcoder
from app.services.audio_identity import ExactUnavailable
from app.services.ffmpeg_runner import FfmpegError
from app.services.journal_settle import TRACK_CHANGED_TEXT, reconcile_journal
from app.services.metadata import TagReadbackError, TagWriteError, write_metadata_tags
from app.services.path_sanitize import PathEscapesRoot
from app.services.recovery_audio import PROBE_OK, AudioReading
from app.services.transcoder import TranscodeResult, transcode
from app.services.waiting_work import RoomNeeded, WaitingWork
from tests.conftest import AppClient, OpenAppClient, bearer
from tests.database_fixtures import OwnedTestDatabase
from tests.rows import must
from tests.sqlite_helpers import table_count
from tests.tool_call_capture import bound_to

# conversion.py's text for a converted master its move could not place.
PLACEMENT_FAILED = (
    "Conversion stopped: the converted file could not be put in place, so the original was kept."
)


@pytest.fixture(autouse=True)
def _no_identity_tool(
    request: pytest.FixtureRequest, monkeypatch: pytest.MonkeyPatch
) -> Iterator[None]:
    """A test of this file not marked as needing ffmpeg starts no tool of the
    audio identity. The identity never raises, so a refused call would pass
    unseen: each call is counted and fails the test at its end."""
    if request.node.get_closest_marker("requires_ffmpeg") is not None:
        yield
        return
    from app.services import audio_identity

    started = []

    def refused(cmd: list[str], *a: object, **k: object) -> NoReturn:
        started.append(cmd[0])
        raise AssertionError("a real tool was started")

    monkeypatch.setattr(audio_identity, "run_capture", refused)
    yield
    assert started == []


def _assert_pathless(text: str, tmp_path: Path) -> None:
    assert text, "a failed job names a reason"
    assert str(tmp_path) not in text, text
    assert "song." not in text, text  # no file name either


CONVERSION_LOGGER = "app.services.conversion"


def _assert_log_pathless(caplog: pytest.LogCaptureFixture, tmp_path: Path) -> None:
    lines = [r.getMessage() for r in caplog.records if r.name == CONVERSION_LOGGER]
    assert lines, "the failure is logged"
    for line in lines:
        assert str(tmp_path) not in line, line
        assert "song." not in line, line


def test_ffmpeg_stderr_naming_the_source_is_not_stored(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    db, _orch, coordinator, source, job_id = _stubbed_job(tmp_path, monkeypatch)
    stderr = f"{source}: Invalid data found when processing input"
    monkeypatch.setattr(
        conv_mod,
        "transcode",
        bound_to(transcode)(lambda *a, **k: TranscodeResult(ok=False, stderr=stderr)),
    )

    with caplog.at_level(logging.INFO):
        conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert job["status"] == "failed"
    _assert_pathless(job["error_text"], tmp_path)
    # ffmpeg's text names files and tags; it stays in TranscodeResult.stderr.
    assert stderr not in caplog.text
    _assert_log_pathless(caplog, tmp_path)
    assert f"conversion job {job_id}: transcode to aac failed" in [
        r.getMessage() for r in caplog.records if r.name == CONVERSION_LOGGER
    ]


def test_a_tag_write_failure_naming_a_path_is_not_stored(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, _orch, coordinator, _source, job_id = _stubbed_job(tmp_path, monkeypatch)

    @bound_to(write_metadata_tags)
    def failing_writer(src: Path, dest: Path, *a: object, **k: object) -> NoReturn:
        raise TagWriteError(f"ffmpeg exited 1: {dest}: Permission denied")

    monkeypatch.setattr(conv_mod, "write_metadata_tags", failing_writer)

    conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert job["status"] == "failed"
    _assert_pathless(job["error_text"], tmp_path)


def test_a_failed_placement_does_not_store_the_destination(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    db, _orch, coordinator, source, job_id = _stubbed_job(tmp_path, monkeypatch)
    refused = []

    def refuse(*a: object, **k: object) -> file_ops.MoveResult:
        inspect.signature(file_ops.move_file).bind(*a, **k)  # the real helper's signature
        refused.append(True)
        return file_ops.MoveResult(moved=False)

    monkeypatch.setattr(master_replace, "move_file", refuse)

    with caplog.at_level(logging.INFO):
        conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert job["status"] == "failed"
    assert refused == [True]
    assert job["error_text"] == PLACEMENT_FAILED  # the refused move's own branch
    _assert_pathless(job["error_text"], tmp_path)
    _assert_log_pathless(caplog, tmp_path)
    assert source.exists()


def test_a_failed_post_conversion_probe_does_not_store_the_temp_path(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    db, _orch, coordinator, _source, job_id = _stubbed_job(tmp_path, monkeypatch)
    real_probe: Callable[..., dict | None] = conv_mod.ffprobe_for_metadata

    def probe(path: Path, *a: object, **k: object) -> dict | None:
        return None if ".tagged." in str(path) else real_probe(path, *a, **k)

    monkeypatch.setattr(conv_mod, "ffprobe_for_metadata", probe)

    with caplog.at_level(logging.INFO):
        conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert job["status"] == "failed"
    _assert_pathless(job["error_text"], tmp_path)
    _assert_log_pathless(caplog, tmp_path)


def test_an_unexpected_os_error_naming_a_path_is_not_stored(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    db, _orch, coordinator, source, job_id = _stubbed_job(tmp_path, monkeypatch)

    def boom(*a: object, **k: object) -> NoReturn:
        raise OSError(errno.EACCES, "Permission denied", str(source))

    monkeypatch.setattr(db, "complete_conversion_job", boom)

    with caplog.at_level(logging.INFO):
        conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert job["status"] == "failed"
    _assert_pathless(job["error_text"], tmp_path)
    _assert_log_pathless(caplog, tmp_path)
    assert "conversion job failed: PermissionError" in caplog.text
    # The class name is for the server's log only: a person reads one plain sentence.
    assert job["error_text"] == "The conversion failed. The original was kept."
    assert source.exists()


def test_a_master_outside_its_owners_root_is_refused_without_paths(tmp_path: Path) -> None:
    db, orch, coordinator = conv._make_orchestrator(tmp_path)
    outside = tmp_path / "elsewhere" / "song.flac"
    outside.parent.mkdir()
    outside.write_bytes(b"x")
    track = conv._add_track(db, outside, codec="flac")
    job_id = orch.enqueue(conv._lib(orch), track.uuid_id, "aac", 192, track.revision)

    conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert job["status"] == "failed"
    _assert_pathless(job["error_text"], tmp_path)


def test_a_target_path_taken_while_the_job_runs_logs_no_path(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    db, orch, coordinator = conv._make_orchestrator(tmp_path)
    source = conv._root(tmp_path) / "song.flac"
    source.write_bytes(b"fake")
    track = conv._add_track(db, source, codec="flac")
    job_id = orch.enqueue(conv._lib(orch), track.uuid_id, "mp3", 320, track.revision)
    (conv._root(tmp_path) / "song.mp3").write_bytes(b"someone else")

    with caplog.at_level(logging.INFO):
        conv._run_submitted(coordinator)

    assert must(db.get_conversion_job(job_id))["status"] == "failed"
    assert "conversion job failed: TargetPathTaken" not in caplog.text  # a named failure
    assert str(tmp_path) not in caplog.text
    assert "song." not in caplog.text


TARGET_FILE_TAKEN = (
    "A file already exists where the converted file would go, so the track was not converted."
)
TARGET_TRACK_TAKEN = (
    "Another track is recorded where the converted file would go, so the track was not converted."
)


def test_a_file_placed_at_the_target_while_the_job_waits_says_a_file_exists(tmp_path: Path) -> None:
    db, orch, coordinator = conv._make_orchestrator(tmp_path)
    source = conv._root(tmp_path) / "song.flac"
    source.write_bytes(b"fake")
    track = conv._add_track(db, source, codec="flac")
    job_id = orch.enqueue(conv._lib(orch), track.uuid_id, "mp3", 320, track.revision)
    (conv._root(tmp_path) / "song.mp3").write_bytes(b"someone else")

    conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"], job["retryable"]) == ("failed", TARGET_FILE_TAKEN, 0)


def test_a_move_refused_because_another_track_has_the_path_says_so_without_a_retry(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, _orch, coordinator, _source, job_id = _stubbed_job(tmp_path, monkeypatch)

    def refuse(*a: object, **k: object) -> NoReturn:
        raise master_replace.MoveRefused(master_replace.MoveRefused.PATH_RECORDED)

    monkeypatch.setattr(conv_mod, "move_to_new_path", refuse)

    conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"], job["retryable"]) == ("failed", TARGET_TRACK_TAKEN, 0)


def test_a_move_refused_with_a_file_at_the_target_says_a_file_exists(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, _orch, coordinator, _source, job_id = _stubbed_job(tmp_path, monkeypatch)

    def refuse(library: Library, uuid_id: str, *, dest: Path, **k: object) -> NoReturn:
        dest.write_bytes(b"someone else")
        raise master_replace.MoveRefused(master_replace.MoveRefused.NOT_PLACED)

    monkeypatch.setattr(conv_mod, "move_to_new_path", refuse)

    conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"], job["retryable"]) == ("failed", TARGET_FILE_TAKEN, 0)


def test_a_move_refused_with_nothing_at_the_target_keeps_the_placement_sentence_and_a_retry(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, _orch, coordinator, _source, job_id = _stubbed_job(tmp_path, monkeypatch)

    def refuse(*a: object, **k: object) -> NoReturn:
        raise master_replace.MoveRefused(master_replace.MoveRefused.NOT_PLACED)

    monkeypatch.setattr(conv_mod, "move_to_new_path", refuse)

    conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"], job["retryable"]) == ("failed", PLACEMENT_FAILED, 1)


@pytest.mark.parametrize("error", [conv_mod.ConversionFailed(), conv_mod.PendingRecovery()])
def test_a_named_failure_without_a_text_shows_no_class_name(error: Exception) -> None:
    """A failure the job has a sentence for carries that sentence; one raised
    without any still reads as a sentence, never as its class name."""
    assert conv_mod.ConversionOrchestrator._job_error_text(error) == (
        "The conversion failed. The original was kept."
    )


# A job's text is shown to a person after "Failed: ". No text may carry a Python
# value ("None", a list in brackets), a class name, an id or a path.
PLAIN_FAILURE = "The conversion failed. The original was kept."


@pytest.mark.parametrize(
    "read_as, logged",
    [(None, "nothing readable"), ("mp3", "mp3")],
    ids=["no audio could be read", "another codec"],
)
def test_a_converted_file_that_is_not_the_requested_codec_fails_with_the_plain_text(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    read_as: str | None,
    logged: str,
) -> None:
    """What the converted file reads as goes to the log; the job says one plain
    sentence."""
    from types import SimpleNamespace

    staged = tmp_path / "u.1.tagged.m4a"
    staged.write_bytes(b"x")
    monkeypatch.setattr(conv_mod, "ffprobe_for_metadata", lambda path: {"streams": []})
    monkeypatch.setattr(
        conv_mod,
        "build_track_metadata",
        lambda raw: None if read_as is None else SimpleNamespace(codec=read_as),
    )

    with caplog.at_level(logging.WARNING), pytest.raises(conv_mod.ConversionFailed) as failure:
        conv_mod._probe_intrinsic_fields(staged, "aac")

    assert conv_mod.ConversionOrchestrator._job_error_text(failure.value) == PLAIN_FAILURE
    lines = [r.getMessage() for r in caplog.records if r.name == CONVERSION_LOGGER]
    assert lines == [f"the converted file reads as {logged}, not as aac"]
    _assert_log_pathless(caplog, tmp_path)


def test_a_job_whose_converted_file_cannot_be_read_as_audio_says_the_plain_sentence(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, _orch, coordinator, source, job_id = _stubbed_job(tmp_path, monkeypatch)
    original = source.read_bytes()
    monkeypatch.setattr(conv_mod, "build_track_metadata", lambda raw: None)

    conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"]) == ("failed", PLAIN_FAILURE)
    assert source.read_bytes() == original


def test_a_queued_job_whose_bitrate_is_no_longer_offered_fails_in_plain_words(
    tmp_path: Path,
) -> None:
    """The refusal a request gets (422) is stored as the job's text when the
    job meets it only when it runs: no Python list in it."""
    db, orch, coordinator = conv._make_orchestrator(tmp_path)
    source = conv._root(tmp_path) / "song.flac"
    source.write_bytes(b"fake")
    track = conv._add_track(db, source, codec="flac")
    job_id = orch.enqueue(conv._lib(orch), track.uuid_id, "mp3", 320, track.revision)
    with db._connection(commit=True) as conn:
        conn.execute("UPDATE conversion_jobs SET target_bitrate = 96 WHERE id = ?", (job_id,))

    conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"]) == (
        "failed",
        "Converting to mp3 needs a target bitrate of 320, 256, 192 or 128 kbps, "
        "so the track was not converted.",
    )
    assert source.read_bytes() == b"fake"


DISK_FULL_TEXT = "The server's disk is full. The conversion stopped and the original was kept."


def _assert_stopped_for_a_full_disk(
    tmp_path: Path,
    db: OwnedTestDatabase,
    job_id: int,
    source: Path,
    original: bytes,
    track: Track,
) -> None:
    job = must(db.get_conversion_job(job_id))
    assert job["status"] == "failed"
    assert job["error_text"] == DISK_FULL_TEXT
    assert conv_mod.CONVERSION_DISK_FULL_ERROR == DISK_FULL_TEXT
    conv._assert_track_untouched(db, track, source, original)
    assert conv._staging_files(tmp_path) == []


def _flac_job_with_original(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> tuple[OwnedTestDatabase, conv._FakeCoordinator, Path, int, bytes, Track]:
    db, _orch, coordinator, source, job_id = _stubbed_job(tmp_path, monkeypatch)
    return (
        db,
        coordinator,
        source,
        job_id,
        source.read_bytes(),
        must(db.get_track_by_uuid(must(db.get_conversion_job(job_id))["uuid_id"])),
    )


def test_a_transcode_that_meets_a_full_disk_reads_the_disk_full_text(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, coordinator, source, job_id, original, track = _flac_job_with_original(
        tmp_path, monkeypatch
    )

    def full(cmd: list[str], output_path: Path, timeout: float, **kwargs: object) -> NoReturn:
        raise FfmpegError(
            "ffmpeg exited 1: No space left on device",
            "No space left on device",
            category=DISK_FULL_CATEGORY,
        )

    monkeypatch.setattr(transcoder, "run_ffmpeg", full)
    monkeypatch.setattr(conv_mod, "transcode", transcode)  # the real mapping of the runner's error

    conv._run_submitted(coordinator)

    _assert_stopped_for_a_full_disk(tmp_path, db, job_id, source, original, track)


def test_a_failed_transcode_result_that_says_no_space_reads_the_disk_full_text(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, coordinator, source, job_id, original, track = _flac_job_with_original(
        tmp_path, monkeypatch
    )
    monkeypatch.setattr(
        conv_mod,
        "transcode",
        bound_to(transcode)(
            lambda *a, **k: TranscodeResult(ok=False, stderr="x: No space left on device")
        ),
    )

    conv._run_submitted(coordinator)

    _assert_stopped_for_a_full_disk(tmp_path, db, job_id, source, original, track)


def test_a_tag_write_that_meets_a_full_disk_reads_the_disk_full_text(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, coordinator, source, job_id, original, track = _flac_job_with_original(
        tmp_path, monkeypatch
    )

    @bound_to(write_metadata_tags)
    def full(src: Path, dest: Path, *a: object, **k: object) -> NoReturn:
        try:
            raise FfmpegError(
                "ffmpeg exited 1", "No space left on device", category=DISK_FULL_CATEGORY
            )
        except FfmpegError as error:
            raise TagWriteError("tag write failed") from error

    monkeypatch.setattr(conv_mod, "write_metadata_tags", full)

    conv._run_submitted(coordinator)

    _assert_stopped_for_a_full_disk(tmp_path, db, job_id, source, original, track)


def test_a_commit_that_meets_a_full_database_disk_reads_the_disk_full_text(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, coordinator, source, job_id, original, track = _flac_job_with_original(
        tmp_path, monkeypatch
    )

    def full(*a: object, **k: object) -> NoReturn:
        raise sqlite3.OperationalError("database or disk is full")

    monkeypatch.setattr(db, "complete_conversion_job", full)

    conv._run_submitted(coordinator)

    _assert_stopped_for_a_full_disk(tmp_path, db, job_id, source, original, track)


def test_a_flush_of_the_tagged_copy_that_meets_a_full_disk_reads_the_disk_full_text(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, coordinator, source, job_id, original, track = _flac_job_with_original(
        tmp_path, monkeypatch
    )
    flushed = []

    def full(path: Path) -> NoReturn:
        flushed.append(path)
        raise OSError(errno.ENOSPC, "No space left on device")

    monkeypatch.setattr(conv_mod, "fsync_file", full)

    conv._run_submitted(coordinator)

    assert len(flushed) == 1
    _assert_stopped_for_a_full_disk(tmp_path, db, job_id, source, original, track)
    assert table_count(db.context.database_path, "storage_reservations") == 0


def _read_as_the_converted_aac(path: Path) -> AudioReading:
    """What recovery reads of the converted marker file: the aac the stubbed job
    committed, with one fixed exact answer."""
    return AudioReading(
        PROBE_OK,
        TrackMetaData(codec="aac", bitrate_kbps=192.0, sample_rate_hz=44100, channels=2),
        ExactUnavailable("failed", None),
    )


def _journal_rows(db: OwnedTestDatabase) -> list[dict]:
    return db.list_journal_entries()


def _reservation_count(db: OwnedTestDatabase) -> int:
    return table_count(db.context.database_path, "storage_reservations")


def test_a_relocating_conversion_whose_journal_delete_meets_a_full_disk_still_succeeds(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    db, coordinator, source, job_id, _original, track = _flac_job_with_original(
        tmp_path, monkeypatch
    )
    real_delete = db.delete_journal_entry
    calls = []

    def full(*a: object, **k: object) -> NoReturn:
        calls.append(a)
        raise sqlite3.OperationalError("database or disk is full")

    monkeypatch.setattr(db, "delete_journal_entry", full)

    conv._run_submitted(coordinator)

    converted = source.with_suffix(".m4a")
    assert len(calls) == 1, "the settle must ask to delete the journal row exactly once"
    # Kept and logged by the settle, not raised out of it as a failed job.
    messages = [r.getMessage() for r in caplog.records]
    assert any(m.startswith("journal row kept for ") for m in messages), messages
    assert not any("conversion job failed" in m for m in messages), messages
    job = must(db.get_conversion_job(job_id))
    assert job["status"] == "done", job
    after = must(db.get_track_by_uuid(must(track).uuid_id))
    assert after.file_path == converted
    assert after.metadata.codec == "aac"
    assert after.revision > must(track).revision
    assert converted.is_file() and converted.stat().st_size > 0
    assert not source.exists()
    rows = _journal_rows(db)
    assert len(rows) == 1 and rows[0]["intent"] == "convert"
    assert conv._staging_files(tmp_path) == []
    assert _reservation_count(db) == 0

    # What start-up recovery does with the kept row: clears it, track unchanged.
    monkeypatch.setattr(db, "delete_journal_entry", real_delete)
    converted_bytes = converted.read_bytes()
    reconcile_journal(db, tmp_path, read_audio=_read_as_the_converted_aac)

    assert _journal_rows(db) == []
    settled = must(db.get_track_by_uuid(must(track).uuid_id))
    assert settled.file_path == after.file_path
    assert settled.revision == after.revision
    assert settled.metadata.codec == after.metadata.codec
    assert converted.read_bytes() == converted_bytes
    assert not source.exists()
    assert conv._staging_files(tmp_path) == []
    assert _reservation_count(db) == 0


def test_a_relocating_conversion_whose_journal_delete_meets_a_busy_database_behaves_as_before(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, coordinator, source, job_id, _original, track = _flac_job_with_original(
        tmp_path, monkeypatch
    )

    def busy(*a: object, **k: object) -> NoReturn:
        raise sqlite3.OperationalError("database is locked")

    monkeypatch.setattr(db, "delete_journal_entry", busy)

    conv._run_submitted(coordinator)

    # A busy database is not a full disk: the error still leaves the settle (it is
    # logged as a failed job), but the commit already happened, so the job stays
    # done with its new values, and the journal row is kept for the next start.
    job = must(db.get_conversion_job(job_id))
    assert job["status"] == "done", job
    assert job["error_text"] is None
    converted = source.with_suffix(".m4a")
    assert must(db.get_track_by_uuid(must(track).uuid_id)).file_path == converted
    assert converted.is_file()
    rows = _journal_rows(db)
    assert len(rows) == 1 and rows[0]["intent"] == "convert"
    assert conv._staging_files(tmp_path) == []
    assert _reservation_count(db) == 0


# The texts a person reads in the conversions list: whole sentences, no path.
DELETING_TEXT = "This track is being deleted, so it was not converted."
MASTER_MISSING_TEXT = "The track's file is missing on the server, so it was not converted."
OUTSIDE_LIBRARY_TEXT = "This track's file is outside the library folder, so it was not converted."
TRACK_CHANGED_SENTENCE = (
    "The track changed after the conversion was asked for. The original was kept."
)


def _assert_whole_sentence(text: str) -> None:
    assert text[0].isupper(), text
    assert text.endswith("."), text
    assert "/" not in text, text


@pytest.mark.parametrize(
    "error, expected",
    [
        (TrackPendingDeletion("some-uuid"), DELETING_TEXT),
        (conv_mod.MasterNotFound("/srv/library/song.flac"), MASTER_MISSING_TEXT),
        (PathEscapesRoot("/srv/elsewhere/song.flac"), OUTSIDE_LIBRARY_TEXT),
    ],
)
def test_a_named_failure_is_stored_as_a_whole_sentence_without_a_path(
    error: Exception, expected: str
) -> None:
    text = conv_mod.ConversionOrchestrator._job_error_text(error)

    assert text == expected
    _assert_whole_sentence(text)


def test_the_track_changed_text_is_a_whole_sentence_kept_equal_in_both_modules() -> None:
    assert conv_mod.TRACK_CHANGED_ERROR == TRACK_CHANGED_SENTENCE
    assert TRACK_CHANGED_TEXT == conv_mod.TRACK_CHANGED_ERROR
    _assert_whole_sentence(TRACK_CHANGED_SENTENCE)


def test_a_failed_transcode_is_stored_as_the_conversion_failed_sentence(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, orch, coordinator = conv._make_orchestrator(tmp_path)
    source = conv._root(tmp_path) / "song.flac"
    source.write_bytes(b"fake")
    track = conv._add_track(db, source, codec="flac")
    job_id = orch.enqueue(conv._lib(orch), track.uuid_id, "aac", 192, track.revision)
    monkeypatch.setattr(
        conv_mod,
        "transcode",
        bound_to(transcode)(lambda *a, **k: TranscodeResult(ok=False, stderr="boom")),
    )

    conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"]) == ("failed", conv_mod.CONVERSION_FAILED_ERROR)
    _assert_whole_sentence(job["error_text"])


# Every text a conversion job can store is a whole sentence (a person reads it as
# it is): a capital letter, a full stop, no path.
PROBE_FAILED_TEXT = (
    "Conversion stopped: the converted file could not be read after it was written, "
    "so the original was kept."
)
TAG_WRITE_FAILED_TEXT = (
    "Conversion stopped: the tags could not be written to the converted file, "
    "so the original was kept."
)
WRITE_FAILED_TEXT = (
    "Conversion stopped: the converted file could not be written to disk, so the original was kept."
)
PLACEMENT_FAILED_TEXT = (
    "Conversion stopped: the converted file could not be put in place, so the original was kept."
)
UNFINISHED_OPERATION_TEXT = (
    "This track had an unfinished file operation that the server had not settled "
    "when the conversion ran, so it was not converted."
)
TRACK_GONE_TEXT = "This track no longer exists, so it was not converted."
DESTINATION_OUTSIDE_TEXT = (
    "The place the converted file would go is outside the library folder, "
    "so the track was not converted."
)
LIBRARY_FOLDER_TEXT = "This account's library folder is not usable, so the track was not converted."


def _is_whole_sentence(text: str) -> bool:
    return text[:1].isupper() and text.endswith(".")


def test_no_text_constant_a_conversion_job_stores_is_a_fragment() -> None:
    from app.services import journal_settle

    names = []
    for module in (conv_mod, journal_settle):
        for name, value in vars(module).items():
            if name.endswith(("_ERROR", "_TEXT")) and isinstance(value, str):
                names.append(f"{module.__name__}.{name}")
                assert _is_whole_sentence(value), (name, value)
    # These constants are among them: deleting one must fail this test.
    for expected in (
        "PROBE_FAILED_ERROR",
        "TAG_WRITE_FAILED_ERROR",
        "WRITE_FAILED_ERROR",
        "PLACEMENT_FAILED_ERROR",
        "UNFINISHED_OPERATION_ERROR",
        "TRACK_GONE_ERROR",
        "DESTINATION_OUTSIDE_ERROR",
        "LIBRARY_FOLDER_ERROR",
        "INTERRUPTED_ERROR",
    ):
        assert f"app.services.conversion.{expected}" in names
    assert "app.services.journal_settle.SWAP_UNPROVEN_TEXT" in names


def test_the_texts_a_restart_and_a_master_that_could_not_be_confirmed_say() -> None:
    from app.services import journal_settle

    assert conv_mod.INTERRUPTED_ERROR == "Interrupted by a server restart."
    assert journal_settle.SWAP_UNPROVEN_TEXT == (
        "The server could not confirm whether the converted file was put in place, "
        "so it cannot say which file the track has now."
    )


def _stubbed_job(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> tuple[OwnedTestDatabase, conv_mod.ConversionOrchestrator, conv._FakeCoordinator, Path, int]:
    """A queued conversion whose tools are stand-ins at our own boundary: the
    transcode writes a small output file, the tag writer copies it, the probe
    reads every file as the converted aac, the audio identity of the converted
    copy is a failed one. No real ffmpeg or ffprobe starts."""
    from types import SimpleNamespace

    from app.services.audio_identity import AudioIdentity, ExactUnavailable

    db, orch, coordinator = conv._make_orchestrator(tmp_path)
    orch.compute_identity = lambda *a, **k: AudioIdentity(
        exact=ExactUnavailable("failed", None), tool_versions=None, computed_at=0
    )
    source = conv._root(tmp_path) / "song.flac"
    source.write_bytes(b"fake")
    track = conv._add_track(db, source, codec="flac")
    job_id = orch.enqueue(conv._lib(orch), track.uuid_id, "aac", 192, track.revision)

    def converted(src: Path, dest: Path, *a: object, **k: object) -> TranscodeResult:
        dest.write_bytes(b"converted")
        return TranscodeResult(ok=True)

    @bound_to(write_metadata_tags)
    def tagged(src: Path, dest: Path, *a: object, **k: object) -> None:
        dest.write_bytes(src.read_bytes())

    monkeypatch.setattr(conv_mod, "transcode", bound_to(transcode)(converted))
    monkeypatch.setattr(conv_mod, "write_metadata_tags", tagged)
    monkeypatch.setattr(conv_mod, "ffprobe_for_metadata", lambda path, *a, **k: {"streams": []})
    monkeypatch.setattr(
        conv_mod,
        "build_track_metadata",
        lambda raw: SimpleNamespace(
            codec="aac", bitrate_kbps=192.0, sample_rate_hz=44100, channels=2
        ),
    )
    return db, orch, coordinator, source, job_id


def test_a_failed_probe_of_the_converted_file_is_stored_as_a_sentence(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, _orch, coordinator, _source, job_id = _stubbed_job(tmp_path, monkeypatch)
    monkeypatch.setattr(
        conv_mod,
        "ffprobe_for_metadata",
        lambda path, *a, **k: None if ".tagged." in str(path) else {"streams": []},
    )

    conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"]) == ("failed", PROBE_FAILED_TEXT)


def test_a_failed_tag_write_is_stored_as_a_sentence(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, _orch, coordinator, _source, job_id = _stubbed_job(tmp_path, monkeypatch)

    @bound_to(write_metadata_tags)
    def failing_writer(src: Path, dest: Path, *a: object, **k: object) -> NoReturn:
        raise TagWriteError("tag write failed")

    monkeypatch.setattr(conv_mod, "write_metadata_tags", failing_writer)

    conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"]) == ("failed", TAG_WRITE_FAILED_TEXT)


def test_a_tag_write_whose_read_back_failed_is_stored_as_the_probe_sentence(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The tags were written; it is the read-back of the written copy that failed,
    so the sentence says the converted file could not be read, not that the tags
    could not be written."""
    db, _orch, coordinator, _source, job_id = _stubbed_job(tmp_path, monkeypatch)

    @bound_to(write_metadata_tags)
    def unreadable_writer(src: Path, dest: Path, *a: object, **k: object) -> NoReturn:
        raise TagReadbackError("re-probe of written file failed")

    monkeypatch.setattr(conv_mod, "write_metadata_tags", unreadable_writer)

    conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"]) == ("failed", PROBE_FAILED_TEXT)


def test_a_read_back_that_finds_nothing_raises_the_read_back_error(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    from app.services import metadata

    def written(
        cmd: list[str], output_path: Path, timeout: float, *, options: object = None
    ) -> None:
        output_path.write_bytes(b"written")

    monkeypatch.setattr(metadata, "run_ffmpeg", written)
    monkeypatch.setattr(metadata, "ffprobe_for_metadata", lambda *a, **k: None)
    source = tmp_path / "a.flac"
    source.write_bytes(b"source")
    dest = tmp_path / "b.flac"

    with pytest.raises(TagReadbackError) as failure:
        write_metadata_tags(source, dest, {"title": "New"})

    assert isinstance(failure.value, TagWriteError)  # every caller of the writer still catches it
    assert not dest.exists()


def test_a_flush_that_fails_for_another_reason_is_stored_as_a_sentence(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, _orch, coordinator, _source, job_id = _stubbed_job(tmp_path, monkeypatch)

    def failing(path: Path) -> NoReturn:
        raise OSError(errno.EIO, "Input/output error")

    monkeypatch.setattr(conv_mod, "fsync_file", failing)

    conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"]) == ("failed", WRITE_FAILED_TEXT)


def test_a_refused_placement_is_stored_as_a_sentence(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, _orch, coordinator, _source, job_id = _stubbed_job(tmp_path, monkeypatch)
    monkeypatch.setattr(
        master_replace, "move_file", lambda *a, **k: file_ops.MoveResult(moved=False)
    )

    conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"]) == ("failed", PLACEMENT_FAILED_TEXT)


class _WaitingList:
    """Stands in for the list of waiting work: what waits, by key. The test hands
    an entry back itself, as the list's own thread would (no thread, no clock)."""

    def __init__(self) -> None:
        self.entries = {}
        self.waits = []

    def wait(
        self,
        key: Hashable,
        version: Hashable,
        reason: str | Iterable[str] | None,
        hand_back: Callable[[], None],
        room: RoomNeeded | None = None,
        own: str | tuple[str, ...] | None = None,
    ) -> None:
        self.waits.append(key)
        self.entries[key] = hand_back

    def forget(self, key: Hashable, version: Hashable = None) -> None:
        self.entries.pop(key, None)

    def hand_back(self) -> None:
        (hand_back,) = self.entries.values()
        hand_back()


def _refused_failure(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    refusals: int,
    waiting: WaitingWork | _WaitingList | None = None,
) -> SimpleNamespace:
    """A job whose tag write fails, while the database refuses the first
    ``refusals`` writes of its failure (as a lock that outlasts its time-out).
    Every write of the failure is counted: (job, text, bound to 'running')."""
    from types import SimpleNamespace

    db, orch, coordinator, _source, job_id = _stubbed_job(tmp_path, monkeypatch)
    transcodes = []
    real_transcode = conv_mod.transcode
    monkeypatch.setattr(
        conv_mod,
        "transcode",
        bound_to(transcode)(lambda *a, **k: transcodes.append(1) or real_transcode(*a, **k)),
    )

    @bound_to(write_metadata_tags)
    def failing_writer(src: Path, dest: Path, *a: object, **k: object) -> NoReturn:
        raise TagWriteError("tag write failed")

    monkeypatch.setattr(conv_mod, "write_metadata_tags", failing_writer)
    refused = [refusals]
    writes = []
    real_mark = db.mark_conversion_job_failed

    def mark(job: int, text: str, **k: object) -> bool:
        writes.append((job, text, k.get("expect")))
        if refused[0]:
            refused[0] -= 1
            raise sqlite3.OperationalError("database is locked")
        return real_mark(job, text, **k)

    monkeypatch.setattr(db, "mark_conversion_job_failed", mark)
    waiting = _WaitingList() if waiting is None else waiting
    orch.waiting_work = waiting
    now = [100.0]
    orch._clock = lambda: now[0]

    conv._run_submitted(coordinator)
    return SimpleNamespace(
        db=db,
        orch=orch,
        job_id=job_id,
        transcodes=transcodes,
        refused=refused,
        writes=writes,
        waiting=waiting,
        now=now,
    )


def test_a_failure_that_could_not_be_recorded_waits_in_the_list_of_waiting_work(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Both failure writes refused: the job would stay 'running' for good. Its
    failure waits in the list of waiting work, which writes it again on its own
    thread; the pool's clock writes nothing. Its own text, no second transcode."""
    r = _refused_failure(tmp_path, monkeypatch, refusals=2)
    write = (r.job_id, TAG_WRITE_FAILED_TEXT, "running")

    assert r.writes == [write, write]
    assert len(r.waiting.entries) == 1 and r.waiting.waits == list(r.waiting.entries)
    assert r.db.get_conversion_job(r.job_id)["status"] == "running"

    for _ in range(3):  # the pool's clock, long after any retry time, the database free
        r.now[0] += conv_mod.CLAIM_RETRY_MAX_S + 1
        r.orch.on_tick()
    assert r.writes == [write, write]
    assert r.db.get_conversion_job(r.job_id)["status"] == "running"

    r.refused[0] = 1
    r.waiting.hand_back()  # refused again: it waits again, under the same key
    assert r.writes == [write] * 3
    assert len(r.waiting.waits) == 2 and r.waiting.waits[0] == r.waiting.waits[1]
    assert list(r.waiting.entries) == [r.waiting.waits[0]]
    assert r.db.get_conversion_job(r.job_id)["status"] == "running"

    r.waiting.hand_back()

    job = r.db.get_conversion_job(r.job_id)
    assert (job["status"], job["error_text"]) == ("failed", TAG_WRITE_FAILED_TEXT)
    assert r.writes == [write] * 4
    assert r.waiting.entries == {}
    assert r.transcodes == [1]


def test_a_kept_failure_waits_in_the_real_list_and_is_written_at_its_due_time(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The real list of waiting work with a fake clock, its pass called directly:
    the failure waits under the job's key; a pass at the due time with the write
    refused again keeps it waiting (not stuck in flight); the next due pass writes
    the job's own text and the entry is gone."""
    from app.services.waiting_work import LOOK_INTERVAL_S, WaitingWork

    class Clock:
        now = 1000.0

        def __call__(self) -> float:
            return self.now

    clock = Clock()
    real_list = WaitingWork(clock=clock)
    r = _refused_failure(tmp_path, monkeypatch, refusals=2, waiting=real_list)
    write = (r.job_id, TAG_WRITE_FAILED_TEXT, "running")
    key = ("conversion_failure", r.job_id)

    assert r.writes == [write, write]
    assert list(real_list._entries) == [key]
    assert r.db.get_conversion_job(r.job_id)["status"] == "running"

    start = clock.now
    real_list.pass_due(start + LOOK_INTERVAL_S - 1)  # not due yet
    assert r.writes == [write, write]

    r.refused[0] = 1
    clock.now = start + LOOK_INTERVAL_S
    real_list.pass_due(clock.now)  # due: the write is refused again
    assert r.writes == [write] * 3
    assert list(real_list._entries) == [key]
    assert real_list._entries[key].in_flight is False
    assert r.db.get_conversion_job(r.job_id)["status"] == "running"

    real_list.pass_due(clock.now + LOOK_INTERVAL_S - 1)  # waits a full interval again
    assert r.writes == [write] * 3

    clock.now += LOOK_INTERVAL_S
    real_list.pass_due(clock.now)  # due again: the write lands

    job = r.db.get_conversion_job(r.job_id)
    assert (job["status"], job["error_text"]) == ("failed", TAG_WRITE_FAILED_TEXT)
    assert r.writes == [write] * 4
    assert real_list._entries == {}
    real_list.pass_due(clock.now + 5 * LOOK_INTERVAL_S)
    assert r.writes == [write] * 4


def test_a_kept_failure_of_a_job_cancelled_meanwhile_writes_nothing_and_ends_its_wait(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    r = _refused_failure(tmp_path, monkeypatch, refusals=2)
    assert len(r.waiting.entries) == 1
    assert r.orch.cancel(conv._lib(r.orch), r.job_id)

    r.waiting.hand_back()

    job = r.db.get_conversion_job(r.job_id)
    assert (job["status"], job["error_text"]) == ("cancelled", None)
    assert r.waiting.entries == {}


def test_a_failure_whose_first_write_was_refused_keeps_its_own_sentence(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The refusal cleared before the second write: that write stores the reason
    the server knew, not the general sentence, and nothing waits."""
    r = _refused_failure(tmp_path, monkeypatch, refusals=1)

    job = r.db.get_conversion_job(r.job_id)
    assert (job["status"], job["error_text"]) == ("failed", TAG_WRITE_FAILED_TEXT)
    assert r.transcodes == [1]
    assert r.waiting.entries == {}


def _inline_sentences(source: str) -> list[tuple[str, int]]:
    """The ``ConversionFailed(`` and ``PendingRecovery(`` calls of ``source`` with
    a string written anywhere inside their arguments: (name, line)."""
    import ast

    inline = []
    for node in ast.walk(ast.parse(source)):
        if not isinstance(node, ast.Call):
            continue
        func = node.func
        name = func.id if isinstance(func, ast.Name) else getattr(func, "attr", None)
        if name not in ("ConversionFailed", "PendingRecovery"):
            continue
        inline.extend(
            (name, node.lineno)
            for argument in [*node.args, *(k.value for k in node.keywords)]
            if any(
                isinstance(part, ast.JoinedStr)
                or (isinstance(part, ast.Constant) and isinstance(part.value, str))
                for part in ast.walk(argument)
            )
        )
    return inline


@pytest.mark.parametrize(
    "source, flagged",
    [
        ('raise ConversionFailed("written here")', True),
        ('raise ConversionFailed(f"{reason}")', True),
        ('raise PendingRecovery("tag " + "write failed")', True),
        ('raise ConversionFailed(e.text or "fragment")', True),
        ('raise PendingRecovery(uuid_id, message="written here")', True),
        ("raise ConversionFailed(NAMED_ERROR)", False),
        ("raise ConversionFailed(str(e))", False),
    ],
)
def test_the_inline_sentence_scan_finds_a_string_anywhere_in_the_arguments(
    source: str, flagged: bool
) -> None:
    assert bool(_inline_sentences(source)) is flagged


def test_no_failure_of_a_conversion_is_given_a_sentence_written_inline() -> None:
    """A stored sentence is a named constant (the constants are checked above); a
    fragment written at the raise would escape that check."""
    import inspect as _inspect

    assert _inline_sentences(_inspect.getsource(conv_mod)) == []


def test_an_unfinished_file_operation_is_stored_as_a_sentence(tmp_path: Path) -> None:
    db, orch, coordinator = conv._make_orchestrator(tmp_path)
    source = conv._root(tmp_path) / "song.mp3"
    source.write_bytes(b"fake")
    track = conv._add_track(db, source, codec="mp3", bitrate_kbps=192.0)
    job_id = orch.enqueue(conv._lib(orch), track.uuid_id, "mp3", 128, track.revision)
    owned = tmp_path / ".staging" / f"{track.uuid_id}.999.tagged.mp3"
    owned.parent.mkdir(exist_ok=True)
    owned.write_bytes(b"owned")
    db.insert_journal_entry("convert", track.uuid_id, old_path=str(source), temp_path=str(owned))

    conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"]) == ("failed", UNFINISHED_OPERATION_TEXT)
    assert track.uuid_id not in job["error_text"]


def test_a_missing_file_and_a_missing_track_each_store_their_own_sentence(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, orch, coordinator = conv._make_orchestrator(tmp_path)
    source = conv._root(tmp_path) / "song.flac"
    source.write_bytes(b"fake")
    track = conv._add_track(db, source, codec="flac")
    file_gone = orch.enqueue(conv._lib(orch), track.uuid_id, "aac", 192, track.revision)
    source.unlink()
    conv._run_submitted(coordinator)
    assert must(db.get_conversion_job(file_gone))["error_text"] == MASTER_MISSING_TEXT

    other = conv._root(tmp_path) / "other.flac"
    other.write_bytes(b"fake")
    track2 = conv._add_track(db, other, codec="flac", title="U")
    row_gone = orch.enqueue(conv._lib(orch), track2.uuid_id, "aac", 192, track2.revision)
    monkeypatch.setattr(db, "get_track_by_uuid", lambda uuid_id, **kwargs: None)
    conv._run_submitted(coordinator)
    assert must(db.get_conversion_job(row_gone))["error_text"] == TRACK_GONE_TEXT


def test_a_destination_and_a_library_folder_the_job_refuses_each_say_so(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, orch, coordinator = conv._make_orchestrator(tmp_path)
    source = conv._root(tmp_path) / "song.flac"
    source.write_bytes(b"fake")
    track = conv._add_track(db, source, codec="flac")
    job_id = orch.enqueue(conv._lib(orch), track.uuid_id, "aac", 192, track.revision)
    monkeypatch.setattr(conv_mod, "_resolve_dest", lambda *a, **k: tmp_path / "elsewhere" / "x.m4a")

    conv._run_submitted(coordinator)

    assert must(db.get_conversion_job(job_id))["error_text"] == DESTINATION_OUTSIDE_TEXT

    second = orch.enqueue(conv._lib(orch), track.uuid_id, "aac", 192, track.revision)

    def refused(*a: object, **k: object) -> NoReturn:
        raise PathEscapesRoot("library_folder is not a plain component")

    monkeypatch.setattr(conv_mod, "library_root", refused)
    conv._run_submitted(coordinator)

    assert must(db.get_conversion_job(second))["error_text"] == LIBRARY_FOLDER_TEXT


@pytest.mark.parametrize(
    "codec, bitrate, tampered, available, expected",
    [
        (
            "aac",
            192,
            (None, None),
            frozenset({"flac"}),
            "The server cannot convert to aac, so the track was not converted.",
        ),
        (
            "mp3",
            320,
            (None, 96),
            None,
            "Converting to mp3 needs a target bitrate of 320, 256, 192 or 128 kbps, "
            "so the track was not converted.",
        ),
        (
            "flac",
            None,
            (None, 192),
            None,
            "Converting to flac takes no target bitrate, so the track was not converted.",
        ),
    ],
    ids=["unavailable codec", "bitrate not offered", "lossless with a bitrate"],
)
def test_a_request_the_job_finds_invalid_is_stored_as_a_sentence(
    tmp_path: Path,
    codec: str,
    bitrate: int | None,
    tampered: tuple[None, int | None],
    available: frozenset[str] | None,
    expected: str,
) -> None:
    db, orch, coordinator = conv._make_orchestrator(tmp_path)
    source = conv._root(tmp_path) / "song.wav"
    source.write_bytes(b"fake")
    track = conv._add_track(db, source, codec="wav")
    job_id = orch.enqueue(conv._lib(orch), track.uuid_id, codec, bitrate, track.revision)
    if available is not None:
        orch.available_encoders = available
    if tampered[1] is not None:
        with db._connection(commit=True) as conn:
            conn.execute(
                "UPDATE conversion_jobs SET target_bitrate = ? WHERE id = ?", (tampered[1], job_id)
            )

    conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"]) == ("failed", expected)
    _assert_whole_sentence(job["error_text"])


# A track whose file the server cannot examine is neither missing nor a crash: the
# library folder that cannot be entered gives the folder's refusal, anything
# else inside a usable folder gives the track's own.
UNUSABLE_FOLDER = {
    "error": "library_folder_unusable",
    "message": "This account's music folder on the server is not usable. The server's admin"
    " needs to fix it.",
    "retryable": False,
}
UNREADABLE_TRACK = {
    "error": "track_file_unreadable",
    "message": "The server can't read this track's file. The server's admin needs to fix it.",
    "retryable": False,
}
# A refusal of access by the file system reads the one permission sentence.
PERMISSION_SENTENCE = (
    "The server doesn't have permission to read this music. The server's admin needs to fix it."
)
REFUSED_TRACK = {
    "error": "track_file_unreadable",
    "message": PERMISSION_SENTENCE,
    "retryable": False,
}
REFUSED_FOLDER = {
    "error": "library_folder_unusable",
    "message": PERMISSION_SENTENCE,
    "retryable": False,
}


@contextlib.contextmanager
def _mode_000(path: Path) -> Iterator[None]:
    """``path`` at mode 000, its mode given back before the test ends."""
    if os.geteuid() == 0:
        pytest.skip("root is not stopped by a folder's mode")
    original = path.stat().st_mode & 0o7777
    path.chmod(0)
    try:
        yield
    finally:
        path.chmod(original)


@pytest.fixture
def fresh_names(monkeypatch: pytest.MonkeyPatch) -> None:
    """A fresh record of the paths already named, so a test counts its own lines."""
    monkeypatch.setattr(permission_refusal, "_named", permission_refusal.NamedPaths(limit=1000))


@pytest.fixture
def app_client(
    open_app_client: OpenAppClient, monkeypatch: pytest.MonkeyPatch
) -> Iterator[AppClient]:
    """A started app whose start-up reads the ffmpeg version from the process
    cache, so it starts no tool (this file's tests not marked for ffmpeg start none)."""
    from app.services import audio_identity

    monkeypatch.setattr(audio_identity, "_tool_versions_cache", "ffmpeg test")
    with open_app_client() as client:
        yield client


@pytest.fixture
def ana(app_client: AppClient, tmp_path: Path) -> dict[str, Any]:
    """Ana, signed up, holding one track in an album folder of her library."""
    db = app_client.app.state.database
    body = app_client.post(
        "/auth/register", json={"username": "Ana", "password": "correct horse battery"}
    ).json()
    user_id = body["user"]["id"]
    root = tmp_path / "music" / db.get_user(user_id)["library_folder"]
    source = root / "Album" / "song.flac"
    source.parent.mkdir(parents=True, exist_ok=True)
    source.write_bytes(b"not really flac")
    track = Track(
        file_path=source,
        metadata=TrackMetaData(
            title="T",
            artist="Art",
            album="Album",
            codec="flac",
            duration=1.0,
            bitrate_kbps=900.0,
            sample_rate_hz=44100,
            channels=2,
        ),
    )
    assert Library(db, user_id).add_track(track)
    revision = db.get_track_by_uuid(track.uuid_id, owner_id=user_id).revision
    return {"token": body["token"], "track": track.uuid_id, "revision": revision, "root": root}


def _post_job(app_client: AppClient, ana: dict[str, Any]) -> httpx.Response:
    return app_client.post(
        "/jobs",
        headers=bearer(ana["token"]),
        json={
            "type": "conversion",
            "uuid_id": ana["track"],
            "params": {"target_codec": "aac", "target_bitrate_kbps": 192},
            "base_revision": ana["revision"],
        },
    )


def _no_jobs(app_client: AppClient) -> bool:
    db = app_client.app.state.database
    return all(
        db.list_conversion_jobs_with_status(s, owner_id=ANY_OWNER) == []
        for s in ("queued", "running", "failed")
    )


def test_a_track_file_under_a_folder_at_mode_000_is_refused_with_the_permission_sentence(
    app_client: AppClient, ana: dict[str, Any], caplog: pytest.LogCaptureFixture, fresh_names: None
) -> None:
    with _mode_000(ana["root"] / "Album"), caplog.at_level(logging.WARNING, logger="uvicorn.error"):
        response = _post_job(app_client, ana)

    assert response.status_code == 503, response.text
    assert response.json()["detail"] == REFUSED_TRACK
    assert _no_jobs(app_client)
    lines = [
        r.getMessage()
        for r in caplog.records
        if r.name == "uvicorn.error" and "Permission refused for user" in r.getMessage()
    ]
    assert len(lines) == 1, lines
    assert "the server tried to read the file's details" in lines[0]
    assert f'on "{ana["root"].name}/Album/song.flac" in the music folder' in lines[0]


def test_a_track_file_that_cannot_be_examined_for_another_reason_keeps_its_own_sentence(
    app_client: AppClient,
    ana: dict[str, Any],
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    fresh_names: None,
) -> None:
    album = ana["root"] / "Album"
    real_exists = pathlib.Path.exists

    def failing(self: Path, *a: object, **k: bool) -> bool:
        if self.is_relative_to(album):
            raise OSError(errno.EIO, "Input/output error")
        return real_exists(self, *a, **k)

    monkeypatch.setattr(pathlib.Path, "exists", failing)
    with caplog.at_level(logging.WARNING, logger="uvicorn.error"):
        response = _post_job(app_client, ana)

    assert response.status_code == 503, response.text
    assert response.json()["detail"] == UNREADABLE_TRACK
    assert _no_jobs(app_client)
    assert not [r for r in caplog.records if "Permission refused" in r.getMessage()]


def test_a_track_file_that_cannot_be_examined_in_a_folder_that_cannot_be_entered(
    app_client: AppClient, ana: dict[str, Any], monkeypatch: pytest.MonkeyPatch
) -> None:
    # The folder becomes unusable after the request's own folder check passed.
    root = ana["root"]
    probed: list[Path] = []

    def unusable(folder: Path) -> PermissionError:
        probed.append(pathlib.Path(folder))
        return PermissionError(errno.EACCES, "Permission denied")

    real_exists = pathlib.Path.exists

    def refused(self: Path, *a: object, **k: bool) -> bool:
        if self.is_relative_to(root):
            raise PermissionError(errno.EACCES, "Permission denied")
        return real_exists(self, *a, **k)

    monkeypatch.setattr(conv_mod, "folder_entry_refusal", unusable)
    monkeypatch.setattr(pathlib.Path, "exists", refused)
    response = _post_job(app_client, ana)

    assert response.status_code == 503, response.text
    assert response.json()["detail"] == REFUSED_FOLDER
    assert probed == [root]
    assert _no_jobs(app_client)


def test_a_queued_job_whose_library_folder_became_mode_000_fails_with_the_permission_sentence(
    tmp_path: Path,
) -> None:
    db, orch, coordinator = conv._make_orchestrator(tmp_path)
    source = conv._root(tmp_path) / "Album" / "song.flac"
    source.parent.mkdir()
    source.write_bytes(b"x")
    track = conv._add_track(db, source, codec="flac")
    job_id = orch.enqueue(conv._lib(orch), track.uuid_id, "aac", 192, track.revision)

    with _mode_000(conv._root(tmp_path)):
        conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"], job["retryable"]) == (
        "failed",
        PERMISSION_SENTENCE,
        0,
    )
    assert source.exists()


def test_a_queued_job_whose_album_folder_became_mode_000_fails_with_the_permission_sentence(
    tmp_path: Path,
) -> None:
    db, orch, coordinator = conv._make_orchestrator(tmp_path)
    source = conv._root(tmp_path) / "Album" / "song.flac"
    source.parent.mkdir()
    source.write_bytes(b"x")
    track = conv._add_track(db, source, codec="flac")
    job_id = orch.enqueue(conv._lib(orch), track.uuid_id, "aac", 192, track.revision)

    with _mode_000(source.parent):
        conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"], job["retryable"]) == (
        "failed",
        PERMISSION_SENTENCE,
        0,
    )
    assert source.read_bytes() == b"x"


def _no_tool_on(
    monkeypatch: pytest.MonkeyPatch, orch: conv_mod.ConversionOrchestrator | None = None
) -> list[str]:
    """Records every tool a conversion would start on the track's file."""
    started: list[str] = []

    def recorder(name: str) -> Callable[..., NoReturn]:
        def record(*args: object, **kwargs: object) -> NoReturn:
            started.append(name)
            raise AssertionError("a tool was started")

        return record

    monkeypatch.setattr(conv_mod, "ffprobe_for_metadata", recorder("probe"))
    monkeypatch.setattr(conv_mod, "transcode", recorder("transcode"))
    if orch is not None:
        monkeypatch.setattr(orch, "_source_exact", recorder("identity"))
    return started


def test_a_track_file_the_server_may_not_open_is_refused_when_the_job_is_asked_for(
    app_client: AppClient,
    ana: dict[str, Any],
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    fresh_names: None,
) -> None:
    started = _no_tool_on(monkeypatch)
    source = ana["root"] / "Album" / "song.flac"

    with _mode_000(source), caplog.at_level(logging.WARNING, logger="uvicorn.error"):
        response = _post_job(app_client, ana)

    assert response.status_code == 503, response.text
    assert response.json()["detail"] == REFUSED_TRACK
    assert _no_jobs(app_client)
    assert started == []
    lines = [
        r.getMessage()
        for r in caplog.records
        if r.name == "uvicorn.error" and "Permission refused for user" in r.getMessage()
    ]
    assert len(lines) == 1, lines
    assert "the server tried to open the file for reading" in lines[0]
    assert f'on "{ana["root"].name}/Album/song.flac" in the music folder' in lines[0]


def test_a_queued_job_whose_file_the_server_may_no_longer_open_fails_before_any_tool(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    fresh_names: None,
) -> None:
    db, orch, coordinator = conv._make_orchestrator(tmp_path)
    source = conv._root(tmp_path) / "Album" / "song.flac"
    source.parent.mkdir()
    source.write_bytes(b"x")
    track = conv._add_track(db, source, codec="flac")
    job_id = orch.enqueue(conv._lib(orch), track.uuid_id, "aac", 192, track.revision)
    started = _no_tool_on(monkeypatch, orch)

    with _mode_000(source), caplog.at_level(logging.WARNING, logger="uvicorn.error"):
        conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"], job["retryable"]) == (
        "failed",
        PERMISSION_SENTENCE,
        0,
    )
    assert started == []
    assert source.read_bytes() == b"x"
    lines = [
        r.getMessage()
        for r in caplog.records
        if r.name == "uvicorn.error" and "Permission refused for user" in r.getMessage()
    ]
    assert len(lines) == 1, lines
    assert "the server tried to open the file for reading" in lines[0]


def test_a_converted_file_whose_move_the_system_refuses_fails_with_the_permission_sentence(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    fresh_names: None,
) -> None:
    db, orch, coordinator, source, job_id = _stubbed_job(tmp_path, monkeypatch)
    root = conv._root(tmp_path)
    real_replace = pathlib.Path.replace
    refused = []

    def replace(self: Path, target: str | os.PathLike[str]) -> Path:
        if pathlib.Path(target).is_relative_to(root):
            refused.append((self, pathlib.Path(target)))
            # As the system raises it: the refusal names the staged copy first.
            raise PermissionError(errno.EACCES, "Permission denied", str(self), None, str(target))
        return real_replace(self, target)

    monkeypatch.setattr(pathlib.Path, "replace", replace)

    with caplog.at_level(logging.WARNING):
        conv._run_submitted(coordinator)
        track = must(db.get_track_by_uuid(must(db.get_conversion_job(job_id))["uuid_id"]))
        second_job = orch.enqueue(conv._lib(orch), track.uuid_id, "aac", 192, track.revision)
        conv._run_submitted(coordinator)

    monkeypatch.undo()
    assert [target.name for _, target in refused] == ["song.m4a", "song.m4a"]
    # Each attempt stages under a fresh name; the line names the library path.
    assert refused[0][0] != refused[1][0]
    shown = refused[0][1].relative_to(tmp_path).as_posix()
    for finished in (job_id, second_job):
        job = must(db.get_conversion_job(finished))
        assert (job["status"], job["error_text"], job["retryable"]) == (
            "failed",
            PERMISSION_SENTENCE,
            0,
        )
    # One line for the library path across every logger, however many attempts.
    warnings = [r for r in caplog.records if r.levelno >= logging.WARNING]
    lines = [r.getMessage() for r in warnings]
    assert len(lines) == 1, lines
    assert warnings[0].name == "uvicorn.error"
    assert "the server tried to open the file for writing" in lines[0]
    assert f'on "{shown}" in the music folder' in lines[0]
    assert ".staging" not in lines[0]
    assert str(tmp_path) not in lines[0]
    assert source.read_bytes() == b"fake"
    assert db.list_journal_entries() == []


def test_a_refused_swap_that_cannot_be_undone_tells_the_operator_once_naming_the_file_and_user(
    tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    db, orch, _ = conv._make_orchestrator(tmp_path)
    source = conv._root(tmp_path) / "song.flac"
    source.write_bytes(b"fake")
    track = conv._add_track(db, source, codec="flac")
    staged = tmp_path / "staged.m4a"
    staged.write_bytes(b"s")

    class _MarkingLibrary:
        def mark_conversion_job_failed(self, *args: object, **kwargs: object) -> bool:
            return True

    with caplog.at_level(logging.INFO):
        orch._undo_refused_swap(
            _MarkingLibrary(),
            5,
            track.uuid_id,
            9,
            track,
            staged,
            original_in_place=False,
            original_size=4,
        )

    [record] = [
        r for r in caplog.records if r.name == "uvicorn.error" and r.levelno == logging.WARNING
    ]
    line = record.getMessage()
    assert "until the server is next started" in line
    assert f'conversion of "song.flac" of user {db.owner_id}:' in line
    assert track.uuid_id not in line
    assert str(tmp_path) not in line


def test_an_unsettled_swap_line_says_only_that_the_swap_reported_an_error(
    tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    db, orch, _ = conv._make_orchestrator(tmp_path)
    source = conv._root(tmp_path) / "song.flac"
    source.write_bytes(b"fake")
    track = conv._add_track(db, source, codec="flac")
    staged = tmp_path / "staged-gone.m4a"  # not there: the rename may have happened

    class _MarkingLibrary:
        def mark_conversion_job_failed(self, *args: object, **kwargs: object) -> bool:
            return True

    with caplog.at_level(logging.INFO):
        orch._undo_refused_swap(
            _MarkingLibrary(),
            5,
            track.uuid_id,
            9,
            track,
            staged,
            original_in_place=True,
            original_size=4,
        )

    [record] = [
        r for r in caplog.records if r.name == "uvicorn.error" and r.levelno == logging.WARNING
    ]
    assert record.getMessage() == (
        f'conversion of "song.flac" of user {db.owner_id}: the swap of its new file for the old '
        "one reported an error and the change could not be taken back; the track cannot be "
        "edited or converted until the server is next started, and the start settles it"
    )


def test_the_unsettled_swap_line_is_written_when_marking_the_job_failed_raises(
    tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    db, orch, _ = conv._make_orchestrator(tmp_path)
    source = conv._root(tmp_path) / "song.flac"
    source.write_bytes(b"fake")
    track = conv._add_track(db, source, codec="flac")
    staged = tmp_path / "staged-gone.m4a"  # not there: the rename may have happened

    class _FailingLibrary:
        def mark_conversion_job_failed(self, *args: object, **kwargs: object) -> NoReturn:
            raise sqlite3.OperationalError("disk I/O error")

    with caplog.at_level(logging.INFO), pytest.raises(sqlite3.OperationalError):
        orch._undo_refused_swap(
            _FailingLibrary(),
            5,
            track.uuid_id,
            9,
            track,
            staged,
            original_in_place=False,
            original_size=4,
        )

    [record] = [
        r for r in caplog.records if r.name == "uvicorn.error" and r.levelno == logging.WARNING
    ]
    assert record.getMessage().endswith(
        "the track cannot be edited or converted until the server is next started, "
        "and the start settles it"
    )
