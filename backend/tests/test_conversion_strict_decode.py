"""Before a lossless conversion (lossless source, lossless target: where the audio
check applies) the original is decoded once in strict mode. Damaged audio refuses
the conversion before any work on the new file. A strict decode that cannot run
is logged and the conversion goes ahead when it is unavailable; when it is killed
the job stops and the original is kept. Hashing, uploads, imports and lossy
conversions are unchanged.

ffmpeg conceals damaged FLAC frames by default (the CRC is not even checked)
and exits 0; ``-err_detect crccheck+explode -max_error_rate 0`` makes it verify
the frame CRCs and exit 69 when any decode error occurred (ffmpeg 9.0.2). Only
that exit means damaged audio: ``-xerror`` also fails a healthy WAV written to
a pipe, and a signal (255) or an input ffmpeg cannot open (1) is no verdict on
the audio.
"""

import json
import re
import shutil
import signal
from collections.abc import Callable
from pathlib import Path
from typing import Any

import pytest

import tests.conversion_fixtures as conv
from app.core.media_types import is_lossless
from app.models import Track
from app.services import audio_identity
from app.services import conversion as conversion_module
from app.services.audio_identity import (
    KIND_PACKETS,
    KIND_PCM,
    AudioIdentity,
    ExactAudioHash,
    ExactUnavailable,
    check_strict_decode,
    compute_exact,
    compute_identity,
)
from app.services.conversion import (
    AUDIO_CHECK_STOPPED_ERROR,
    SOURCE_DAMAGED_ERROR,
    ConversionOrchestrator,
)
from app.services.ffmpeg_runner import (
    CaptureResult,
    CaptureTimeout,
    FfmpegError,
    FfmpegProcessRegistry,
    ToolOptions,
    run_capture,
    scaled_timeout,
)
from app.services.metadata import write_metadata_tags
from app.services.transcoder import TranscodeResult, transcode
from tests.identity_conversion_fixtures import _settled
from tests.identity_rows import _identity
from tests.owned_database import OwnedTestDatabase
from tests.rows import must
from tests.sqlite_helpers import sql_exec
from tests.tool_call_capture import bound_to, tool_call
from tests.tool_stand_ins import copying_tags, reads_break_off

LOGGER = "app.services.conversion"
DAMAGED_TEXT = "Conversion stopped: the original has damaged audio, so it was not converted."
DIGEST = "ab" * 32
StrictVerdict = Callable[[Path, dict[str, Any]], str | None]

# Marker media: no tool reads them; the scripted ffmpeg below answers from their bytes.
# Every FLAC carries ``_flac_header(SECOND)``: one second of audio at 44.1 kHz.
SECOND = 44_100
FLAC_BODY = b"healthy flac frames " * 10
DAMAGED_BODY = b"damaged flac frames " * 10
CUT_AT = 100  # where the cut FLAC's last whole frame ends, in its body
# A healthy last frame whose CRC ends in a zero byte, preceded by a nonzero one.
ZERO_CRC_BODY = b"healthy frames, the last CRC byte zero " * 6 + b"\x07\x00"
# A healthy WAV written to a pipe: its size fields say "unknown" (0xFFFFFFFF).
PIPED_WAV = b"RIFF\xff\xff\xff\xffWAVE" + b"piped wav samples " * 8
WHOLE_WAV = b"RIFF\xa8\x00\x00\x00WAVE" + b"whole wav samples " * 8
ALAC = b"\x00\x00\x00\x20ftypM4A " + b"alac samples " * 8
MP3 = b"ID3\x04" + b"lossy mp3 frames " * 8
COMPLETE = b"out_time_us=1000000\nprogress=end\n"
TRUNCATED = b"out_time_us=500000\nprogress=end\n"
PROBE = CaptureResult(
    0,
    json.dumps(
        {
            "streams": [
                {
                    "sample_rate": "44100",
                    "channels": 2,
                    "bits_per_raw_sample": "16",
                    "bits_per_sample": 0,
                }
            ]
        }
    ).encode(),
    "",
)
GOOD_HASH = ExactAudioHash(KIND_PCM, DIGEST, 44100, 2, 16)


def _strict_report(data: bytes) -> bytes | None:
    """What our ffmpeg stand-in decodes from ``data`` in strict mode: the progress
    report of a clean decode (a whole healthy stream; a FLAC cut where a frame
    starts decodes cleanly too, but short), None for damaged audio or any byte
    after the last frame (ffmpeg reads FLAC to the end of the file)."""
    if data in (PIPED_WAV, WHOLE_WAV, ALAC):
        return COMPLETE
    if data[:42] == _flac_header(SECOND):
        if data[42:] in (FLAC_BODY, ZERO_CRC_BODY):
            return COMPLETE
        if data[42:] == FLAC_BODY[:CUT_AT]:
            return TRUNCATED
    return None


def _input_bytes(source: str) -> bytes:
    """The bytes an ffmpeg ``-i`` argument reads: a file, or its first bytes
    through the ``subfile`` protocol."""
    bounded = re.fullmatch(r"subfile,,start,0,end,(\d+),,:file:(.+)", source)
    if bounded is None:
        return Path(source).read_bytes()
    return Path(bounded.group(2)).read_bytes()[: int(bounded.group(1))]


class _ScriptedTools:
    """Stands in for ``run_capture`` across several calls: the probe answers one
    audio stream, a strict decode (``-err_detect``) answers from the bytes its
    ``-i`` argument reads (exit 0, with the progress report when one is asked
    for; exit 69 for damage), the lenient exact hash answers its digest.
    Every call is recorded as ``(command, bound arguments)``."""

    def __init__(self) -> None:
        self.calls = []

    def __call__(self, cmd: list[str], **kwargs: object) -> CaptureResult:
        self.calls.append((list(cmd), tool_call(run_capture, cmd, **kwargs)))
        if cmd[0] == "ffprobe":
            return PROBE
        assert cmd[0] == "ffmpeg", cmd
        data = _input_bytes(cmd[cmd.index("-i") + 1])
        if "-err_detect" in cmd:
            report = _strict_report(data)
            if report is None:
                return CaptureResult(returncode=69, stdout=b"", stderr="decode error")
            return CaptureResult(
                returncode=0, stdout=report if "-progress" in cmd else b"", stderr=""
            )
        if cmd[cmd.index("-f") + 1] == "hash":
            return CaptureResult(0, f"SHA256={DIGEST}\n".encode(), "")
        raise AssertionError(f"unexpected command {cmd!r}")

    def hash_commands(self) -> list[list[str]]:
        return [cmd for cmd, _ in self.calls if "hash" in cmd]


@pytest.fixture
def tools(monkeypatch: pytest.MonkeyPatch) -> _ScriptedTools:
    runner = _ScriptedTools()
    monkeypatch.setattr(audio_identity, "run_capture", runner)
    return runner


def _lenient_hash(
    tools: _ScriptedTools, path: Path, codec: str
) -> ExactAudioHash | ExactUnavailable:
    """Independent expectation: the lenient decode every other step uses (the
    exact hash) runs no strict flag and reads its digest from the answer."""
    exact = compute_exact(path, codec)
    cmd = tools.hash_commands()[-1]
    assert "-err_detect" not in cmd and "-max_error_rate" not in cmd
    assert cmd[cmd.index("-i") + 1] == str(path)
    assert exact == GOOD_HASH
    return exact


@pytest.fixture(scope="module")
def audio(tmp_path_factory: pytest.TempPathFactory) -> dict[str, Path]:
    root = tmp_path_factory.mktemp("strict-decode")
    files = {
        "good": (root / "good.flac", _flac_header(SECOND) + FLAC_BODY),
        "damaged": (root / "damaged.flac", _flac_header(SECOND) + DAMAGED_BODY),
        "piped_wav": (root / "piped.wav", PIPED_WAV),
        "alac": (root / "healthy.m4a", ALAC),
        "mp3": (root / "lossy.mp3", MP3),
    }
    for path, data in files.values():
        path.write_bytes(data)
    return {name: path for name, (path, _) in files.items()}


# --- the strict decode itself (a scripted ffmpeg answering from the bytes it reads) ----


def test_a_healthy_flac_passes_the_default_and_the_strict_decode(
    audio: dict[str, Path], tools: _ScriptedTools
) -> None:
    _lenient_hash(tools, audio["good"], "flac")
    assert check_strict_decode(audio["good"]) is None


@pytest.mark.parametrize(
    "name, codec", [("piped_wav", "pcm_s16le"), ("alac", "alac")], ids=["piped_wav", "alac"]
)
def test_healthy_wav_and_alac_pass_the_strict_decode(
    audio: dict[str, Path], tools: _ScriptedTools, name: str, codec: str
) -> None:
    _lenient_hash(tools, audio[name], codec)
    assert check_strict_decode(audio[name]) is None


def test_a_damaged_flac_passes_the_default_decode_and_the_hash_but_fails_the_strict_one(
    audio: dict[str, Path], tools: _ScriptedTools
) -> None:
    # The lenient decode (and so the exact hash) sees nothing wrong.
    _lenient_hash(tools, audio["damaged"], "flac")
    assert isinstance(compute_exact(audio["damaged"], "flac"), ExactAudioHash)
    # The strict decode reports it as a decode error (= damaged audio).
    assert check_strict_decode(audio["damaged"]) == "decode_error"


# --- the strict decode's command and outcome mapping (no process) ---------------------


class _FakeCapture:
    def __init__(
        self, result: CaptureResult | None = None, raises: BaseException | None = None
    ) -> None:
        self.result, self.raises, self.calls = result, raises, []

    def __call__(self, cmd: list[str], **kwargs: object) -> CaptureResult | None:
        self.calls.append((cmd, tool_call(run_capture, cmd, **kwargs)))
        if self.raises is not None:
            raise self.raises
        return self.result


def _file(tmp_path: Path) -> Path:
    path = tmp_path / "song.flac"
    path.write_bytes(b"x" * 2048)
    return path


def test_the_strict_decode_runs_low_priority_on_the_shared_runner_with_strict_flags(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    path = _file(tmp_path)
    fake = _FakeCapture(CaptureResult(returncode=0, stdout=b"", stderr=""))
    monkeypatch.setattr(audio_identity, "run_capture", fake)
    registry = FfmpegProcessRegistry()

    assert (
        check_strict_decode(
            path, options=ToolOptions(registry=registry, job_id=7, low_priority=True)
        )
        is None
    )

    [(cmd, kwargs)] = fake.calls
    assert cmd[0] == "ffmpeg"
    before_input = cmd[: cmd.index("-i")]
    assert "-xerror" not in cmd  # it also fails healthy files
    assert before_input[before_input.index("-err_detect") + 1] == "crccheck+explode"
    assert cmd[cmd.index("-max_error_rate") + 1] == "0"
    assert cmd[cmd.index("-i") + 1] == str(path)
    assert cmd[cmd.index("-map") + 1] == "0:a:0"  # the stream the hash and transcoder read
    assert cmd[-3:] == ["-f", "null", "-"]
    assert kwargs["timeout_s"] == scaled_timeout(path)
    assert (kwargs["registry"], kwargs["job_id"], kwargs["low_priority"]) == (registry, 7, True)


@pytest.mark.parametrize(
    "fake, reason",
    [
        (
            _FakeCapture(CaptureResult(returncode=69, stdout=b"", stderr="CRC error")),
            "decode_error",
        ),
        # No verdict on the audio: the input could not be opened (1), a crash, an -xerror
        # style stop (183). A SIGTERM (255) and a read error (251) broke the run off.
        (_FakeCapture(CaptureResult(returncode=1, stdout=b"", stderr="")), "internal_error"),
        (_FakeCapture(CaptureResult(returncode=255, stdout=b"", stderr="")), "run_failed"),
        (_FakeCapture(CaptureResult(returncode=251, stdout=b"", stderr="")), "run_failed"),
        (_FakeCapture(CaptureResult(returncode=183, stdout=b"", stderr="")), "internal_error"),
        (
            _FakeCapture(CaptureResult(returncode=-signal.SIGSEGV, stdout=b"", stderr="")),
            "internal_error",
        ),
        (_FakeCapture(CaptureResult(returncode=-signal.SIGKILL, stdout=b"", stderr="")), "killed"),
        (_FakeCapture(CaptureResult(returncode=127, stdout=b"", stderr="")), "tool_missing"),
        (_FakeCapture(raises=FfmpegError("ffmpeg not found")), "tool_missing"),
        (_FakeCapture(raises=CaptureTimeout("ffmpeg timed out after 30s")), "timeout"),
        (_FakeCapture(raises=RuntimeError("boom")), "internal_error"),
    ],
)
def test_the_strict_decode_names_why_it_did_not_pass(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, fake: _FakeCapture, reason: str
) -> None:
    monkeypatch.setattr(audio_identity, "run_capture", fake)
    assert check_strict_decode(_file(tmp_path)) == reason


def test_a_missing_original_is_not_called_damaged(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    fake = _FakeCapture(CaptureResult(returncode=0, stdout=b"", stderr=""))
    monkeypatch.setattr(audio_identity, "run_capture", fake)
    assert check_strict_decode(tmp_path / "gone.flac") == "master_missing"
    assert fake.calls == []


# --- the conversion (its tools are stand-ins; the job and its files are real) ---------

OUTPUT = b"converted to "  # the transcode's output marker: these bytes, then the codec


def _probe_of(codec: str) -> dict[str, object]:
    return {
        "streams": [
            {
                "codec_type": "audio",
                "codec_name": codec,
                "sample_rate": "44100",
                "channels": 2,
                "bits_per_raw_sample": "16",
            }
        ],
        "format": {},
    }


def _strict_verdict(path: Path, call: dict[str, Any]) -> str | None:
    """The conversion's strict decode, answered from the bytes it is asked to read:
    the whole original, or its first ``audio_end`` bytes."""
    data = Path(path).read_bytes()
    if call["audio_end"] is not None:
        data = data[: call["audio_end"]]
    return None if _strict_report(data) == COMPLETE else "decode_error"


def _tool_stand_ins(
    monkeypatch: pytest.MonkeyPatch, orch: ConversionOrchestrator, source_codec: str
) -> None:
    """The probe reads the source as ``source_codec`` and a transcoded file as the
    codec its marker names; the transcode writes that marker, the tag writer copies
    it; every hash answers ``GOOD_HASH`` (a lossy codec: packets)."""

    def probe(
        file_path: Path, input_format: str | None = None, timeout: float | None = None
    ) -> dict:
        data = Path(file_path).read_bytes()
        return _probe_of(data[len(OUTPUT) :].decode() if data.startswith(OUTPUT) else source_codec)

    @bound_to(transcode)
    def transcoded(
        source: Path, dest: Path, target_codec: str, *args: object, **kwargs: object
    ) -> TranscodeResult:
        Path(dest).write_bytes(OUTPUT + target_codec.encode())
        return TranscodeResult(ok=True, stderr="")

    def compute(path: Path, codec_hint: str, **kwargs: object) -> AudioIdentity:
        tool_call(compute_identity, path, codec_hint, **kwargs)
        exact = (
            GOOD_HASH
            if is_lossless(codec_hint)
            else ExactAudioHash(KIND_PACKETS, DIGEST, 44100, 2, None)
        )
        return AudioIdentity(exact=exact, tool_versions=None, computed_at=1)

    monkeypatch.setattr(conversion_module, "ffprobe_for_metadata", probe)
    monkeypatch.setattr(conversion_module, "transcode", transcoded)
    monkeypatch.setattr(
        conversion_module, "write_metadata_tags", bound_to(write_metadata_tags)(copying_tags)
    )
    orch.compute_identity = compute


class _Order:
    """Records the order of the strict decode, the source hash and the transcode."""

    def __init__(
        self,
        monkeypatch: pytest.MonkeyPatch,
        orch: ConversionOrchestrator,
        strict: StrictVerdict | None = None,
    ) -> None:
        self.events, self.strict_calls = [], []
        real_transcode: Callable[..., TranscodeResult] = conversion_module.transcode
        real_compute = orch.compute_identity

        def transcode(*args: object, **kwargs: object) -> TranscodeResult:
            self.events.append("transcode")
            return real_transcode(*args, **kwargs)

        def compute(path: Path, codec_hint: str | None, **kwargs: object) -> AudioIdentity:
            if ".tagged." not in Path(path).name:
                self.events.append("source hash")
            return real_compute(path, codec_hint, **kwargs)

        def check(path: Path, **kwargs: object) -> str | None:
            self.events.append("strict decode")
            call = tool_call(check_strict_decode, path, **kwargs)
            self.strict_calls.append((Path(path), call))
            return (_strict_verdict if strict is None else strict)(path, call)

        monkeypatch.setattr(conversion_module, "transcode", transcode)
        orch.compute_identity = compute
        orch.check_strict_decode = check


def _world(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    fixture: Path,
    codec: str,
    target: str,
    bitrate: int | None = None,
    *,
    strict: StrictVerdict | None = None,
) -> tuple[
    OwnedTestDatabase,
    ConversionOrchestrator,
    conv._FakeCoordinator,
    Track,
    Path,
    dict | None,
    _Order,
    int,
]:
    db, orch, coordinator = conv._make_orchestrator(tmp_path)
    source = conv._root(tmp_path) / f"song{fixture.suffix}"
    shutil.copyfile(fixture, source)
    track = conv._add_track(db, source, codec=codec)
    _settled(db, track.uuid_id)
    # The stored digest is stale, so the job hashes the source itself.
    sql_exec(
        db,
        "UPDATE track_audio_identity SET exact_state = 'pending' WHERE uuid_id = ?",
        (track.uuid_id,),
    )
    before = _identity(db, track.uuid_id)
    _tool_stand_ins(monkeypatch, orch, codec)
    order = _Order(monkeypatch, orch, strict)
    job_id = orch.enqueue(conv._lib(orch), track.uuid_id, target, bitrate, track.revision)
    return db, orch, coordinator, track, source, before, order, job_id


def _assert_nothing_changed(
    db: OwnedTestDatabase,
    track: Track,
    source: Path,
    original: bytes,
    before: dict | None,
    tmp_path: Path,
) -> None:
    conv._assert_track_untouched(db, track, source, original)
    assert must(db.get_track_by_uuid(track.uuid_id)).metadata == track.metadata
    assert not source.with_suffix(".m4a").exists()
    assert db.list_journal_entries() == []
    assert conv._staging_files(tmp_path) == []
    assert _identity(db, track.uuid_id) == before


def test_a_damaged_original_refuses_a_lossless_conversion_before_any_work(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, audio: dict[str, Path]
) -> None:
    db, _orch, coordinator, track, source, before, order, job_id = _world(
        tmp_path, monkeypatch, audio["damaged"], "flac", "alac"
    )
    original = source.read_bytes()

    conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"]) == ("failed", DAMAGED_TEXT)
    assert SOURCE_DAMAGED_ERROR == DAMAGED_TEXT
    assert order.events == ["strict decode"]  # no source hash, no transcode
    _assert_nothing_changed(db, track, source, original, before, tmp_path)


def test_a_healthy_original_is_decoded_strictly_once_before_the_hash_and_the_transcode(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, audio: dict[str, Path]
) -> None:
    db, orch, coordinator, track, source, _before, order, job_id = _world(
        tmp_path, monkeypatch, audio["good"], "flac", "alac"
    )

    conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"]) == ("done", None)
    assert order.events == ["strict decode", "source hash", "transcode"]
    [(path, kwargs)] = order.strict_calls
    assert path == source
    assert (kwargs["registry"], kwargs["job_id"], kwargs["low_priority"]) == (
        orch._registry,
        job_id,
        True,
    )
    # The audio check itself is unchanged: verified, so the fingerprint is kept.
    assert must(_identity(db, track.uuid_id))["fp_state"] == "current"


@pytest.mark.parametrize(
    "name, codec, target, bitrate",
    [
        ("damaged", "flac", "aac", 256),  # lossy target: converts, damage and all
        ("mp3", "mp3", "flac", None),  # lossy source
    ],
)
def test_a_conversion_outside_the_lossless_check_never_decodes_strictly(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    audio: dict[str, Path],
    name: str,
    codec: str,
    target: str,
    bitrate: int | None,
) -> None:
    db, _orch, coordinator, _track, _source, _before, order, job_id = _world(
        tmp_path, monkeypatch, audio[name], codec, target, bitrate
    )

    conv._run_submitted(coordinator)

    assert must(db.get_conversion_job(job_id))["status"] == "done"
    assert order.strict_calls == []


@pytest.mark.parametrize("reason", ["tool_missing", "timeout", "internal_error", "output_error"])
def test_a_strict_decode_that_cannot_run_lets_the_checked_conversion_go_ahead(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    audio: dict[str, Path],
    caplog: pytest.LogCaptureFixture,
    reason: str,
) -> None:
    caplog.set_level("INFO", logger=LOGGER)
    db, _orch, coordinator, track, _source, _before, order, job_id = _world(
        tmp_path, monkeypatch, audio["good"], "flac", "alac", strict=lambda p, k: reason
    )

    conv._run_submitted(coordinator)

    assert (
        must(db.get_conversion_job(job_id))["status"],
        must(db.get_conversion_job(job_id))["error_text"],
    ) == ("done", None)
    assert any(
        r.name == LOGGER
        and "audio check unavailable" in r.getMessage()
        and reason in r.getMessage()
        for r in caplog.records
    )
    # The hash check still ran and passed (fingerprint kept as verified unchanged).
    assert order.events == ["strict decode", "source hash", "transcode"]
    assert must(_identity(db, track.uuid_id))["fp_state"] == "current"


def test_a_killed_strict_decode_stops_the_job_and_keeps_the_original(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, audio: dict[str, Path]
) -> None:
    db, _orch, coordinator, track, source, before, order, job_id = _world(
        tmp_path, monkeypatch, audio["good"], "flac", "alac", strict=lambda p, k: "killed"
    )
    original = source.read_bytes()

    conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"]) == ("failed", AUDIO_CHECK_STOPPED_ERROR)
    assert order.events == ["strict decode"]
    _assert_nothing_changed(db, track, source, original, before, tmp_path)


def test_a_cancel_during_the_strict_decode_ends_cancelled_with_the_original_kept(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, audio: dict[str, Path]
) -> None:
    holder = {}

    def cancel_then_killed(path: Path, kwargs: dict) -> str:
        assert holder["orch"].cancel(conv._lib(holder["orch"]), kwargs["job_id"])
        return "killed"

    db, orch, coordinator, track, source, before, order, job_id = _world(
        tmp_path, monkeypatch, audio["good"], "flac", "alac", strict=cancel_then_killed
    )
    holder["orch"] = orch
    original = source.read_bytes()

    conv._run_submitted(coordinator)

    assert must(db.get_conversion_job(job_id))["status"] == "cancelled"
    assert order.events == ["strict decode"]
    _assert_nothing_changed(db, track, source, original, before, tmp_path)


# --- "Retry": a FLAC whose only fault is a trailing tag or padding -------------
#
# When the strict check fails, try once more with a recognised trailing tag or
# padding stripped; the file is damaged only if that also fails. ffmpeg's FLAC
# reader runs to the end of the file, so an ID3v1 tag, an APEv2 tag or zero
# padding after the last frame is an "invalid sync code" (exit 69).

ID3V1 = (
    b"TAG"
    + b"Title".ljust(30, b"\0")
    + b"Artist".ljust(30, b"\0")
    + b"Album".ljust(30, b"\0")
    + b"2020"
    + b"comment".ljust(30, b"\0")
    + b"\x00"
)


def _ape(header: bool) -> bytes:
    """An APEv2 tag with one item; footer always, header when asked."""
    item = (5).to_bytes(4, "little") + b"\0\0\0\0" + b"Title\0" + b"Hello"
    size = len(item) + 32  # items + footer, the header not counted
    flags = 0x80000000 if header else 0  # "this tag has a header"
    footer = (
        b"APETAGEX"
        + (2000).to_bytes(4, "little")
        + size.to_bytes(4, "little")
        + (1).to_bytes(4, "little")
        + flags.to_bytes(4, "little")
        + b"\0" * 8
    )
    head = (
        b"APETAGEX"
        + (2000).to_bytes(4, "little")
        + size.to_bytes(4, "little")
        + (1).to_bytes(4, "little")
        + (flags | 0x20000000).to_bytes(4, "little")
        + b"\0" * 8
    )
    return (head if header else b"") + item + footer


@pytest.fixture(scope="module")
def trailed(audio: dict[str, Path], tmp_path_factory: pytest.TempPathFactory) -> dict:
    root = tmp_path_factory.mktemp("trailers")
    good = audio["good"].read_bytes()
    damaged = audio["damaged"].read_bytes()
    files = {
        "id3v1": good + ID3V1,
        "zeros": good + b"\0" * 4096,
        "damaged_id3v1": damaged + ID3V1,
        "garbage": good + bytes(range(1, 129)),  # 128 bytes, not a recognised tag
    }
    paths = {}
    for name, data in files.items():
        paths[name] = root / f"{name}.flac"
        paths[name].write_bytes(data)
    # A WAV cut in the middle of its last sample: the header promises one more byte.
    paths["wav_cut_mid_sample"] = root / "cut.wav"
    paths["wav_cut_mid_sample"].write_bytes(WHOLE_WAV[:-1])
    paths["good_size"] = len(good)
    return paths


# The trailer reader (no process).


@pytest.mark.parametrize(
    "tail, stripped",
    [
        (ID3V1, 128),
        (b"\0" * 4096, 4096),
        (_ape(header=False), len(_ape(header=False))),
        (_ape(header=True), len(_ape(header=True))),
        (_ape(header=True) + ID3V1, len(_ape(header=True)) + 128),
        (b"\0" * 300 + ID3V1, 428),
    ],
    ids=["id3v1", "zeros", "ape", "ape-with-header", "ape-then-id3v1", "zeros-then-id3v1"],
)
def test_a_recognised_trailer_is_found_and_measured(
    tmp_path: Path, tail: bytes, stripped: int
) -> None:
    path = tmp_path / "song.flac"
    audio_bytes = b"fLaC" + b"\x11" * 5000
    path.write_bytes(audio_bytes + tail)

    assert audio_identity.audio_end_without_trailer(path) == len(audio_bytes + tail) - stripped


@pytest.mark.parametrize(
    "tail",
    [
        b"",  # nothing after the audio
        bytes(range(1, 129)),  # 128 bytes of something else
        b"TAG"[:2] + b"\x11" * 126,  # not "TAG"
        b"APETAGEX" + b"\xff" * 24,  # an APE footer whose size is nonsense
        b"\0" * (1024 * 1024 + 1),  # a zero run longer than any padding (1 MiB)
    ],
    ids=["none", "other-bytes", "not-tag", "bad-ape-size", "zeros-over-1mib"],
)
def test_anything_else_is_no_trailer(tmp_path: Path, tail: bytes) -> None:
    path = tmp_path / "song.flac"
    path.write_bytes(b"fLaC" + b"\x11" * 5000 + tail)

    assert audio_identity.audio_end_without_trailer(path) is None


def test_a_file_that_is_only_padding_has_no_audio_end(tmp_path: Path) -> None:
    path = tmp_path / "song.flac"
    path.write_bytes(b"\0" * 4096)
    assert audio_identity.audio_end_without_trailer(path) is None
    assert audio_identity.audio_end_without_trailer(tmp_path / "gone.flac") is None


def test_the_retry_reads_the_original_up_to_the_audio_end_and_writes_nothing(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    path = _file(tmp_path)
    fake = _FakeCapture(CaptureResult(returncode=0, stdout=b"", stderr=""))
    monkeypatch.setattr(audio_identity, "run_capture", fake)

    assert (
        check_strict_decode(path, options=ToolOptions(job_id=7, low_priority=True), audio_end=2000)
        is None
    )

    [(cmd, kwargs)] = fake.calls
    assert cmd[cmd.index("-i") + 1] == f"subfile,,start,0,end,2000,,:file:{path.resolve()}"
    assert cmd[cmd.index("-err_detect") + 1] == "crccheck+explode"  # the same strict flags
    assert kwargs["timeout_s"] == scaled_timeout(path)
    assert sorted(p.name for p in tmp_path.iterdir()) == ["song.flac"]


# The strict decode of the stripped bytes (the scripted ffmpeg reads the bound it is given).


@pytest.mark.parametrize(
    "name, verdict",
    [
        ("id3v1", None),
        ("zeros", None),
        ("damaged_id3v1", "decode_error"),
    ],
)
def test_the_strict_decode_of_the_audio_before_the_trailer(
    trailed: dict, tools: _ScriptedTools, name: str, verdict: str | None
) -> None:
    path = trailed[name]
    assert check_strict_decode(path) == "decode_error"  # the false "damaged", or real damage
    end = audio_identity.audio_end_without_trailer(path)
    assert end == trailed["good_size"]
    assert check_strict_decode(path, audio_end=end) == verdict


# The conversion.


@pytest.mark.parametrize("name", ["id3v1", "zeros"])
def test_a_healthy_flac_with_a_trailing_tag_or_padding_converts(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, trailed: dict, name: str
) -> None:
    db, _orch, coordinator, track, source, _before, order, job_id = _world(
        tmp_path, monkeypatch, trailed[name], "flac", "alac"
    )
    original = source.read_bytes()

    conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"]) == ("done", None)
    assert order.events == ["strict decode", "strict decode", "source hash", "transcode"]
    assert order.strict_calls[1][1]["audio_end"] == trailed["good_size"]
    assert order.strict_calls[1][0] == source  # the original, read in place
    # The audio check passed: the trailer is not audio.
    assert must(_identity(db, track.uuid_id))["fp_state"] == "current"
    converted = source.with_suffix(".m4a")
    assert converted.is_file() and not source.exists()
    assert ID3V1 not in converted.read_bytes()  # the trailer is not carried over
    assert original == trailed[name].read_bytes()  # the job read it; nothing wrote to it


@pytest.mark.parametrize(
    "name, strict_runs",
    [
        ("damaged_id3v1", 2),  # the retry runs and fails: damaged
        ("garbage", 1),  # nothing recognised: no retry
    ],
)
def test_damaged_audio_or_an_unknown_trailer_is_still_refused(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, trailed: dict, name: str, strict_runs: int
) -> None:
    db, _orch, coordinator, track, source, before, order, job_id = _world(
        tmp_path, monkeypatch, trailed[name], "flac", "alac"
    )
    original = source.read_bytes()

    conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"]) == ("failed", DAMAGED_TEXT)
    assert order.events == ["strict decode"] * strict_runs
    _assert_nothing_changed(db, track, source, original, before, tmp_path)


def test_a_wav_cut_mid_sample_is_refused_as_damaged(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, trailed: dict
) -> None:
    """An incomplete last sample is no trailer; the file is incomplete, so it
    stays refused. No retry runs for a WAV (its data chunk bounds the audio; a WAV
    with an ID3v1 after it already passes)."""
    db, _orch, coordinator, track, source, before, order, job_id = _world(
        tmp_path, monkeypatch, trailed["wav_cut_mid_sample"], "pcm_s16le", "flac"
    )
    original = source.read_bytes()
    looked_for_trailers = []
    real_candidates = audio_identity.audio_end_candidates
    monkeypatch.setattr(
        audio_identity,
        "audio_end_candidates",
        lambda path: looked_for_trailers.append(path) or real_candidates(path),
    )

    conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"]) == ("failed", DAMAGED_TEXT)
    assert order.events == ["strict decode"]
    assert looked_for_trailers == []  # the retry is for a FLAC only
    _assert_nothing_changed(db, track, source, original, before, tmp_path)


@pytest.mark.parametrize(
    "second, outcome",
    [
        # The first attempt already said damaged; a retry that cannot run gives no
        # verdict, so the first one stands.
        ("timeout", ("failed", DAMAGED_TEXT)),
        ("internal_error", ("failed", DAMAGED_TEXT)),
        ("tool_missing", ("failed", DAMAGED_TEXT)),
        ("output_error", ("failed", DAMAGED_TEXT)),
        ("master_missing", ("failed", DAMAGED_TEXT)),
        ("killed", ("failed", AUDIO_CHECK_STOPPED_ERROR)),  # a stop is still a stop
        ("run_failed", ("failed", AUDIO_CHECK_STOPPED_ERROR)),  # a read error says nothing
        (None, ("done", None)),
    ],
)
def test_a_retry_that_cannot_run_keeps_the_first_verdict(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    trailed: dict,
    second: str | None,
    outcome: tuple[str, str | None],
) -> None:
    # The whole file fails; the retry's answer is given only at the end the trailer leaves.
    def verdict(path: Path, call: dict) -> str | None:
        return second if call["audio_end"] == trailed["good_size"] else "decode_error"

    db, _orch, coordinator, _track, _source, _before, order, job_id = _world(
        tmp_path, monkeypatch, trailed["id3v1"], "flac", "alac", strict=verdict
    )

    conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"]) == outcome
    assert [k.get("audio_end") for _, k in order.strict_calls] == [None, trailed["good_size"]]


# --- the bytes before the trailer must be the whole stream the header announces,
# and a tag is only a well-formed one -------------------------------------------


@pytest.fixture(scope="module")
def cut_on_a_frame() -> bytes:
    """The good FLAC cut exactly where a frame starts, halfway through: its header
    still announces the whole second."""
    return _flac_header(SECOND) + FLAC_BODY[:CUT_AT]


@pytest.mark.parametrize("tail", [b"\0" * 4096, ID3V1], ids=["zeros", "id3v1"])
def test_a_flac_missing_its_last_frames_is_still_refused(
    tmp_path: Path, tools: _ScriptedTools, cut_on_a_frame: bytes, tail: bytes
) -> None:
    path = tmp_path / "half.flac"
    path.write_bytes(cut_on_a_frame + tail)

    assert check_strict_decode(path) == "decode_error"
    end = audio_identity.audio_end_without_trailer(path)
    assert end == len(cut_on_a_frame)
    assert check_strict_decode(path, audio_end=end) == "decode_error"


def test_a_forged_apev2_footer_cannot_hide_damage(
    tmp_path: Path, tools: _ScriptedTools, audio: dict[str, Path], cut_on_a_frame: bytes
) -> None:
    """A footer whose size covers damaged frames is no well-formed tag."""
    rest = bytearray(audio["good"].read_bytes()[len(cut_on_a_frame) :])
    for i in range(0, len(rest), 7):
        rest[i] ^= 0xFF
    size = len(rest) + 32
    footer = (
        b"APETAGEX"
        + (2000).to_bytes(4, "little")
        + size.to_bytes(4, "little")
        + (0).to_bytes(4, "little")
        + (0).to_bytes(4, "little")
        + b"\0" * 8
    )
    path = tmp_path / "forged.flac"
    path.write_bytes(cut_on_a_frame + bytes(rest) + footer)

    assert check_strict_decode(path) == "decode_error"
    end = audio_identity.audio_end_without_trailer(path)
    # Zero bytes inside the 32-byte footer may count as padding; the "tag" never does.
    assert end is None or end > len(path.read_bytes()) - 32
    assert end is None or check_strict_decode(path, audio_end=end) == "decode_error"
    # Whatever the retry would try still reads through the damaged frames.
    assert all(
        candidate >= len(cut_on_a_frame) + len(rest)
        for candidate in audio_identity.audio_end_candidates(path)
    )


@pytest.mark.parametrize(
    "tail",
    [
        # Item count says 1, the items area holds garbage.
        b"\x99" * 40
        + b"APETAGEX"
        + (2000).to_bytes(4, "little")
        + (72).to_bytes(4, "little")
        + (1).to_bytes(4, "little")
        + (0).to_bytes(4, "little")
        + b"\0" * 8,
        # The header flag is set but no header sits where it says.
        _ape(header=False)[:-32]
        + b"APETAGEX"
        + (2000).to_bytes(4, "little")
        + (len(_ape(header=False))).to_bytes(4, "little")
        + (1).to_bytes(4, "little")
        + (0x80000000).to_bytes(4, "little")
        + b"\0" * 8,
        # A size beyond any real tag (16 MiB + 1).
        b"APETAGEX"
        + (2000).to_bytes(4, "little")
        + (16 * 1024 * 1024 + 1).to_bytes(4, "little")
        + (1).to_bytes(4, "little")
        + (0).to_bytes(4, "little")
        + b"\0" * 8,
    ],
    ids=["items-do-not-parse", "header-missing", "oversized"],
)
def test_a_malformed_apev2_tag_is_no_trailer(tmp_path: Path, tail: bytes) -> None:
    path = tmp_path / "song.flac"
    path.write_bytes(b"fLaC" + b"\x11" * 5000 + tail)

    end = audio_identity.audio_end_without_trailer(path)
    # Zero bytes inside the 32-byte footer may count as padding; the "tag" never does.
    assert end is None or end > len(path.read_bytes()) - 32


def _flac_header(total_samples: int, rate: int = 44100) -> bytes:
    """fLaC + a last-block STREAMINFO with ``total_samples`` (36 bits) at ``rate``."""
    info = bytearray(34)
    packed = (rate << 44) | (1 << 41) | (15 << 36) | total_samples  # 2 ch, 16 bit
    info[10:18] = packed.to_bytes(8, "big")
    return b"fLaC" + bytes([0x80, 0, 0, 34]) + bytes(info)


@pytest.mark.parametrize(
    "out_us, total, verdict",
    [
        (2_000_000, 88_200, None),  # the whole announced stream
        (1_973_696, 88_200, "decode_error"),  # frames missing at the end
        (None, 88_200, "output_error"),  # no progress report: no verdict
        (1_973_696, 0, None),  # the header does not say (unknown): no check
    ],
    ids=["complete", "frames-missing", "no-report", "total-unknown"],
)
def test_the_retry_compares_the_decoded_length_with_the_header(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    out_us: int | None,
    total: int,
    verdict: str | None,
) -> None:
    path = tmp_path / "song.flac"
    path.write_bytes(_flac_header(total) + b"\x11" * 4000)
    report = b"" if out_us is None else f"out_time_us={out_us}\nprogress=end\n".encode()
    fake = _FakeCapture(CaptureResult(returncode=0, stdout=report, stderr=""))
    monkeypatch.setattr(audio_identity, "run_capture", fake)

    assert check_strict_decode(path, audio_end=3000) == verdict

    [(cmd, _kwargs)] = fake.calls
    assert cmd[cmd.index("-progress") + 1] == "pipe:1"


def test_a_retry_cut_short_by_a_read_error_is_not_called_damaged(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    path = tmp_path / "song.flac"
    path.write_bytes(_flac_header(44100) + b"\x11" * 4000)
    half = CaptureResult(returncode=0, stdout=b"out_time_us=500000\nprogress=end\n", stderr="")
    monkeypatch.setattr(audio_identity, "run_capture", _FakeCapture(half))
    reads_break_off(monkeypatch, path)

    assert check_strict_decode(path, audio_end=3000) == "run_failed"


# --- a healthy last frame whose CRC ends in a zero byte ---------------------------
#
# A FLAC frame ends with its CRC-16, whose low byte is 0x00 in about 1 frame of 256.
# The retry strips a trailing tag, then a run of zero bytes, and that run must not
# take the CRC's own zero byte. The marker FLAC's body ends in one zero byte after a
# nonzero one, as such a frame does.


@pytest.fixture(scope="module")
def zero_crc(tmp_path_factory: pytest.TempPathFactory) -> dict:
    root = tmp_path_factory.mktemp("zero-crc")
    audio_bytes = _flac_header(SECOND) + ZERO_CRC_BODY
    damaged = bytearray(audio_bytes)
    damaged[200] ^= 0xFF  # a byte of the audio: it no longer decodes
    files = {
        "plain": audio_bytes,
        "id3v1": audio_bytes + ID3V1,
        "zeros": audio_bytes + b"\0" * 4096,
        "damaged_id3v1": bytes(damaged) + ID3V1,
    }
    paths = {}
    for name, data in files.items():
        paths[name] = root / f"{name}.flac"
        paths[name].write_bytes(data)
    paths["size"] = len(audio_bytes)
    return paths


def test_the_built_flac_is_healthy_and_its_last_crc_byte_is_zero(
    zero_crc: dict, tools: _ScriptedTools
) -> None:
    plain = zero_crc["plain"]
    assert plain.read_bytes()[-1] == 0
    assert check_strict_decode(plain) is None
    _lenient_hash(tools, plain, "flac")


@pytest.mark.parametrize("name", ["id3v1", "zeros"])
def test_a_healthy_flac_whose_last_crc_byte_is_zero_converts_with_a_trailer(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, zero_crc: dict, name: str
) -> None:
    db, _orch, coordinator, track, _source, _before, order, job_id = _world(
        tmp_path, monkeypatch, zero_crc[name], "flac", "alac"
    )

    conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"]) == ("done", None)
    assert order.strict_calls[-1][1]["audio_end"] == zero_crc["size"]
    assert must(_identity(db, track.uuid_id))["fp_state"] == "current"  # the audio check passed


def test_damaged_audio_whose_last_crc_byte_is_zero_is_still_refused(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, zero_crc: dict
) -> None:
    db, _orch, coordinator, track, source, before, _order, job_id = _world(
        tmp_path, monkeypatch, zero_crc["damaged_id3v1"], "flac", "alac"
    )
    original = source.read_bytes()

    conv._run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"]) == ("failed", DAMAGED_TEXT)
    _assert_nothing_changed(db, track, source, original, before, tmp_path)
