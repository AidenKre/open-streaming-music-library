"""The audio identity fixture matrix, on real ffmpeg (``requires_ffmpeg``).

Expected groups come from ``tests/audio_fixtures.py``, written by hand from
how each file was generated, never from ``compute_exact``. Results recorded on
ffmpeg 9.0.2 (2026-11-10), including the one case whose result is only
recorded: a seekable MP3 with appended APEv2 + ID3v1 tags keeps the packet
digest of its source.
"""

from __future__ import annotations

import itertools

import pytest

from app.services.audio_identity import (
    ExactAudioHash,
    ExactUnavailable,
    compute_exact,
    compute_identity,
    exact_match,
)
from tests.audio_fixtures import Fixture, build_identity_fixtures

pytestmark = pytest.mark.requires_ffmpeg
Results = dict[str, ExactAudioHash | ExactUnavailable]


@pytest.fixture(scope="module")
def fixtures(tmp_path_factory: pytest.TempPathFactory) -> dict[str, Fixture]:
    # One build per xdist worker and module, in that worker's own temp dir.
    return build_identity_fixtures(tmp_path_factory.mktemp("identity-fixtures"))


@pytest.fixture(scope="module")
def results(fixtures: dict[str, Fixture]) -> Results:
    return {name: compute_exact(fx.path, fx.codec_hint) for name, fx in fixtures.items()}


def test_every_file_gets_its_expected_kind(fixtures: dict[str, Fixture], results: Results) -> None:
    for name, fx in fixtures.items():
        result = results[name]
        if fx.kind is None:
            continue
        assert isinstance(result, ExactAudioHash), (name, result)
        assert result.kind == fx.kind, name


def test_exact_equality_follows_the_expected_groups(
    fixtures: dict[str, Fixture], results: Results
) -> None:
    hashed = [name for name, fx in fixtures.items() if fx.group is not None]
    mismatches = []
    for a, b in itertools.combinations(hashed, 2):
        expected = fixtures[a].group == fixtures[b].group
        if exact_match(results[a], results[b]) != expected:
            mismatches.append((a, b, "expected match" if expected else "expected no match"))
    assert mismatches == []


def test_padded_copy_reports_its_own_depth_but_the_same_digest(results: Results) -> None:
    sixteen, padded = results["flac16.flac"], results["flac16_padded24.flac"]
    assert isinstance(sixteen, ExactAudioHash) and isinstance(padded, ExactAudioHash)
    assert (sixteen.bits_per_sample, padded.bits_per_sample) == (16, 24)
    assert sixteen.digest == padded.digest


def test_pcm_parameters_are_the_stream_parameters(results: Results) -> None:
    for name in ("flac24.flac", "alac24.m4a", "wav16.wav", "wav_f32.wav"):
        result = results[name]
        assert isinstance(result, ExactAudioHash), name
        assert (result.sample_rate_hz, result.channels) == (44100, 2), name


def test_opus_is_unsupported(results: Results) -> None:
    assert results["clip.opus"] == ExactUnavailable(state="unsupported", reason=None)


def test_corrupt_file_is_failed_with_a_path_free_reason(
    fixtures: dict[str, Fixture], results: Results
) -> None:
    result = results["corrupt.flac"]
    assert isinstance(result, ExactUnavailable) and result.state == "failed"
    assert result.reason in {"decode_error", "probe_error", "output_error"}
    assert str(fixtures["corrupt.flac"].path.parent) not in result.reason


def test_low_priority_with_a_registry_gives_the_same_digest(
    fixtures: dict[str, Fixture], results: Results
) -> None:
    from app.services.ffmpeg_runner import FfmpegProcessRegistry, ToolOptions

    fx = fixtures["flac24.flac"]
    again = compute_exact(
        fx.path,
        fx.codec_hint,
        options=ToolOptions(registry=FfmpegProcessRegistry(), job_id="identity", low_priority=True),
    )
    assert again == results["flac24.flac"]


def test_compute_identity_records_the_ffmpeg_version(
    fixtures: dict[str, Fixture], results: Results
) -> None:
    fx = fixtures["flac24.flac"]
    identity = compute_identity(fx.path, fx.codec_hint)
    assert identity.exact == results["flac24.flac"]
    assert identity.tool_versions is not None and identity.tool_versions.startswith("ffmpeg ")
