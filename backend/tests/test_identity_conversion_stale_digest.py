"""A stored source digest that no longer describes the master.

The lossless check may use the stored digest when the row is ``current``. If
that digest is stale (a file hashed while still being written, or replaced
out of band), a correct conversion would fail with "did not match" for ever.
So on a mismatch whose source digest came from storage, the job hashes the
source once more and fails only if the fresh digest mismatches too. When the
fresh digest differs from the stored one, the row is marked stale so the
worker recomputes it. Expected digests come from the recorded exact-hash table.
"""

from collections.abc import Callable
from pathlib import Path

import pytest

import app.services.conversion as conv_mod
import tests.conversion_fixtures as conv
from app.services.audio_identity import AudioIdentity, compute_identity
from app.services.conversion import TRACK_CHANGED_ERROR
from tests.identity_conversion_fixtures import _ComputeSpy
from tests.identity_rows import _identity
from tests.owned_database import OwnedTestDatabase
from tests.recorded_conversion_tools import EXACT, _label_of, _RecordedTools
from tests.rows import must
from tests.sqlite_helpers import sql_dicts
from tests.test_identity_conversion import MISMATCH, _mismatched, _recorded_world
from tests.tool_call_capture import tool_call

STALE = "f" * 64


def test_a_correct_conversion_passes_over_a_stale_stored_digest(
    tmp_path: Path, tools: _RecordedTools
) -> None:
    expected = EXACT["flac24.flac"].digest
    db, _orch, coordinator, track, _source, _before, spy, _wakeup, job_id = _recorded_world(
        tmp_path, tools, "flac24.flac", "alac", stored=STALE
    )

    conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"]) == ("done", None)
    assert [(name, hint) for name, hint, _ in spy.computed_source()] == [("song.flac", "flac")]
    row = must(_identity(db, track.uuid_id))
    assert (row["exact_state"], row["exact_digest"]) == ("current", expected)
    master = Path(must(db.get_track_by_uuid(track.uuid_id)).file_path)
    assert master.suffix == ".m4a" and EXACT[_label_of(master)].digest == expected


def test_a_real_mismatch_over_a_stale_digest_still_fails_and_marks_the_row_stale(
    tmp_path: Path, tools: _RecordedTools
) -> None:
    db, _orch, coordinator, track, source, before, spy, wakeup, job_id = _recorded_world(
        tmp_path, tools, "flac24.flac", "alac", stored=STALE
    )
    spy.rewrite_temp = _mismatched
    original = source.read_bytes()

    conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"]) == ("failed", MISMATCH)
    conv._assert_track_untouched(db, track, source, original)
    assert db.list_journal_entries() == []
    assert len(spy.computed_source()) == 1
    row = must(_identity(db, track.uuid_id))
    # The stored digest was wrong: the worker must recompute every layer.
    assert (row["generation"], row["exact_state"], row["fp_state"], row["match_state"]) == (
        must(before)["generation"] + 1,
        "pending",
        "pending",
        "pending",
    )
    assert wakeup.seen == [(must(before)["generation"] + 1, 0)]  # woken after the mark committed


def test_a_mismatch_over_a_correct_stored_digest_fails_and_leaves_the_row(
    tmp_path: Path, tools: _RecordedTools
) -> None:
    db, _orch, coordinator, track, _source, before, spy, wakeup, job_id = _recorded_world(
        tmp_path, tools, "flac24.flac", "alac", stored=EXACT["flac24.flac"].digest
    )
    spy.rewrite_temp = _mismatched

    conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"]) == ("failed", MISMATCH)
    assert len(spy.computed_source()) == 1  # re-hashed once, agreed with storage
    assert _identity(db, track.uuid_id) == before
    assert wakeup.seen == []


def test_a_track_change_during_the_re_hash_is_a_track_change_not_absorbed(
    tmp_path: Path, tools: _RecordedTools
) -> None:
    """Another writer bumps the generation while the source is hashed again: the
    job must not adopt that generation as its own."""
    db, orch, coordinator, track, source, _before, spy, _wakeup, job_id = _recorded_world(
        tmp_path, tools, "flac24.flac", "alac", stored=STALE
    )
    real = spy.__call__

    class BumpingSpy(type(spy)):
        def __call__(self, path: Path, codec_hint: str | None, **kwargs: object) -> AudioIdentity:
            identity = real(path, codec_hint, **kwargs)
            if ".tagged." not in Path(path).name:
                sql_dicts(
                    db,
                    "UPDATE track_audio_identity SET generation = generation + 1 WHERE uuid_id = ?",
                    (track.uuid_id,),
                )
            return identity

    orch.compute_identity = BumpingSpy()
    original = source.read_bytes()

    conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"]) == ("failed", TRACK_CHANGED_ERROR)
    conv._assert_track_untouched(db, track, source, original)
    assert db.list_journal_entries() == []


UNVERIFIED = (
    "Conversion stopped: the converted audio could not be verified against the "
    "original, so the original was kept."
)


def _failing_source_rehash(spy: _ComputeSpy, reason: str) -> Callable[..., AudioIdentity]:
    """The spy, except that hashing the source (not the converted temp) fails with ``reason``."""
    from app.services.audio_identity import AudioIdentity, ExactUnavailable

    real = spy.__call__

    def failing_source(path: Path, codec_hint: str | None, **kwargs: object) -> AudioIdentity:
        if ".tagged." in Path(path).name:
            return real(path, codec_hint, **kwargs)
        # The call is recorded on the spy; nothing hashes the file.
        spy.calls.append(
            (Path(path).name, codec_hint, tool_call(compute_identity, path, codec_hint, **kwargs))
        )
        return AudioIdentity(
            exact=ExactUnavailable("failed", reason), tool_versions=None, computed_at=1
        )

    return failing_source


@pytest.mark.parametrize("reason", ["timeout", "decode_error", "tool_missing"])
def test_a_re_hash_that_cannot_run_after_a_mismatch_fails_the_job_unverified(
    tmp_path: Path, tools: _RecordedTools, reason: str
) -> None:
    """The converted audio did not match the stored digest, and nothing clears
    that evidence: the job fails, the original stays, the message says the
    conversion could not be verified (not that it did not match), and the row
    is marked stale so the worker recomputes it and a retry can pass."""
    db, orch, coordinator, track, source, before, spy, wakeup, job_id = _recorded_world(
        tmp_path, tools, "flac24.flac", "alac", stored=STALE
    )
    orch.compute_identity = _failing_source_rehash(spy, reason)
    original = source.read_bytes()

    conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"]) == ("failed", UNVERIFIED)
    conv._assert_track_untouched(db, track, source, original)
    assert db.list_journal_entries() == []
    assert not list(source.parent.glob("*.m4a"))  # no converted copy left beside the original
    row = must(_identity(db, track.uuid_id))
    assert (row["generation"], row["exact_state"], row["fp_state"], row["match_state"]) == (
        must(before)["generation"] + 1,
        "pending",
        "pending",
        "pending",
    )
    assert wakeup.seen == [(must(before)["generation"] + 1, 0)]  # woken after the mark committed


def test_a_killed_re_hash_stops_the_job_and_keeps_the_original(
    tmp_path: Path, tools: _RecordedTools
) -> None:
    """A re-hash killed (shutdown or cancel) after a stored-digest mismatch stops
    the job with the "check stopped" text; the master is untouched."""
    db, orch, coordinator, track, source, _before, spy, _wakeup, job_id = _recorded_world(
        tmp_path, tools, "flac24.flac", "alac", stored=STALE
    )
    orch.compute_identity = _failing_source_rehash(spy, "killed")
    original = source.read_bytes()

    conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"]) == ("failed", conv_mod.AUDIO_CHECK_STOPPED_ERROR)
    conv._assert_track_untouched(db, track, source, original)
    assert db.list_journal_entries() == []
    assert not list(source.parent.glob("*.m4a"))


# --- a stored digest whose parameters no longer describe the file ---------------------------------


def _stale_parameters(db: OwnedTestDatabase, uuid_id: str) -> None:
    sql_dicts(
        db,
        "UPDATE track_audio_identity SET exact_digest = ?, sample_rate_hz = 8000 WHERE uuid_id = ?",
        (STALE, uuid_id),
    )


def test_stored_parameters_that_differ_from_the_output_are_checked_against_a_fresh_hash(
    tmp_path: Path, tools: _RecordedTools
) -> None:
    """The stored row is not trusted for its parameters either: the source is hashed
    again, the conversion is verified against that, and the row is marked stale."""
    expected = EXACT["flac24.flac"].digest
    db, _orch, coordinator, track, _source, before, spy, wakeup, job_id = _recorded_world(
        tmp_path, tools, "flac24.flac", "alac", stored=STALE
    )
    _stale_parameters(db, track.uuid_id)

    conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"]) == ("done", None)
    assert [(name, hint) for name, hint, _ in spy.computed_source()] == [("song.flac", "flac")]
    assert wakeup.seen[0] == (must(before)["generation"] + 1, 0)  # marked stale, then woken
    row = must(_identity(db, track.uuid_id))
    assert (row["exact_state"], row["exact_digest"]) == ("current", expected)


def test_a_real_mismatch_behind_stale_stored_parameters_still_fails(
    tmp_path: Path, tools: _RecordedTools
) -> None:
    db, _orch, coordinator, track, source, _before, spy, _wakeup, job_id = _recorded_world(
        tmp_path, tools, "flac24.flac", "alac", stored=STALE
    )
    _stale_parameters(db, track.uuid_id)
    spy.rewrite_temp = _mismatched
    original = source.read_bytes()

    conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"]) == ("failed", MISMATCH)
    conv._assert_track_untouched(db, track, source, original)


def test_stale_stored_parameters_with_a_re_hash_that_cannot_run_fail_unverified(
    tmp_path: Path, tools: _RecordedTools
) -> None:
    db, orch, coordinator, track, source, _before, spy, _wakeup, job_id = _recorded_world(
        tmp_path, tools, "flac24.flac", "alac", stored=STALE
    )
    _stale_parameters(db, track.uuid_id)
    orch.compute_identity = _failing_source_rehash(spy, "timeout")
    original = source.read_bytes()

    conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"]) == ("failed", UNVERIFIED)
    conv._assert_track_untouched(db, track, source, original)


# --- each clause of the fresh-hash decision on its own -------------------


def test_a_correct_stored_digest_with_wrong_stored_parameters_is_still_marked_stale(
    tmp_path: Path, tools: _RecordedTools
) -> None:
    """The stored digest is right but its sample rate is not: the row did not describe
    the file, so it is marked stale even though the fresh digest equals the stored one."""
    db, _orch, coordinator, track, _source, before, spy, wakeup, job_id = _recorded_world(
        tmp_path, tools, "flac24.flac", "alac", stored=EXACT["flac24.flac"].digest
    )
    sql_dicts(
        db,
        "UPDATE track_audio_identity SET sample_rate_hz = 8000 WHERE uuid_id = ?",
        (track.uuid_id,),
    )

    conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"]) == ("done", None)
    assert len(spy.computed_source()) == 1  # hashed again
    g = must(before)["generation"]
    assert wakeup.seen == [(g + 1, 0), (g + 2, 0)]  # the stale mark, then the commit


def test_a_real_parameter_change_behind_a_stale_stored_digest_skips_the_check(
    tmp_path: Path, tools: _RecordedTools, caplog: pytest.LogCaptureFixture
) -> None:
    """The stored digest is stale and the conversion really changes the sample rate:
    the fresh hash shows a parameter change, so the check is skipped, not failed."""
    from app.services.audio_identity import AudioIdentity, ExactAudioHash

    caplog.set_level("INFO", logger="app.services.conversion")

    def other_rate(identity: AudioIdentity) -> AudioIdentity:
        exact = identity.exact
        assert isinstance(exact, ExactAudioHash)
        return AudioIdentity(
            exact=ExactAudioHash(exact.kind, "0" * 64, 8000, exact.channels, exact.bits_per_sample),
            tool_versions=identity.tool_versions,
            computed_at=identity.computed_at,
        )

    db, _orch, coordinator, _track, _source, _before, spy, _wakeup, job_id = _recorded_world(
        tmp_path, tools, "flac24.flac", "alac", stored=STALE
    )
    spy.rewrite_temp = other_rate

    conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"]) == ("done", None)
    assert len(spy.computed_source()) == 1
    assert any("parameter change" in r.getMessage() for r in caplog.records)


def test_the_fresh_re_hash_runs_under_the_jobs_registry_and_job_id(
    tmp_path: Path, tools: _RecordedTools
) -> None:
    """A cancel during the re-hash must reach its ffmpeg."""
    db, orch, coordinator, _track, _source, _before, spy, _wakeup, job_id = _recorded_world(
        tmp_path, tools, "flac24.flac", "alac", stored=STALE
    )

    conv._run_submitted(coordinator)

    assert must(db.get_conversion_job(job_id))["status"] == "done"
    [(name, _, call)] = spy.computed_source()  # the stored digest disagreed: one fresh hash
    assert name == "song.flac"
    assert (call["registry"], call["job_id"], call["low_priority"]) == (
        orch._registry,
        job_id,
        False,
    )
