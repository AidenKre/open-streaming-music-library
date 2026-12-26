"""Conversion verification and the conversion identity writers.

The DB layer first: ``_write_conversion_identity_in`` stores the identity the
job computed for the converted file. It bumps ``generation`` (the new bytes are
in place), writes the exact layer, keeps the fingerprint only when the PCM
digest was verified unchanged, and sends the match back to pending.
"""

import contextlib
import shutil
from collections.abc import Callable, Iterator
from pathlib import Path
from typing import NoReturn

import pytest

import tests.conversion_fixtures as conv
from app.core.media_types import CODEC_TO_EXT
from app.core.owner import ANY_OWNER
from app.database.database import Database
from app.database.track_writes import AudioColumns, ConversionResult
from app.database.tracks import ConversionJobNotRunning
from app.library import Library
from app.models.track import Track
from app.services import conversion as conversion_module
from app.services.audio_identity import (
    KIND_PACKETS,
    AudioIdentity,
    ExactAudioHash,
    ExactUnavailable,
    compute_identity,
)
from app.services.conversion import TRACK_CHANGED_ERROR, ConversionOrchestrator
from app.services.duplicate_detection import StagedRef, TrackRef, find_duplicates
from app.services.track_editor import reconcile_journal
from app.services.transcoder import SourceAudioParams, TranscodeResult
from tests.crash import Crash
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_conversion_fixtures import (
    _ComputeSpy,
    _JobWakeup,
    _lossless_world,
    _settled,
)
from tests.identity_rows import DIGEST, _identity
from tests.owned_database import add_test_user
from tests.recorded_conversion_tools import EXACT, _label_of, _plant, _RecordedTools
from tests.rows import must, running_conversion_job
from tests.sqlite_helpers import sql_dicts, sqlite_error
from tests.test_identity_writers import _bare_track, _current, _new_track
from tests.tool_call_capture import tool_call

NEW_DIGEST = "cd" * 32
AAC_256 = AudioColumns("aac", 256.0, 44100, 2)

_World = tuple[
    OwnedTestDatabase,
    ConversionOrchestrator,
    conv._FakeCoordinator,
    Track,
    Path,
    dict | None,
]


def _track(db: OwnedTestDatabase) -> str:
    track = _new_track(identity=_current())
    assert db.add_track(track)
    return track.uuid_id


def _write(
    db: OwnedTestDatabase,
    uuid_id: str,
    identity: AudioIdentity,
    *,
    audio_unchanged: bool,
    commit: bool = True,
) -> bool:
    with db._connection(commit=commit) as conn:
        return Database._write_conversion_identity_in(
            conn, uuid_id, identity, audio_unchanged=audio_unchanged
        )


def _aac(computed_at: int = 1_800_000_000) -> AudioIdentity:
    return AudioIdentity(
        exact=ExactAudioHash(KIND_PACKETS, NEW_DIGEST, 44100, 2, None),
        tool_versions="ffmpeg 9.0.2",
        computed_at=computed_at,
    )


LIFECYCLE = {"match_state": "pending", "priority": 0, "attempts": 0, "next_attempt_at": None}


# --- the primitive -------------------------------------------------------------------


def test_a_converted_file_gets_its_job_identity_and_a_new_generation(db: OwnedTestDatabase) -> None:
    uuid_id = _track(db)
    _settled(db, uuid_id)

    assert _write(db, uuid_id, _aac(), audio_unchanged=False) is True

    row = must(_identity(db, uuid_id))
    assert {
        k: row[k]
        for k in (
            "generation",
            "exact_state",
            "exact_kind",
            "exact_digest",
            "sample_rate_hz",
            "channels",
            "bits_per_sample",
            "failure_reason",
            "computed_at",
            "tool_versions",
            *LIFECYCLE,
        )
    } == {
        "generation": 4,
        "exact_state": "current",
        "exact_kind": "packets_sha256",
        "exact_digest": NEW_DIGEST,
        "sample_rate_hz": 44100,
        "channels": 2,
        "bits_per_sample": None,
        "failure_reason": None,
        "computed_at": 1_800_000_000,
        "tool_versions": "ffmpeg 9.0.2",
        **LIFECYCLE,
    }


def test_a_changed_audio_sends_the_fingerprint_back_to_pending(db: OwnedTestDatabase) -> None:
    uuid_id = _track(db)
    before = must(_settled(db, uuid_id))

    _write(db, uuid_id, _aac(), audio_unchanged=False)

    row = must(_identity(db, uuid_id))
    assert row["fp_state"] == "pending"
    assert row["fp_algorithm"] == before["fp_algorithm"]  # stale-but-safe, like a mark


def test_a_verified_unchanged_audio_keeps_the_fingerprint(db: OwnedTestDatabase) -> None:
    uuid_id = _track(db)
    before = must(_settled(db, uuid_id))

    _write(db, uuid_id, _current(computed_at=1_900_000_000), audio_unchanged=True)

    row = must(_identity(db, uuid_id))
    assert (row["fp_state"], row["fp_algorithm"]) == ("current", "chromaprint-2")
    assert (row["exact_state"], row["exact_digest"], row["generation"]) == ("current", DIGEST, 4)
    assert row["matcher_version"] == before["matcher_version"]
    assert {k: row[k] for k in LIFECYCLE} == LIFECYCLE


def test_no_fingerprinter_stays_unavailable_after_a_conversion(db: OwnedTestDatabase) -> None:
    uuid_id = _track(db)
    _settled(db, uuid_id, fp_state="unavailable")

    _write(db, uuid_id, _aac(), audio_unchanged=False)

    assert must(_identity(db, uuid_id))["fp_state"] == "unavailable"


def _unreadable(
    db: OwnedTestDatabase, uuid_id: str, *, exact_state: str = "failed", fp_state: str = "failed"
) -> None:
    """What the worker leaves after the exact hash failed for good: exact 'failed'
    with nothing known, and the fingerprint marked failed with it (no fpcalc run)."""
    sql_dicts(
        db,
        "UPDATE track_audio_identity SET generation = 3, exact_state = ?, "
        "exact_kind = NULL, exact_digest = NULL, sample_rate_hz = NULL, channels = NULL, "
        "bits_per_sample = NULL, fp_state = ?, fp_algorithm = 'chromaprint-2', "
        "match_state = 'current', attempts = 4, next_attempt_at = NULL, "
        "failure_reason = 'decode_error' WHERE uuid_id = ?",
        (exact_state, fp_state, uuid_id),
    )


@pytest.mark.parametrize("exact_state", ["failed", "pending"])
def test_an_unchanged_conversion_retries_a_print_the_failed_exact_hash_failed(
    db: OwnedTestDatabase, exact_state: str
) -> None:
    # The print was failed only because the exact hash could not be made
    # ('pending' = that state after a tag-edit mark). The conversion now wrote a
    # current exact hash, so the print is tried again, as the worker's own
    # successful exact compute would do (``_fp_after_exact``).
    uuid_id = _track(db)
    _unreadable(db, uuid_id, exact_state=exact_state)

    _write(db, uuid_id, _current(computed_at=1_900_000_000), audio_unchanged=True)

    row = must(_identity(db, uuid_id))
    assert (row["exact_state"], row["fp_state"]) == ("current", "pending")
    assert {k: row[k] for k in LIFECYCLE} == LIFECYCLE
    # ...and the fingerprinting worker sees it as due work.
    assert (
        db.next_identity_work(2_000_000_000, skip={}, owner_id=ANY_OWNER, fingerprint=True)
        == uuid_id
    )


@pytest.mark.parametrize(
    "exact_state, fp_state",
    [
        ("current", "failed"),  # the print failed for its own reason; the audio did not change
        ("current", "current"),  # a stored print of unchanged audio is kept
        ("current", "too_short"),
        ("current", "low_information"),
        ("failed", "unavailable"),  # no fingerprinter: never claims one exists
        ("failed", "pending"),  # already waiting
    ],
)
def test_an_unchanged_conversion_keeps_every_other_print_state(
    db: OwnedTestDatabase, exact_state: str, fp_state: str
) -> None:
    uuid_id = _track(db)
    if exact_state == "current":
        _settled(db, uuid_id, fp_state=fp_state)
    else:
        _unreadable(db, uuid_id, exact_state=exact_state, fp_state=fp_state)

    _write(db, uuid_id, _current(computed_at=1_900_000_000), audio_unchanged=True)

    row = must(_identity(db, uuid_id))
    assert (row["exact_state"], row["fp_state"], row["fp_algorithm"]) == (
        "current",
        fp_state,
        "chromaprint-2",
    )


def test_a_changed_conversion_still_re_pends_a_print_that_failed_on_its_own(
    db: OwnedTestDatabase,
) -> None:
    uuid_id = _track(db)
    _settled(db, uuid_id, fp_state="failed")

    _write(db, uuid_id, _aac(), audio_unchanged=False)

    assert must(_identity(db, uuid_id))["fp_state"] == "pending"


def test_a_failed_job_hash_is_stored_pending_with_nothing_known(db: OwnedTestDatabase) -> None:
    uuid_id = _track(db)
    _settled(db, uuid_id)

    _write(
        db,
        uuid_id,
        AudioIdentity(
            exact=ExactUnavailable("failed", "tool_missing"),
            tool_versions=None,
            computed_at=7,
        ),
        audio_unchanged=False,
    )

    row = must(_identity(db, uuid_id))
    assert (
        row["generation"],
        row["exact_state"],
        row["exact_kind"],
        row["exact_digest"],
        row["sample_rate_hz"],
        row["channels"],
        row["failure_reason"],
    ) == (4, "pending", None, None, None, None, None)
    assert {k: row[k] for k in LIFECYCLE} == LIFECYCLE


def test_a_track_without_an_identity_row_is_left_for_the_reconcile(db: OwnedTestDatabase) -> None:
    uuid_id = _bare_track(db)

    assert _write(db, uuid_id, _aac(), audio_unchanged=False) is False
    assert _identity(db, uuid_id) is None


def test_the_conversion_primitive_never_commits(db: OwnedTestDatabase) -> None:
    uuid_id = _track(db)
    before = _settled(db, uuid_id)

    _write(db, uuid_id, _aac(), audio_unchanged=False, commit=False)

    assert _identity(db, uuid_id) == before


# --- the owned wrappers (in-place writer and the job's source read) -------------------


def test_the_owned_writer_writes_for_the_owner_only(db: OwnedTestDatabase) -> None:
    uuid_id = _track(db)
    before = _settled(db, uuid_id)
    other = add_test_user(db, "other")

    assert Library(db, other).write_conversion_identity(uuid_id, _aac()) is False
    assert _identity(db, uuid_id) == before

    assert Library(db, db.owner_id).write_conversion_identity(uuid_id, _aac()) is True
    row = must(_identity(db, uuid_id))
    assert (row["generation"], row["exact_digest"], row["fp_state"]) == (4, NEW_DIGEST, "pending")


def test_the_owned_read_returns_the_row_for_the_owner_only(db: OwnedTestDatabase) -> None:
    uuid_id = _track(db)
    before = must(_settled(db, uuid_id))
    other = add_test_user(db, "other")

    assert Library(db, other).get_audio_identity(uuid_id) is None
    row = Library(db, db.owner_id).get_audio_identity(uuid_id)
    assert {
        k: row[k]
        for k in (
            "generation",
            "exact_state",
            "exact_kind",
            "exact_digest",
            "sample_rate_hz",
            "channels",
        )
    } == {
        k: before[k]
        for k in (
            "generation",
            "exact_state",
            "exact_kind",
            "exact_digest",
            "sample_rate_hz",
            "channels",
        )
    }
    assert Library(db, db.owner_id).get_audio_identity("no-such-uuid") is None


# --- complete_conversion_job: the relocating writer (identity in its commit) ----------


def test_the_relocating_commit_writes_the_job_identity_in_its_transaction(
    db: OwnedTestDatabase,
) -> None:
    uuid_id = _track(db)
    _settled(db, uuid_id)
    job_id = running_conversion_job(db, uuid_id)

    db.complete_conversion_job(
        job_id,
        uuid_id,
        result=ConversionResult(AAC_256, file_path="/m/Lucky.m4a", identity=_aac()),
        file_size=None,
    )

    row = must(_identity(db, uuid_id))
    assert (row["generation"], row["exact_kind"], row["exact_digest"], row["fp_state"]) == (
        4,
        "packets_sha256",
        NEW_DIGEST,
        "pending",
    )
    assert must(db.get_conversion_job(job_id))["status"] == "done"


def test_the_relocating_commit_passes_audio_unchanged_through(db: OwnedTestDatabase) -> None:
    uuid_id = _track(db)
    _settled(db, uuid_id)
    job_id = running_conversion_job(db, uuid_id)

    result = ConversionResult(
        AudioColumns("alac", None, 44100, 2),
        file_path="/m/Lucky.m4a",
        identity=_current(),
        audio_unchanged=True,
    )
    db.complete_conversion_job(job_id, uuid_id, result=result, file_size=None)

    assert must(_identity(db, uuid_id))["fp_state"] == "current"


def test_a_refused_commit_leaves_the_identity_untouched(db: OwnedTestDatabase) -> None:
    uuid_id = _track(db)
    before = _settled(db, uuid_id)
    job_id = running_conversion_job(db, uuid_id)
    db.mark_conversion_job_cancelled(job_id)

    with pytest.raises(ConversionJobNotRunning):
        db.complete_conversion_job(
            job_id,
            uuid_id,
            result=ConversionResult(AAC_256, file_path="/m/Lucky.m4a", identity=_aac()),
            file_size=None,
        )

    assert _identity(db, uuid_id) == before


def test_an_in_place_commit_marks_the_identity_stale_before_the_replace(
    db: OwnedTestDatabase,
) -> None:
    """The in-place commit runs before ``os.replace``: no identity yet. The old
    digest describes audio about to be replaced, so the commit marks the row
    stale ('conversion': digest cleared, every layer pending)."""
    uuid_id = _track(db)
    before = must(_settled(db, uuid_id))
    job_id = running_conversion_job(db, uuid_id)

    db.complete_conversion_job(
        job_id,
        uuid_id,
        result=ConversionResult(AAC_256, inplace_journal=("/m/Lucky.flac", "/s/t.m4a")),
        file_size=None,
    )

    row = must(_identity(db, uuid_id))
    assert (
        row["generation"],
        row["exact_state"],
        row["exact_kind"],
        row["exact_digest"],
        row["fp_state"],
        row["match_state"],
    ) == (before["generation"] + 1, "pending", None, None, "pending", "pending")


# --- the conversion writers open no second connection ------------------------


def test_no_conversion_identity_writer_opens_a_connection_inside_its_transaction(
    db: OwnedTestDatabase, connection_depth: dict[str, int]
) -> None:
    uuid_id = _track(db)
    job_id = running_conversion_job(db, uuid_id)
    connection_depth["max"] = 0

    db.complete_conversion_job(
        job_id,
        uuid_id,
        result=ConversionResult(AAC_256, file_path="/m/Lucky.m4a", identity=_aac()),
        file_size=None,
    )
    db.write_conversion_identity(uuid_id, _aac())
    db.get_audio_identity(uuid_id)

    assert must(_identity(db, uuid_id))["generation"] == 3
    assert connection_depth["max"] == 1


# --- the conversion job as an identity writer ----------------------------------------
#
# The job computes the identity of the converted file and stores it once the new bytes
# are at the master path: in the relocating commit, or (in place) in a short
# transaction after ``os.replace`` and before the journal row is deleted. A failure or
# crash after the replace converges through journal recovery ('conversion' mark).


def _conversion_world(
    tmp_path: Path,
    codec: str,
    target: str,
    bitrate: int,
    *,
    make_audio: Callable[..., None] = conv._make_audio,
) -> tuple[*_World, _JobWakeup, int]:
    db, orch, coordinator = conv._make_orchestrator(tmp_path)
    ext = {"flac": "flac", "mp3": "mp3"}[codec]
    source = conv._root(tmp_path) / f"song.{ext}"
    make_audio(source, codec=codec)
    track = conv._add_track(
        db, source, codec=codec, bitrate_kbps=192.0 if codec == "mp3" else 1000.0
    )
    before = _settled(db, track.uuid_id)
    wakeup = _JobWakeup(db, track.uuid_id)
    orch.identity_signal = wakeup
    job_id = orch.enqueue(conv._lib(orch), track.uuid_id, target, bitrate, track.revision)
    return db, orch, coordinator, track, source, before, wakeup, job_id


def _writer_world(
    tmp_path: Path, tools: _RecordedTools, codec: str, target: str, bitrate: int
) -> tuple[*_World, _JobWakeup, int]:
    """``_conversion_world`` on a planted master, with the recorded tools attached."""
    world = _conversion_world(
        tmp_path,
        codec,
        target,
        bitrate,
        make_audio=lambda path, codec: _plant(path, f"sine.{codec}"),
    )
    _db, orch, _coordinator, track, _source, _before, _wakeup, job_id = world
    orch.compute_identity = tools.compute
    tools.attach(orch, track, job_id, f"sine.{codec}", target, bitrate)
    return world


def test_a_relocating_conversion_stores_the_new_files_identity_and_signals_after(
    tmp_path: Path, tools: _RecordedTools
) -> None:
    db, _orch, coordinator, track, _source, before, wakeup, job_id = _writer_world(
        tmp_path, tools, "flac", "aac", 256
    )

    conv._run_submitted(coordinator)

    assert must(db.get_conversion_job(job_id))["status"] == "done"
    master = Path(must(db.get_track_by_uuid(track.uuid_id)).file_path)
    row = must(_identity(db, track.uuid_id))
    assert (row["generation"], row["exact_state"], row["exact_kind"]) == (
        must(before)["generation"] + 1,
        "current",
        "packets_sha256",
    )
    assert (
        row["exact_digest"] == EXACT[_label_of(master)].digest == EXACT["sine.flac>aac@256"].digest
    )
    assert (row["fp_state"], row["match_state"], row["priority"]) == ("pending", "pending", 0)
    assert wakeup.seen == [(must(before)["generation"] + 1, 0)]


def test_an_in_place_conversion_stores_the_identity_after_the_replace_and_signals_after(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, tools: _RecordedTools
) -> None:
    db, _orch, coordinator, track, source, before, wakeup, job_id = _writer_world(
        tmp_path, tools, "mp3", "mp3", 128
    )
    original = source.read_bytes()
    real_write = db.write_conversion_identity
    at_write = []

    def spy(*args: object, **kwargs: object) -> bool:
        at_write.append((source.read_bytes() != original, len(db.list_journal_entries())))
        return real_write(*args, **kwargs)

    monkeypatch.setattr(db, "write_conversion_identity", spy)

    conv._run_submitted(coordinator)

    assert must(db.get_conversion_job(job_id))["status"] == "done"
    assert at_write == [(True, 1)]  # new bytes in place, journal row not yet deleted
    row = must(_identity(db, track.uuid_id))
    # Two bumps: the commit's 'conversion' mark, then the write.
    assert (row["generation"], row["exact_state"], row["exact_kind"]) == (
        must(before)["generation"] + 2,
        "current",
        "packets_sha256",
    )
    assert (
        row["exact_digest"] == EXACT[_label_of(source)].digest == EXACT["sine.mp3>mp3@128"].digest
    )
    assert row["fp_state"] == "pending"
    assert db.list_journal_entries() == []
    assert wakeup.seen == [(must(before)["generation"] + 2, 0)]


def test_an_in_place_identity_write_that_fails_keeps_the_job_done_and_recovery_marks(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, tools: _RecordedTools
) -> None:
    db, _orch, coordinator, track, source, before, wakeup, job_id = _writer_world(
        tmp_path, tools, "mp3", "mp3", 128
    )
    original = source.read_bytes()

    def boom(*args: object, **kwargs: object) -> NoReturn:
        raise sqlite_error("database is locked")

    with monkeypatch.context() as failing:
        failing.setattr(db, "write_conversion_identity", boom)

        conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"]) == ("done", None)
    assert source.read_bytes() != original
    assert [e["intent"] for e in db.list_journal_entries()] == ["convert"]
    assert wakeup.seen == []
    # The commit already marked the identity stale ('conversion'),
    # so the old digest of the replaced audio is not left 'current'.
    row = must(_identity(db, track.uuid_id))
    assert (
        row["generation"],
        row["exact_state"],
        row["exact_kind"],
        row["exact_digest"],
        row["fp_state"],
        row["match_state"],
    ) == (must(before)["generation"] + 1, "pending", None, None, "pending", "pending")

    reconcile_journal(db, tmp_path, read_audio=tools.read_audio)

    row = must(_identity(db, track.uuid_id))
    assert (row["generation"], row["exact_state"], row["exact_digest"], row["fp_state"]) == (
        must(before)["generation"] + 2,
        "pending",
        None,
        "pending",
    )
    assert db.list_journal_entries() == []


def test_an_in_place_conversion_whose_identity_write_fails_is_no_exact_copy_of_the_original(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, tools: _RecordedTools
) -> None:
    # The file now holds other audio; an upload of the original
    # must not be refused against it, nor the finder call it an exact copy.
    db, _orch, coordinator, track, _source, before, _wakeup, job_id = _writer_world(
        tmp_path, tools, "mp3", "mp3", 128
    )
    original = AudioIdentity(
        exact=ExactAudioHash(
            must(before)["exact_kind"],
            must(before)["exact_digest"],
            must(before)["sample_rate_hz"],
            must(before)["channels"],
            must(before)["bits_per_sample"],
        ),
        tool_versions=None,
        computed_at=0,
    )

    def exact_copies() -> tuple[list[TrackRef | StagedRef], list[str]]:
        with db._connection() as conn:
            report = find_duplicates(conn, original, owner_id=db.owner_id)
            _, refused = Database._exact_library_matches_in(
                conn, owner_id=db.owner_id, item_uuid="item-1", identity=original, acknowledged={}
            )
        return [m.subject for m in report.matches if m.kind == "exact"], refused

    assert exact_copies() == ([TrackRef(track.uuid_id)], [track.uuid_id])

    def boom(*args: object, **kwargs: object) -> NoReturn:
        raise sqlite_error("database is locked")

    monkeypatch.setattr(db, "write_conversion_identity", boom)
    conv._run_submitted(coordinator)

    assert must(db.get_conversion_job(job_id))["status"] == "done"
    assert exact_copies() == ([], [])


def test_a_crash_between_the_replace_and_the_identity_write_converges_through_recovery(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, tools: _RecordedTools
) -> None:
    db, _orch, coordinator, track, source, before, _wakeup, _job_id = _writer_world(
        tmp_path, tools, "mp3", "mp3", 128
    )
    original = source.read_bytes()
    snap = {}

    def crash(*args: object, **kwargs: object) -> NoReturn:
        # The process dies here; the next startup runs journal recovery.
        reconcile_journal(db, tmp_path, read_audio=tools.read_audio)
        snap.update(
            row=_identity(db, track.uuid_id),
            journal=db.list_journal_entries(),
            replaced=source.read_bytes() != original,
        )
        raise Crash()

    monkeypatch.setattr(db, "write_conversion_identity", crash)

    with pytest.raises(Crash):
        conv._run_submitted(coordinator)

    assert snap["replaced"] is True
    assert snap["journal"] == []
    row = snap["row"]
    assert (
        row["generation"],
        row["exact_state"],
        row["exact_digest"],
        row["fp_state"],
        row["match_state"],
        row["priority"],
    ) == (must(before)["generation"] + 2, "pending", None, "pending", "pending", 0)


def test_a_crash_after_the_relocating_commit_converges_through_recovery(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, tools: _RecordedTools
) -> None:
    db, _orch, coordinator, track, _source, before, wakeup, _job_id = _writer_world(
        tmp_path, tools, "flac", "aac", 256
    )
    real_complete = db.complete_conversion_job
    snap = {}

    def commit_then_crash(*args: object, **kwargs: object) -> NoReturn:
        real_complete(*args, **kwargs)
        snap["committed"] = _identity(db, track.uuid_id)
        reconcile_journal(db, tmp_path, read_audio=tools.read_audio)
        snap["recovered"] = _identity(db, track.uuid_id)
        raise Crash()

    monkeypatch.setattr(db, "complete_conversion_job", commit_then_crash)

    with pytest.raises(Crash):
        conv._run_submitted(coordinator)

    committed, recovered = snap["committed"], snap["recovered"]
    assert (committed["generation"], committed["exact_state"]) == (
        must(before)["generation"] + 1,
        "current",
    )
    # Recovery's 'conversion' mark clears the digest (unknown until
    # the worker hashes the master again), never a digest it cannot vouch for.
    assert (recovered["generation"], recovered["exact_state"], recovered["exact_digest"]) == (
        must(before)["generation"] + 2,
        "pending",
        None,
    )
    assert wakeup.seen == []


# --- verification: lossless integer -> lossless integer --------------------------
#
# The converted file's PCM digest must equal the source's. The source digest is the
# stored one when the row is `current` for the source generation, else computed in the
# job. A mismatch fails the job with the exact message and leaves everything as it was.

MISMATCH = (
    "Conversion stopped: the converted audio did not match the original, so the original was kept."
)


# Each cell with the source parameters the transcoder must be given (bits, rate, channels):
# the padded 16-bit FLAC advertises 24 bits, and 24 is what the target keeps.
LOSSLESS_CASES = [
    ("flac24.flac", "alac", SourceAudioParams(24, 44100, 2)),
    ("alac24.m4a", "flac", SourceAudioParams(24, 44100, 2)),
    ("wav24.wav", "flac", SourceAudioParams(24, 44100, 2)),
    ("wav24.wav", "alac", SourceAudioParams(24, 44100, 2)),
    ("flac24_level0.flac", "alac", SourceAudioParams(24, 44100, 2)),
    ("flac24_retag.flac", "alac", SourceAudioParams(24, 44100, 2)),
    ("flac16.flac", "alac", SourceAudioParams(16, 44100, 2)),
    ("alac16.m4a", "flac", SourceAudioParams(16, 44100, 2)),
    ("wav16.wav", "flac", SourceAudioParams(16, 44100, 2)),
    ("wav16.wav", "alac", SourceAudioParams(16, 44100, 2)),
    ("flac16_padded24.flac", "alac", SourceAudioParams(24, 44100, 2)),
    ("flac24_silence.flac", "alac", SourceAudioParams(24, 44100, 2)),
    ("unrelated24.flac", "alac", SourceAudioParams(24, 44100, 2)),
]


def _recorded_world(
    tmp_path: Path, tools: _RecordedTools, name: str, target: str, *, stored: str | None = None
) -> tuple[*_World, _ComputeSpy, _JobWakeup, int]:
    """``_lossless_world`` on a planted ``name``, with the recorded tools attached."""
    world = _lossless_world(
        tmp_path, tools.fixture(name), target, stored=stored, compute=tools.compute
    )
    _db, orch, _coordinator, track, _source, _before, _spy, _wakeup, job_id = world
    tools.attach(orch, track, job_id, name, target)
    return world


@pytest.mark.parametrize(
    "name,target,params",
    LOSSLESS_CASES,
    ids=[f"{name}-{target}" for name, target, _ in LOSSLESS_CASES],
)
def test_a_lossless_conversion_passes_and_keeps_the_digest_and_fingerprint(
    tmp_path: Path, tools: _RecordedTools, name: str, target: str, params: SourceAudioParams
) -> None:
    """Over the whole lossless fixture set: no false mismatch from
    stream selection, padding/priming or bit depth (16-bit into a 24-bit container)."""
    expected = EXACT[name].digest
    db, _orch, coordinator, track, _source, before, _spy, wakeup, job_id = _recorded_world(
        tmp_path, tools, name, target
    )

    conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"]) == ("done", None)
    master = Path(must(db.get_track_by_uuid(track.uuid_id)).file_path)
    assert master.suffix == f".{CODEC_TO_EXT[target]}"
    row = must(_identity(db, track.uuid_id))
    assert (row["generation"], row["exact_state"], row["exact_kind"], row["exact_digest"]) == (
        must(before)["generation"] + 1,
        "current",
        "pcm_sha256",
        expected,
    )
    assert EXACT[_label_of(master)].digest == expected
    assert tools.source_params == [params]
    # Verified unchanged: the fingerprint is kept.
    assert (row["fp_state"], row["fp_algorithm"]) == ("current", "chromaprint-2")
    assert (row["match_state"], row["priority"]) == ("pending", 0)
    assert wakeup.seen == [(must(before)["generation"] + 1, 0)]


def test_the_stored_digest_is_used_when_current_for_the_source_generation(
    tmp_path: Path, tools: _RecordedTools
) -> None:
    db, orch, coordinator, track, _source, _before, spy, _wakeup, job_id = _recorded_world(
        tmp_path, tools, "flac24.flac", "alac", stored=EXACT["flac24.flac"].digest
    )

    conv._run_submitted(coordinator)

    assert must(db.get_conversion_job(job_id))["status"] == "done"
    assert spy.computed_source() == []  # only the converted temp was hashed
    assert [c[1] for c in spy.calls] == ["alac"]
    _, _, kwargs = spy.calls[0]
    assert kwargs.get("registry") is orch._registry and kwargs.get("job_id") == job_id
    assert must(_identity(db, track.uuid_id))["fp_state"] == "current"


def test_the_source_digest_is_computed_when_the_stored_one_is_not_current(
    tmp_path: Path, tools: _RecordedTools
) -> None:
    db, _orch, coordinator, track, _source, _before, spy, _wakeup, job_id = _recorded_world(
        tmp_path, tools, "flac24.flac", "alac"
    )  # stored digest pending (stale)

    conv._run_submitted(coordinator)

    assert must(db.get_conversion_job(job_id))["status"] == "done"
    assert [(name, hint) for name, hint, _ in spy.computed_source()] == [("song.flac", "flac")]
    assert must(_identity(db, track.uuid_id))["exact_digest"] == EXACT["flac24.flac"].digest


def _mismatched(identity: AudioIdentity) -> AudioIdentity:
    exact = identity.exact
    assert isinstance(exact, ExactAudioHash)
    return AudioIdentity(
        exact=ExactAudioHash(
            exact.kind, "0" * 64, exact.sample_rate_hz, exact.channels, exact.bits_per_sample
        ),
        tool_versions=identity.tool_versions,
        computed_at=identity.computed_at,
    )


def test_a_mismatch_fails_the_job_and_leaves_everything_as_it_was(
    tmp_path: Path, tools: _RecordedTools
) -> None:
    """Master bytes, track row, revision, journal and identity untouched;
    ``error_text`` carries the human message with the stable code verbatim."""
    db, _orch, coordinator, track, source, before, spy, wakeup, job_id = _recorded_world(
        tmp_path, tools, "flac24.flac", "alac"
    )
    spy.rewrite_temp = _mismatched
    original = source.read_bytes()

    conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert job["status"] == "failed"
    assert job["error_text"] == MISMATCH
    assert "conversion_audio_mismatch" not in job["error_text"]
    conv._assert_track_untouched(db, track, source, original)
    assert must(db.get_track_by_uuid(track.uuid_id)).metadata == track.metadata
    assert not source.with_suffix(".m4a").exists()
    assert db.list_journal_entries() == []
    assert conv._staging_files(tmp_path) == []
    assert _identity(db, track.uuid_id) == before
    assert wakeup.seen == []


def test_a_source_change_during_the_job_is_a_track_change_not_a_mismatch(
    tmp_path: Path, tools: _RecordedTools, monkeypatch: pytest.MonkeyPatch
) -> None:
    """A writer bumped the identity generation while the job transcoded: the source
    digest no longer describes the master the job read, so it is never compared."""
    db, _orch, coordinator, track, _source, _before, spy, _wakeup, job_id = _recorded_world(
        tmp_path, tools, "flac24.flac", "alac", stored=EXACT["flac24.flac"].digest
    )
    spy.rewrite_temp = _mismatched
    # the recorded tools' stand-in
    real_transcode: Callable[..., TranscodeResult] = conversion_module.transcode

    def transcode_then_rewrite(*args: object, **kwargs: object) -> TranscodeResult:
        result = real_transcode(*args, **kwargs)
        sql_dicts(
            db,
            "UPDATE track_audio_identity SET generation = generation + 1 WHERE uuid_id = ?",
            (track.uuid_id,),
        )
        return result

    monkeypatch.setattr(conversion_module, "transcode", transcode_then_rewrite)

    conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"]) == ("failed", TRACK_CHANGED_ERROR)
    assert must(db.get_track_by_uuid(track.uuid_id)).revision == track.revision


# --- where the check does not apply, or cannot run ----------------------
#
# Not applicable (lossy target, lossy source, float source, a parameter change, a
# multi-stream source) -> logged and skipped; the job still converts and the
# fingerprint goes back to pending (the audio was not verified unchanged). A hash
# that cannot run (tool missing, timeout) is not a mismatch: logged, and the job
# proceeds unverified. A new file whose audio cannot be read is refused for every
# target. A hash killed by a cancel or shutdown stops the job.

LOGGER = "app.services.conversion"


def _skip_logged(caplog: pytest.LogCaptureFixture, reason: str) -> bool:
    return any(
        r.name == LOGGER and "audio check skipped" in r.getMessage() and reason in r.getMessage()
        for r in caplog.records
    )


def _run_case(
    tmp_path: Path,
    tools: _RecordedTools,
    name: str,
    target: str,
    bitrate: int | None = None,
    spy: _ComputeSpy | None = None,
) -> tuple[OwnedTestDatabase, Track, Path, dict | None, _ComputeSpy, dict | None]:
    fixture = tools.fixture(name)
    db, orch, coordinator = conv._make_orchestrator(tmp_path)
    source = conv._root(tmp_path) / f"song{fixture.path.suffix}"
    shutil.copyfile(fixture.path, source)
    track = conv._add_track(db, source, codec=fixture.codec_hint)
    _settled(db, track.uuid_id)
    sql_dicts(
        db,
        "UPDATE track_audio_identity SET exact_state = 'pending' WHERE uuid_id = ?",
        (track.uuid_id,),
    )  # the source digest is computed, never the stale stored one
    before = _identity(db, track.uuid_id)
    spy = spy or _ComputeSpy(compute=tools.compute)
    orch.compute_identity = spy
    job_id = orch.enqueue(conv._lib(orch), track.uuid_id, target, bitrate, track.revision)
    tools.attach(orch, track, job_id, name, target, bitrate)
    conv._run_submitted(coordinator)
    return db, track, source, before, spy, db.get_conversion_job(job_id)


# The last field: the source parameters given to the transcoder (none for a lossy
# target, 16 bits for a lossy source, no bit depth for float).
@pytest.mark.parametrize(
    "name,target,bitrate,reason,params",
    [
        ("flac24.flac", "aac", 256, "lossy target", None),
        ("alac16.m4a", "mp3", 320, "lossy target", None),
        ("mp3_320.mp3", "flac", None, "lossy source", SourceAudioParams(16, 44100, 2)),
        ("aac256.m4a", "alac", None, "lossy source", SourceAudioParams(16, 44100, 2)),
        ("wav_f32.wav", "flac", None, "float source", SourceAudioParams(None, 44100, 2)),
    ],
    ids=[
        "flac24.flac-aac-256-lossy target",
        "alac16.m4a-mp3-320-lossy target",
        "mp3_320.mp3-flac-None-lossy source",
        "aac256.m4a-alac-None-lossy source",
        "wav_f32.wav-flac-None-float source",
    ],
)
def test_a_conversion_the_check_does_not_apply_to_skips_with_a_log(
    tmp_path: Path,
    tools: _RecordedTools,
    caplog: pytest.LogCaptureFixture,
    name: str,
    target: str,
    bitrate: int | None,
    reason: str,
    params: SourceAudioParams | None,
) -> None:
    caplog.set_level("INFO", logger=LOGGER)
    db, track, _source, before, spy, job = _run_case(tmp_path, tools, name, target, bitrate)

    assert (must(job)["status"], must(job)["error_text"]) == ("done", None)
    assert _skip_logged(caplog, reason)
    assert spy.computed_source() == []  # no source hash when the check cannot apply
    row = must(_identity(db, track.uuid_id))
    # AAC -> ALAC stays an .m4a: an in-place conversion, whose commit also marks the
    # identity stale before the write, so two bumps.
    bumps = 2 if name == "aac256.m4a" else 1
    assert (row["generation"], row["exact_state"], row["fp_state"]) == (
        must(before)["generation"] + bumps,
        "current",
        "pending",
    )
    assert tools.source_params == [params]


def test_a_parameter_change_skips_with_a_log(
    tmp_path: Path, tools: _RecordedTools, caplog: pytest.LogCaptureFixture
) -> None:
    caplog.set_level("INFO", logger=LOGGER)

    def other_rate(identity: AudioIdentity) -> AudioIdentity:
        exact = identity.exact
        assert isinstance(exact, ExactAudioHash)
        return AudioIdentity(
            exact=ExactAudioHash(
                exact.kind, "0" * 64, 48000, exact.channels, exact.bits_per_sample
            ),
            tool_versions=identity.tool_versions,
            computed_at=identity.computed_at,
        )

    db, track, _source, _before, _spy, job = _run_case(
        tmp_path,
        tools,
        "flac24.flac",
        "alac",
        spy=_ComputeSpy(rewrite_temp=other_rate, compute=tools.compute),
    )

    assert (must(job)["status"], must(job)["error_text"]) == ("done", None)
    assert _skip_logged(caplog, "parameter change")
    assert must(_identity(db, track.uuid_id))["fp_state"] == "pending"


def test_a_multi_stream_source_skips_rather_than_failing_falsely(
    tmp_path: Path, tools: _RecordedTools, caplog: pytest.LogCaptureFixture
) -> None:
    """ALAC .m4a with two audio streams of different audio: a stereo tone first and a
    5.1 noise second, marked default (its recorded answer). ffmpeg's default stream
    choice (the second) differs from ``0:a:0`` (verified on 9.0.2: the transcoder
    converts the 5.1 stream down to stereo, so a ``0:a:0`` comparison would fail falsely)."""
    caplog.set_level("INFO", logger=LOGGER)

    _db, _, _source, _before, _spy, job = _run_case(tmp_path, tools, "two.m4a", "flac")

    assert (must(job)["status"], must(job)["error_text"]) == ("done", None)
    assert _skip_logged(caplog, "multiple audio streams")


def _failed(reason: str) -> Callable[[AudioIdentity], AudioIdentity]:
    def rewrite(identity: AudioIdentity) -> AudioIdentity:
        return AudioIdentity(
            exact=ExactUnavailable("failed", reason),
            tool_versions=identity.tool_versions,
            computed_at=identity.computed_at,
        )

    return rewrite


@pytest.mark.parametrize("reason", ["tool_missing", "timeout"])
def test_a_hash_that_cannot_run_is_not_a_mismatch_and_the_job_proceeds(
    tmp_path: Path, tools: _RecordedTools, caplog: pytest.LogCaptureFixture, reason: str
) -> None:
    caplog.set_level("INFO", logger=LOGGER)
    db, track, _source, before, _spy, job = _run_case(
        tmp_path,
        tools,
        "flac24.flac",
        "alac",
        spy=_ComputeSpy(rewrite_temp=_failed(reason), compute=tools.compute),
    )

    assert (must(job)["status"], must(job)["error_text"]) == ("done", None)
    assert any(
        r.name == LOGGER
        and "audio check unavailable" in r.getMessage()
        and reason in r.getMessage()
        for r in caplog.records
    )
    row = must(_identity(db, track.uuid_id))
    # The new file's identity is unknown: pending for the worker, never `failed`.
    assert (row["generation"], row["exact_state"], row["exact_digest"], row["fp_state"]) == (
        must(before)["generation"] + 1,
        "pending",
        None,
        "pending",
    )


def test_a_source_hash_that_cannot_run_lets_the_job_proceed(
    tmp_path: Path, tools: _RecordedTools, caplog: pytest.LogCaptureFixture
) -> None:
    caplog.set_level("INFO", logger=LOGGER)

    class SourceFails(_ComputeSpy):
        def __call__(self, path: Path, codec_hint: str | None, **kwargs: object) -> AudioIdentity:
            if ".tagged." not in Path(path).name:
                self.calls.append(
                    (
                        Path(path).name,
                        codec_hint,
                        tool_call(compute_identity, path, codec_hint, **kwargs),
                    )
                )
                return AudioIdentity(
                    exact=ExactUnavailable("failed", "timeout"), tool_versions=None, computed_at=1
                )
            return super().__call__(path, codec_hint, **kwargs)

    db, track, _source, _before, _spy, job = _run_case(
        tmp_path, tools, "flac24.flac", "alac", spy=SourceFails(compute=tools.compute)
    )

    assert (must(job)["status"], must(job)["error_text"]) == ("done", None)
    assert any(
        "audio check unavailable" in r.getMessage() and "timeout" in r.getMessage()
        for r in caplog.records
        if r.name == LOGGER
    )
    assert must(_identity(db, track.uuid_id))["exact_state"] == "current"


def test_a_killed_hash_stops_the_job_and_keeps_the_original(
    tmp_path: Path, tools: _RecordedTools
) -> None:
    """A cancel or shutdown killed the check: the job never commits unverified."""
    fixture = tools.fixture("flac24.flac")
    db, orch, coordinator = conv._make_orchestrator(tmp_path)
    source = conv._root(tmp_path) / "song.flac"
    shutil.copyfile(fixture.path, source)
    track = conv._add_track(db, source, codec="flac")
    before = _settled(db, track.uuid_id)
    orch.compute_identity = _ComputeSpy(rewrite_temp=_failed("killed"), compute=tools.compute)
    original = source.read_bytes()
    job_id = orch.enqueue(conv._lib(orch), track.uuid_id, "alac", None, track.revision)
    tools.attach(orch, track, job_id, "flac24.flac", "alac")

    conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert job["status"] == "failed"
    assert job["error_text"] == conversion_module.AUDIO_CHECK_STOPPED_ERROR
    conv._assert_track_untouched(db, track, source, original)
    assert db.list_journal_entries() == []
    assert _identity(db, track.uuid_id) == before


def _lossy_case(
    tmp_path: Path, tools: _RecordedTools, reason: str
) -> tuple[OwnedTestDatabase, Track, Path, dict | None, dict]:
    """An ALAC master converted to MP3 while the new file's hash fails with ``reason``."""
    tmp_path.mkdir(exist_ok=True)
    spy = _ComputeSpy(rewrite_temp=_failed(reason), compute=tools.compute)
    db, track, source, before, _spy, job = _run_case(
        tmp_path, tools, "alac16.m4a", "mp3", 320, spy=spy
    )
    return db, track, source, before, must(job)


@pytest.mark.parametrize(
    "reason,error",
    [
        ("decode_error", conversion_module.AUDIO_UNREADABLE_ERROR),
        ("probe_error", conversion_module.AUDIO_UNREADABLE_ERROR),
        ("output_error", conversion_module.AUDIO_UNREADABLE_ERROR),
        ("killed", conversion_module.AUDIO_CHECK_STOPPED_ERROR),
    ],
)
def test_a_lossy_copy_whose_audio_was_not_read_keeps_the_original(
    tmp_path: Path, tools: _RecordedTools, reason: str, error: str
) -> None:
    original = tools.fixture("alac16.m4a").path.read_bytes()

    db, track, source, before, job = _lossy_case(tmp_path, tools, reason)

    assert (job["status"], job["error_text"]) == ("failed", error)
    conv._assert_track_untouched(db, track, source, original)
    assert not source.with_suffix(".mp3").exists()
    assert db.list_journal_entries() == []
    assert _identity(db, track.uuid_id) == before


# --- read-back, races and stat snapshots -------------------------------------


@pytest.mark.parametrize("reason", ["decode_error", "probe_error", "output_error"])
def test_a_converted_file_that_cannot_be_read_back_fails_and_keeps_the_original(
    tmp_path: Path, tools: _RecordedTools, reason: str
) -> None:
    """ffmpeg could not decode the new lossless file; committing would delete
    the lossless original for a file nothing could verify."""
    fixture = tools.fixture("flac24.flac")
    db, orch, coordinator = conv._make_orchestrator(tmp_path)
    source = conv._root(tmp_path) / "song.flac"
    shutil.copyfile(fixture.path, source)
    track = conv._add_track(db, source, codec="flac")
    before = _identity(db, track.uuid_id)
    orch.compute_identity = _ComputeSpy(rewrite_temp=_failed(reason), compute=tools.compute)
    original = source.read_bytes()
    job_id = orch.enqueue(conv._lib(orch), track.uuid_id, "alac", None, track.revision)
    tools.attach(orch, track, job_id, "flac24.flac", "alac")

    conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert job["status"] == "failed"
    assert job["error_text"] == conversion_module.AUDIO_UNREADABLE_ERROR
    conv._assert_track_untouched(db, track, source, original)
    assert not source.with_suffix(".m4a").exists()
    assert db.list_journal_entries() == []
    assert _identity(db, track.uuid_id) == before


def test_a_source_change_after_the_check_and_before_the_commit_is_a_track_change(
    tmp_path: Path, tools: _RecordedTools, monkeypatch: pytest.MonkeyPatch
) -> None:
    """A writer that bumps the identity generation without a revision (the
    settle check's unreadable branch) between the check and the lock."""
    db, orch, coordinator, track, source, _before, _spy, _wakeup, job_id = _recorded_world(
        tmp_path, tools, "flac24.flac", "alac", stored=EXACT["flac24.flac"].digest
    )
    original = source.read_bytes()
    real_lock = orch.track_locks.lock

    @contextlib.contextmanager
    def bump_then_lock(key: str) -> Iterator[None]:
        sql_dicts(
            db,
            "UPDATE track_audio_identity SET generation = generation + 1 WHERE uuid_id = ?",
            (track.uuid_id,),
        )
        with real_lock(key):
            yield

    monkeypatch.setattr(orch.track_locks, "lock", bump_then_lock)

    conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"]) == ("failed", TRACK_CHANGED_ERROR)
    conv._assert_track_untouched(db, track, source, original)
    assert db.list_journal_entries() == []


def test_a_conversion_write_forgets_the_old_files_stat_snapshot(db: OwnedTestDatabase) -> None:
    """The stat snapshot described the old master; unknown is NULL."""
    uuid_id = _track(db)
    _settled(db, uuid_id)
    sql_dicts(
        db,
        "UPDATE track_audio_identity SET stat_size = 10, stat_mtime_ns = 20, "
        "stat_inode = 30 WHERE uuid_id = ?",
        (uuid_id,),
    )

    _write(db, uuid_id, _aac(), audio_unchanged=False)

    row = must(_identity(db, uuid_id))
    assert (row["stat_size"], row["stat_mtime_ns"], row["stat_inode"]) == (None, None, None)
