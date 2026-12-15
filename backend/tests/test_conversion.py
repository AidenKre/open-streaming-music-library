from __future__ import annotations

import copy
import errno
import inspect
import json
import logging
import os
import sqlite3
import subprocess
import threading
from collections.abc import Callable, Sequence
from dataclasses import replace
from pathlib import Path
from types import MethodType, SimpleNamespace
from typing import Any, NoReturn, TypedDict, Unpack

import pytest

from app.core.media_types import CODEC_TO_EXT
from app.database.core import TrackNotFound
from app.database.database import Database
from app.database.track_writes import AudioColumns, ConversionResult, ConversionUndo
from app.database.tracks import SIZE_UNCHANGED, ConversionJobActive, RevisionConflict
from app.library import Library
from app.models.track import Track
from app.models.track_meta_data import TrackMetaData
from app.services import audio_identity as audio_identity_module
from app.services import conversion as conversion_module
from app.services import ffmpeg_runner, master_replace
from app.services import metadata as metadata_module
from app.services import transcoder as transcoder_module
from app.services.conversion import (
    TRACK_CHANGED_ERROR,
    ConversionOrchestrator,
    InsufficientDiskSpace,
    MasterNotFound,
    NoOpConversion,
    TargetPathTaken,
    reconcile_conversion_jobs,
)
from app.services.encoder_coordinator import EncoderCoordinator
from app.services.ffmpeg_runner import FfmpegProcessRegistry, ToolOptions
from app.services.file_ops import MoveResult
from app.services.load_probe import LoadProbe
from app.services.storage_ledger import StorageLedger
from app.services.track_editor import reconcile_journal
from app.services.transcoder import SourceAudioParams, TranscodeResult, transcode
from app.services.work_pool import BUSY_RETRY_S, Slot, UserTurns, WorkLevel, WorkPool
from tests.conversion_fixtures import (
    _add_track,
    _assert_track_untouched,
    _FakeCoordinator,
    _lib,
    _make_orchestrator,
    _root,
    _run_submitted,
    _staging_files,
)
from tests.conversion_stand_ins import install_conversion_tools, probe_master, write_master
from tests.crash import Crash
from tests.manual_clock import ManualClock
from tests.owned_database import OwnedTestDatabase, add_test_user
from tests.rows import must
from tests.sqlite_helpers import sql_dicts, sql_exec, sql_rows
from tests.tool_call_capture import bound_to, tool_call
from tests.track_paths import allow_two_tracks_on_one_path, set_track_path

# What a job says when it failed for a reason the server has no sentence for.
CONVERSION_FAILED_TEXT = "The conversion failed. The original was kept."

# ── fixture builders ────────────────────────────────────────────────────────


def _make_placeholder(path: Path, data: bytes = b"placeholder-not-audio") -> None:
    """Stand-in master for a case that must end before any media read (no ffmpeg)."""
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)


def _audio_stream(probe: dict) -> dict:
    return next(s for s in probe["streams"] if s["codec_type"] == "audio")


def _tag(probe: dict, key: str) -> str | None:
    tags = {k.lower(): v for k, v in probe.get("format", {}).get("tags", {}).items()}
    return tags.get(key)


def _is_case_insensitive_fs(directory: Path) -> bool:
    probe = directory / "CaseProbe.TMP"
    probe.write_bytes(b"x")
    try:
        return (directory / "caseprobe.tmp").exists()
    finally:
        probe.unlink()


# ── orchestrator plumbing ───────────────────────────────────────────────────


def _second_owner(db: OwnedTestDatabase) -> int:
    """A user other than the adapter's default owner."""
    with db._connection(commit=True) as conn:
        return conn.execute(
            "INSERT INTO users (username, username_key, password_hash, library_folder, "
            "created_at) VALUES ('other', 'other', 'h', 'other', 0)"
        ).lastrowid


# ── enqueue() validation (no ffmpeg) ────────────────────────────────────────


class TestEnqueueValidation:
    def test_enqueue__unknown_uuid__raises_track_not_found(self, tmp_path: Path) -> None:
        _, orch, _ = _make_orchestrator(tmp_path)
        with pytest.raises(TrackNotFound):
            orch.enqueue(_lib(orch), "no-such-uuid", "aac", 192, None)

    def test_enqueue__stale_base_revision__raises_revision_conflict(self, tmp_path: Path) -> None:
        db, orch, _ = _make_orchestrator(tmp_path)
        source = _root(tmp_path) / "song.flac"
        source.write_bytes(b"fake")
        track = _add_track(db, source, codec="flac")

        with pytest.raises(RevisionConflict):
            orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision - 1)

    def test_enqueue__missing_master_file__raises_master_not_found(self, tmp_path: Path) -> None:
        db, orch, _ = _make_orchestrator(tmp_path)
        source = _root(tmp_path) / "song.flac"  # never written to disk
        track = _add_track(db, source, codec="flac")

        with pytest.raises(MasterNotFound):
            orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision)

    def test_enqueue__unsupported_codec__raises_value_error(self, tmp_path: Path) -> None:
        db, orch, _ = _make_orchestrator(tmp_path)
        source = _root(tmp_path) / "song.flac"
        source.write_bytes(b"fake")
        track = _add_track(db, source, codec="flac")

        with pytest.raises(ValueError):
            orch.enqueue(_lib(orch), track.uuid_id, "wav", None, track.revision)

    def test_enqueue__codec_unavailable_on_this_build__raises_value_error(
        self, tmp_path: Path
    ) -> None:
        db, orch, _ = _make_orchestrator(tmp_path, available_encoders=frozenset({"aac"}))
        source = _root(tmp_path) / "song.flac"
        source.write_bytes(b"fake")
        track = _add_track(db, source, codec="flac")

        with pytest.raises(ValueError):
            orch.enqueue(_lib(orch), track.uuid_id, "mp3", 192, track.revision)

    def test_enqueue__lossy_target_missing_bitrate__raises_value_error(
        self, tmp_path: Path
    ) -> None:
        db, orch, _ = _make_orchestrator(tmp_path)
        source = _root(tmp_path) / "song.flac"
        source.write_bytes(b"fake")
        track = _add_track(db, source, codec="flac")

        with pytest.raises(ValueError):
            orch.enqueue(_lib(orch), track.uuid_id, "aac", None, track.revision)

    def test_enqueue__lossless_same_codec__raises_no_op_conversion(self, tmp_path: Path) -> None:
        db, orch, _ = _make_orchestrator(tmp_path)
        source = _root(tmp_path) / "song.flac"
        source.write_bytes(b"fake")
        track = _add_track(db, source, codec="flac")

        with pytest.raises(NoOpConversion):
            orch.enqueue(_lib(orch), track.uuid_id, "flac", None, track.revision)

    def test_enqueue__lossy_same_codec__allowed_not_blocked(self, tmp_path: Path) -> None:
        db, orch, coordinator = _make_orchestrator(tmp_path)
        source = _root(tmp_path) / "song.mp3"
        source.write_bytes(b"fake")
        track = _add_track(db, source, codec="mp3", bitrate_kbps=320.0)

        job_id = orch.enqueue(_lib(orch), track.uuid_id, "mp3", 128, track.revision)

        assert must(db.get_conversion_job(job_id))["status"] == "queued"
        assert len(coordinator.submitted) == 1

    def test_enqueue__insufficient_disk_space__raises(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, orch, _ = _make_orchestrator(tmp_path)
        source = _root(tmp_path) / "song.flac"
        source.write_bytes(b"x" * 1000)
        track = _add_track(db, source, codec="flac")

        class _TinyDisk:
            free = 1

        orch.storage_ledger = StorageLedger(
            db,
            path=tmp_path,
            floor_bytes=0,
            boot_id="test-boot",
            default_limit_bytes=None,
            disk_usage=lambda _path: _TinyDisk(),
        )

        with pytest.raises(InsufficientDiskSpace):
            orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision)

    def test_enqueue__valid__persists_queued_job_and_submits(self, tmp_path: Path) -> None:
        db, orch, coordinator = _make_orchestrator(tmp_path)
        source = _root(tmp_path) / "song.flac"
        source.write_bytes(b"fake")
        track = _add_track(db, source, codec="flac")

        job_id = orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision)

        job = must(db.get_conversion_job(job_id))
        assert job["status"] == "queued"
        assert job["target_codec"] == "aac"
        assert job["target_container"] == "m4a"
        assert job["target_bitrate"] == 192
        assert job["base_revision"] == track.revision
        assert len(coordinator.submitted) == 1

    def test_enqueue__job_belongs_to_the_tracks_owner(self, tmp_path: Path) -> None:
        db, orch, _ = _make_orchestrator(tmp_path)
        source = _root(tmp_path) / "song.flac"
        source.write_bytes(b"fake")
        other = _second_owner(db)
        added = Track(
            file_path=source,
            metadata=TrackMetaData(
                codec="flac",
                duration=0.3,
                bitrate_kbps=1000.0,
                sample_rate_hz=44100,
                channels=2,
                title="T",
                artist="Art",
            ),
        )
        assert db.add_track(added, owner_id=other)
        track = must(db.get_track_by_uuid(added.uuid_id, owner_id=other))

        job_id = orch.enqueue(Library(db, other), track.uuid_id, "aac", 192, track.revision)

        assert must(db.get_conversion_job(job_id, owner_id=other))["owner_id"] == other

    def test_enqueue__job_already_active__raises_conversion_job_active(
        self, tmp_path: Path
    ) -> None:
        db, orch, coordinator = _make_orchestrator(tmp_path)
        source = _root(tmp_path) / "song.flac"
        source.write_bytes(b"fake")
        track = _add_track(db, source, codec="flac")
        first = orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision)

        with pytest.raises(ConversionJobActive) as exc_info:
            orch.enqueue(_lib(orch), track.uuid_id, "mp3", 320, track.revision)

        assert exc_info.value.job_id == first
        assert len(coordinator.submitted) == 1

    def test_enqueue__target_path_taken__raises_before_persisting(self, tmp_path: Path) -> None:
        db, orch, coordinator = _make_orchestrator(tmp_path)
        source = _root(tmp_path) / "Song.mp3"
        source.write_bytes(b"fake")
        (_root(tmp_path) / "Song.m4a").write_bytes(b"someone else")
        track = _add_track(db, source, codec="mp3", bitrate_kbps=320.0)

        with pytest.raises(TargetPathTaken):
            orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision)

        assert coordinator.submitted == []
        assert db.list_conversion_jobs()[0] == []


# ── cancel() ─────────────────────────────────────────────────────────────────


class TestCancel:
    def test_cancel__queued_job__marks_cancelled_returns_true(self, tmp_path: Path) -> None:
        db, orch, _ = _make_orchestrator(tmp_path)
        source = _root(tmp_path) / "song.flac"
        source.write_bytes(b"fake")
        track = _add_track(db, source, codec="flac")
        job_id = orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision)

        assert orch.cancel(_lib(orch), job_id) is True
        assert must(db.get_conversion_job(job_id))["status"] == "cancelled"

    def test_cancel__already_terminal__returns_false(self, tmp_path: Path) -> None:
        db, orch, _ = _make_orchestrator(tmp_path)
        source = _root(tmp_path) / "song.flac"
        source.write_bytes(b"fake")
        track = _add_track(db, source, codec="flac")
        job_id = orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision)
        orch.cancel(_lib(orch), job_id)

        assert orch.cancel(_lib(orch), job_id) is False

    def test_cancel__running_job__calls_registry_kill(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, orch, _coordinator = _make_orchestrator(tmp_path)
        source = _root(tmp_path) / "song.flac"
        source.write_bytes(b"fake")
        track = _add_track(db, source, codec="flac")
        job_id = orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision)
        db.mark_conversion_job_running(job_id)

        killed = {}
        monkeypatch.setattr(orch._registry, "kill", lambda jid: killed.setdefault("id", jid))

        orch.cancel(_lib(orch), job_id)

        assert killed["id"] == job_id
        assert must(db.get_conversion_job(job_id))["status"] == "cancelled"


# ── worker pipeline: race safety (no ffmpeg) ────────────────────────────────


class TestWorkerRaceSafety:
    def test_worker__cancel_before_running__noops_leaves_source_untouched(
        self, tmp_path: Path
    ) -> None:
        db, orch, coordinator = _make_orchestrator(tmp_path)
        source = _root(tmp_path) / "song.flac"
        source.write_bytes(b"fake")
        track = _add_track(db, source, codec="flac")
        job_id = orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision)
        assert orch.cancel(_lib(orch), job_id) is True

        _run_submitted(coordinator)  # simulate the pool finally getting to it

        assert must(db.get_conversion_job(job_id))["status"] == "cancelled"
        assert source.exists()

    def test_worker__cancel_arrives_mid_run__stays_cancelled_not_failed(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, orch, coordinator = _make_orchestrator(tmp_path)
        source = _root(tmp_path) / "song.flac"
        source.write_bytes(b"fake")
        track = _add_track(db, source, codec="flac")
        job_id = orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision)

        @bound_to(transcode)
        def fake_transcode(
            src: Path, dest: Path, *args: object, **kwargs: object
        ) -> TranscodeResult:
            # Simulate a cancel request landing while this step was "running"
            # (the transcode had already produced its temp).
            dest.write_bytes(b"partial-transcode")
            orch.cancel(_lib(orch), job_id)
            return TranscodeResult(ok=True)

        monkeypatch.setattr("app.services.conversion.transcode", fake_transcode)

        _run_submitted(coordinator)

        assert must(db.get_conversion_job(job_id))["status"] == "cancelled"
        assert _staging_files(tmp_path) == []
        _assert_track_untouched(db, track, source, b"fake")
        assert not (_root(tmp_path) / "song.m4a").exists()
        assert db.list_journal_entries() == []

    def test_worker__transcode_fails__job_marked_failed_with_stderr(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, orch, coordinator = _make_orchestrator(tmp_path)
        source = _root(tmp_path) / "song.flac"
        source.write_bytes(b"fake")
        track = _add_track(db, source, codec="flac")
        job_id = orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision)

        monkeypatch.setattr(
            "app.services.conversion.transcode",
            bound_to(transcode)(lambda *a, **k: TranscodeResult(ok=False, stderr="boom")),
        )

        _run_submitted(coordinator)

        job = must(db.get_conversion_job(job_id))
        assert job["status"] == "failed"
        # ffmpeg stderr names files; it goes to the log only.
        assert job["error_text"] == "The conversion failed. The original was kept."
        assert source.exists()  # original untouched

    def test_worker__revision_bumped_between_enqueue_and_run__fails_track_changed(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, orch, coordinator = _make_orchestrator(tmp_path)
        source = _root(tmp_path) / "song.flac"
        source.write_bytes(b"fake")
        track = _add_track(db, source, codec="flac")
        job_id = orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision)
        db.apply_track_metadata_edit(
            track.uuid_id, {"title": "Edited"}, track.revision, file_size=SIZE_UNCHANGED
        )
        edited = db.get_track_by_uuid(track.uuid_id)

        transcoded = []
        monkeypatch.setattr(
            "app.services.conversion.transcode",
            bound_to(transcode)(lambda *a, **k: transcoded.append(a) or TranscodeResult(ok=True)),
        )

        _run_submitted(coordinator)

        job = must(db.get_conversion_job(job_id))
        assert job["status"] == "failed"
        assert job["error_text"] == TRACK_CHANGED_ERROR
        assert transcoded == []  # failed fast, before any encode
        _assert_track_untouched(db, edited, source, b"fake")

    def test_worker__target_path_appears_after_enqueue__fails_without_clobbering(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, orch, coordinator = _make_orchestrator(tmp_path)
        source = _root(tmp_path) / "Song.mp3"
        source.write_bytes(b"fake")
        track = _add_track(db, source, codec="mp3", bitrate_kbps=320.0)
        job_id = orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision)
        squatter = _root(tmp_path) / "Song.m4a"
        squatter.write_bytes(b"someone else")
        transcoded = []
        monkeypatch.setattr(
            "app.services.conversion.transcode",
            bound_to(transcode)(lambda *a, **k: transcoded.append(a) or TranscodeResult(ok=True)),
        )

        _run_submitted(coordinator)

        assert must(db.get_conversion_job(job_id))["status"] == "failed"
        assert transcoded == []
        assert squatter.read_bytes() == b"someone else"
        _assert_track_untouched(db, track, source, b"fake")


class TestRunTimeRefusals:
    """The request refusals that enqueue() answers with a named error, raised
    instead while the job runs (the track or the folder changed after the job was
    queued)."""

    def test_a_job_whose_track_became_the_same_lossless_codec_fails_without_touching_it(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, orch, coordinator = _make_orchestrator(tmp_path)
        source = _root(tmp_path) / "song.flac"
        source.write_bytes(b"fake")
        track = _add_track(db, source, codec="flac")
        job_id = orch.enqueue(_lib(orch), track.uuid_id, "alac", None, track.revision)
        with db._connection(commit=True) as conn:  # no revision bump
            conn.execute(
                "UPDATE trackmetadata SET codec = 'alac' WHERE uuid_id = ?", (track.uuid_id,)
            )
        transcoded = []
        monkeypatch.setattr(
            "app.services.conversion.transcode",
            bound_to(transcode)(lambda *a, **k: transcoded.append(a) or TranscodeResult(ok=True)),
        )

        _run_submitted(coordinator)

        job = must(db.get_conversion_job(job_id))
        assert (job["status"], job["error_text"]) == ("failed", CONVERSION_FAILED_TEXT)
        assert transcoded == []
        assert source.read_bytes() == b"fake"
        assert db.list_journal_entries() == []

    def test_a_job_whose_encoder_went_away_fails_with_the_readable_refusal(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """The run-time re-check turns a refused request into the job's failure
        text (ConversionRequestInvalid)."""
        db, orch, coordinator = _make_orchestrator(tmp_path)
        source = _root(tmp_path) / "song.flac"
        source.write_bytes(b"fake")
        track = _add_track(db, source, codec="flac")
        job_id = orch.enqueue(_lib(orch), track.uuid_id, "mp3", 320, track.revision)
        orch.available_encoders = frozenset({"aac"})
        monkeypatch.setattr(
            "app.services.conversion.transcode",
            bound_to(transcode)(lambda *a, **k: TranscodeResult(ok=True)),
        )

        _run_submitted(coordinator)

        job = must(db.get_conversion_job(job_id))
        assert (job["status"], job["error_text"]) == (
            "failed",
            "The server cannot convert to mp3, so the track was not converted.",
        )
        assert source.read_bytes() == b"fake"

    def test_a_job_whose_target_path_became_taken_fails_with_the_taken_text(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, orch, coordinator = _make_orchestrator(tmp_path)
        source = _root(tmp_path) / "song.flac"
        source.write_bytes(b"fake")
        track = _add_track(db, source, codec="flac")
        job_id = orch.enqueue(_lib(orch), track.uuid_id, "mp3", 320, track.revision)
        squatter = _root(tmp_path) / "song.mp3"
        squatter.write_bytes(b"someone else")
        monkeypatch.setattr(
            "app.services.conversion.transcode",
            bound_to(transcode)(lambda *a, **k: TranscodeResult(ok=True)),
        )

        _run_submitted(coordinator)

        job = must(db.get_conversion_job(job_id))
        assert (job["status"], job["error_text"]) == (
            "failed",
            "A file already exists where the converted file would go, "
            "so the track was not converted.",
        )
        assert squatter.read_bytes() == b"someone else"
        assert source.read_bytes() == b"fake"
        assert db.list_journal_entries() == []
        assert _staging_files(tmp_path) == []


# ── reconcile_conversion_jobs / resume_queued (no ffmpeg) ───────────────────


class TestReconcileConversionJobs:
    def test_reconcile__orphaned_running_job__flipped_to_failed(self, tmp_path: Path) -> None:
        db, orch, _ = _make_orchestrator(tmp_path)
        source = _root(tmp_path) / "song.flac"
        source.write_bytes(b"fake")
        track = _add_track(db, source, codec="flac")
        job_id = orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision)
        db.mark_conversion_job_running(job_id)

        reconcile_conversion_jobs(db, tmp_path / ".staging")

        job = must(db.get_conversion_job(job_id))
        assert job["status"] == "failed"
        assert job["error_text"] == "Interrupted by a server restart."

    def test_reconcile__queued_and_done_jobs__left_alone(self, tmp_path: Path) -> None:
        db, _, _ = _make_orchestrator(tmp_path)
        track_a = _add_track(db, _root(tmp_path) / "a.flac", codec="flac")
        track_b = _add_track(db, _root(tmp_path) / "b.flac", codec="flac")
        queued = db.insert_conversion_job(track_a.uuid_id, "aac", "m4a", 192)
        done = db.insert_conversion_job(track_b.uuid_id, "aac", "m4a", 192)
        db.mark_conversion_job_running(done)
        result = ConversionResult(AudioColumns("aac", 192.0, 44100, 2))
        db.complete_conversion_job(done, track_b.uuid_id, result=result, file_size=None)

        reconcile_conversion_jobs(db, tmp_path / ".staging")

        assert must(db.get_conversion_job(queued))["status"] == "queued"
        assert must(db.get_conversion_job(done))["status"] == "done"

    def test_reconcile__missing_staging_dir__no_error(self, tmp_path: Path) -> None:
        db, _, _ = _make_orchestrator(tmp_path)
        reconcile_conversion_jobs(db, tmp_path / "does-not-exist")

    def test_reconcile__sweeps_unowned_conversion_temps_keeps_owned_and_unrelated(
        self, tmp_path: Path
    ) -> None:
        db, _, _ = _make_orchestrator(tmp_path)
        staging = tmp_path / ".staging"
        staging.mkdir()
        orphan_convert = staging / "u1.convert.m4a"
        orphan_tagged = staging / "u1.tagged.m4a"
        owned_tagged = staging / "u2.tagged.mp3"
        editor_temp = staging / "u3.flac"  # editor temp ({uuid}{suffix})
        unrelated = staging / "notes.txt"
        for p in (orphan_convert, orphan_tagged, owned_tagged, editor_temp, unrelated):
            p.write_bytes(b"x")
        db.insert_journal_entry(
            "convert", "u2", old_path=str(tmp_path / "u2.mp3"), temp_path=str(owned_tagged)
        )

        reconcile_conversion_jobs(db, staging)

        assert not orphan_convert.exists()
        assert not orphan_tagged.exists()
        assert owned_tagged.exists()
        assert editor_temp.exists()
        assert unrelated.exists()


class TestResumeQueued:
    def test_resume_queued__submits_each_queued_job_only(self, tmp_path: Path) -> None:
        db, orch, coordinator = _make_orchestrator(tmp_path)
        tracks = [_add_track(db, _root(tmp_path) / f"{n}.flac", codec="flac") for n in "abc"]
        db.insert_conversion_job(
            tracks[0].uuid_id, "aac", "m4a", 192, base_revision=tracks[0].revision
        )
        db.insert_conversion_job(
            tracks[1].uuid_id, "mp3", "mp3", 320, base_revision=tracks[1].revision
        )
        running = db.insert_conversion_job(tracks[2].uuid_id, "aac", "m4a", 192)
        db.mark_conversion_job_running(running)

        orch.resume_queued()

        # One call per queued job, naming no job: each claims one when it runs.
        assert len(coordinator.submitted) == 2
        assert all(fn == orch._claim_and_run for fn, _, _ in coordinator.submitted)

    def test_resume_queued__skips_a_user_being_deleted(self, tmp_path: Path) -> None:
        """A user left ``deleting`` by a refused boot resume gets no conversion
        written into their half-deleted folder."""
        db, orch, coordinator = _make_orchestrator(tmp_path)
        sam = add_test_user(db, "sam")
        mine = _add_track(db, _root(tmp_path) / "a.flac", codec="flac")
        theirs = Track(
            file_path=tmp_path / "sam" / "b.flac",
            metadata=TrackMetaData(codec="flac", duration=1.0, title="B", artist="Art"),
        )
        assert db.add_track(theirs, owner_id=sam)
        kept = db.insert_conversion_job(mine.uuid_id, "aac", "m4a", 192)
        Library(db, sam).insert_conversion_job(theirs.uuid_id, "aac", "m4a", 192)
        db.mark_user_deleting(sam, 1)

        orch.resume_queued()

        assert [fn for fn, _, _ in coordinator.submitted] == [orch._claim_and_run]
        assert must(db.get_conversion_job(kept))["status"] == "queued"

    def test_resume_queued__resumed_job_runs_and_validates(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        # A queued job resubmitted after a restart re-runs every enqueue check:
        # here its master vanished while the server was down.
        db, orch, coordinator = _make_orchestrator(tmp_path)
        source = _root(tmp_path) / "song.flac"
        track = _add_track(db, source, codec="flac")
        job_id = db.insert_conversion_job(
            track.uuid_id, "aac", "m4a", 192, base_revision=track.revision
        )

        orch.resume_queued()
        _run_submitted(coordinator)

        job = must(db.get_conversion_job(job_id))
        assert (job["status"], job["error_text"]) == (
            "failed",
            "The track's file is missing on the server, so it was not converted.",
        )

    def test_resume_queued__track_revision_moved__fails_track_changed(self, tmp_path: Path) -> None:
        db, orch, coordinator = _make_orchestrator(tmp_path)
        source = _root(tmp_path) / "song.flac"
        source.write_bytes(b"fake")
        track = _add_track(db, source, codec="flac")
        job_id = db.insert_conversion_job(
            track.uuid_id, "aac", "m4a", 192, base_revision=track.revision
        )
        db.apply_track_metadata_edit(
            track.uuid_id, {"title": "Edited"}, track.revision, file_size=SIZE_UNCHANGED
        )

        orch.resume_queued()
        _run_submitted(coordinator)

        job = must(db.get_conversion_job(job_id))
        assert job["status"] == "failed"
        assert job["error_text"] == TRACK_CHANGED_ERROR
        assert source.read_bytes() == b"fake"


class TestResumeQueuedEndToEnd:
    def _setup(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> tuple[OwnedTestDatabase, ConversionOrchestrator, _FakeCoordinator, Track, int]:
        db, orch, coordinator = _make_orchestrator(tmp_path)
        install_conversion_tools(monkeypatch, orch)
        source = _root(tmp_path) / "song.flac"
        write_master(source, "flac")
        track = _add_track(db, source, codec="flac")
        job_id = db.insert_conversion_job(
            track.uuid_id, "aac", "m4a", 192, base_revision=track.revision
        )
        return db, orch, coordinator, track, job_id

    def test_resume_queued__resumed_job_converts(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, orch, coordinator, track, job_id = self._setup(tmp_path, monkeypatch)
        (tmp_path / ".staging").mkdir()  # left behind by the enqueue before the restart

        orch.resume_queued()
        assert len(coordinator.submitted) == 1
        _run_submitted(coordinator)

        assert must(db.get_conversion_job(job_id))["status"] == "done"
        updated = must(db.get_track_by_uuid(track.uuid_id))
        assert updated.metadata.codec == "aac"
        assert _audio_stream(probe_master(Path(updated.file_path)))["codec_name"] == "aac"

    def test_resume_queued__staging_dir_missing__still_converts(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, orch, coordinator, track, job_id = self._setup(tmp_path, monkeypatch)
        assert not (tmp_path / ".staging").exists()

        orch.resume_queued()
        assert len(coordinator.submitted) == 1
        _run_submitted(coordinator)

        assert must(db.get_conversion_job(job_id))["status"] == "done"
        updated = must(db.get_track_by_uuid(track.uuid_id))
        assert updated.metadata.codec == "aac"
        assert _audio_stream(probe_master(Path(updated.file_path)))["codec_name"] == "aac"


# ── claimed when granted: users in turn (no ffmpeg) ─────────────────────────


class TestClaimWhenGranted:
    def _recording(
        self, orch: ConversionOrchestrator, monkeypatch: pytest.MonkeyPatch
    ) -> list[dict]:
        ran = []
        monkeypatch.setattr(orch, "_run_job", lambda job, slot: ran.append(job))
        return ran

    def test_two_users_conversions_take_turns(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, orch, _coordinator = _make_orchestrator(tmp_path)
        sam = add_test_user(db, "sam")
        mine = [_add_track(db, _root(tmp_path) / f"{n}.flac", codec="flac") for n in "ab"]
        theirs = Track(
            file_path=tmp_path / "sam" / "c.flac",
            metadata=TrackMetaData(codec="flac", duration=1.0, title="C", artist="Art"),
        )
        assert db.add_track(theirs, owner_id=sam)
        first = db.insert_conversion_job(mine[0].uuid_id, "aac", "m4a", 192)
        second = db.insert_conversion_job(mine[1].uuid_id, "aac", "m4a", 192)
        sams = Library(db, sam).insert_conversion_job(theirs.uuid_id, "aac", "m4a", 192)
        ran = self._recording(orch, monkeypatch)

        for _ in range(3):
            orch._claim_and_run(_a_slot())

        # The owner's two queued jobs do not hold sam's: A, B, A, not A, A, B.
        assert [job["id"] for job in ran] == [first, sams, second]
        assert [job["owner_id"] for job in ran] == [db.owner_id, sam, db.owner_id]
        assert all(job["status"] == "running" for job in ran)

    def test_a_call_that_finds_no_queued_job_ends(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        _db, orch, _coordinator = _make_orchestrator(tmp_path)
        ran = self._recording(orch, monkeypatch)

        assert orch._claim_and_run(_a_slot()) is None

        assert ran == []

    def test_a_queued_conversion_survives_a_restart(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, orch, _coordinator = _make_orchestrator(tmp_path)
        source = _root(tmp_path) / "song.flac"
        source.write_bytes(b"fake")
        track = _add_track(db, source, codec="flac")
        job_id = orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision)
        # The server stops before the pool grants the call: the job stays queued.
        assert must(db.get_conversion_job(job_id))["status"] == "queued"

        restarted = _FakeCoordinator()
        again = replace(
            orch,
            encoder_coordinator=restarted,
            _registry=FfmpegProcessRegistry(),
            _turns=UserTurns(),
        )
        ran = self._recording(again, monkeypatch)
        again.resume_queued()
        _run_submitted(restarted)

        assert [job["id"] for job in ran] == [job_id]
        assert must(db.get_conversion_job(job_id))["status"] == "running"

    def test_nothing_queued_starts_after_the_pool_is_closed(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, orch, _ = _make_orchestrator(tmp_path)
        pool = WorkPool(hard_maximum=1, base_budget=1)
        # The coordinator's own submit_conversion, on a real pool.
        orch.encoder_coordinator = SimpleNamespace(
            submit_conversion=MethodType(
                EncoderCoordinator.submit_conversion, SimpleNamespace(pool=pool)
            )
        )
        # Another interactive job holds the one slot, so the conversion waits.
        held = must(
            pool.acquire(WorkLevel.INTERACTIVE, source="tag_edit", should_stop=lambda: False)
        )
        source = _root(tmp_path) / "song.flac"
        source.write_bytes(b"fake")
        track = _add_track(db, source, codec="flac")
        ran = self._recording(orch, monkeypatch)
        job_id = orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision)

        pool.close()
        held.release(finished=True)

        assert pool.wait_idle(5)
        assert ran == []
        assert must(db.get_conversion_job(job_id))["status"] == "queued"

    def test_a_job_cancelled_while_its_call_waited_is_not_run(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, orch, coordinator = _make_orchestrator(tmp_path)
        source = _root(tmp_path) / "song.flac"
        source.write_bytes(b"fake")
        track = _add_track(db, source, codec="flac")
        job_id = orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision)
        assert orch.cancel(_lib(orch), job_id) is True
        ran = self._recording(orch, monkeypatch)

        _run_submitted(coordinator)

        assert ran == []
        assert must(db.get_conversion_job(job_id))["status"] == "cancelled"


# ── a claim that fails is tried again (real pool, injected clock) ───────────


def _a_slot() -> Slot:
    """A real grant on a pool of its own, for a call that only passes the slot along."""
    return Slot(WorkPool(hard_maximum=1, base_budget=1), WorkLevel.BULK, "stand-in", 1)


def _on_a_real_pool(
    # Reason: a namespace stands in for its typed encoder coordinator
    orch,  # noqa: ANN001
    hard_max: int,
) -> tuple[WorkPool, ManualClock]:
    """Wire the orchestrator to a real pool, through the coordinator's own
    submit_conversion; the orchestrator reads the pool's clock."""
    clock = ManualClock(now=0.0)
    pool = WorkPool(
        hard_maximum=hard_max, base_budget=max(1, hard_max - 1), clock=clock, stop_poll_s=0.05
    )
    orch.encoder_coordinator = SimpleNamespace(
        pool=pool,
        submit_conversion=MethodType(
            EncoderCoordinator.submit_conversion, SimpleNamespace(pool=pool)
        ),
    )
    orch._clock = clock
    return pool, clock


def _settled(pool: WorkPool) -> None:
    assert pool.wait_idle(60), "the pool's conversion calls did not end"


def _busy_claims(db: OwnedTestDatabase, monkeypatch: pytest.MonkeyPatch, times: int) -> list[int]:
    """The claim answers busy ``times`` times, then claims; returns the attempts."""
    attempts = []
    real: Callable[..., dict | None] = db.claim_next_conversion

    def claim(**kwargs: object) -> dict | None:
        attempts.append(1)
        if len(attempts) <= times:
            raise sqlite3.OperationalError("database is locked")
        return real(**kwargs)

    monkeypatch.setattr(db, "claim_next_conversion", claim)
    return attempts


def _flac_track(db: OwnedTestDatabase, tmp_path: Path, name: str = "song") -> Track:
    source = _root(tmp_path) / f"{name}.flac"
    write_master(source, "flac")
    return _add_track(db, source, codec="flac")


class _NoOtherLoad(LoadProbe):
    """A load probe that reads no other load on the machine."""

    works = True

    def other_load(self, own: float, hard_max: int) -> float:
        return 0.0


def _wait_for_condition(predicate: Callable[[], bool], timeout_s: float = 10.0) -> None:
    deadline = threading.Event()
    waited = 0.0
    while not predicate():
        assert waited < timeout_s, "the condition never held within the time-out"
        deadline.wait(0.005)
        waited += 0.005


class TestAConversionAtBudgetZeroOnOneCore:
    def test_a_conversion_runs_while_playback_holds_the_budget_at_zero_and_no_background_job_starts(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, orch, _ = _make_orchestrator(tmp_path)
        clock = ManualClock(now=0.0)
        pool = WorkPool(
            hard_maximum=1,
            base_budget=1,
            clock=clock,
            stop_poll_s=0.05,
            load_probe=_NoOtherLoad(),
            adaptive=True,
        )
        orch.encoder_coordinator = SimpleNamespace(
            pool=pool,
            submit_conversion=MethodType(
                EncoderCoordinator.submit_conversion, SimpleNamespace(pool=pool)
            ),
        )
        orch._clock = clock
        source = _root(tmp_path) / "song.flac"
        source.write_bytes(b"fake")
        track = _add_track(db, source, codec="flac")

        events = []
        started = threading.Event()
        finish = threading.Event()

        def run_job(job: dict, slot: Slot) -> None:
            events.append(("conversion started", pool.budget, slot.level))
            started.set()
            assert finish.wait(10), "the test never let the conversion finish"
            events.append(("conversion ended", pool.budget, slot.level))

        monkeypatch.setattr(orch, "_run_job", run_job)

        def background(level: WorkLevel, name: str) -> None:
            slot = pool.acquire(level, source=name, should_stop=lambda: False)
            if slot is None:  # the pool was closed by a failed run
                return
            events.append((name, pool.budget, slot.level))
            slot.release(finished=True)

        threads = [
            threading.Thread(target=background, args=(WorkLevel.BULK, "identity"), daemon=True),
            threading.Thread(
                target=background, args=(WorkLevel.MAINTENANCE, "warmup"), daemon=True
            ),
        ]
        try:
            pool.playback_started()
            assert pool.budget == 0

            job_id = orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision)
            assert started.wait(10), "a conversion never started at budget 0"
            assert pool.running == 1

            for thread in threads:
                thread.start()
            _wait_for_condition(lambda: sum(pool.snapshot().waiting.values()) == 2)
            assert [e[0] for e in events] == ["conversion started"]
            assert events[0][1:] == (0, WorkLevel.INTERACTIVE)

            finish.set()
            _wait_for_condition(lambda: must(db.get_conversion_job(job_id))["status"] != "queued")
            _wait_for_condition(lambda: pool.running == 0)
            # The conversion is over, but playback still holds the budget at 0.
            assert [e[0] for e in events] == ["conversion started", "conversion ended"]

            pool.playback_ended()
            assert pool.budget == 0  # a rise waits for two ticks
            pool.tick()
            assert pool.budget == 0
            assert [e[0] for e in events] == ["conversion started", "conversion ended"]
            pool.tick()
            assert pool.budget == 1
            for thread in threads:
                thread.join(timeout=10)
                assert not thread.is_alive()
            assert pool.wait_idle(10)
        finally:
            finish.set()
            pool.close()

        # Bulk before maintenance, both only after the conversion ended and the budget rose.
        assert [e[0] for e in events] == [
            "conversion started",
            "conversion ended",
            "identity",
            "warmup",
        ]
        assert events[2][1] == 1 and events[3][1] == 1


@pytest.mark.parametrize("hard_max", [1, 12])
class TestAFailedClaimIsTriedAgain:
    def test_a_busy_claim_is_tried_again_after_the_retry_time(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, hard_max: int
    ) -> None:
        db, orch, _ = _make_orchestrator(tmp_path)
        install_conversion_tools(monkeypatch, orch)
        pool, clock = _on_a_real_pool(orch, hard_max)
        track = _flac_track(db, tmp_path)
        attempts = _busy_claims(db, monkeypatch, times=1)

        job_id = orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision)
        _settled(pool)
        assert len(attempts) == 1
        # Busy is no job's failure: the job waits, queued.
        assert must(db.get_conversion_job(job_id))["status"] == "queued"

        clock.now += BUSY_RETRY_S - 1
        pool.tick()
        _settled(pool)
        assert len(attempts) == 1, "the claim was tried again before its retry time"

        clock.now += 1
        pool.tick()
        _settled(pool)
        assert len(attempts) == 2, "the busy claim was never tried again"
        assert must(db.get_conversion_job(job_id))["status"] == "done"
        assert must(db.get_track_by_uuid(track.uuid_id)).metadata.codec == "aac"

    def test_a_claim_busy_for_three_retry_times_is_tried_once_per_retry_time(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, hard_max: int
    ) -> None:
        db, orch, _ = _make_orchestrator(tmp_path)
        install_conversion_tools(monkeypatch, orch)
        pool, clock = _on_a_real_pool(orch, hard_max)
        track = _flac_track(db, tmp_path)
        attempts = _busy_claims(db, monkeypatch, times=3)

        job_id = orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision)
        _settled(pool)
        assert len(attempts) == 1

        for attempt in (2, 3, 4):
            assert must(db.get_conversion_job(job_id))["status"] == "queued"
            pool.tick()  # no retry time has passed: no attempt, no spin
            _settled(pool)
            assert len(attempts) == attempt - 1
            clock.now += BUSY_RETRY_S
            pool.tick()
            _settled(pool)
            assert len(attempts) == attempt

        assert must(db.get_conversion_job(job_id))["status"] == "done"

    def test_each_failed_claim_logs_one_line_with_no_path(
        self,
        tmp_path: Path,
        monkeypatch: pytest.MonkeyPatch,
        caplog: pytest.LogCaptureFixture,
        hard_max: int,
    ) -> None:
        db, orch, _ = _make_orchestrator(tmp_path)
        pool, clock = _on_a_real_pool(orch, hard_max)
        source = _root(tmp_path) / "song.flac"
        source.write_bytes(b"fake")
        track = _add_track(db, source, codec="flac")
        # Busy first, then an error whose text names a path; then the claim works.
        errors = [
            RuntimeError(f"cannot read {tmp_path / 'database.db'}"),
            sqlite3.OperationalError("database is locked"),
        ]
        real: Callable[..., dict | None] = db.claim_next_conversion

        def claim(**kwargs: object) -> dict | None:
            if errors:
                raise errors.pop()
            return real(**kwargs)

        monkeypatch.setattr(db, "claim_next_conversion", claim)
        ran = []
        monkeypatch.setattr(orch, "_run_job", lambda job, slot: ran.append(job["id"]))
        caplog.set_level(logging.INFO, logger="app.services.conversion")

        job_id = orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision)
        _settled(pool)
        for _ in range(2):
            clock.now += BUSY_RETRY_S
            pool.tick()
            _settled(pool)

        assert ran == [job_id]
        lines = [r for r in caplog.records if r.name == "app.services.conversion"]
        assert [(r.levelno, r.getMessage()) for r in lines] == [
            (logging.INFO, "conversion: database busy; retrying later"),
            (logging.ERROR, "conversion claim failed: RuntimeError; calls owed: 1; retrying later"),
        ]
        assert all(r.exc_info is None for r in lines)
        assert "Traceback" not in caplog.text
        assert str(tmp_path) not in caplog.text


def _count_submissions(orch: ConversionOrchestrator) -> list[int]:
    """Count every claim call submitted to the pool from here on."""
    submitted = []
    real = orch.encoder_coordinator.submit_conversion

    def submit(fn: Callable[[Slot], None]) -> None:
        submitted.append(1)
        real(fn)

    orch.encoder_coordinator.submit_conversion = submit
    return submitted


def _failing_claims(
    db: OwnedTestDatabase,
    monkeypatch: pytest.MonkeyPatch,
    clock: ManualClock,
    error: Sequence[Exception],
) -> list[float]:
    """Every claim raises while ``error`` holds one; returns the attempt times."""
    times = []
    real: Callable[..., dict | None] = db.claim_next_conversion

    def claim(**kwargs: object) -> dict | None:
        times.append(clock.now)
        if error:
            raise error[0]
        return real(**kwargs)

    monkeypatch.setattr(db, "claim_next_conversion", claim)
    return times


def _conversion_lines(caplog: pytest.LogCaptureFixture) -> list[tuple[int, str]]:
    return [
        (r.levelno, r.getMessage()) for r in caplog.records if r.name == "app.services.conversion"
    ]


@pytest.mark.parametrize("hard_max", [1, 12])
class TestAFailedRunIsNotAFailedClaim:
    def test_a_run_that_raises_fails_its_job_with_its_own_line_and_no_extra_claim(
        self,
        tmp_path: Path,
        monkeypatch: pytest.MonkeyPatch,
        caplog: pytest.LogCaptureFixture,
        hard_max: int,
    ) -> None:
        db, orch, _ = _make_orchestrator(tmp_path)
        pool, clock = _on_a_real_pool(orch, hard_max)
        source = _root(tmp_path) / "song.flac"
        source.write_bytes(b"fake")
        track = _add_track(db, source, codec="flac")
        submitted = _count_submissions(orch)

        def run_job(job: dict, slot: Slot) -> NoReturn:
            raise RuntimeError(f"cannot read {tmp_path / 'song.flac'}")

        monkeypatch.setattr(orch, "_run_job", run_job)
        caplog.set_level(logging.INFO, logger="app.services.conversion")

        job_id = orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision)
        _settled(pool)
        for wait in (0, BUSY_RETRY_S, 300):
            clock.now += wait
            pool.tick()
            _settled(pool)

        job = must(db.get_conversion_job(job_id))
        assert job["status"] == "failed"
        assert job["error_text"] == CONVERSION_FAILED_TEXT
        assert submitted == [1], "a failed run scheduled another claim"
        lines = _conversion_lines(caplog)
        assert lines == [(logging.ERROR, "conversion failed: RuntimeError")]
        assert not any("claim failed" in text for _, text in lines)
        assert str(tmp_path) not in caplog.text


@pytest.mark.parametrize("hard_max", [1, 12])
class TestALastingClaimErrorBacksOff:
    def test_a_lasting_claim_error_backs_off_to_the_cap_with_one_line_per_tick(
        self,
        tmp_path: Path,
        monkeypatch: pytest.MonkeyPatch,
        caplog: pytest.LogCaptureFixture,
        hard_max: int,
    ) -> None:
        db, orch, _ = _make_orchestrator(tmp_path)
        install_conversion_tools(monkeypatch, orch)
        pool, clock = _on_a_real_pool(orch, hard_max)
        tracks = [_flac_track(db, tmp_path, f"song{i}") for i in range(5)]
        error = [RuntimeError(f"no such table in {tmp_path / 'database.db'}")]
        times = _failing_claims(db, monkeypatch, clock, error)
        caplog.set_level(logging.INFO, logger="app.services.conversion")

        jobs = [orch.enqueue(_lib(orch), t.uuid_id, "aac", 192, t.revision) for t in tracks]
        _settled(pool)
        assert times == [0.0] * 5

        pool.tick()
        _settled(pool)
        failed_line = (
            logging.ERROR,
            "conversion claim failed: RuntimeError; calls owed: 5; retrying later",
        )
        assert _conversion_lines(caplog) == [failed_line], "not one line for five lost calls"

        waits = (5, 10, 20, 40, 80, 160, 300, 300, 300)
        for round_, wait in enumerate(waits, start=1):
            attempts = len(times)
            clock.now += wait - 1
            pool.tick()
            _settled(pool)
            assert len(times) == attempts, f"tried again before a wait of {wait} s"
            clock.now += 1
            pool.tick()
            _settled(pool)
            assert times[attempts:] == [clock.now] * 5, f"not tried again after {wait} s"
            # This round's line is written at the next tick, one for all five calls.
            assert _conversion_lines(caplog) == [failed_line] * round_
        assert all(must(db.get_conversion_job(j))["status"] == "queued" for j in jobs)
        assert str(tmp_path) not in caplog.text

        # The error stops: at the next retry time every queued job converts.
        error.clear()
        clock.now += 300
        pool.tick()
        _settled(pool)
        assert [must(db.get_conversion_job(j))["status"] for j in jobs] == ["done"] * 5
        assert all(must(db.get_track_by_uuid(t.uuid_id)).metadata.codec == "aac" for t in tracks)

        # The wait is set back: the next lasting error is tried again after BUSY_RETRY_S.
        later = _flac_track(db, tmp_path, "later")
        error.append(RuntimeError("no such table"))
        orch.enqueue(_lib(orch), later.uuid_id, "aac", 192, later.revision)
        _settled(pool)
        attempts = len(times)
        clock.now += BUSY_RETRY_S
        pool.tick()
        _settled(pool)
        assert len(times) == attempts + 1, "the wait was not set back after a claim succeeded"


# ── end-to-end pipeline (tool stand-ins) ─────────────────────────────────────


def _tool_calls(
    monkeypatch: pytest.MonkeyPatch, orch: ConversionOrchestrator
) -> list[tuple[str, dict[str, Any]]]:
    """Each media tool call of a conversion, in order, as ``(name, values)``.

    Called after ``install_conversion_tools``: each installed stand-in is wrapped.
    ``values`` are the arguments as the real function binds them, with the
    options' fields (``held`` among them) for a tool that takes ``options``; for
    the probe, ``held`` is what its run would start under. Each start is checked
    against the tool rule, then the installed stand-in answers."""
    calls: list[tuple[str, dict[str, Any]]] = []

    def with_options(
        name: str, real: Callable[..., object], installed: Callable[..., object]
    ) -> Callable[..., object]:
        def record(*args: object, **kwargs: object) -> object:
            values = tool_call(real, *args, **kwargs)
            ffmpeg_runner._check_held(values["options"])
            calls.append((name, values))
            return installed(*args, **kwargs)

        return record

    installed_probe: Callable[..., dict | None] = conversion_module.ffprobe_for_metadata

    def probe(*args: object, **kwargs: object) -> dict | None:
        bound = inspect.signature(metadata_module.ffprobe_for_metadata).bind(*args, **kwargs)
        bound.apply_defaults()
        values = dict(bound.arguments)
        with metadata_module.probe_registration() as options:
            ffmpeg_runner._check_held(options)
            values["held"] = options.held
        calls.append(("ffprobe_for_metadata", values))
        return installed_probe(*args, **kwargs)

    monkeypatch.setattr(
        conversion_module,
        "transcode",
        with_options("transcode", transcoder_module.transcode, conversion_module.transcode),
    )
    monkeypatch.setattr(
        conversion_module,
        "write_metadata_tags",
        with_options(
            "write_metadata_tags",
            metadata_module.write_metadata_tags,
            conversion_module.write_metadata_tags,
        ),
    )
    monkeypatch.setattr(conversion_module, "ffprobe_for_metadata", probe)
    monkeypatch.setattr(
        orch,
        "compute_identity",
        with_options(
            "compute_identity", audio_identity_module.compute_identity, orch.compute_identity
        ),
    )
    monkeypatch.setattr(
        orch,
        "check_strict_decode",
        with_options(
            "check_strict_decode",
            audio_identity_module.check_strict_decode,
            orch.check_strict_decode,
        ),
    )
    return calls


class TestEndToEndConversion:
    def test_flac_to_aac__path_changes__converts_and_updates_db(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, orch, coordinator = _make_orchestrator(tmp_path)
        install_conversion_tools(monkeypatch, orch)
        source = _root(tmp_path) / "song.flac"
        write_master(source, "flac", title="Original Title")
        track = _add_track(db, source, codec="flac", title="DB Title", artist="DB Artist")

        job_id = orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision)
        _run_submitted(coordinator)

        job = must(db.get_conversion_job(job_id))
        assert job["status"] == "done"

        updated = must(db.get_track_by_uuid(track.uuid_id))
        assert updated.metadata.codec == "aac"
        assert str(updated.file_path).endswith(".m4a")
        assert Path(updated.file_path).exists()
        assert not source.exists()
        assert updated.revision > track.revision
        assert db.list_journal_entries() == []
        assert _staging_files(tmp_path) == []

    def test_flac_to_alac__lossless_target__mirrors_source_sample_params(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        # The one case that exercises SourceAudioParams mirroring end to end:
        # a stereo 24-bit/96 kHz source, where ffmpeg's ALAC defaults would
        # otherwise not obviously coincide with the source.
        db, orch, coordinator = _make_orchestrator(tmp_path)
        install_conversion_tools(monkeypatch, orch)
        calls = _tool_calls(monkeypatch, orch)
        source = _root(tmp_path) / "song.flac"
        write_master(source, "flac_24_96")
        track = _add_track(db, source, codec="flac", sample_rate_hz=96000)

        job_id = orch.enqueue(_lib(orch), track.uuid_id, "alac", None, track.revision)
        _run_submitted(coordinator)

        assert must(db.get_conversion_job(job_id))["status"] == "done"
        updated = must(db.get_track_by_uuid(track.uuid_id))
        assert updated.metadata.codec == "alac"
        assert str(updated.file_path).endswith(".m4a")
        stream = _audio_stream(probe_master(Path(updated.file_path)))
        assert stream["codec_name"] == "alac"
        assert [v["source_params"] for n, v in calls if n == "transcode"] == [
            SourceAudioParams(24, 96000, 2)
        ]

    def test_with_the_tool_rule_on_every_tool_of_a_conversion_carries_its_slot(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, orch, coordinator = _make_orchestrator(tmp_path)
        install_conversion_tools(monkeypatch, orch)
        source = _root(tmp_path) / "song.flac"
        write_master(source, "flac")
        track = _add_track(db, source, codec="flac")
        job_id = orch.enqueue(_lib(orch), track.uuid_id, "alac", None, track.revision)
        [(_, (slot,), _)] = coordinator.submitted
        calls = _tool_calls(monkeypatch, orch)
        ffmpeg_runner.require_held(True)

        _run_submitted(coordinator)

        assert must(db.get_conversion_job(job_id))["status"] == "done"
        assert calls and all(v["held"] is slot for _, v in calls)
        names = [name for name, _ in calls]
        assert "transcode" in names
        assert "check_strict_decode" in names
        # Both hashes: the original's, before the transcode, and the result's.
        hashed = [Path(v["path"]).name for n, v in calls if n == "compute_identity"]
        assert len(hashed) == 2
        assert hashed[0] == source.name
        assert ".tagged." in hashed[1]
        # The source probe of a lossless target, and the result's probe.
        assert names.count("ffprobe_for_metadata") == 2
        assert "write_metadata_tags" in names

    def test_mp3_to_mp3_new_bitrate__same_path__replaces_in_place(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, orch, coordinator = _make_orchestrator(tmp_path)
        install_conversion_tools(monkeypatch, orch)
        source = _root(tmp_path) / "song.mp3"
        write_master(source, "mp3_192")
        track = _add_track(db, source, codec="mp3", bitrate_kbps=192.0)

        job_id = orch.enqueue(_lib(orch), track.uuid_id, "mp3", 128, track.revision)
        _run_submitted(coordinator)

        job = must(db.get_conversion_job(job_id))
        assert job["status"] == "done"

        updated = must(db.get_track_by_uuid(track.uuid_id))
        assert updated.metadata.codec == "mp3"
        assert str(updated.file_path) == str(source)
        probed_kbps = int(_audio_stream(probe_master(source))["bit_rate"]) / 1000
        assert probed_kbps == pytest.approx(128, abs=8)
        assert updated.metadata.bitrate_kbps == pytest.approx(128, abs=8)
        assert updated.metadata.bitrate_kbps != track.metadata.bitrate_kbps
        assert updated.revision > track.revision
        assert db.list_journal_entries() == []
        assert _staging_files(tmp_path) == []

    def test_conversion__bakes_db_authoritative_tags_not_stale_source_tags(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, orch, coordinator = _make_orchestrator(tmp_path)
        install_conversion_tools(monkeypatch, orch)
        source = _root(tmp_path) / "song.flac"
        write_master(source, "flac", title="Stale File Title")
        track = _add_track(db, source, codec="flac", title="Fresh DB Title", artist="DB Artist")

        job_id = orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision)
        _run_submitted(coordinator)
        assert must(db.get_conversion_job(job_id))["status"] == "done"

        updated = must(db.get_track_by_uuid(track.uuid_id))
        assert _tag(probe_master(Path(updated.file_path)), "title") == "Fresh DB Title"


_RECORDED_ANSWERS = Path(__file__).parent / "fixtures" / "conversion_identity_probe_answers.json"


def _recorded_source(name: str) -> dict:
    """ffprobe's recorded answer for the source file ``name`` (ffmpeg 9.1)."""
    return json.loads(_RECORDED_ANSWERS.read_text())[name]["source"]


def _flac24_at_96k_surround() -> dict:
    answer = copy.deepcopy(_recorded_source("flac24.flac"))
    stream = _audio_stream(answer)
    stream["sample_rate"] = "96000"
    stream["channels"] = 6
    return answer


@pytest.mark.parametrize(
    "answer,source_codec,expected",
    [
        pytest.param(
            lambda: _recorded_source("flac24.flac"),
            "flac",
            SourceAudioParams(24, 44100, 2),
            id="flac24",
        ),
        pytest.param(
            lambda: _recorded_source("alac24.m4a"),
            "alac",
            SourceAudioParams(24, 44100, 2),
            id="alac24",
        ),
        pytest.param(
            lambda: _recorded_source("flac16.flac"),
            "flac",
            SourceAudioParams(16, 44100, 2),
            id="flac16",
        ),
        pytest.param(
            lambda: _recorded_source("wav16.wav"),
            "pcm_s16le",
            SourceAudioParams(16, 44100, 2),
            id="wav16-from-sample-fmt",
        ),
        pytest.param(
            lambda: _recorded_source("wav24.wav"),
            "pcm_s24le",
            SourceAudioParams(24, 44100, 2),
            id="wav24",
        ),
        pytest.param(
            lambda: _recorded_source("wav_f32.wav"),
            "pcm_f32le",
            SourceAudioParams(None, 44100, 2),
            id="wav-float",
        ),
        pytest.param(
            lambda: _recorded_source("mp3_320.mp3"),
            "mp3",
            SourceAudioParams(16, 44100, 2),
            id="mp3",
        ),
        pytest.param(
            lambda: _recorded_source("aac256.m4a"), "aac", SourceAudioParams(16, 44100, 2), id="aac"
        ),
        pytest.param(
            _flac24_at_96k_surround, "flac", SourceAudioParams(24, 96000, 6), id="flac24-96k-6ch"
        ),
        pytest.param(lambda: None, "flac", None, id="no-answer"),
        pytest.param(lambda: {"streams": [], "format": {}}, "flac", None, id="no-audio-stream"),
    ],
)
def test_the_source_parameters_come_from_the_probe(
    answer: Callable[[], dict | None], source_codec: str, expected: SourceAudioParams | None
) -> None:
    assert conversion_module._source_params_from_probe(answer(), source_codec) == expected


def _assert_db_matches_master(db: OwnedTestDatabase, uuid_id: str) -> dict:
    updated = must(db.get_track_by_uuid(uuid_id))
    stream = _audio_stream(probe_master(Path(updated.file_path)))
    assert updated.metadata.codec == stream["codec_name"]
    assert updated.metadata.sample_rate_hz == int(stream["sample_rate"])
    assert updated.metadata.channels == stream["channels"]
    return stream


class TestRealConversionMatrix:
    @pytest.mark.parametrize(
        "target,bitrate,ext", [("aac", 256, "m4a"), ("alac", None, "m4a"), ("mp3", 320, "mp3")]
    )
    def test_hires_flac_with_cover__converts_keeps_art_and_stores_probed_values(
        self,
        tmp_path: Path,
        monkeypatch: pytest.MonkeyPatch,
        target: str,
        bitrate: int | None,
        ext: str,
    ) -> None:
        db, orch, coordinator = _make_orchestrator(tmp_path)
        install_conversion_tools(monkeypatch, orch)
        calls = _tool_calls(monkeypatch, orch)
        source = _root(tmp_path) / "song.flac"
        write_master(source, "flac_24_96")
        track = _add_track(db, source, codec="flac", sample_rate_hz=96000, has_album_art=True)

        job_id = orch.enqueue(_lib(orch), track.uuid_id, target, bitrate, track.revision)
        _run_submitted(coordinator)

        job = must(db.get_conversion_job(job_id))
        assert job["status"] == "done", job
        updated = must(db.get_track_by_uuid(track.uuid_id))
        assert Path(updated.file_path).suffix == f".{ext}"
        assert not source.exists()
        stream = _assert_db_matches_master(db, track.uuid_id)
        assert stream["codec_name"] == target
        if target == "alac":
            assert [v["source_params"] for n, v in calls if n == "transcode"] == [
                SourceAudioParams(24, 96000, 2)
            ]
        else:
            assert [v["source_params"] for n, v in calls if n == "transcode"] == [None]
        # The cover is carried: the transcode does not drop the picture stream.
        assert [v["strip_video"] for n, v in calls if n == "transcode"] == [False]
        assert _staging_files(tmp_path) == []

    def test_mp3_to_flac__lossy_source__16_bit_output(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, orch, coordinator = _make_orchestrator(tmp_path)
        install_conversion_tools(monkeypatch, orch)
        calls = _tool_calls(monkeypatch, orch)
        source = _root(tmp_path) / "song.mp3"
        write_master(source, "mp3_192")
        track = _add_track(db, source, codec="mp3", bitrate_kbps=192.0)

        job_id = orch.enqueue(_lib(orch), track.uuid_id, "flac", None, track.revision)
        _run_submitted(coordinator)

        assert must(db.get_conversion_job(job_id))["status"] == "done"
        stream = _assert_db_matches_master(db, track.uuid_id)
        assert stream["codec_name"] == "flac"
        assert [v["source_params"] for n, v in calls if n == "transcode"] == [
            SourceAudioParams(16, 44100, 2)
        ]
        updated = must(db.get_track_by_uuid(track.uuid_id))
        assert must(updated.metadata.bitrate_kbps) > 0  # format-level fallback for lossless

    def test_alac_to_flac__keeps_24_bit(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, orch, coordinator = _make_orchestrator(tmp_path)
        install_conversion_tools(monkeypatch, orch)
        calls = _tool_calls(monkeypatch, orch)
        source = _root(tmp_path) / "song.m4a"
        write_master(source, "alac")
        assert int(_audio_stream(probe_master(source))["bits_per_raw_sample"]) == 24
        track = _add_track(db, source, codec="alac", sample_rate_hz=96000)

        job_id = orch.enqueue(_lib(orch), track.uuid_id, "flac", None, track.revision)
        _run_submitted(coordinator)

        assert must(db.get_conversion_job(job_id))["status"] == "done"
        stream = _assert_db_matches_master(db, track.uuid_id)
        assert stream["codec_name"] == "flac"
        assert [v["source_params"] for n, v in calls if n == "transcode"] == [
            SourceAudioParams(24, 96000, 2)
        ]

    def test_surround_96k_flac_to_mp3__stores_resampled_downmixed_probed_values(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, orch, coordinator = _make_orchestrator(tmp_path)
        install_conversion_tools(monkeypatch, orch)
        source = _root(tmp_path) / "song.flac"
        write_master(source, "flac_24_96_surround")
        assert _audio_stream(probe_master(source))["channels"] == 6
        track = _add_track(db, source, codec="flac", sample_rate_hz=96000, channels=6)

        job_id = orch.enqueue(_lib(orch), track.uuid_id, "mp3", 320, track.revision)
        _run_submitted(coordinator)

        job = must(db.get_conversion_job(job_id))
        assert job["status"] == "done", job
        stream = _assert_db_matches_master(db, track.uuid_id)
        assert int(stream["sample_rate"]) <= 48000
        assert stream["channels"] <= 2


# ── WAV sources ──────────────────────────────────────────────────────────────

_WAV_MEDIA = {"pcm_s16le": "wav_s16", "pcm_s24le": "wav_s24", "pcm_f32le": "wav_f32"}


class TestWavSources:
    @pytest.mark.parametrize("pcm_codec", ["pcm_s16le", "pcm_s24le", "pcm_f32le"])
    @pytest.mark.parametrize("target", ["flac", "alac"])
    def test_wav_to_lossless__keeps_rate_channels_and_bit_depth(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, pcm_codec: str, target: str
    ) -> None:
        db, orch, coordinator = _make_orchestrator(tmp_path)
        install_conversion_tools(monkeypatch, orch)
        calls = _tool_calls(monkeypatch, orch)
        source = _root(tmp_path) / "song.wav"
        write_master(source, _WAV_MEDIA[pcm_codec])
        track = _add_track(db, source, codec=pcm_codec, bitrate_kbps=1536.0, sample_rate_hz=48000)

        job_id = orch.enqueue(_lib(orch), track.uuid_id, target, None, track.revision)
        _run_submitted(coordinator)

        job = must(db.get_conversion_job(job_id))
        assert job["status"] == "done", job
        updated = must(db.get_track_by_uuid(track.uuid_id))
        assert Path(updated.file_path).suffix == f".{CODEC_TO_EXT[target]}"
        assert not source.exists()
        stream = _assert_db_matches_master(db, track.uuid_id)
        assert stream["codec_name"] == target
        # The source's depth, rate and channels go to the encoder (a float
        # source has no integer depth to mirror: the encoder's default).
        assert [v["source_params"] for n, v in calls if n == "transcode"] == [
            {
                "pcm_s16le": SourceAudioParams(16, 48000, 2),
                "pcm_s24le": SourceAudioParams(24, 48000, 2),
                "pcm_f32le": SourceAudioParams(None, 48000, 2),
            }[pcm_codec]
        ]
        assert db.list_journal_entries() == []
        assert _staging_files(tmp_path) == []


# ── cancel races in the tag-bake -> commit window ───────────────────────────


def _cancel_race_setup(
    tmp_path: Path, case: str, monkeypatch: pytest.MonkeyPatch
) -> tuple[
    OwnedTestDatabase, ConversionOrchestrator, _FakeCoordinator, Track, Path, Path, bytes, str, int
]:
    """Returns (db, orch, coordinator, track, source, dest, original_bytes, target, bitrate).

    The media tools are the stand-ins and the sources are test masters."""
    db, orch, coordinator = _make_orchestrator(tmp_path)
    install_conversion_tools(monkeypatch, orch)
    if case == "flac_to_aac":  # path-change branch
        source = _root(tmp_path) / "song.flac"
        write_master(source, "flac")
        track = _add_track(db, source, codec="flac")
        target, bitrate, dest = "aac", 192, _root(tmp_path) / "song.m4a"
    elif case == "mp3_to_mp3":  # same-path branch
        source = _root(tmp_path) / "song.mp3"
        write_master(source, "mp3_192")
        track = _add_track(db, source, codec="mp3", bitrate_kbps=192.0)
        target, bitrate, dest = "mp3", 128, source
    elif case == "alac_to_aac":  # same-path branch (.m4a -> .m4a)
        source = _root(tmp_path) / "song.m4a"
        write_master(source, "alac")
        track = _add_track(db, source, codec="alac", sample_rate_hz=96000)
        target, bitrate, dest = "aac", 192, source
    else:
        raise AssertionError(case)
    return db, orch, coordinator, track, source, dest, source.read_bytes(), target, bitrate


_CANCEL_CASES = ["flac_to_aac", "mp3_to_mp3", "alac_to_aac"]


class TestCancelRaces:
    def _assert_cancelled_cleanly(
        self,
        tmp_path: Path,
        db: OwnedTestDatabase,
        track: Track,
        source: Path,
        dest: Path,
        original: bytes,
        job_id: int,
    ) -> None:
        assert must(db.get_conversion_job(job_id))["status"] == "cancelled"
        _assert_track_untouched(db, track, source, original)
        if dest != source:
            assert not dest.exists()
        assert db.list_journal_entries() == []
        assert _staging_files(tmp_path) == []

    @pytest.mark.parametrize("case", _CANCEL_CASES)
    def test_cancel_after_tag_bake_before_lock__nothing_lands(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, case: str
    ) -> None:
        db, orch, coordinator, track, source, dest, original, target, bitrate = _cancel_race_setup(
            tmp_path, case, monkeypatch
        )
        job_id = orch.enqueue(_lib(orch), track.uuid_id, target, bitrate, track.revision)
        real_probe = conversion_module._probe_intrinsic_fields

        def probe_then_cancel(
            path: Path, target_codec: str
        ) -> tuple[str, float | None, int | None, int | None]:
            assert orch.cancel(_lib(orch), job_id) is True
            return real_probe(path, target_codec)

        monkeypatch.setattr(conversion_module, "_probe_intrinsic_fields", probe_then_cancel)

        _run_submitted(coordinator)

        self._assert_cancelled_cleanly(tmp_path, db, track, source, dest, original, job_id)

    @pytest.mark.parametrize("case", _CANCEL_CASES)
    def test_cancel_inside_lock_right_before_commit__commit_refused(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, case: str
    ) -> None:
        # Lands after the in-lock _raise_if_cancelled check passed, so only
        # complete_conversion_job's 'running' condition stands between the
        # cancel and the conversion landing.
        db, orch, coordinator, track, source, dest, original, target, bitrate = _cancel_race_setup(
            tmp_path, case, monkeypatch
        )
        job_id = orch.enqueue(_lib(orch), track.uuid_id, target, bitrate, track.revision)
        real_complete = db.complete_conversion_job
        calls = []

        def cancel_then_complete(*args: object, **kwargs: object) -> tuple[int, int | None]:
            calls.append(kwargs)
            assert orch.cancel(_lib(orch), job_id) is True
            return real_complete(*args, **kwargs)

        monkeypatch.setattr(db, "complete_conversion_job", cancel_then_complete)

        _run_submitted(coordinator)

        assert len(calls) == 1
        self._assert_cancelled_cleanly(tmp_path, db, track, source, dest, original, job_id)

    def test_cancel_after_move_before_commit__path_change_reverted(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, orch, coordinator, track, source, dest, original, target, bitrate = _cancel_race_setup(
            tmp_path, "flac_to_aac", monkeypatch
        )
        job_id = orch.enqueue(_lib(orch), track.uuid_id, target, bitrate, track.revision)
        real_move = master_replace.move_file

        def move_then_cancel(*args: Path, **kwargs: Path) -> MoveResult:
            moved = real_move(*args, **kwargs)
            assert dest.exists()
            assert orch.cancel(_lib(orch), job_id) is True
            return moved

        monkeypatch.setattr(master_replace, "move_file", move_then_cancel)

        _run_submitted(coordinator)

        self._assert_cancelled_cleanly(tmp_path, db, track, source, dest, original, job_id)


# ── cancel-then-re-POST overlap (real threads) ──────────────────────────────

_WAIT_S = 30


class TestCancelThenRepostOverlap:
    def test_cancelled_job_still_running__new_job_converts_once(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        # A user cancels job A while its worker is still mid-transcode, then immediately re-POSTs
        # (job B). B must run to completion while A is still alive, and A's eventual wake-up must
        # neither commit nor touch B's temps or B's converted master.
        db, orch, coordinator = _make_orchestrator(tmp_path)
        install_conversion_tools(monkeypatch, orch)
        source = _root(tmp_path) / "song.flac"
        write_master(source, "flac")
        track = _add_track(db, source, codec="flac")

        job_a = orch.enqueue(_lib(orch), track.uuid_id, "aac", 256, track.revision)
        fn_a, args_a, kwargs_a = coordinator.submitted[-1]

        real_transcode: Callable[..., TranscodeResult] = conversion_module.transcode
        a_entered = threading.Event()
        release_a = threading.Event()
        dests: dict[int, Path] = {}
        a_wait_timed_out = []

        def gated_transcode(
            src: Path,
            dest: Path,
            *args: object,
            # Reason: keyword values differ in type; the fake reads options.job_id
            **kwargs,  # noqa: ANN003
        ) -> TranscodeResult:
            jid = kwargs["options"].job_id
            dests[jid] = dest
            if jid == job_a:
                a_entered.set()
                if not release_a.wait(timeout=_WAIT_S):
                    a_wait_timed_out.append(True)
            return real_transcode(src, dest, *args, **kwargs)

        monkeypatch.setattr(conversion_module, "transcode", gated_transcode)

        thread_a = threading.Thread(target=fn_a, args=args_a, kwargs=kwargs_a, daemon=True)
        thread_a.start()
        try:
            assert a_entered.wait(timeout=_WAIT_S), "job A never reached transcode"
            assert must(db.get_conversion_job(job_a))["status"] == "running"
            assert orch.cancel(_lib(orch), job_a) is True

            # Re-POST right away: allowed, A is no longer queued/running.
            pre_b = must(db.get_track_by_uuid(track.uuid_id))
            job_b = orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, pre_b.revision)
            assert job_b != job_a
            fn_b, args_b, kwargs_b = coordinator.submitted[-1]
            thread_b = threading.Thread(target=fn_b, args=args_b, kwargs=kwargs_b, daemon=True)
            thread_b.start()
            thread_b.join(timeout=_WAIT_S)
            assert not thread_b.is_alive(), "job B did not finish"
            assert thread_a.is_alive()  # A is still parked in its transcode
            assert must(db.get_conversion_job(job_b))["status"] == "done", db.get_conversion_job(
                job_b
            )
        finally:
            release_a.set()
            thread_a.join(timeout=_WAIT_S)
        assert not thread_a.is_alive(), "job A did not finish after release"
        assert a_wait_timed_out == []

        assert must(db.get_conversion_job(job_a))["status"] == "cancelled"
        assert must(db.get_conversion_job(job_b))["status"] == "done"
        updated = must(db.get_track_by_uuid(track.uuid_id))
        assert updated.metadata.codec == "aac"
        assert Path(updated.file_path) == _root(tmp_path) / "song.m4a"
        assert updated.revision == pre_b.revision + 1
        assert sorted(p.name for p in _root(tmp_path).glob("*.m4a")) == ["song.m4a"]
        assert not source.exists()
        assert _audio_stream(probe_master(_root(tmp_path) / "song.m4a"))["codec_name"] == "aac"
        assert set(dests) == {job_a, job_b}
        assert dests[job_a] != dests[job_b]  # job-scoped temp names
        for jid in (job_a, job_b):
            assert dests[jid].name == f"{track.uuid_id}.{jid}.convert.m4a"
        assert _staging_files(tmp_path) == []
        assert db.list_journal_entries() == []


# ── same-path journaling invariant (tool stand-ins) ─────────────────────────


class TestSamePathJournaling:
    def _setup(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> tuple[
        OwnedTestDatabase, ConversionOrchestrator, _FakeCoordinator, Track, Path, bytes, int
    ]:
        db, orch, coordinator = _make_orchestrator(tmp_path)
        install_conversion_tools(monkeypatch, orch)
        source = _root(tmp_path) / "song.mp3"
        write_master(source, "mp3_192")
        track = _add_track(db, source, codec="mp3", bitrate_kbps=192.0)
        job_id = orch.enqueue(_lib(orch), track.uuid_id, "mp3", 128, track.revision)
        return db, orch, coordinator, track, source, source.read_bytes(), job_id

    def test_commit_raises__no_journal_row_master_untouched(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, _orch, coordinator, track, source, original, job_id = self._setup(tmp_path, monkeypatch)

        def boom(*args: object, **kwargs: object) -> NoReturn:
            raise sqlite3.OperationalError("disk I/O error")

        monkeypatch.setattr(db, "complete_conversion_job", boom)

        _run_submitted(coordinator)

        job = must(db.get_conversion_job(job_id))
        assert job["status"] == "failed"
        # An unexpected error is stored as one plain sentence: no text of the
        # error (it may name a path) and no class name.
        assert job["error_text"] == CONVERSION_FAILED_TEXT
        assert db.list_journal_entries() == []
        assert _staging_files(tmp_path) == []
        _assert_track_untouched(db, track, source, original)

        reconcile_journal(db, tmp_path)

        _assert_track_untouched(db, track, source, original)

    def test_crash_after_commit_before_replace__reconcile_redoes_replace(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, _orch, coordinator, track, source, original, _job_id = self._setup(
            tmp_path, monkeypatch
        )
        real_replace = os.replace
        failed = []

        def crash_at_the_tagged_temp(
            src: str | os.PathLike[str],
            dst: str | os.PathLike[str],
            *args: object,
            **kwargs: object,
        ) -> None:
            # The process dies at the swap (a refused swap is another case: it
            # is undone); recovery's later replace goes through.
            if ".tagged." in str(src) and not failed:
                failed.append(src)
                raise Crash()
            return real_replace(src, dst, *args, **kwargs)

        monkeypatch.setattr(conversion_module.os, "replace", crash_at_the_tagged_temp)

        with pytest.raises(Crash):
            _run_submitted(coordinator)

        assert failed, "the in-place replace was never attempted"
        entries = db.list_journal_entries()
        assert len(entries) == 1
        assert entries[0]["intent"] == "convert"
        assert Path(entries[0]["temp_path"]).exists()  # the journal owns the temp
        assert source.read_bytes() == original  # replace hasn't happened yet
        advanced = must(db.get_track_by_uuid(track.uuid_id))
        assert advanced.revision > track.revision

        # Startup: the journal sweep must not eat the journal-owned temp.
        reconcile_conversion_jobs(db, tmp_path / ".staging")
        assert Path(entries[0]["temp_path"]).exists()
        reconcile_journal(db, tmp_path)

        assert db.list_journal_entries() == []
        assert _staging_files(tmp_path) == []
        assert source.read_bytes() != original
        stream = _audio_stream(probe_master(source))
        assert stream["codec_name"] == advanced.metadata.codec == "mp3"
        assert int(stream["bit_rate"]) / 1000 == pytest.approx(128, abs=8)
        assert advanced.metadata.bitrate_kbps == pytest.approx(128, abs=8)


class TestPendingRecovery:
    """A same-path replace that failed in-process and could not be undone
    leaves its journal row + temp for the next startup to finish. Until then a
    new conversion of that track must not run: it would either clobber the
    journal-owned temp or have reconcile later overwrite its result with the
    older one."""

    def _leave_pending_replace(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> tuple[OwnedTestDatabase, ConversionOrchestrator, _FakeCoordinator, Track, Path, Path]:
        db, orch, coordinator, track, source, _original, _job_id = TestSamePathJournaling()._setup(
            tmp_path, monkeypatch
        )
        with monkeypatch.context() as m:
            _fail_tagged_replace(m)
            _refuse_undo(m, db)
            _run_submitted(coordinator)
        [entry] = db.list_journal_entries()
        return db, orch, coordinator, track, source, Path(entry["temp_path"])

    def test_enqueue__journal_row_outstanding__raises_pending_recovery(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, orch, coordinator, track, _source, owned_temp = self._leave_pending_replace(
            tmp_path, monkeypatch
        )
        current = must(db.get_track_by_uuid(track.uuid_id))
        submitted = len(coordinator.submitted)

        with pytest.raises(conversion_module.PendingRecovery):
            orch.enqueue(_lib(orch), track.uuid_id, "mp3", 320, current.revision)

        assert len(coordinator.submitted) == submitted
        assert owned_temp.exists()

    def test_queued_job__journal_row_appears__fails_without_touching_owned_temp(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, orch, coordinator = _make_orchestrator(tmp_path)
        source = _root(tmp_path) / "song.mp3"
        _make_placeholder(source)
        track = _add_track(db, source, codec="mp3", bitrate_kbps=192.0)
        job_id = orch.enqueue(_lib(orch), track.uuid_id, "mp3", 128, track.revision)
        staging = tmp_path / ".staging"
        staging.mkdir(exist_ok=True)
        # Same name scheme an earlier job (id 999) would have used.
        owned = staging / f"{track.uuid_id}.999.tagged.mp3"
        owned.write_bytes(b"owned")
        db.insert_journal_entry(
            "convert", track.uuid_id, old_path=str(source), temp_path=str(owned)
        )

        _run_submitted(coordinator)

        job = must(db.get_conversion_job(job_id))
        assert (job["status"], job["error_text"]) == (
            "failed",
            "This track had an unfinished file operation that the server had not settled "
            "when the conversion ran, so it was not converted.",
        )
        assert track.uuid_id not in job["error_text"]  # a person never sees an internal ID
        assert owned.read_bytes() == b"owned"

    def test_queued_job__a_row_runtime_can_finish_appears__is_settled_and_the_job_converts(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """The fence in the job run: a row the running server can finish (here an
        in-place row whose replace already happened) is finished under the track
        lock, and the conversion goes on instead of refusing."""
        db, orch, coordinator = _make_orchestrator(tmp_path)
        install_conversion_tools(monkeypatch, orch)
        source = _root(tmp_path) / "song.flac"
        write_master(source, "flac")
        track = _add_track(db, source)
        job_id = orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision)
        db.insert_journal_entry("inplace", track.uuid_id, old_path=str(source))

        _run_submitted(coordinator)

        assert must(db.get_conversion_job(job_id))["status"] == "done"
        assert db.list_journal_entries() == []
        assert source.with_suffix(".m4a").exists()

    def test_temp_names_are_job_scoped(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, orch, coordinator = _make_orchestrator(tmp_path)
        install_conversion_tools(monkeypatch, orch)
        source = _root(tmp_path) / "song.flac"
        write_master(source, "flac")
        track = _add_track(db, source)
        job_id = orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision)
        seen = []
        real_transcode: Callable[..., TranscodeResult] = conversion_module.transcode

        def spy(src: Path, dest: Path, *args: object, **kwargs: object) -> TranscodeResult:
            seen.append(dest.name)
            return real_transcode(src, dest, *args, **kwargs)

        monkeypatch.setattr(conversion_module, "transcode", spy)
        _run_submitted(coordinator)

        assert seen == [f"{track.uuid_id}.{job_id}.convert.m4a"]
        assert must(db.get_conversion_job(job_id))["status"] == "done"


class TestWorkerBookkeepingFailures:
    def test_first_read_after_the_claim_raises__job_failed_not_stuck_running(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, orch, coordinator = _make_orchestrator(tmp_path)
        source = _root(tmp_path) / "song.flac"
        source.write_bytes(b"x")
        track = _add_track(db, source)
        job_id = orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision)

        def busy(_job_id: int, **_kwargs: object) -> NoReturn:
            raise sqlite3.OperationalError("database is locked")

        # The claim marks the job running; the run's own first read then fails.
        with monkeypatch.context() as m:
            m.setattr(db, "get_conversion_job", busy)
            _run_submitted(coordinator)

        job = must(db.get_conversion_job(job_id))
        assert job["status"] == "failed"
        # An unexpected error is stored as one plain sentence: no text of the
        # error (it may name a path) and no class name.
        assert job["error_text"] == CONVERSION_FAILED_TEXT
        # No longer "active": the track can be converted again.
        assert orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision) != job_id

    @pytest.mark.parametrize("hard_max", [1, 12])
    def test_mark_running_raises__job_failed_not_stuck_queued(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, hard_max: int
    ) -> None:
        db, orch, _ = _make_orchestrator(tmp_path)
        install_conversion_tools(monkeypatch, orch)
        pool, _clock = _on_a_real_pool(orch, hard_max)
        tracks = [_flac_track(db, tmp_path, name) for name in ("one", "two")]
        real_library = conversion_module.Library
        fails = [RuntimeError("not a busy database")]

        def library(db: Database, owner_id: int, root: Path | None = None) -> Library:
            # The claim has named a job and marked it running; what follows fails once.
            if fails:
                raise fails.pop()
            return real_library(db, owner_id, root)

        monkeypatch.setattr(conversion_module, "Library", library)
        jobs = [orch.enqueue(_lib(orch), t.uuid_id, "aac", 192, t.revision) for t in tracks]
        _settled(pool)

        by_status = {must(db.get_conversion_job(j))["status"]: j for j in jobs}
        # The named job failed, not stuck; the next queued job still ran.
        assert sorted(by_status) == ["done", "failed"]
        job = must(db.get_conversion_job(by_status["failed"]))
        # An unexpected error is stored as one plain sentence: no text of the
        # error (it may name a path) and no class name.
        assert job["error_text"] == CONVERSION_FAILED_TEXT
        # No longer "active": the track can be converted again.
        track = must(db.get_track_by_uuid(job["uuid_id"]))
        assert orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision) != job["id"]
        _settled(pool)

    @pytest.mark.integration
    def test_shutdown__kills_running_ffmpeg(self, tmp_path: Path) -> None:
        _, orch, _ = _make_orchestrator(tmp_path)
        proc = subprocess.Popen(["sleep", "30"], start_new_session=True)
        try:
            orch._registry.register(7, proc)
            orch.shutdown()
            assert proc.wait(timeout=5) != 0
        finally:
            if proc.poll() is None:
                proc.kill()
                proc.wait(timeout=5)

    @pytest.mark.integration
    def test_shutdown__a_conversion_that_starts_its_ffmpeg_afterwards_is_killed(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """A running job between two ffmpeg steps when the server stops has
        nothing registered to kill; the process it starts afterwards is killed on
        arrival instead of outliving the server."""
        from app.services.ffmpeg_runner import FfmpegError, run_ffmpeg

        db, orch, coordinator = _make_orchestrator(tmp_path)
        source = _root(tmp_path) / "song.mp3"
        source.write_bytes(b"x")
        track = _add_track(db, source, codec="mp3", bitrate_kbps=320.0)
        job_id = orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision)
        errors: list[str] = []

        @bound_to(transcode)
        def transcode_starting_a_process(
            src: Path, dest: Path, *args: object, options: ToolOptions, **kwargs: object
        ) -> TranscodeResult:
            # The stop arrives while the job runs but has no process; then the
            # real transcode's step: one ffmpeg process run through the job's
            # registry (a sleep stands in for ffmpeg).
            orch.shutdown()
            try:
                run_ffmpeg(["sleep", "30"], dest, timeout=5, options=options)
            except FfmpegError as e:
                errors.append(str(e))
            return TranscodeResult(ok=False)

        monkeypatch.setattr(conversion_module, "transcode", transcode_starting_a_process)
        _run_submitted(coordinator)

        # Killed on arrival (SIGKILL), not ended by run_ffmpeg's own timeout.
        assert len(errors) == 1 and errors[0].startswith("ffmpeg exited -9"), errors
        assert must(db.get_conversion_job(job_id))["status"] == "queued"
        assert source.read_bytes() == b"x"

    def test_shutdown__a_queued_job_taken_afterwards_stays_queued(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """A queued job a pool thread takes after the stop does not start (it
        would only be killed and stored as failed); it stays queued, and the next
        start resumes it."""
        db, orch, coordinator = _make_orchestrator(tmp_path)
        source = _root(tmp_path) / "song.mp3"
        source.write_bytes(b"x")
        track = _add_track(db, source, codec="mp3", bitrate_kbps=320.0)
        job_id = orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision)
        started: list[Path] = []

        @bound_to(transcode)
        def transcode_spy(
            src: Path, dest: Path, *args: object, **kwargs: object
        ) -> TranscodeResult:
            started.append(dest)
            return TranscodeResult(ok=False)

        monkeypatch.setattr(conversion_module, "transcode", transcode_spy)
        orch.shutdown()
        _run_submitted(coordinator)

        assert started == []
        assert must(db.get_conversion_job(job_id))["status"] == "queued"
        assert source.read_bytes() == b"x"


# ── path-change crash windows (tool stand-ins) ──────────────────────────────


class TestPathChangeCrashWindows:
    """At each crash point, startup's reconcile_journal is run against the
    exact on-disk + DB state the crash would leave (inside the hook, before
    any in-process cleanup can run), and the resulting state is recorded."""

    def _setup(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> tuple[OwnedTestDatabase, ConversionOrchestrator, _FakeCoordinator, Track, Path, Path, int]:
        db, orch, coordinator = _make_orchestrator(tmp_path)
        install_conversion_tools(monkeypatch, orch)
        source = _root(tmp_path) / "song.flac"
        write_master(source, "flac")
        track = _add_track(db, source, codec="flac")
        job_id = orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision)
        return db, orch, coordinator, track, source, _root(tmp_path) / "song.m4a", job_id

    def _snapshot(
        self, db: OwnedTestDatabase, track: Track, source: Path, dest: Path
    ) -> dict[str, object]:
        current = must(db.get_track_by_uuid(track.uuid_id))
        return {
            "journal": db.list_journal_entries(),
            "source_bytes": source.read_bytes() if source.exists() else None,
            "dest_exists": dest.exists(),
            "db_path": str(current.file_path),
            "db_codec": current.metadata.codec,
            "db_revision": current.revision,
            "dest_codec": _audio_stream(probe_master(dest))["codec_name"]
            if dest.exists()
            else None,
        }

    def _assert_reverted(
        self, snap: dict[str, object], track: Track, source: Path, original: bytes
    ) -> None:
        assert snap["journal"] == []
        assert snap["source_bytes"] == original
        assert snap["dest_exists"] is False
        assert snap["db_path"] == str(source)
        assert snap["db_codec"] == "flac"
        assert snap["db_revision"] == track.revision

    def test_crash_after_journal_insert_before_move__old_master_kept(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, _orch, coordinator, track, source, dest, job_id = self._setup(tmp_path, monkeypatch)
        original = source.read_bytes()
        snap = {}

        def crash_before_move(*args: object, **kwargs: object) -> NoReturn:
            assert len(db.list_journal_entries()) == 1
            reconcile_journal(db, tmp_path)
            snap.update(self._snapshot(db, track, source, dest))
            raise Crash()

        monkeypatch.setattr(master_replace, "move_file", crash_before_move)

        with pytest.raises(Crash):
            _run_submitted(coordinator)

        self._assert_reverted(snap, track, source, original)
        reconcile_conversion_jobs(db, tmp_path / ".staging")
        assert must(db.get_conversion_job(job_id))["status"] == "failed"
        assert _staging_files(tmp_path) == []

    def test_crash_after_move_before_commit__new_copy_dropped(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, _orch, coordinator, track, source, dest, job_id = self._setup(tmp_path, monkeypatch)
        original = source.read_bytes()
        real_move = master_replace.move_file
        snap = {}

        def move_then_crash(*args: Path, **kwargs: Path) -> NoReturn:
            assert real_move(*args, **kwargs).moved
            assert dest.exists()
            reconcile_journal(db, tmp_path)
            snap.update(self._snapshot(db, track, source, dest))
            raise Crash()

        monkeypatch.setattr(master_replace, "move_file", move_then_crash)

        with pytest.raises(Crash):
            _run_submitted(coordinator)

        self._assert_reverted(snap, track, source, original)
        reconcile_conversion_jobs(db, tmp_path / ".staging")
        assert must(db.get_conversion_job(job_id))["status"] == "failed"

    def test_crash_after_commit_before_source_unlink__new_master_kept(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, _orch, coordinator, track, source, dest, job_id = self._setup(tmp_path, monkeypatch)
        real_complete = db.complete_conversion_job
        snap = {}

        def commit_then_crash(*args: object, **kwargs: object) -> NoReturn:
            real_complete(*args, **kwargs)
            assert source.exists() and dest.exists()
            reconcile_journal(db, tmp_path)
            snap.update(self._snapshot(db, track, source, dest))
            raise Crash()

        monkeypatch.setattr(db, "complete_conversion_job", commit_then_crash)

        with pytest.raises(Crash):
            _run_submitted(coordinator)

        assert snap["journal"] == []
        assert snap["source_bytes"] is None  # old master removed
        assert snap["dest_exists"] is True
        assert snap["db_path"] == str(dest)
        assert snap["db_codec"] == snap["dest_codec"] == "aac"
        assert snap["db_revision"] > track.revision
        assert must(db.get_conversion_job(job_id))["status"] == "done"


# ── revision re-check (tool stand-ins) ──────────────────────────────────────


class TestRevisionRecheck:
    def test_revision_bumped_during_transcode__fails_track_changed_master_untouched(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, orch, coordinator = _make_orchestrator(tmp_path)
        install_conversion_tools(monkeypatch, orch)
        source = _root(tmp_path) / "song.flac"
        write_master(source, "flac")
        track = _add_track(db, source, codec="flac")
        original = source.read_bytes()
        job_id = orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision)
        real_transcode: Callable[..., TranscodeResult] = conversion_module.transcode

        def edit_then_transcode(*args: object, **kwargs: object) -> TranscodeResult:
            db.apply_track_metadata_edit(
                track.uuid_id, {"title": "Edited"}, track.revision, file_size=SIZE_UNCHANGED
            )
            return real_transcode(*args, **kwargs)

        monkeypatch.setattr(conversion_module, "transcode", edit_then_transcode)

        _run_submitted(coordinator)

        job = must(db.get_conversion_job(job_id))
        assert job["status"] == "failed"
        assert job["error_text"] == TRACK_CHANGED_ERROR
        edited = must(db.get_track_by_uuid(track.uuid_id))
        assert edited.metadata.title == "Edited"
        assert edited.metadata.codec == "flac"
        assert str(edited.file_path) == str(source)
        assert source.read_bytes() == original
        assert not (_root(tmp_path) / "song.m4a").exists()
        assert db.list_journal_entries() == []
        assert _staging_files(tmp_path) == []


# ── case handling ───────────────────────────────────────────────────────────


class TestExtensionCase:
    def test_uppercase_mp3_reencode__converts(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, orch, coordinator = _make_orchestrator(tmp_path)
        install_conversion_tools(monkeypatch, orch)
        source = _root(tmp_path) / "Song.MP3"
        write_master(source, "mp3_192")
        track = _add_track(db, source, codec="mp3", bitrate_kbps=192.0)

        job_id = orch.enqueue(_lib(orch), track.uuid_id, "mp3", 128, track.revision)
        _run_submitted(coordinator)

        assert must(db.get_conversion_job(job_id))["status"] == "done"
        updated = must(db.get_track_by_uuid(track.uuid_id))
        if _is_case_insensitive_fs(tmp_path):
            assert str(updated.file_path) == str(source)  # replaced in place
        audio = [p for p in _root(tmp_path).iterdir() if p.suffix.lower() == ".mp3"]
        assert len(audio) == 1  # never two copies of the master
        stream = _audio_stream(probe_master(Path(updated.file_path)))
        assert int(stream["bit_rate"]) / 1000 == pytest.approx(128, abs=8)
        assert db.list_journal_entries() == []

    def test_uppercase_m4a_alac_to_aac__same_path_on_case_insensitive_fs(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, orch, coordinator = _make_orchestrator(tmp_path)
        install_conversion_tools(monkeypatch, orch)
        source = _root(tmp_path) / "Song.M4A"
        write_master(source, "alac")
        track = _add_track(db, source, codec="alac", sample_rate_hz=96000)
        case_insensitive = _is_case_insensitive_fs(tmp_path)

        job_id = orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision)
        _run_submitted(coordinator)

        assert must(db.get_conversion_job(job_id))["status"] == "done"
        updated = must(db.get_track_by_uuid(track.uuid_id))
        if case_insensitive:
            assert str(updated.file_path) == str(source)
        else:
            assert str(updated.file_path) == str(_root(tmp_path) / "Song.m4a")
            assert not source.exists()
        m4as = [p for p in _root(tmp_path).iterdir() if p.suffix.lower() == ".m4a"]
        assert len(m4as) == 1
        assert _audio_stream(probe_master(Path(updated.file_path)))["codec_name"] == "aac"
        assert db.list_journal_entries() == []
        assert _staging_files(tmp_path) == []


# ── per-user roots and path containment ─────────────────────────────────────


class TestOwnerRootContainment:
    def _spy_transcode(self, monkeypatch: pytest.MonkeyPatch) -> list[tuple[object, ...]]:
        calls = []

        @bound_to(transcode)
        def spy(*a: object, **k: object) -> TranscodeResult:
            calls.append(a)
            return TranscodeResult(ok=False, stderr="must not run")

        monkeypatch.setattr(conversion_module, "transcode", spy)
        return calls

    def _assert_refused(
        self,
        tmp_path: Path,
        db: OwnedTestDatabase,
        orch: ConversionOrchestrator,
        track: Track,
        job_id: int,
        master: Path,
        original: bytes,
        calls: list[tuple[object, ...]],
    ) -> None:
        job = must(db.get_conversion_job(job_id))
        assert job["status"] == "failed"
        # the refusal is stored without either path.
        assert "outside" in job["error_text"], job["error_text"]
        assert str(tmp_path) not in job["error_text"]
        assert calls == []  # never reached the encoder
        assert master.read_bytes() == original
        after = must(db.get_track_by_uuid(track.uuid_id))
        assert after.revision == track.revision
        assert str(after.file_path) == str(track.file_path)
        assert after.metadata.codec == track.metadata.codec
        assert _staging_files(tmp_path) == []
        assert db.list_journal_entries() == []
        assert list(_root(tmp_path).iterdir()) == [] or all(
            p.is_symlink() for p in _root(tmp_path).iterdir()
        )

    def test_relocate_of_master_in_another_users_folder_is_refused(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, orch, coordinator = _make_orchestrator(tmp_path)
        source = tmp_path / "sam" / "Art" / "x.flac"
        _make_placeholder(source)
        track = _add_track(db, source, codec="flac")
        original = source.read_bytes()
        job_id = orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision)
        calls = self._spy_transcode(monkeypatch)

        _run_submitted(coordinator)

        self._assert_refused(tmp_path, db, orch, track, job_id, source, original, calls)
        assert not (tmp_path / "sam" / "Art" / "x.m4a").exists()

    def test_inplace_conversion_of_master_resolving_outside_root_is_refused(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, orch, coordinator = _make_orchestrator(tmp_path)
        outside = tmp_path / "outside"
        _make_placeholder(outside / "x.m4a")
        (_root(tmp_path) / "Art").symlink_to(outside, target_is_directory=True)
        source = _root(tmp_path) / "Art" / "x.m4a"
        track = _add_track(db, source, codec="aac", bitrate_kbps=192.0)
        original = (outside / "x.m4a").read_bytes()
        job_id = orch.enqueue(_lib(orch), track.uuid_id, "aac", 128, track.revision)
        calls = self._spy_transcode(monkeypatch)

        _run_submitted(coordinator)

        self._assert_refused(tmp_path, db, orch, track, job_id, outside / "x.m4a", original, calls)
        assert sorted(p.name for p in outside.iterdir()) == ["x.m4a"]

    def test_second_users_relocate_conversion_lands_under_their_root(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, orch, coordinator = _make_orchestrator(tmp_path)
        install_conversion_tools(monkeypatch, orch)
        sam = add_test_user(db, "sam")
        source = tmp_path / "sam" / "Art" / "x.flac"
        write_master(source, "flac")
        track = Track(
            file_path=source,
            metadata=TrackMetaData(
                codec="flac",
                duration=0.3,
                bitrate_kbps=1000.0,
                sample_rate_hz=44100,
                channels=2,
                title="T",
                artist="Art",
            ),
        )
        assert db.add_track(track, owner_id=sam)
        revision = must(db.get_track_by_uuid(track.uuid_id, owner_id=sam)).revision
        lib = Library(db, sam, root=tmp_path / "sam")

        job_id = orch.enqueue(lib, track.uuid_id, "aac", 192, revision)
        _run_submitted(coordinator)

        assert must(db.get_conversion_job(job_id, owner_id=sam))["status"] == "done"
        new_path = tmp_path / "sam" / "Art" / "x.m4a"
        assert new_path.exists()
        assert not source.exists()
        updated = must(db.get_track_by_uuid(track.uuid_id, owner_id=sam))
        assert str(updated.file_path) == str(new_path)
        assert updated.metadata.codec == "aac"
        assert list(_root(tmp_path).iterdir()) == []
        assert _staging_files(tmp_path) == []


# ── cache eviction ──────────────────────────────────────────────────────────


class TestCacheEviction:
    def test_successful_conversion__evicts_both_caches(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, orch, coordinator = _make_orchestrator(tmp_path)
        install_conversion_tools(monkeypatch, orch)
        source = _root(tmp_path) / "song.flac"
        write_master(source, "flac")
        track = _add_track(db, source, codec="flac")
        evicted = {"cache": [], "default": []}
        monkeypatch.setattr(orch.cache, "remove_all_for_uuid", evicted["cache"].append)
        monkeypatch.setattr(orch.default_cache, "remove_all_for_uuid", evicted["default"].append)

        job_id = orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision)
        _run_submitted(coordinator)

        assert must(db.get_conversion_job(job_id))["status"] == "done"
        assert track.uuid_id in evicted["cache"]
        assert track.uuid_id in evicted["default"]

    def test_failed_conversion__does_not_evict(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, orch, coordinator = _make_orchestrator(tmp_path)
        source = _root(tmp_path) / "song.flac"
        _make_placeholder(source)
        track = _add_track(db, source, codec="flac")
        # Both caches the orchestrator evicts through (evict_track_caches).
        evicted = {"cache": [], "default": []}
        monkeypatch.setattr(orch.cache, "remove_all_for_uuid", evicted["cache"].append)
        monkeypatch.setattr(orch.default_cache, "remove_all_for_uuid", evicted["default"].append)
        monkeypatch.setattr(
            "app.services.conversion.transcode",
            bound_to(transcode)(lambda *a, **k: TranscodeResult(ok=False, stderr="boom")),
        )

        job_id = orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision)
        _run_submitted(coordinator)

        job = must(db.get_conversion_job(job_id))
        assert (job["status"], job["error_text"]) == (
            "failed",
            "The conversion failed. The original was kept.",
        )
        assert evicted == {"cache": [], "default": []}

    def test_no_default_cache__converts_without_error(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, orch, coordinator = _make_orchestrator(tmp_path, default_cache=None)
        install_conversion_tools(monkeypatch, orch)
        source = _root(tmp_path) / "song.flac"
        write_master(source, "flac")
        track = _add_track(db, source, codec="flac")
        evicted = []
        monkeypatch.setattr(orch.cache, "remove_all_for_uuid", evicted.append)

        job_id = orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision)
        _run_submitted(coordinator)

        assert must(db.get_conversion_job(job_id))["status"] == "done"
        assert track.uuid_id in evicted


# ── tag bake (tool stand-ins) ───────────────────────────────────────────────


class TestTagBake:
    def test_null_db_column__file_tag_preserved(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, orch, coordinator = _make_orchestrator(tmp_path)
        install_conversion_tools(monkeypatch, orch)
        source = _root(tmp_path) / "song.flac"
        write_master(source, "flac", track="7", genre="FileGenre")
        track = _add_track(db, source, codec="flac", track_number=None, genre=None)

        orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision)
        _run_submitted(coordinator)

        updated = must(db.get_track_by_uuid(track.uuid_id))
        probe = probe_master(Path(updated.file_path))
        assert (_tag(probe, "track") or "").split("/")[0] == "7"
        assert _tag(probe, "genre") == "FileGenre"

    def test_non_null_db_column__overrides_file_tag(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, orch, coordinator = _make_orchestrator(tmp_path)
        install_conversion_tools(monkeypatch, orch)
        source = _root(tmp_path) / "song.flac"
        write_master(source, "flac", track="7", genre="FileGenre")
        track = _add_track(db, source, codec="flac", track_number=3, genre="DbGenre")

        orch.enqueue(_lib(orch), track.uuid_id, "mp3", 192, track.revision)
        _run_submitted(coordinator)

        updated = must(db.get_track_by_uuid(track.uuid_id))
        probe = probe_master(Path(updated.file_path))
        assert (_tag(probe, "track") or "").split("/")[0] == "3"
        assert _tag(probe, "genre") == "DbGenre"


# ── a same-file conversion whose final swap is refused ─────────────────────
#
# The conversion fails and says to convert again; one attempt. A refused swap is
# undone in one transaction: the catalog row reads as before the conversion (at a
# new revision), the journal row and the staged copy go, and the job fails with a
# sentence that says so. Only when that undo cannot be made does the state stay
# what a crash at that instant leaves: the job is failed with the sentence that
# says the next start checks it, its journal row and staged file are kept, the
# running server does not put the file in place, and the next start puts it in
# place, bumps the track's revision and marks the job done, or ends it failed with
# a true sentence when the swap can never happen.

SWAP_REFUSED_TEXT = (
    "The converted file could not replace the original, so the original was kept. Convert it again."
)
PERMISSION_SENTENCE = (
    "The server doesn't have permission to read this music. The server's admin needs to fix it."
)
SWAP_PENDING_TEXT = (
    "The conversion could not be finished. The server checks this track at its next start."
)
SWAP_LOST_TEXT = "The converted file was lost, so the original was kept. Convert it again."
SWAP_UNPROVEN_TEXT = (
    "The server could not confirm whether the converted file was put in place, "
    "so it cannot say which file the track has now."
)


def _fail_tagged_replace(
    monkeypatch: pytest.MonkeyPatch, times: int = 1, *, after: bool = False
) -> list[Path]:
    """``os.replace`` of a staged converted file raises ``times`` times, then
    works. ``after``: the rename happens and the error is reported all the same."""
    real_replace = os.replace
    failures = []

    def replace(
        src: str | os.PathLike[str], dst: str | os.PathLike[str], *args: object, **kwargs: object
    ) -> None:
        if ".tagged." in str(src) and len(failures) < times:
            failures.append(Path(src))
            if after:
                real_replace(src, dst, *args, **kwargs)
            raise OSError("simulated rename failure")
        return real_replace(src, dst, *args, **kwargs)

    monkeypatch.setattr(conversion_module.os, "replace", replace)
    return failures


def _copy_over_then_fail_tagged_replace(
    monkeypatch: pytest.MonkeyPatch, *, into_the_file: bool
) -> list[Path]:
    """``os.replace`` of a staged converted file as a file system without a real
    rename makes it: the staged bytes are put at the destination's name
    (``into_the_file``: written into the file that is there; else a new file
    takes the name), then it fails, and the staged file is still there."""
    real_replace = os.replace
    failures = []

    def replace(
        src: str | os.PathLike[str], dst: str | os.PathLike[str], *args: object, **kwargs: object
    ) -> None:
        if ".tagged." in str(src) and not failures:
            failures.append(Path(src))
            if into_the_file:
                # The same file, written over: a later time of its own, so that
                # telling it apart never rests on the timestamp resolution.
                before = os.stat(dst)
                Path(dst).write_bytes(Path(src).read_bytes())
                os.utime(dst, ns=(before.st_atime_ns, before.st_mtime_ns + 1_000_000_000))
            else:
                copy = Path(str(dst) + ".copy")
                copy.write_bytes(Path(src).read_bytes())
                real_replace(copy, dst)
            raise OSError("simulated failure after the copy")
        return real_replace(src, dst, *args, **kwargs)

    monkeypatch.setattr(conversion_module.os, "replace", replace)
    return failures


def _refuse_undo(monkeypatch: pytest.MonkeyPatch, db: OwnedTestDatabase) -> None:
    """The database refuses the transaction that takes the conversion back."""

    def busy(*args: object, **kwargs: object) -> NoReturn:
        raise sqlite3.OperationalError("database is locked")

    monkeypatch.setattr(db, "undo_inplace_conversion", busy)


def _catalog_row(db: OwnedTestDatabase, uuid_id: str) -> tuple[dict, dict]:
    """Every stored column of the track but its revision and change time."""
    [track] = sql_dicts(db, "SELECT * FROM tracks WHERE uuid_id = ?", (uuid_id,))
    [meta] = sql_dicts(db, "SELECT * FROM trackmetadata WHERE uuid_id = ?", (uuid_id,))
    for name in ("revision", "last_updated"):
        track.pop(name)
    return track, meta


def _start(db: OwnedTestDatabase, tmp_path: Path) -> None:
    """The next start's recovery, in main.py's order."""
    reconcile_journal(db, tmp_path)
    reconcile_conversion_jobs(db, tmp_path / ".staging")


class TestSameFileSwapRefused:
    def _setup(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> tuple[
        OwnedTestDatabase, ConversionOrchestrator, _FakeCoordinator, Track, Path, bytes, int
    ]:
        db, orch, coordinator, track, source, original, job_id = TestSamePathJournaling()._setup(
            tmp_path, monkeypatch
        )
        return db, orch, coordinator, track, source, original, job_id

    def _not_undone(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> tuple[OwnedTestDatabase, ConversionOrchestrator, Track, Path, bytes, int, dict]:
        """The swap was refused and the undo's transaction too: the row and the
        staged copy are kept, as after a crash at that instant."""
        db, orch, coordinator, track, source, original, job_id = self._setup(tmp_path, monkeypatch)
        with monkeypatch.context() as m:  # the faults end with the job
            failures = _fail_tagged_replace(m)
            _refuse_undo(m, db)
            _run_submitted(coordinator)
        assert len(failures) == 1
        [entry] = db.list_journal_entries()
        return db, orch, track, source, original, job_id, entry

    def test_a_refused_swap_fails_the_job_and_keeps_the_original(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, _orch, coordinator, track, source, original, job_id = self._setup(tmp_path, monkeypatch)
        before = _catalog_row(db, track.uuid_id)
        seen = []
        real_undo = db.undo_inplace_conversion

        def undo(*args: object, **kwargs: object) -> int | None:
            # What a client that syncs in this instant reads: the committed row.
            seen.append(db.get_track_by_uuid(track.uuid_id))
            return real_undo(*args, **kwargs)

        monkeypatch.setattr(db, "undo_inplace_conversion", undo)
        failures = _fail_tagged_replace(monkeypatch)

        _run_submitted(coordinator)

        assert len(failures) == 1  # one attempt, no retry
        job = must(db.get_conversion_job(job_id))
        assert (job["status"], job["error_text"]) == ("failed", SWAP_REFUSED_TEXT)
        assert source.read_bytes() == original
        assert _catalog_row(db, track.uuid_id) == before
        assert db.list_journal_entries() == [] and _staging_files(tmp_path) == []
        assert sql_rows(db, "SELECT COUNT(*) FROM storage_reservations") == [(0,)]
        # A client that read the committed row reads the track again.
        [committed] = seen
        assert committed.metadata.bitrate_kbps == pytest.approx(128, abs=8)
        assert (
            track.revision < committed.revision < must(db.get_track_by_uuid(track.uuid_id)).revision
        )

    def test_a_swap_refused_by_permission_stores_the_sentence_and_cannot_be_retried(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
    ) -> None:
        from app.core import permission_refusal

        monkeypatch.setattr(permission_refusal, "_named", permission_refusal.NamedPaths(limit=1000))
        db, _orch, coordinator, track, source, original, job_id = self._setup(tmp_path, monkeypatch)
        before = _catalog_row(db, track.uuid_id)
        real_replace = os.replace
        failures = []

        def replace(
            src: str | os.PathLike[str],
            dst: str | os.PathLike[str],
            *args: object,
            **kwargs: object,
        ) -> None:
            if ".tagged." in str(src) and not failures:
                failures.append(Path(src))
                raise PermissionError(errno.EACCES, "Permission denied")
            return real_replace(src, dst, *args, **kwargs)

        monkeypatch.setattr(conversion_module.os, "replace", replace)

        with caplog.at_level(logging.WARNING, logger="uvicorn.error"):
            _run_submitted(coordinator)

        assert len(failures) == 1
        job = must(db.get_conversion_job(job_id))
        assert (job["status"], job["error_text"], job["retryable"]) == (
            "failed",
            PERMISSION_SENTENCE,
            0,
        )
        lines = [
            r.getMessage()
            for r in caplog.records
            if r.name == "uvicorn.error" and "Permission refused for user" in r.getMessage()
        ]
        assert len(lines) == 1, lines
        assert "the server tried to open the file for writing" in lines[0]
        assert source.read_bytes() == original
        assert db.list_journal_entries() == []
        assert _catalog_row(db, track.uuid_id) == before

    def test_after_a_refused_swap_the_next_start_changes_nothing(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, _orch, coordinator, track, source, original, job_id = self._setup(tmp_path, monkeypatch)
        with monkeypatch.context() as m:
            _fail_tagged_replace(m)
            _run_submitted(coordinator)
        undone = db.get_track_by_uuid(track.uuid_id)

        _start(db, tmp_path)

        assert source.read_bytes() == original
        assert db.get_track_by_uuid(track.uuid_id) == undone
        job = must(db.get_conversion_job(job_id))
        assert (job["status"], job["error_text"]) == ("failed", SWAP_REFUSED_TEXT)

    def test_after_a_refused_swap_the_track_is_edited_and_converted_again(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """ "Convert it again." is true: nothing of the failed job is in the way."""
        from app.services.track_edit import WriteMode
        from app.services.track_editor import TrackEditor

        db, orch, coordinator, track, _source, _original, _job_id = self._setup(
            tmp_path, monkeypatch
        )
        with monkeypatch.context() as m:
            _fail_tagged_replace(m)
            _run_submitted(coordinator)

        current = must(db.get_track_by_uuid(track.uuid_id))
        revision, _ = TrackEditor(tmp_path, tmp_path / ".staging").apply_edit(
            _lib(orch),
            track.uuid_id,
            {"title": "Edited"},
            current.revision,
            WriteMode.db_and_master,
        )
        again = orch.enqueue(_lib(orch), track.uuid_id, "mp3", 128, revision)
        _run_submitted(coordinator)

        job = must(db.get_conversion_job(again))
        assert (job["status"], job["error_text"]) == ("done", None)
        assert must(db.get_track_by_uuid(track.uuid_id)).metadata.bitrate_kbps == pytest.approx(
            128, abs=8
        )
        assert db.list_journal_entries() == [] and _staging_files(tmp_path) == []

    def test_a_refused_swap_leaves_the_identity_marked_for_a_new_hash(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """The undo does not put the old digest back as current (it restores no
        identity): the worker hashes the unchanged file again."""
        db, orch, coordinator, track, _source, _original, _job_id = self._setup(
            tmp_path, monkeypatch
        )
        sql_exec(
            db,
            "UPDATE track_audio_identity SET exact_state = 'current', "
            "exact_kind = 'packets_sha256', exact_digest = 'old', match_state = 'current' "
            "WHERE uuid_id = ?",
            (track.uuid_id,),
        )
        generation = must(db.get_audio_identity(track.uuid_id, owner_id=db.owner_id))["generation"]
        notified = []
        orch.identity_signal = type(
            "Signal", (), {"notify": lambda self: notified.append(db.list_journal_entries())}
        )()
        _fail_tagged_replace(monkeypatch)

        _run_submitted(coordinator)

        row = must(db.get_audio_identity(track.uuid_id, owner_id=db.owner_id))
        assert (row["exact_state"], row["exact_digest"], row["match_state"]) == (
            "pending",
            None,
            "pending",
        )
        assert row["generation"] > generation
        assert notified == [
            []
        ]  # woken once, after the journal row went (the worker skips a journaled track)

    def test_a_refused_swap_that_cannot_be_undone_fails_the_job_until_the_next_start(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        from app.services.track_edit import WriteMode
        from app.services.track_editor import MasterWriteError, TrackEditor

        db, orch, track, source, original, job_id, entry = self._not_undone(tmp_path, monkeypatch)

        job = must(db.get_conversion_job(job_id))
        assert (job["status"], job["error_text"]) == ("failed", SWAP_PENDING_TEXT)
        assert entry["intent"] == "convert" and Path(entry["temp_path"]).is_file()
        assert source.read_bytes() == original
        current = must(db.get_track_by_uuid(track.uuid_id))
        # Like any kept row: the track's edits and conversions wait for it.
        with pytest.raises(MasterWriteError):
            TrackEditor(tmp_path, tmp_path / ".staging").apply_edit(
                _lib(orch),
                track.uuid_id,
                {"title": "Edited"},
                current.revision,
                WriteMode.db_and_master,
            )
        with pytest.raises(conversion_module.PendingRecovery):
            orch.enqueue(_lib(orch), track.uuid_id, "mp3", 128, current.revision)

    def test_an_undo_that_answers_nothing_was_undone_keeps_the_row_and_the_staged_copy(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """ "Nothing was undone" (None) is treated like a refused undo, not like an
        undo."""
        db, _orch, coordinator, _track, source, original, job_id = self._setup(
            tmp_path, monkeypatch
        )
        with monkeypatch.context() as m:
            _fail_tagged_replace(m)
            m.setattr(db, "undo_inplace_conversion", lambda *args, **kwargs: None)
            _run_submitted(coordinator)

        job = must(db.get_conversion_job(job_id))
        assert (job["status"], job["error_text"]) == ("failed", SWAP_PENDING_TEXT)
        [entry] = db.list_journal_entries()
        staged = Path(entry["temp_path"]).read_bytes()
        assert source.read_bytes() == original

        _start(db, tmp_path)

        job = must(db.get_conversion_job(job_id))
        assert (job["status"], job["error_text"]) == ("done", None)
        assert source.read_bytes() == staged

    def test_a_swap_that_reports_an_error_after_it_happened_is_not_undone(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """The staged copy is gone, so the rename may have happened: nothing is
        taken back, and the next start reads the file and says done."""
        db, _orch, coordinator, track, source, original, job_id = self._setup(tmp_path, monkeypatch)
        with monkeypatch.context() as m:
            _fail_tagged_replace(m, after=True)
            _run_submitted(coordinator)

        job = must(db.get_conversion_job(job_id))
        assert (job["status"], job["error_text"]) == ("failed", SWAP_PENDING_TEXT)
        assert source.read_bytes() != original
        assert len(db.list_journal_entries()) == 1
        assert must(db.get_track_by_uuid(track.uuid_id)).metadata.bitrate_kbps == pytest.approx(
            128, abs=8
        )

        _start(db, tmp_path)

        job = must(db.get_conversion_job(job_id))
        assert (job["status"], job["error_text"]) == ("done", None)
        assert source.read_bytes() != original
        assert db.list_journal_entries() == []

    @pytest.mark.parametrize(
        "into_the_file",
        [True, False],
        ids=["written into the original", "a new file under the original's name"],
    )
    def test_a_swap_that_wrote_over_the_original_and_kept_the_staged_copy_is_not_undone(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, into_the_file: bool
    ) -> None:
        """A file system without a real rename may copy the staged file over the
        original and then fail with the staged file still there. A staged copy
        that is still there proves nothing then: the original is gone, so the
        catalog must keep describing the converted file, and the next start
        settles the job."""
        db, _orch, coordinator, track, source, original, job_id = self._setup(tmp_path, monkeypatch)
        with monkeypatch.context() as m:
            failures = _copy_over_then_fail_tagged_replace(m, into_the_file=into_the_file)
            _run_submitted(coordinator)

        assert len(failures) == 1
        job = must(db.get_conversion_job(job_id))
        assert (job["status"], job["error_text"]) == ("failed", SWAP_PENDING_TEXT)
        [entry] = db.list_journal_entries()
        staged = Path(entry["temp_path"]).read_bytes()
        assert source.read_bytes() == staged != original
        # Not written back to the original's values: the file is the converted one.
        assert must(db.get_track_by_uuid(track.uuid_id)).metadata.bitrate_kbps == pytest.approx(
            128, abs=8
        )

        _start(db, tmp_path)

        job = must(db.get_conversion_job(job_id))
        assert (job["status"], job["error_text"]) == ("done", None)
        assert source.read_bytes() == staged
        assert db.list_journal_entries() == [] and _staging_files(tmp_path) == []

    def test_a_refused_swap_whose_original_cannot_be_examined_is_not_undone(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """The master could not be examined before the swap nor after it: two
        unknowns are not "the same file". Nothing is taken back."""
        db, _orch, coordinator, track, _source, _original, job_id = self._setup(
            tmp_path, monkeypatch
        )
        with monkeypatch.context() as m:
            m.setattr(conversion_module, "_master_identity", lambda path: None)
            failures = _fail_tagged_replace(m)
            _run_submitted(coordinator)

        assert len(failures) == 1
        job = must(db.get_conversion_job(job_id))
        assert (job["status"], job["error_text"]) == ("failed", SWAP_PENDING_TEXT)
        [entry] = db.list_journal_entries()
        assert Path(entry["temp_path"]).is_file()
        assert must(db.get_track_by_uuid(track.uuid_id)).metadata.bitrate_kbps == pytest.approx(
            128, abs=8
        )

    def test_a_refused_swap_that_removed_the_original_is_not_undone(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """A rename that removes what is at the destination and then fails: the
        staged copy is still there and the original is gone. The catalog keeps
        describing the converted file, and the next start puts it in place."""
        db, _orch, coordinator, track, source, _original, job_id = self._setup(
            tmp_path, monkeypatch
        )
        real_replace = os.replace
        failures = []

        def remove_then_fail(
            src: str | os.PathLike[str],
            dst: str | os.PathLike[str],
            *args: object,
            **kwargs: object,
        ) -> None:
            if ".tagged." in str(src) and not failures:
                failures.append(Path(src))
                os.unlink(dst)
                raise OSError("simulated failure after the destination was removed")
            return real_replace(src, dst, *args, **kwargs)

        with monkeypatch.context() as m:
            m.setattr(conversion_module.os, "replace", remove_then_fail)
            _run_submitted(coordinator)

        assert len(failures) == 1 and not source.exists()
        job = must(db.get_conversion_job(job_id))
        assert (job["status"], job["error_text"]) == ("failed", SWAP_PENDING_TEXT)
        [entry] = db.list_journal_entries()
        staged = Path(entry["temp_path"]).read_bytes()
        assert must(db.get_track_by_uuid(track.uuid_id)).metadata.bitrate_kbps == pytest.approx(
            128, abs=8
        )

        _start(db, tmp_path)

        job = must(db.get_conversion_job(job_id))
        assert (job["status"], job["error_text"]) == ("done", None)
        assert source.read_bytes() == staged
        assert db.list_journal_entries() == [] and _staging_files(tmp_path) == []

    def test_a_swap_that_wrote_through_a_linked_original_is_not_undone(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """The master's path is a link: bytes written through it change the file
        it points to and leave the link itself as it was."""
        db, _orch, coordinator, track, source, original, job_id = self._setup(tmp_path, monkeypatch)
        target = source.with_name("kept elsewhere.mp3")
        source.rename(target)
        source.symlink_to(target)
        with monkeypatch.context() as m:
            failures = _copy_over_then_fail_tagged_replace(m, into_the_file=True)
            _run_submitted(coordinator)

        assert len(failures) == 1
        job = must(db.get_conversion_job(job_id))
        assert (job["status"], job["error_text"]) == ("failed", SWAP_PENDING_TEXT)
        [entry] = db.list_journal_entries()
        assert source.is_symlink()
        assert target.read_bytes() == Path(entry["temp_path"]).read_bytes() != original
        assert must(db.get_track_by_uuid(track.uuid_id)).metadata.bitrate_kbps == pytest.approx(
            128, abs=8
        )

    def test_the_running_server_never_puts_the_file_in_place(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """The idle pass leaves the row to the next start, also when its staged
        file has gone missing meanwhile."""
        from app.services.track_editor import finish_kept_journal_rows

        db, orch, track, source, original, job_id, entry = self._not_undone(tmp_path, monkeypatch)
        committed = must(db.get_track_by_uuid(track.uuid_id))

        assert finish_kept_journal_rows(db, tmp_path, orch.track_locks) == 0
        Path(entry["temp_path"]).unlink()
        assert finish_kept_journal_rows(db, tmp_path, orch.track_locks) == 0

        assert source.read_bytes() == original
        assert len(db.list_journal_entries()) == 1
        job = must(db.get_conversion_job(job_id))
        assert (job["status"], job["error_text"]) == ("failed", SWAP_PENDING_TEXT)
        assert must(db.get_track_by_uuid(track.uuid_id)).revision == committed.revision

    def test_the_next_start_puts_it_in_place_bumps_the_revision_and_marks_it_done(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, _orch, track, source, _original, job_id, entry = self._not_undone(tmp_path, monkeypatch)
        staged = Path(entry["temp_path"]).read_bytes()
        committed = must(db.get_track_by_uuid(track.uuid_id))

        _start(db, tmp_path)

        assert source.read_bytes() == staged
        job = must(db.get_conversion_job(job_id))
        assert (job["status"], job["error_text"]) == ("done", None)
        assert db.list_journal_entries() == [] and _staging_files(tmp_path) == []
        # apps learn that the audio changed.
        assert must(db.get_track_by_uuid(track.uuid_id)).revision > committed.revision

    def test_a_lost_staged_file_ends_the_job_failed_with_the_database_back_in_line(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, _orch, track, source, original, job_id, entry = self._not_undone(tmp_path, monkeypatch)
        Path(entry["temp_path"]).unlink()  # deleted outside the app
        committed = must(db.get_track_by_uuid(track.uuid_id))
        assert committed.metadata.bitrate_kbps == pytest.approx(128, abs=8)

        _start(db, tmp_path)

        assert source.read_bytes() == original
        job = must(db.get_conversion_job(job_id))
        assert (job["status"], job["error_text"]) == ("failed", SWAP_LOST_TEXT)
        after = must(db.get_track_by_uuid(track.uuid_id))
        assert after.metadata.bitrate_kbps == pytest.approx(192, abs=8)  # the file's own
        assert after.revision > committed.revision
        assert db.list_journal_entries() == []

    def test_another_track_at_the_path_ends_the_job_failed_and_keeps_it(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, _orch, _track, source, _original, job_id, entry = self._not_undone(
            tmp_path, monkeypatch
        )
        source.unlink()  # A's master vanished outside the app; an import placed B there
        source.write_bytes(b"track B's only copy")
        # Two rows naming one file: the state the unique index now refuses.
        allow_two_tracks_on_one_path(db)
        _add_track(db, source, codec="mp3", bitrate_kbps=192.0, title="B")

        _start(db, tmp_path)

        assert source.read_bytes() == b"track B's only copy"
        job = must(db.get_conversion_job(job_id))
        assert (job["status"], job["error_text"]) == ("failed", SWAP_UNPROVEN_TEXT)
        assert Path(entry["temp_path"]).is_file()  # kept as evidence
        assert len(db.list_journal_entries()) == 1

    def test_a_track_that_moved_on_ends_the_job_failed(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, _orch, track, source, original, job_id, _entry = self._not_undone(tmp_path, monkeypatch)
        other = source.with_name("other.mp3")
        other.write_bytes(original)
        set_track_path(db, track.uuid_id, other)

        _start(db, tmp_path)

        # The startup settle: the old path's copy has the track's own audio, so it
        # is removed as redundant; the track's file stays.
        assert other.read_bytes() == original
        assert not source.exists() or source.read_bytes() == original
        job = must(db.get_conversion_job(job_id))
        assert (job["status"], job["error_text"]) == ("failed", TRACK_CHANGED_ERROR)
        assert db.list_journal_entries() == []

    @pytest.mark.parametrize("crash_at", ["replace", "undo", "failed_mark", "after_failed"])
    def test_a_crash_before_the_undo_ends_like_a_crash_before_the_swap(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, crash_at: str
    ) -> None:
        """A crash at the swap itself (between the commit and the rename), after
        the refused swap and before its undo, or on the way of an undo that was
        refused: the next start puts the converted file in place, and the job is
        done."""
        db, _orch, coordinator, track, source, original, job_id = self._setup(tmp_path, monkeypatch)

        def crash(*args: object, **kwargs: object) -> NoReturn:
            raise Crash()

        with monkeypatch.context() as m:  # the faults end with the crashed process
            if crash_at == "replace":
                real_replace = os.replace
                m.setattr(
                    conversion_module.os,
                    "replace",
                    lambda src, dst, *a, **k: (
                        crash() if ".tagged." in str(src) else real_replace(src, dst, *a, **k)
                    ),
                )
            else:
                _fail_tagged_replace(m)
                if crash_at == "undo":
                    m.setattr(db, "undo_inplace_conversion", crash)
                else:
                    _refuse_undo(m, db)
            if crash_at == "failed_mark":
                m.setattr(db, "mark_conversion_job_failed", crash)
            if crash_at == "after_failed":
                _run_submitted(coordinator)
            else:
                with pytest.raises(Crash):
                    _run_submitted(coordinator)
        [entry] = db.list_journal_entries()
        staged = Path(entry["temp_path"]).read_bytes()
        committed = must(db.get_track_by_uuid(track.uuid_id))
        assert source.read_bytes() == original

        _start(db, tmp_path)

        assert source.read_bytes() == staged
        job = must(db.get_conversion_job(job_id))
        assert (job["status"], job["error_text"]) == ("done", None)
        assert db.list_journal_entries() == [] and _staging_files(tmp_path) == []
        assert must(db.get_track_by_uuid(track.uuid_id)).revision > committed.revision

    @pytest.mark.parametrize("crash_at", ["flush", "unlink"])
    def test_a_crash_after_the_undo_ends_undone_at_the_next_start(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, crash_at: str
    ) -> None:
        """The undo committed and the process died before the staged copy went:
        the next start removes the copy nobody owns and changes nothing else."""
        db, _orch, coordinator, track, source, original, job_id = self._setup(tmp_path, monkeypatch)
        before = _catalog_row(db, track.uuid_id)

        def crash(*args: object, **kwargs: object) -> NoReturn:
            raise Crash()

        with monkeypatch.context() as m:
            _fail_tagged_replace(m)
            if crash_at == "flush":
                real_flush, calls = db.make_durable, []
                m.setattr(
                    db,
                    "make_durable",
                    lambda *a, **k: crash() if calls else (calls.append(1), real_flush(*a, **k))[1],
                )
            else:
                real_unlink = Path.unlink
                m.setattr(
                    Path,
                    "unlink",
                    lambda self, *a, **k: (
                        crash()
                        if ".tagged." in self.name and self.exists()
                        else real_unlink(self, *a, **k)
                    ),
                )
            with pytest.raises(Crash):
                _run_submitted(coordinator)
        assert len(_staging_files(tmp_path)) == 1 and db.list_journal_entries() == []

        _start(db, tmp_path)

        assert source.read_bytes() == original
        assert _catalog_row(db, track.uuid_id) == before
        job = must(db.get_conversion_job(job_id))
        assert (job["status"], job["error_text"]) == ("failed", SWAP_REFUSED_TEXT)
        assert _staging_files(tmp_path) == []

    def test_a_staged_copy_that_cannot_be_removed_waits_for_the_next_start(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, _orch, coordinator, track, source, original, job_id = self._setup(tmp_path, monkeypatch)
        before = _catalog_row(db, track.uuid_id)
        real_unlink = Path.unlink

        def unlink(self: Path, *args: bool, **kwargs: bool) -> None:
            if ".tagged." in self.name and self.exists():
                raise OSError(13, "Permission denied")
            return real_unlink(self, *args, **kwargs)

        with monkeypatch.context() as m:
            _fail_tagged_replace(m)
            m.setattr(Path, "unlink", unlink)
            _run_submitted(coordinator)

        job = must(db.get_conversion_job(job_id))
        assert (job["status"], job["error_text"]) == ("failed", SWAP_REFUSED_TEXT)
        assert _catalog_row(db, track.uuid_id) == before and db.list_journal_entries() == []
        assert sql_rows(db, "SELECT COUNT(*) FROM storage_reservations") == [(0,)]
        assert len(_staging_files(tmp_path)) == 1

        _start(db, tmp_path)

        assert _staging_files(tmp_path) == [] and source.read_bytes() == original

    def test_no_sequence_of_requests_converts_the_track_twice(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """While the row exists a Retry is refused; after the next start finished the
        swap, a Retry of the same target is refused because the track already has
        that format. The track was transcoded exactly once."""
        db, orch, coordinator, track, _source, _original, job_id = self._setup(
            tmp_path, monkeypatch
        )
        transcodes = []
        real_transcode: Callable[..., TranscodeResult] = conversion_module.transcode
        monkeypatch.setattr(
            conversion_module,
            "transcode",
            lambda *a, **k: transcodes.append(1) or real_transcode(*a, **k),
        )
        with monkeypatch.context() as m:
            _fail_tagged_replace(m)
            _refuse_undo(m, db)
            _run_submitted(coordinator)
        submitted = len(coordinator.submitted)

        current = must(db.get_track_by_uuid(track.uuid_id))
        with pytest.raises(conversion_module.PendingRecovery):
            orch.enqueue(_lib(orch), track.uuid_id, "mp3", 128, current.revision)
        _start(db, tmp_path)
        current = must(db.get_track_by_uuid(track.uuid_id))
        with pytest.raises(ValueError, match="already in this format"):
            orch.enqueue(_lib(orch), track.uuid_id, "mp3", 128, current.revision)

        assert len(coordinator.submitted) == submitted
        assert transcodes == [1]
        assert must(db.get_conversion_job(job_id))["status"] == "done"


class TestSameFileSwapStartupRecheck:
    """The next start ends in a true state also after a crash between its own
    writes, a track that moved on after its staged file was lost, or a master that
    is gone."""

    def _not_undone(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> tuple[OwnedTestDatabase, ConversionOrchestrator, Track, Path, bytes, int, dict]:
        return TestSameFileSwapRefused()._not_undone(tmp_path, monkeypatch)

    def test_a_crash_after_the_lost_refresh_still_ends_lost(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, _orch, _track, source, original, job_id, entry = self._not_undone(tmp_path, monkeypatch)
        Path(entry["temp_path"]).unlink()

        def crash(*args: object, **kwargs: object) -> NoReturn:
            raise Crash()

        with monkeypatch.context() as m:
            m.setattr(db, "delete_journal_entry", crash)
            with pytest.raises(Crash):
                reconcile_journal(db, tmp_path)
        assert len(db.list_journal_entries()) == 1  # refreshed, settled, row kept

        _start(db, tmp_path)

        assert source.read_bytes() == original
        job = must(db.get_conversion_job(job_id))
        assert (job["status"], job["error_text"]) == ("failed", SWAP_LOST_TEXT)
        assert db.list_journal_entries() == []

    def test_a_lost_staged_file_of_a_track_that_moved_on_ends_track_changed(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, _orch, track, source, original, job_id, entry = self._not_undone(tmp_path, monkeypatch)
        Path(entry["temp_path"]).unlink()
        other = source.with_name("other.mp3")
        other.write_bytes(original)
        set_track_path(db, track.uuid_id, other)

        _start(db, tmp_path)

        job = must(db.get_conversion_job(job_id))
        assert (job["status"], job["error_text"]) == ("failed", TRACK_CHANGED_ERROR)
        assert db.list_journal_entries() == []
        # The startup settle: the old path's copy has the track's own audio, so it
        # is removed as redundant; the track's file stays.
        assert other.read_bytes() == original
        assert not source.exists() or source.read_bytes() == original

    def test_a_lost_staged_file_and_a_missing_master_end_the_job(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, _orch, _track, source, _original, job_id, entry = self._not_undone(
            tmp_path, monkeypatch
        )
        Path(entry["temp_path"]).unlink()
        source.unlink()

        _start(db, tmp_path)

        job = must(db.get_conversion_job(job_id))
        assert (job["status"], job["error_text"]) == ("failed", SWAP_UNPROVEN_TEXT)
        # The startup settle: a row with no copy and no track file goes; the job's
        # sentence is the same.
        assert db.list_journal_entries() == []


class TestSameFileSwapPhase8:
    """The startup settles journal rows through ``journal_settle``; a deletion
    answers busy while a journal row exists."""

    def _not_undone(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> tuple[OwnedTestDatabase, ConversionOrchestrator, Track, Path, bytes, int, dict]:
        return TestSameFileSwapRefused()._not_undone(tmp_path, monkeypatch)

    def test_a_deletion_of_the_track_is_busy_while_the_row_is_kept(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, _orch, track, _source, _original, _job_id, _entry = self._not_undone(
            tmp_path, monkeypatch
        )

        assert db.read_deletion_target(track.uuid_id, owner_id=db.owner_id)["busy"] is True

        _start(db, tmp_path)
        assert db.read_deletion_target(track.uuid_id, owner_id=db.owner_id)["busy"] is False

    def test_a_staged_copy_that_is_no_regular_file_ends_lost_with_the_old_columns(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """The replace never happened; the track is read again from its file."""
        db, _orch, track, source, original, job_id, entry = self._not_undone(tmp_path, monkeypatch)
        staged = Path(entry["temp_path"])
        elsewhere = staged.with_name("elsewhere.mp3")
        elsewhere.write_bytes(staged.read_bytes())
        staged.unlink()
        staged.symlink_to(elsewhere)
        committed = must(db.get_track_by_uuid(track.uuid_id))

        _start(db, tmp_path)

        assert source.read_bytes() == original
        job = must(db.get_conversion_job(job_id))
        assert (job["status"], job["error_text"]) == ("failed", SWAP_LOST_TEXT)
        after = must(db.get_track_by_uuid(track.uuid_id))
        assert after.metadata.bitrate_kbps == pytest.approx(192, abs=8)
        assert after.revision > committed.revision

    @pytest.mark.parametrize("case", ["at_its_own_path", "recorded_elsewhere"])
    def test_a_missing_track_file_gets_the_converted_copy_and_ends_done(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, case: str
    ) -> None:
        """At its own path the copy is put in place (the redo); recorded elsewhere,
        the converted copy is adopted as the track's file."""
        db, _orch, track, source, _original, job_id, entry = self._not_undone(tmp_path, monkeypatch)
        converted = Path(entry["temp_path"]).read_bytes()
        if case == "at_its_own_path":
            source.unlink()
        else:
            set_track_path(db, track.uuid_id, source.with_name("moved.mp3"))

        _start(db, tmp_path)

        job = must(db.get_conversion_job(job_id))
        assert (job["status"], job["error_text"]) == ("done", None)
        after = must(db.get_track_by_uuid(track.uuid_id))
        assert Path(after.file_path).read_bytes() == converted
        assert db.list_journal_entries() == []


class TestSameFileSwapPhase8Recheck:
    def _not_undone(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> tuple[OwnedTestDatabase, ConversionOrchestrator, Track, Path, bytes, int, dict]:
        return TestSameFileSwapRefused()._not_undone(tmp_path, monkeypatch)

    @pytest.mark.parametrize("crash_at", ["settle_swapped_conversion_job", "delete_journal_entry"])
    def test_a_stop_after_adopting_the_converted_copy_still_ends_done(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, crash_at: str
    ) -> None:
        """The adopted copy is the track's file: a rerun never calls that "moved on"."""
        db, _orch, track, source, _original, job_id, entry = self._not_undone(tmp_path, monkeypatch)
        converted = Path(entry["temp_path"]).read_bytes()
        set_track_path(db, track.uuid_id, source.with_name("moved.mp3"))

        def crash(*args: object, **kwargs: object) -> NoReturn:
            raise Crash()

        with monkeypatch.context() as m:
            m.setattr(db, crash_at, crash)
            with pytest.raises(Crash):
                reconcile_journal(db, tmp_path)
        _start(db, tmp_path)

        job = must(db.get_conversion_job(job_id))
        assert (job["status"], job["error_text"]) == ("done", None)
        assert Path(must(db.get_track_by_uuid(track.uuid_id)).file_path).read_bytes() == converted
        assert db.list_journal_entries() == []

    @pytest.mark.parametrize("staged_left", [False, True], ids=["staged-gone", "staged-left"])
    def test_a_rerun_with_the_track_at_the_recovered_name_ends_by_the_staged_name(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, staged_left: bool
    ) -> None:
        """An earlier start placed the converted copy under this row's
        recovered name and pointed the track at it, then stopped before the row
        went. With nothing left at the staged name that is the adoption: the job
        ends done. A file still at the staged name proves no such move: the job
        ends "track changed"."""
        db, _orch, track, source, _original, job_id, entry = self._not_undone(tmp_path, monkeypatch)
        staged = Path(entry["temp_path"])
        converted = staged.read_bytes()
        recovered = source.with_name(f"{source.stem} (recovered {entry['id']}){staged.suffix}")
        staged.rename(recovered)
        set_track_path(db, track.uuid_id, recovered)
        if staged_left:
            staged.write_bytes(converted)
        committed = must(db.get_track_by_uuid(track.uuid_id))

        _start(db, tmp_path)

        job = must(db.get_conversion_job(job_id))
        after = must(db.get_track_by_uuid(track.uuid_id))
        assert str(after.file_path) == str(recovered) and recovered.read_bytes() == converted
        assert db.list_journal_entries() == []
        if staged_left:
            assert (job["status"], job["error_text"]) == ("failed", TRACK_CHANGED_ERROR)
        else:
            assert (job["status"], job["error_text"]) == ("done", None)
            assert after.revision > committed.revision

    @pytest.mark.parametrize(
        "crash_at", ["bump_track_revision", "settle_swapped_conversion_job", "delete_journal_entry"]
    )
    def test_a_stop_after_adopting_at_the_recovered_name_still_ends_done(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, crash_at: str
    ) -> None:
        """The real way in: no ordinary name is free (the track's
        recorded path has another suffix, something is at the old path), so the
        first start adopts the converted copy under the recovered name and stops
        before the row goes. The rerun ends the job done."""
        db, _orch, track, source, _original, job_id, entry = self._not_undone(tmp_path, monkeypatch)
        staged = Path(entry["temp_path"])
        converted = staged.read_bytes()
        recovered = source.with_name(f"{source.stem} (recovered {entry['id']}){staged.suffix}")
        source.unlink()
        source.symlink_to(tmp_path / "nowhere.mp3")  # the old path is taken, no file
        set_track_path(db, track.uuid_id, source.with_name("moved.flac"))

        def crash(*args: object, **kwargs: object) -> NoReturn:
            raise Crash()

        with monkeypatch.context() as m:
            m.setattr(db, crash_at, crash)
            with pytest.raises(Crash):
                reconcile_journal(db, tmp_path)
        assert str(must(db.get_track_by_uuid(track.uuid_id)).file_path) == str(recovered)
        assert not os.path.lexists(staged) and len(db.list_journal_entries()) == 1

        _start(db, tmp_path)

        job = must(db.get_conversion_job(job_id))
        assert (job["status"], job["error_text"]) == ("done", None)
        assert recovered.read_bytes() == converted
        assert db.list_journal_entries() == []

    def test_an_unreadable_master_with_a_lost_staged_file_ends_the_job(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """ffprobe refuses the file for good: the columns become unknown, the job
        ends and the row goes, so the track is not busy for good."""
        db, _orch, track, source, _original, job_id, entry = self._not_undone(tmp_path, monkeypatch)
        Path(entry["temp_path"]).unlink()
        source.write_bytes(b"not audio at all")

        _start(db, tmp_path)

        job = must(db.get_conversion_job(job_id))
        assert (job["status"], job["error_text"]) == ("failed", SWAP_UNPROVEN_TEXT)
        assert db.list_journal_entries() == []
        assert must(db.get_track_by_uuid(track.uuid_id)).metadata.codec is None
        assert db.read_deletion_target(track.uuid_id, owner_id=db.owner_id)["busy"] is False


class TestAlreadyInTheTargetFormat:
    """A conversion to the format the track already has is refused: lossless by the
    existing same-codec rule, lossy (same codec, the same preset) by a rule of its own."""

    def _track(
        self,
        tmp_path: Path,
        codec: str,
        # Reason: the shared helper's bitrate type omits the unknown None
        bitrate,  # noqa: ANN001
    ) -> tuple[OwnedTestDatabase, ConversionOrchestrator, Track]:
        db, orch, _ = _make_orchestrator(tmp_path)
        ext = {"mp3": "mp3", "aac": "m4a", "flac": "flac", "alac": "m4a"}[codec]
        source = _root(tmp_path) / f"song.{ext}"
        source.write_bytes(b"x")
        return db, orch, _add_track(db, source, codec=codec, bitrate_kbps=bitrate)

    @pytest.mark.parametrize(
        "codec, bitrate, target, target_bitrate",
        [
            ("mp3", 128.0, "mp3", 128),
            ("mp3", 131.4, "mp3", 128),
            ("aac", 256.0, "aac", 256),
            # ffmpeg's AAC can land far below its preset (256k -> 193.8).
            ("aac", 193.8, "aac", 256),
            ("mp3", 128.0, "mp3", 320),  # a higher bitrate of the same lossy codec gains nothing
        ],
    )
    def test_a_lossy_track_already_at_the_target_is_refused(
        self, tmp_path: Path, codec: str, bitrate: float, target: str, target_bitrate: int
    ) -> None:
        _db, orch, track = self._track(tmp_path, codec, bitrate)
        with pytest.raises(ValueError, match="already in this format"):
            orch.enqueue(_lib(orch), track.uuid_id, target, target_bitrate, track.revision)

    @pytest.mark.parametrize("codec, target", [("flac", "flac"), ("alac", "alac")])
    def test_a_lossless_track_already_at_the_target_is_refused(
        self, tmp_path: Path, codec: str, target: str
    ) -> None:
        _db, orch, track = self._track(tmp_path, codec, 1000.0)
        with pytest.raises(NoOpConversion):
            orch.enqueue(_lib(orch), track.uuid_id, target, None, track.revision)

    @pytest.mark.parametrize(
        "codec, bitrate, target, target_bitrate",
        [
            ("mp3", 320.0, "mp3", 128),  # a real change of bitrate
            ("mp3", None, "mp3", 128),  # unknown bitrate: not known to be the same
            ("aac", 256.0, "mp3", 256),  # another codec
        ],
    )
    def test_other_lossy_requests_are_accepted(
        self, tmp_path: Path, codec: str, bitrate: float | None, target: str, target_bitrate: int
    ) -> None:
        _db, orch, track = self._track(tmp_path, codec, bitrate)
        assert orch.enqueue(_lib(orch), track.uuid_id, target, target_bitrate, track.revision)


class _OwnerKeywords(TypedDict, total=False):
    owner_id: int


class TestSwapJobTransitions:
    """The job and track writes of a refused swap, for the job's owner only."""

    def _job(
        self, tmp_path: Path, status: str
    ) -> tuple[OwnedTestDatabase, ConversionOrchestrator, Track, int]:
        db, orch, _ = _make_orchestrator(tmp_path)
        source = _root(tmp_path) / "song.mp3"
        source.write_bytes(b"x")
        track = _add_track(db, source, codec="mp3", bitrate_kbps=320.0)
        job_id = orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision)
        sql_exec(
            db,
            "UPDATE conversion_jobs SET status = ?, error_text = 'why' WHERE id = ?",
            (status, job_id),
        )
        return db, orch, track, job_id

    @pytest.mark.parametrize(
        "status, moved",
        [
            ("done", True),
            ("queued", False),
            ("running", False),
            ("cancelled", False),
            ("failed", False),
        ],
    )
    def test_failed_after_commit_moves_only_a_done_job(
        self, tmp_path: Path, status: str, moved: bool
    ) -> None:
        db, _orch, _track, job_id = self._job(tmp_path, status)

        assert db.mark_conversion_job_failed(job_id, "the reason", expect="done") is moved

        job = must(db.get_conversion_job(job_id))
        assert (job["status"], job["error_text"]) == (
            ("failed", "the reason") if moved else (status, "why")
        )

    @pytest.mark.parametrize(
        "status, moved",
        [
            ("failed", True),
            ("done", True),
            ("queued", False),
            ("running", False),
            ("cancelled", False),
        ],
    )
    @pytest.mark.parametrize("outcome", ["done", "failed"])
    def test_settle_moves_only_a_failed_or_done_job_of_that_track(
        self, tmp_path: Path, status: str, moved: bool, outcome: str
    ) -> None:
        db, _orch, track, job_id = self._job(tmp_path, status)
        text = None if outcome == "done" else "the final reason"

        assert db.settle_swapped_conversion_job(job_id, "another-track", error_text=text) is False
        assert db.settle_swapped_conversion_job(job_id, track.uuid_id, error_text=text) is moved

        job = must(db.get_conversion_job(job_id))
        assert (job["status"], job["error_text"]) == ((outcome, text) if moved else (status, "why"))

    def test_bump_track_revision_advances_the_revision(self, tmp_path: Path) -> None:
        db, _orch, track, _job_id = self._job(tmp_path, "done")
        revision = must(db.get_track_by_uuid(track.uuid_id)).revision

        assert db.bump_track_revision(track.uuid_id, owner_id=db.owner_id) == revision + 1
        assert must(db.get_track_by_uuid(track.uuid_id)).revision == revision + 1

    def _committed(
        self, tmp_path: Path
    ) -> tuple[OwnedTestDatabase, Track, int, int, int, tuple[dict, dict]]:
        """A same-file conversion as its commit leaves it: the job done, the
        catalog row describing the converted audio, the journal row written."""
        db, orch, _ = _make_orchestrator(tmp_path)
        source = _root(tmp_path) / "song.mp3"
        source.write_bytes(b"x")
        track = _add_track(db, source, codec="mp3", bitrate_kbps=320.0)
        before = _catalog_row(db, track.uuid_id)
        job_id = orch.enqueue(_lib(orch), track.uuid_id, "mp3", 128, track.revision)
        assert db.mark_conversion_job_running(job_id)
        journal = (str(source), str(tmp_path / ".staging" / "x.tagged.mp3"))
        result = ConversionResult(AudioColumns("mp3", 128.0, 22050, 1), inplace_journal=journal)
        revision, journal_id = db.complete_conversion_job(
            job_id, track.uuid_id, result=result, file_size=None
        )
        assert _catalog_row(db, track.uuid_id) != before
        return db, track, job_id, must(journal_id), revision, before

    @staticmethod
    def _undo(
        db: OwnedTestDatabase,
        uuid_id: str,
        job_id: int,
        journal_id: int,
        **owner: Unpack[_OwnerKeywords],
    ) -> int | None:
        before = AudioColumns("mp3", 320.0, 44100, 2)
        undo = ConversionUndo(journal_id, "the reason", before)
        size = 1  # the original's size: b"x"
        if owner:  # another owner's call, past the test adapter's default
            return Database.undo_inplace_conversion(
                db, job_id, uuid_id, undo=undo, file_size=size, **owner
            )
        return db.undo_inplace_conversion(job_id, uuid_id, undo=undo, file_size=size)

    @staticmethod
    def _state(
        db: OwnedTestDatabase, uuid_id: str, job_id: int
    ) -> tuple[tuple[dict, dict], int, int, tuple[str, str | None]]:
        job = must(db.get_conversion_job(job_id))
        return (
            _catalog_row(db, uuid_id),
            must(db.get_track_by_uuid(uuid_id)).revision,
            len(sql_rows(db, "SELECT id FROM edit_journal")),
            (job["status"], job["error_text"]),
        )

    def test_the_undo_puts_the_row_back_removes_the_journal_row_and_fails_the_job(
        self, tmp_path: Path
    ) -> None:
        db, track, job_id, journal_id, revision, before = self._committed(tmp_path)

        assert self._undo(db, track.uuid_id, job_id, journal_id) == revision + 1

        assert self._state(db, track.uuid_id, job_id) == (
            before,
            revision + 1,
            0,
            ("failed", "the reason"),
        )

    @pytest.mark.parametrize("status", ["queued", "running", "failed", "cancelled"])
    def test_the_undo_moves_only_a_done_job(self, tmp_path: Path, status: str) -> None:
        db, track, job_id, journal_id, _revision, _before = self._committed(tmp_path)
        sql_exec(
            db,
            "UPDATE conversion_jobs SET status = ?, error_text = 'why' WHERE id = ?",
            (status, job_id),
        )
        committed = self._state(db, track.uuid_id, job_id)

        assert self._undo(db, track.uuid_id, job_id, journal_id) is None

        assert self._state(db, track.uuid_id, job_id) == committed

    @pytest.mark.parametrize(
        "case",
        [
            "row_gone",
            "another_row",
            "another_track",
            # A row that exists but is not this conversion's own is never deleted in its place.
            "another_tracks_row",
            "another_owners_row",
            "not_a_convert_row",
        ],
    )
    def test_the_undo_needs_the_conversions_own_journal_row(
        self, tmp_path: Path, case: str
    ) -> None:
        db, track, job_id, journal_id, _revision, _before = self._committed(tmp_path)
        uuid_id = track.uuid_id
        if case == "row_gone":
            db.delete_journal_entry(journal_id)
        elif case == "another_row":
            journal_id += 1
        elif case == "another_track":
            uuid_id = "another-track"
        elif case == "not_a_convert_row":
            journal_id = db.insert_journal_entry(
                "inplace", track.uuid_id, old_path=str(track.file_path), temp_path="edit"
            )
        else:
            owner = db.owner_id if case == "another_tracks_row" else _second_owner(db)
            other = _root(tmp_path) / "other.mp3"
            other.write_bytes(b"y")
            added = Track(
                file_path=other,
                metadata=TrackMetaData(
                    codec="mp3",
                    duration=0.3,
                    bitrate_kbps=320.0,
                    sample_rate_hz=44100,
                    channels=2,
                    title="Other",
                    artist="Art",
                ),
            )
            assert db.add_track(added, owner_id=owner)
            journal_id = db.insert_journal_entry(
                "convert", added.uuid_id, old_path=str(other), temp_path="staged", owner_id=owner
            )
        committed = self._state(db, track.uuid_id, job_id)

        assert self._undo(db, uuid_id, job_id, journal_id) is None

        assert self._state(db, track.uuid_id, job_id) == committed

    def test_an_undo_that_fails_halfway_changes_nothing(self, tmp_path: Path) -> None:
        db, track, job_id, journal_id, _revision, _before = self._committed(tmp_path)
        committed = self._state(db, track.uuid_id, job_id)
        sql_exec(
            db,
            "CREATE TRIGGER refuse_failed BEFORE UPDATE OF status ON conversion_jobs "
            "BEGIN SELECT RAISE(ABORT, 'refused'); END",
        )

        with pytest.raises(sqlite3.IntegrityError):
            self._undo(db, track.uuid_id, job_id, journal_id)

        assert self._state(db, track.uuid_id, job_id) == committed

    def test_another_owner_can_undo_nothing(self, tmp_path: Path) -> None:
        db, track, job_id, journal_id, _revision, _before = self._committed(tmp_path)
        committed = self._state(db, track.uuid_id, job_id)

        assert self._undo(db, track.uuid_id, job_id, journal_id, owner_id=_second_owner(db)) is None

        assert self._state(db, track.uuid_id, job_id) == committed

    def test_another_owner_can_move_nothing(self, tmp_path: Path) -> None:
        db, _orch, track, job_id = self._job(tmp_path, "done")
        other = _second_owner(db)
        revision = must(db.get_track_by_uuid(track.uuid_id)).revision

        assert (
            Database.mark_conversion_job_failed(db, job_id, "x", owner_id=other, expect="done")
            is False
        )
        assert (
            Database.settle_swapped_conversion_job(db, job_id, track.uuid_id, owner_id=other)
            is False
        )
        assert Database.bump_track_revision(db, track.uuid_id, owner_id=other) is None
        assert must(db.get_conversion_job(job_id))["status"] == "done"
        assert must(db.get_track_by_uuid(track.uuid_id)).revision == revision


def test_the_track_changed_text_is_written_once_in_a_module_without_imports() -> None:
    """Start-up recovery and the job show one sentence for one event: the text
    lives in one dependency-free module that both import."""
    import ast

    sentence = "The track changed after the conversion was asked for"
    app_dir = Path(__file__).resolve().parent.parent / "app"
    holders = sorted(
        str(path.relative_to(app_dir))
        for path in app_dir.rglob("*.py")
        if sentence in path.read_text(encoding="utf-8")
    )

    assert holders == ["services/conversion_texts.py"]
    from app.services import conversion_texts, journal_settle

    assert conversion_module.TRACK_CHANGED_ERROR is conversion_texts.TRACK_CHANGED_ERROR
    assert journal_settle.TRACK_CHANGED_TEXT is conversion_texts.TRACK_CHANGED_ERROR
    tree = ast.parse(Path(conversion_texts.__file__).read_text(encoding="utf-8"))
    assert not [n for n in ast.walk(tree) if isinstance(n, (ast.Import, ast.ImportFrom))]


def test_an_alac_test_master_probes_as_a_24_bit_alac_file(tmp_path: Path) -> None:
    """The ALAC stand-in answers as ffprobe does for a 24-bit ALAC file at 96 kHz."""
    master = tmp_path / "song.m4a"
    write_master(master, "alac")

    stream = _audio_stream(probe_master(master))

    assert stream["codec_name"] == "alac"
    assert stream["bits_per_raw_sample"] == "24"
    assert stream["sample_rate"] == "96000"


# ── a conversion interrupted by the server's stop is not logged as failed ───


def _seeded_flac_job(
    tmp_path: Path,
) -> tuple[OwnedTestDatabase, ConversionOrchestrator, _FakeCoordinator, int]:
    db, orch, coordinator = _make_orchestrator(tmp_path)
    source = _root(tmp_path) / "song.flac"
    source.write_bytes(b"fake")
    track = _add_track(db, source, codec="flac")
    job_id = orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision)
    return db, orch, coordinator, job_id


def _the_encoder_ends(monkeypatch: pytest.MonkeyPatch, fn: Callable[..., None]) -> None:
    """The real ``transcode`` runs; only the ffmpeg runner under it is a stand-in."""
    monkeypatch.setattr(transcoder_module, "_failures_warned", set())
    monkeypatch.setattr(transcoder_module, "run_ffmpeg", fn)


def _job_lines(caplog: pytest.LogCaptureFixture) -> list[tuple[int, str]]:
    return [
        (r.levelno, r.getMessage())
        for r in caplog.records
        if r.name in ("app.services.transcoder", "app.services.conversion")
    ]


class TestAStoppedConversionIsNotLoggedAsFailed:
    def test_a_conversion_ended_by_the_stop_logs_one_info_line_and_no_failure(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
    ) -> None:
        db, orch, coordinator, job_id = _seeded_flac_job(tmp_path)

        def killed_by_the_stop(*args: object, **kwargs: object) -> NoReturn:
            orch.shutdown()  # the stop closes the registry and kills the encoder
            raise ffmpeg_runner.FfmpegError("ffmpeg was killed", category=ffmpeg_runner.KILLED)

        _the_encoder_ends(monkeypatch, killed_by_the_stop)
        caplog.set_level(logging.DEBUG)

        _run_submitted(coordinator)

        assert must(db.get_conversion_job(job_id))["status"] == "queued"
        lines = _job_lines(caplog)
        assert not [line for _, line in lines if "failed" in line]
        assert (
            lines.count(
                (
                    logging.INFO,
                    "A conversion to aac was interrupted by the server's stop; "
                    "the job is put back and runs again after the next start.",
                )
            )
            == 1
        )

    def test_a_transcode_that_fails_for_another_reason_still_warns(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
    ) -> None:
        db, _orch, coordinator, job_id = _seeded_flac_job(tmp_path)

        def fails(*args: object, **kwargs: object) -> NoReturn:
            raise ffmpeg_runner.FfmpegError("exit 1", category="exit 1")

        _the_encoder_ends(monkeypatch, fails)
        caplog.set_level(logging.DEBUG)

        _run_submitted(coordinator)

        assert must(db.get_conversion_job(job_id))["status"] == "failed"
        lines = _job_lines(caplog)
        assert (logging.WARNING, "transcode to aac failed: FfmpegError (exit 1)") in lines
        assert not [line for _, line in lines if "interrupted by the server's stop" in line]

    def test_a_kill_that_is_not_the_stop_still_warns(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
    ) -> None:
        _db, _orch, coordinator, _job_id = _seeded_flac_job(tmp_path)

        def cancelled_by_the_person(*args: object, **kwargs: object) -> NoReturn:
            raise ffmpeg_runner.FfmpegError("ffmpeg was killed", category=ffmpeg_runner.KILLED)

        _the_encoder_ends(monkeypatch, cancelled_by_the_person)
        caplog.set_level(logging.DEBUG)

        _run_submitted(coordinator)

        assert (logging.WARNING, "transcode to aac failed: FfmpegError (killed)") in _job_lines(
            caplog
        )
