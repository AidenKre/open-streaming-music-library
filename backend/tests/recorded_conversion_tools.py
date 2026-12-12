"""The conversion job's media tools, from recorded answers.

A test source is a tiny labelled file, not audio. The stand-ins answer from its label:
ffprobe with the answer recorded for that source or for its converted output
(``fixtures/conversion_identity_probe_answers.json``, by source and target), the
transcoder by writing the converted payload's label, the tag writer by copying, and
the identity computer from the exact-hash table below. Only the job's own logic runs.
"""

import functools
import json
from os import PathLike
from pathlib import Path
from typing import Any, NoReturn

import pytest

from app.core.media_types import CODEC_TO_EXT
from app.models.track import Track
from app.services import audio_identity, transcoder
from app.services import conversion as conversion_module
from app.services import metadata as metadata_module
from app.services.audio_identity import (
    KIND_PACKETS,
    KIND_PCM,
    KIND_PCM_FLOAT,
    AudioIdentity,
    ExactAudioHash,
    check_strict_decode,
    compute_identity,
)
from app.services.conversion import ConversionOrchestrator
from app.services.duplicate_detection import MatcherParams
from app.services.ffmpeg_runner import ToolOptions
from app.services.fingerprinter import Fingerprinter
from app.services.metadata import build_track_metadata, write_metadata_tags
from app.services.recovery_audio import PROBE_OK, AudioReading
from app.services.transcoder import SourceAudioParams, TranscodeResult, transcode
from tests.audio_fixtures import Fixture
from tests.tool_call_capture import bound_to
from tests.tool_stand_ins import copying_tags

_ANSWERS = Path(__file__).parent / "fixtures" / "conversion_identity_probe_answers.json"
_LABEL = b"OSML-TEST-AUDIO "

# The sources by name: (codec hint, exact-equality group, exact kind), the groups as
# ``audio_fixtures.build_identity_fixtures`` makes them.
_SOURCES = {
    "flac24.flac": ("flac", "G24", KIND_PCM),
    "alac24.m4a": ("alac", "G24", KIND_PCM),
    "wav24.wav": ("pcm_s24le", "G24", KIND_PCM),
    "flac24_retag.flac": ("flac", "G24", KIND_PCM),
    "flac24_level0.flac": ("flac", "G24", KIND_PCM),
    "flac16.flac": ("flac", "G16", KIND_PCM),
    "alac16.m4a": ("alac", "G16", KIND_PCM),
    "wav16.wav": ("pcm_s16le", "G16", KIND_PCM),
    "flac16_padded24.flac": ("flac", "G16", KIND_PCM),
    "flac24_silence.flac": ("flac", "G24_SILENCE", KIND_PCM),
    "unrelated24.flac": ("flac", "GUNRELATED", KIND_PCM),
    "wav_f32.wav": ("pcm_f32le", "GF32", KIND_PCM_FLOAT),
    "mp3_320.mp3": ("mp3", "GMP3_320", KIND_PACKETS),
    "aac256.m4a": ("aac", "GAAC_256", KIND_PACKETS),
    # A stereo stream first and a 5.1 stream second, marked default.
    "two.m4a": ("alac", "GTWO_STREAMS", KIND_PCM),
}

G24, G16, G24_SILENCE, GUNRELATED = "24" * 32, "16" * 32, "5a" * 32, "e1" * 32


def _pcm(digest: str, bits: int) -> ExactAudioHash:
    return ExactAudioHash(KIND_PCM, digest, 44100, 2, bits)


def _packets(digest: str, channels: int = 2) -> ExactAudioHash:
    return ExactAudioHash(KIND_PACKETS, digest, 44100, channels, None)


# The exact hash of each label: a source's, and a converted output's ("<source>><target>").
# A lossless copy keeps its source's group; a lossy input and each converted packet
# stream have their own digest. Parameters as the real computer reported them.
EXACT = {
    "flac24.flac": _pcm(G24, 24),
    "flac24.flac>alac": _pcm(G24, 24),
    "alac24.m4a": _pcm(G24, 24),
    "alac24.m4a>flac": _pcm(G24, 24),
    "wav24.wav": _pcm(G24, 24),
    "wav24.wav>flac": _pcm(G24, 24),
    "wav24.wav>alac": _pcm(G24, 24),
    "flac24_level0.flac": _pcm(G24, 24),
    "flac24_level0.flac>alac": _pcm(G24, 24),
    "flac24_retag.flac": _pcm(G24, 24),
    "flac24_retag.flac>alac": _pcm(G24, 24),
    "flac16.flac": _pcm(G16, 16),
    "flac16.flac>alac": _pcm(G16, 16),
    "alac16.m4a": _pcm(G16, 16),
    "alac16.m4a>flac": _pcm(G16, 16),
    "wav16.wav": _pcm(G16, 16),
    "wav16.wav>flac": _pcm(G16, 16),
    "wav16.wav>alac": _pcm(G16, 16),
    # 16-bit audio padded into 24 bits: advertised 24, still the 16-bit audio.
    "flac16_padded24.flac": _pcm(G16, 24),
    "flac16_padded24.flac>alac": _pcm(G16, 24),
    "flac24_silence.flac": _pcm(G24_SILENCE, 24),
    "flac24_silence.flac>alac": _pcm(G24_SILENCE, 24),
    "unrelated24.flac": _pcm(GUNRELATED, 24),
    "unrelated24.flac>alac": _pcm(GUNRELATED, 24),
    "wav_f32.wav": ExactAudioHash(KIND_PCM_FLOAT, "f3" * 32, 44100, 2, 32),
    "wav_f32.wav>flac": _pcm("f2" * 32, 24),
    "mp3_320.mp3": _packets("a3" * 32),
    "mp3_320.mp3>flac": _pcm("a4" * 32, 16),
    "aac256.m4a": _packets("ac" * 32),
    "aac256.m4a>alac": _pcm("ad" * 32, 16),
    "flac24.flac>aac@256": _packets("b1" * 32),
    "alac16.m4a>mp3@320": _packets("b2" * 32),
    "two.m4a>flac": _pcm("b3" * 32, 16),
    "sine.flac>aac@256": _packets("b4" * 32, channels=1),
    "sine.mp3>mp3@128": _packets("b5" * 32, channels=1),
}


def _plant(path: str | PathLike[str], label: str) -> None:
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(_LABEL + label.encode() + b"\n")


def _label_of(path: str | PathLike[str]) -> str:
    data = Path(path).read_bytes()
    assert data.startswith(_LABEL), f"{Path(path).name} is no labelled test file"
    return data[len(_LABEL) :].split(b"\n", 1)[0].decode()


def _hint_of(label: str) -> str:
    """The codec hint the job passes for a label: the source's, or the target's."""
    if ">" in label:
        return label.split(">", 1)[1].split("@", 1)[0]
    return _SOURCES[label][0]


@functools.cache
def _recorded() -> dict[str, Any]:
    return json.loads(_ANSWERS.read_text())


def _target_key(target: str, bitrate: int | None) -> str:
    return target if bitrate is None else f"{target}@{bitrate}"


def _fake_compute(
    path: Path,
    codec_hint: str | None,
    *,
    fingerprinter: Fingerprinter | None = None,
    known_duration_s: float | None = None,
    params: MatcherParams | None = None,
    options: ToolOptions | None = None,
) -> AudioIdentity:
    """The identity computer: the exact hash of the bytes it is given, by their label."""
    label = _label_of(path)
    assert codec_hint == _hint_of(label), (label, codec_hint)
    return AudioIdentity(exact=EXACT[label], tool_versions="ffmpeg 9.1", computed_at=1_800_000_000)


class _RecordedTools:
    """The stand-ins of one test, at the names ``conversion`` imports."""

    def __init__(self, monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
        self._dir = tmp_path / "recorded"
        self._answers: dict[Path, tuple[str, dict]] = {}
        self.source_params, self.reads = [], []
        self.compute = bound_to(compute_identity)(_fake_compute)
        monkeypatch.setattr(conversion_module, "ffprobe_for_metadata", self._probe)
        monkeypatch.setattr(conversion_module, "transcode", bound_to(transcode)(self._transcode))
        monkeypatch.setattr(
            conversion_module, "write_metadata_tags", bound_to(write_metadata_tags)(copying_tags)
        )
        for module in (metadata_module, audio_identity, transcoder):
            monkeypatch.setattr(module, "run_capture", _no_real_tool)
        for module in (metadata_module, transcoder):
            monkeypatch.setattr(module, "run_ffmpeg", _no_real_tool)

    def fixture(self, name: str) -> Fixture:
        """A planted source of ``name``, as the audio fixtures describe it."""
        hint, group, kind = _SOURCES[name]
        path = self._dir / name
        _plant(path, name)
        return Fixture(path, hint, group, kind)

    def attach(
        self,
        orch: ConversionOrchestrator,
        track: Track,
        job_id: int,
        name: str,
        target: str,
        bitrate: int | None = None,
    ) -> None:
        """The job's paths and their answers: the master, the transcoded and the tagged temp."""
        key = _target_key(target, bitrate)
        case = _recorded()[name]
        stem = orch.staging_dir / f"{track.uuid_id}.{job_id}"
        ext = CODEC_TO_EXT[target]
        if "source" in case:
            self._answers[Path(track.file_path)] = (name, case["source"])
        for part in ("convert", "tagged"):
            self._answers[Path(f"{stem}.{part}.{ext}")] = (f"{name}>{key}", case["targets"][key])
        orch.check_strict_decode = bound_to(check_strict_decode)(
            lambda path, *, options=None, audio_end=None: None
        )

    def _probe(
        self, file_path: Path, input_format: str | None = None, timeout: float | None = None
    ) -> dict:
        path = Path(file_path)
        assert path in self._answers, f"no recorded answer for {path.name}"
        label, answer = self._answers[path]
        assert _label_of(path) == label
        return json.loads(json.dumps(answer))

    def _transcode(
        self,
        source: Path,
        dest: Path,
        target_codec: str,
        bitrate_kbps: int | None = None,
        source_params: SourceAudioParams | None = None,
        strip_video: bool = False,
        *,
        options: ToolOptions | None = None,
    ) -> TranscodeResult:
        self.source_params.append(source_params)
        _plant(dest, f"{_label_of(source)}>{_target_key(target_codec, bitrate_kbps)}")
        return TranscodeResult(ok=True, stderr="")

    def read_audio(self, path: str | PathLike[str]) -> AudioReading:
        """Startup recovery's reading of a file: its recorded metadata and exact hash."""
        label = _label_of(path)
        self.reads.append((Path(path).name, label))
        source, _, key = label.partition(">")
        case = _recorded()[source]
        answer = json.loads(json.dumps(case["targets"][key] if key else case["source"]))
        return AudioReading(PROBE_OK, build_track_metadata(answer), EXACT[label])


def _no_real_tool(*args: object, **kwargs: object) -> NoReturn:
    raise AssertionError("a real media tool was started")


@pytest.fixture
def tools(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> _RecordedTools:
    return _RecordedTools(monkeypatch, tmp_path)
