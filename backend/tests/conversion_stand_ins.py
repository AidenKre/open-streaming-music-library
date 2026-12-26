"""Stand-ins for the media tools a conversion and its recovery use.

A test master is a small marker file, not audio: ``write_master(path, media)``
writes one. Its bytes carry the marker's audio ID and its tags, padded to the
size of its media, so an original, a converted output and a foreign file differ
by probe, by identity, by bytes and by size. The audio ID names the media first
(``"mp3_192:original"``); every technical fact (codec, bitrate, rate, channels)
and the exact digest are derived from it, never from the catalog, the file's
name, the arguments of the call that wrote it or a job's status. Tags are
written into the marker and leave its audio ID as it was. Two masters written
with the same media carry the same audio. A lossless copy carries its source's
audio: the exact hash of a lossless output reads past each lossless media that
came ``"from "`` another (``"alac:from flac_24_96:original"`` hashes as
``"flac_24_96:original"``), so a lossless conversion at equal rate and channels
passes the audio check.

``probe_master(path)`` answers as ffprobe does for that file: a fresh copy of
the recorded answer of its codec (``fixtures/conversion_probes.json``) with the
marker's technical fields and tags, or None for bytes that are no marker and for
a file that cannot be read (ffprobe exits the same way for both; recovery's own
``read_audio`` tells them apart).

``install_conversion_tools(monkeypatch, orch)`` puts the stand-ins in place for
one test: the transcode, tag writer and probe at ``conversion``'s imported
names, the tag writer at ``track_editor``'s, the probe and the exact hash at
recovery's media lookups, and ``orch``'s own ``compute_identity`` and
``check_strict_decode``. The tool runners themselves refuse to start: a case
that still reaches a real tool fails. ``install_media_tools(monkeypatch)`` puts
the same stand-ins in place without an orchestrator, for a test with none.
``install_real_tag_writer(monkeypatch)``, called after either, puts the real tag
writer back, over a runner and a probe that work on the marker files.
"""

from __future__ import annotations

import copy
import functools
import hashlib
import inspect
import json
from collections.abc import Callable, Collection, Mapping
from dataclasses import dataclass
from pathlib import Path
from typing import NoReturn

import pytest

from app.core.media_types import is_lossless, is_lossy
from app.services import (
    audio_identity,
    conversion,
    ffmpeg_runner,
    metadata,
    recovery_audio,
    track_editor,
    transcoder,
)
from app.services.audio_identity import AudioIdentity, ExactAudioHash, ExactUnavailable
from app.services.conversion import ConversionOrchestrator
from app.services.duplicate_detection import MatcherParams
from app.services.ffmpeg_runner import ToolOptions
from app.services.fingerprinter import Fingerprinter
from app.services.identity_reasons import (
    REASON_DECODE_ERROR,
    REASON_MASTER_MISSING,
    reason_for_capture_exception,
)
from app.services.metadata import TagWriteError
from app.services.transcoder import SourceAudioParams, TranscodeResult
from tests.tool_call_capture import BindsTo, bound_to

_MAGIC = b"OSML-TEST-MEDIA\n"
_PROBES = Path(__file__).parent / "fixtures" / "conversion_probes.json"


@dataclass(frozen=True)
class Media:
    codec: str
    bitrate_kbps: int
    size: int
    sample_rate_hz: int = 44100
    channels: int = 2
    bits_per_sample: int | None = None
    # The key of the recorded probe answer; None: the codec.
    answer: str | None = None


MEDIA = {
    "flac": Media("flac", 1000, 6144, bits_per_sample=16),
    "aac_edit_source": Media("aac", 256, 3584),
    "mp3_192": Media("mp3", 192, 4096),
    "mp3_128": Media("mp3", 128, 2560),
    "aac_192": Media("aac", 192, 3072),
    "alac": Media("alac", 2304, 5120, sample_rate_hz=96000, bits_per_sample=24),
    "aac_256": Media("aac", 256, 3840),
    "flac_24_96": Media(
        "flac", 2304, 6656, sample_rate_hz=96000, bits_per_sample=24, answer="flac_24"
    ),
    "flac_24_96_surround": Media(
        "flac", 6912, 7168, sample_rate_hz=96000, channels=6, bits_per_sample=24, answer="flac_24"
    ),
    "wav_s16": Media("pcm_s16le", 1536, 7680, sample_rate_hz=48000, bits_per_sample=16),
    "wav_s24": Media("pcm_s24le", 2304, 8192, sample_rate_hz=48000, bits_per_sample=24),
    "wav_f32": Media("pcm_f32le", 3072, 8704, sample_rate_hz=48000, bits_per_sample=32),
    "mp3_320": Media("mp3", 320, 4608, sample_rate_hz=48000),
}

# What the encoder writes for each conversion the tests request.
_TARGETS = {
    ("mp3", 128): "mp3_128",
    ("aac", 192): "aac_192",
    ("aac", 256): "aac_256",
    ("mp3", 192): "mp3_192",
    ("mp3", 320): "mp3_320",
    ("alac", None): "alac",
    ("flac", None): "flac",
}

_DURATION = "0.300000"


def _marker_bytes(audio: str, tags: dict) -> bytes:
    media = MEDIA[audio.split(":", 1)[0]]
    body = _MAGIC + json.dumps({"audio": audio, "tags": tags}, sort_keys=True).encode() + b"\n"
    assert len(body) <= media.size, "the marker does not fit its media's size"
    return body + b"\0" * (media.size - len(body))


def _write(path: Path | str, audio: str, tags: dict[str, str | None]) -> None:
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(_marker_bytes(audio, tags))


def _read_marker(path: Path | str) -> tuple[str, dict[str, str | None]] | None:
    """(audio ID, tags) of a marker file; None for any other bytes. A file that
    cannot be read raises its ``OSError``."""
    data = Path(path).read_bytes()
    if not data.startswith(_MAGIC):
        return None
    line = data[len(_MAGIC) :].split(b"\n", 1)[0]
    try:
        body = json.loads(line)
        audio, tags = body["audio"], body["tags"]
    except (ValueError, KeyError, TypeError):
        return None
    if not isinstance(audio, str) or audio.split(":", 1)[0] not in MEDIA:
        return None
    return audio, dict(tags)


def _media_of(audio: str) -> Media:
    return MEDIA[audio.split(":", 1)[0]]


def write_master(
    path: Path | str, media: str, *, title: str = "T", artist: str = "Art", **tags: str | None
) -> None:
    """A test master of ``media`` (a key of ``MEDIA``) with these tags."""
    assert media in MEDIA, f"unknown test media {media!r}"
    _write(path, f"{media}:original", {"title": title, "artist": artist, **tags})


def _carried(audio: str) -> str:
    """The audio a lossless copy carries: past each lossless media made from another."""
    while True:
        key, _, rest = audio.partition(":")
        if not (is_lossless(MEDIA[key].codec) and rest.startswith("from ")):
            return audio
        audio = rest[len("from ") :]


@functools.cache
def _recorded_probes() -> dict:
    return json.loads(_PROBES.read_text())


def probe_master(path: Path | str) -> dict | None:
    """ffprobe's answer for ``path``: a fresh dict each read, or None."""
    try:
        marker = _read_marker(path)
    except OSError:
        return None
    if marker is None:
        return None
    audio, tags = marker
    media = _media_of(audio)
    answer = copy.deepcopy(_recorded_probes()[media.answer or media.codec])
    stream = next(s for s in answer["streams"] if s["codec_type"] == "audio")
    stream["sample_rate"] = str(media.sample_rate_hz)
    stream["channels"] = media.channels
    stream["duration"] = _DURATION
    bit_rate = str(media.bitrate_kbps * 1000)
    if "bit_rate" in stream:
        stream["bit_rate"] = bit_rate
    answer["format"]["bit_rate"] = bit_rate
    answer["format"]["duration"] = _DURATION
    answer["format"]["size"] = str(media.size)
    answer["format"]["tags"] = dict(tags)
    return answer


def _exact(
    path: Path | str, codec_hint: str | None, *, options: ToolOptions | None = None
) -> ExactUnavailable | ExactAudioHash:
    """The exact hash of a marker: the kind as the real one picks it from
    ``codec_hint``, the digest and parameters from the marker's audio ID."""
    if codec_hint in audio_identity.FLOAT_PCM_CODECS:
        kind = audio_identity.KIND_PCM_FLOAT
    elif codec_hint is not None and is_lossless(codec_hint):
        kind = audio_identity.KIND_PCM
    elif codec_hint is not None and is_lossy(codec_hint):
        kind = audio_identity.KIND_PACKETS
    else:
        return ExactUnavailable("unsupported", None)
    try:
        if not Path(path).is_file():
            return ExactUnavailable("failed", REASON_MASTER_MISSING)
        marker = _read_marker(path)
    except OSError as e:
        return ExactUnavailable("failed", reason_for_capture_exception(e)[0])
    if marker is None:
        return ExactUnavailable("failed", REASON_DECODE_ERROR)
    audio = marker[0]
    media = _media_of(audio)
    hashed = _carried(audio) if kind == audio_identity.KIND_PCM else audio
    return ExactAudioHash(
        kind,
        hashlib.sha256(hashed.encode()).hexdigest(),
        media.sample_rate_hz,
        media.channels,
        None if kind == audio_identity.KIND_PACKETS else media.bits_per_sample,
    )


def _transcode(
    source: Path,
    dest: Path,
    target_codec: str,
    bitrate_kbps: int | None = None,
    source_params: SourceAudioParams | None = None,
    strip_video: bool = False,
    *,
    options: ToolOptions | None = None,
) -> TranscodeResult:
    target = _TARGETS.get((target_codec, bitrate_kbps))
    if target is None:
        raise AssertionError(
            f"no test media for a conversion to {target_codec} at {bitrate_kbps} kbps"
        )
    marker = _read_marker(source)
    if marker is None:
        return TranscodeResult(ok=False, stderr="Invalid data found when processing input")
    audio, tags = marker
    _write(dest, f"{target}:from {audio}", tags)
    return TranscodeResult(ok=True, stderr="")


def _write_tags(
    source: Path,
    dest: Path,
    tags: Mapping[str, str | None],
    *,
    unedited: Collection[str] = (),
    check_audio: bool = False,
    options: ToolOptions | None = None,
) -> None:
    marker = _read_marker(source)
    if marker is None:
        raise TagWriteError("tag write failed")
    audio, written = marker
    for key, value in tags.items():
        if value is None or value == "":
            written.pop(key, None)
        else:
            written[key] = value
    _write(dest, audio, written)


def _identity(
    path: Path,
    codec_hint: str | None,
    *,
    fingerprinter: Fingerprinter | None = None,
    known_duration_s: float | None = None,
    params: MatcherParams | None = None,
    options: ToolOptions | None = None,
) -> AudioIdentity:
    return AudioIdentity(
        exact=_exact(path, codec_hint),
        tool_versions="ffmpeg test",
        computed_at=0,
        fingerprint=None,
    )


def _strict_decode(
    path: Path, *, options: ToolOptions | None = None, audio_end: int | None = None
) -> str | None:
    if not Path(path).is_file():
        return REASON_MASTER_MISSING
    try:
        marker = _read_marker(path)
    except OSError as e:
        return reason_for_capture_exception(e)[0]
    return None if marker is not None else REASON_DECODE_ERROR


def _bound_plain(real: Callable[..., object]) -> BindsTo:
    """``bound_to`` for a tool function that takes no ``options``."""

    def wrap[R](fake: Callable[..., R]) -> Callable[..., R]:
        @functools.wraps(fake)
        def checked(*args: object, **kwargs: object) -> R:
            inspect.signature(real).bind(*args, **kwargs)
            return fake(*args, **kwargs)

        return checked

    return wrap


_probe = _bound_plain(metadata.ffprobe_for_metadata)(
    lambda file_path, input_format=None, timeout=None: probe_master(file_path)
)


def _no_real_tool(*args: object, **kwargs: object) -> NoReturn:
    raise AssertionError("a real media tool was started in a test with the tool stand-ins")


def install_media_tools(monkeypatch: pytest.MonkeyPatch) -> None:
    """The stand-ins at the modules' names for this test (undone with ``monkeypatch``)."""
    tags = bound_to(metadata.write_metadata_tags)(_write_tags)
    monkeypatch.setattr(conversion, "transcode", bound_to(transcoder.transcode)(_transcode))
    monkeypatch.setattr(conversion, "write_metadata_tags", tags)
    monkeypatch.setattr(conversion, "ffprobe_for_metadata", _probe)
    monkeypatch.setattr(track_editor, "write_metadata_tags", tags)
    monkeypatch.setattr(recovery_audio, "ffprobe_for_metadata", _probe)
    monkeypatch.setattr(
        audio_identity, "compute_exact", bound_to(audio_identity.compute_exact)(_exact)
    )
    for module in (metadata, audio_identity, transcoder):
        monkeypatch.setattr(module, "run_capture", _no_real_tool)
    for module in (metadata, transcoder):
        monkeypatch.setattr(module, "run_ffmpeg", _no_real_tool)


def _run_tag_write(cmd: list[str], output_path: Path, *args: object, **kwargs: object) -> None:
    """ffmpeg's stream copy with the ``-metadata`` arguments of ``cmd`` applied."""
    source = Path(cmd[cmd.index("-i") + 1])
    given = [cmd[i + 1] for i, arg in enumerate(cmd) if arg == "-metadata"]
    _write_tags(source, output_path, dict(tag.split("=", 1) for tag in given))


def install_real_tag_writer(monkeypatch: pytest.MonkeyPatch) -> None:
    """The real tag writer for an edit and a conversion, its tools on marker files."""
    run = bound_to(ffmpeg_runner.run_ffmpeg)(_run_tag_write)
    monkeypatch.setattr(metadata, "run_ffmpeg", run)
    monkeypatch.setattr(metadata, "ffprobe_for_metadata", _probe)
    monkeypatch.setattr(audio_identity, "hash_audio", bound_to(audio_identity.hash_audio)(_packets))
    for module in (conversion, track_editor):
        monkeypatch.setattr(module, "write_metadata_tags", metadata.write_metadata_tags)


def _packets(path: Path, ffmpeg_codec: str, *, options: ToolOptions) -> str:
    """The stream hash of a marker: its audio ID."""
    marker = _read_marker(path)
    assert marker is not None
    return marker[0]


def install_conversion_tools(monkeypatch: pytest.MonkeyPatch, orch: ConversionOrchestrator) -> None:
    """The stand-ins for this test (undone with ``monkeypatch``)."""
    install_media_tools(monkeypatch)
    monkeypatch.setattr(
        orch, "compute_identity", bound_to(audio_identity.compute_identity)(_identity)
    )
    monkeypatch.setattr(
        orch, "check_strict_decode", bound_to(audio_identity.check_strict_decode)(_strict_decode)
    )
