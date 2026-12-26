"""The building blocks startup recovery uses to settle a journal row's files.

Recovery reads a file it cannot prove by the ownership rules, compares its
decoded audio with the track's own file (the exact audio hash, computed now),
and either deletes a redundant copy or makes the file a track of the row's
owner. These tests pin the pieces on their own:

- ``read_audio``: one timed probe (codec, technical columns, a new track's
  metadata) and the exact hash; it tells a file ffprobe *refuses* from one whose
  reading is *unknown* (timeout, missing tool).
- ``leftover_verdict``: the content rule's decision table: an unreadable
  leftover is deleted only when ffprobe refuses it and the track's own file
  hashed; nothing readable: leave it.
- ``Organizer.register_in_place``: a file already inside the library becomes a
  track without moving.
- ``refresh_track_audio_properties(file_path=...)``: the technical columns and
  the path describe the file that is actually there.
- ``ffprobe_for_metadata(timeout=...)``: recovery passes its own bound; other
  callers get the shared probe bound, never an untimed call.
"""

import errno
import io
import json
from pathlib import Path
from typing import Any, NoReturn

import pytest

from app.database import ANY_OWNER
from app.models.track import Track
from app.models.track_meta_data import TrackMetaData
from app.services import audio_identity, organizer
from app.services import metadata as metadata_mod
from app.services import recovery_audio as recovery_audio_mod
from app.services.audio_identity import ExactAudioHash, ExactUnavailable
from app.services.ffmpeg_runner import (
    CaptureOverflow,
    CaptureResult,
    CaptureTimeout,
    ToolLane,
    run_capture,
)
from app.services.metadata import ProbeUnavailable, probe_unavailable_raises
from app.services.recovery_audio import (
    LEAVE,
    MAKE_TRACK,
    PROBE_OK,
    PROBE_REFUSED,
    PROBE_UNKNOWN,
    RECOVERY_PROBE_TIMEOUT_S,
    REDUNDANT,
    UNREADABLE,
    AudioReading,
    leftover_verdict,
    read_audio,
)
from tests.owned_database import OwnedTestDatabase
from tests.rows import must
from tests.tool_call_capture import tool_call
from tests.tool_stand_ins import CaptureRunner
from tests.track_editor_fixtures import _add_track, _db

META = TrackMetaData(
    codec="aac", duration=1.0, bitrate_kbps=192.0, sample_rate_hz=44100, channels=2, title="T"
)


def _hash(digest: str, kind: str = "packets_sha256") -> ExactAudioHash:
    return ExactAudioHash(kind, digest, 44100, 2, None)


def _reading(
    probe: str = PROBE_OK, exact: ExactAudioHash | ExactUnavailable | None = None
) -> AudioReading:
    return AudioReading(probe=probe, metadata=META if probe == PROBE_OK else None, exact=exact)


OK_A = _reading(exact=_hash("a"))
OK_B = _reading(exact=_hash("b"))
OK_A_PCM = _reading(exact=_hash("a", kind="pcm_sha256"))
HASH_TIMEOUT = _reading(exact=ExactUnavailable("failed", "timeout"))
HASH_DECODE = _reading(exact=ExactUnavailable("failed", "decode_error"))
HASH_UNSUPPORTED = _reading(exact=ExactUnavailable("unsupported", None))
REFUSED = _reading(probe=PROBE_REFUSED)
UNKNOWN = _reading(probe=PROBE_UNKNOWN)


# --- the content rule's decision table ------------------------------------------------------------


@pytest.mark.parametrize(
    "leftover,track,verdict",
    [
        (OK_A, OK_A, REDUNDANT),  # same audio: a redundant copy
        (OK_B, OK_A, MAKE_TRACK),  # different audio
        (OK_A_PCM, OK_A, MAKE_TRACK),  # a lossless original vs a lossy result never match
        (HASH_TIMEOUT, OK_A, LEAVE),  # unknown is never "same" nor "different"
        (HASH_DECODE, OK_A, MAKE_TRACK),  # probes, but the hash failed: it may be audio
        (HASH_UNSUPPORTED, OK_A, MAKE_TRACK),
        (REFUSED, OK_A, UNREADABLE),  # ffprobe refuses it, the track's file hashed
        (OK_A, HASH_TIMEOUT, MAKE_TRACK),  # the track's file proves nothing: keep the leftover
        (OK_A, REFUSED, MAKE_TRACK),
        (OK_A, UNKNOWN, MAKE_TRACK),
        (REFUSED, HASH_DECODE, LEAVE),  # nothing readable
        (REFUSED, UNKNOWN, LEAVE),
        (REFUSED, REFUSED, LEAVE),
        (UNKNOWN, OK_A, LEAVE),  # the leftover's probe timed out; never deleted on a guess
        (UNKNOWN, HASH_TIMEOUT, LEAVE),
    ],
)
def test_the_content_rule_decides_from_both_readings(
    leftover: AudioReading, track: AudioReading, verdict: str
) -> None:
    assert leftover_verdict(leftover, track) == verdict


# --- read_audio: recorded tool answers ------------------------------------------------------------

# One real ffprobe answer (-show_streams -show_format -of json) for a tagged FLAC,
# recorded once; the tests feed it to our code in place of the tool.
_TAGGED_FLAC = json.loads(
    (Path(__file__).parent / "fixtures" / "ffprobe_flac_tagged.json").read_text()
)
_DIGEST = "ab" * 32
_OTHER_DIGEST = "cd" * 32


def _probe_answer(title: str = "Song", artist: str = "Art") -> CaptureResult:
    answer = json.loads(json.dumps(_TAGGED_FLAC))
    answer["format"]["tags"].update(title=title, artist=artist)
    return CaptureResult(0, json.dumps(answer).encode(), "")


def _stream_answer() -> CaptureResult:
    stream = _TAGGED_FLAC["streams"][0]
    return CaptureResult(
        0,
        json.dumps(
            {
                "streams": [
                    {key: stream[key] for key in ("sample_rate", "channels", "bits_per_raw_sample")}
                ]
            }
        ).encode(),
        "",
    )


def _hash_answer(digest: str) -> CaptureResult:
    return CaptureResult(0, f"SHA256={digest}\n".encode(), "")


class _ByInputPath(CaptureRunner):
    """A runner whose answer depends on the file name the command reads: the
    command's input is the argument after ``-i``, or the last one for ffprobe."""

    def __init__(self, answers_by_name: dict[tuple[str, str], CaptureResult]) -> None:
        super().__init__({})
        self.answers_by_name = answers_by_name

    def __call__(self, cmd: list[str], **kwargs: object) -> CaptureResult:
        name = Path(cmd[cmd.index("-i") + 1] if "-i" in cmd else cmd[-1]).name
        self.answers = {cmd[0]: self.answers_by_name[(cmd[0], name)]}
        return super().__call__(cmd, **kwargs)


def _marker(path: Path) -> Path:
    path.write_bytes(b"marker")
    return path


def test_a_decodable_file_reads_with_its_metadata_and_exact_hash(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    path = _marker(tmp_path / "a.flac")
    probes = CaptureRunner({"ffprobe": _probe_answer("Song", "Art")})
    identity = CaptureRunner({"ffprobe": _stream_answer(), "ffmpeg": _hash_answer(_DIGEST)})
    monkeypatch.setattr(metadata_mod, "run_capture", probes)
    monkeypatch.setattr(audio_identity, "run_capture", identity)

    reading = read_audio(path)

    assert reading.probe == PROBE_OK
    assert must(reading.metadata).codec == "flac" and must(reading.metadata).title == "Song"
    assert isinstance(reading.exact, ExactAudioHash)
    assert reading.exact.kind == "pcm_sha256" and reading.exact.digest == _DIGEST
    assert probes.calls[0][1]["timeout_s"] == RECOVERY_PROBE_TIMEOUT_S
    ((hash_cmd, hash_call),) = [call for call in identity.calls if call[0][0] == "ffmpeg"]
    assert hash_call["held"] == ToolLane.STARTUP
    assert "-map" in hash_cmd and hash_cmd[hash_cmd.index("-map") + 1] == "0:a:0"
    assert hash_cmd[hash_cmd.index("-c:a") + 1] == "pcm_s32le"
    assert hash_cmd[hash_cmd.index("-f") + 1] == "hash"


def test_two_tag_versions_of_the_same_audio_hash_equal_and_other_audio_does_not(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    a = _marker(tmp_path / "a.flac")
    b = _marker(tmp_path / "b.flac")
    c = _marker(tmp_path / "c.flac")
    # The same audio with other tags (b), other audio with the same tags (c).
    monkeypatch.setattr(
        metadata_mod,
        "run_capture",
        _ByInputPath(
            {
                ("ffprobe", "a.flac"): _probe_answer("One", "Art"),
                ("ffprobe", "b.flac"): _probe_answer("Two", "Other"),
                ("ffprobe", "c.flac"): _probe_answer("One", "Art"),
            }
        ),
    )
    monkeypatch.setattr(
        audio_identity,
        "run_capture",
        _ByInputPath(
            {
                **{("ffprobe", name): _stream_answer() for name in ("a.flac", "b.flac", "c.flac")},
                ("ffmpeg", "a.flac"): _hash_answer(_DIGEST),
                ("ffmpeg", "b.flac"): _hash_answer(_DIGEST),
                ("ffmpeg", "c.flac"): _hash_answer(_OTHER_DIGEST),
            }
        ),
    )

    assert (
        must(read_audio(a).metadata).title == "One" and must(read_audio(b).metadata).title == "Two"
    )
    assert leftover_verdict(read_audio(b), read_audio(a)) == REDUNDANT
    assert leftover_verdict(read_audio(c), read_audio(a)) == MAKE_TRACK


def test_a_file_ffprobe_refuses_reads_as_refused(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    path = _marker(tmp_path / "junk.m4a")  # readable, so the refusal is the file's own answer
    probes = CaptureRunner(
        {"ffprobe": CaptureResult(1, b"", "Invalid data found when processing input")}
    )
    identity = CaptureRunner({})
    monkeypatch.setattr(metadata_mod, "run_capture", probes)
    monkeypatch.setattr(audio_identity, "run_capture", identity)

    assert read_audio(path).probe == PROBE_REFUSED
    assert identity.calls == []  # a refused file is never hashed


def test_a_probe_that_times_out_reads_as_unknown_never_refused(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    path = tmp_path / "slow.m4a"
    path.write_bytes(b"x")
    seen = {}

    def slow(cmd: list[str], **kwargs: object) -> NoReturn:
        seen["timeout"] = timeout_s = tool_call(run_capture, cmd, **kwargs)["timeout_s"]
        raise CaptureTimeout(f"ffprobe timed out after {timeout_s}s")

    monkeypatch.setattr(metadata_mod, "run_capture", slow)

    reading = read_audio(path)

    assert reading.probe == PROBE_UNKNOWN
    assert seen["timeout"] == RECOVERY_PROBE_TIMEOUT_S


def test_a_missing_ffprobe_reads_as_unknown(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    path = tmp_path / "a.m4a"
    path.write_bytes(b"x")

    def missing(*args: object, **kwargs: object) -> NoReturn:
        raise FileNotFoundError("ffprobe")

    # The process start inside run_capture (the probes run through it).
    monkeypatch.setattr("app.services.ffmpeg_runner.subprocess.Popen", missing)

    assert read_audio(path).probe == PROBE_UNKNOWN


def test_the_probe_timeout_is_bounded() -> None:
    assert 0 < RECOVERY_PROBE_TIMEOUT_S <= 60


# --- ffprobe_for_metadata: always bounded; recovery passes its own bound --------------------------


def _capture_run(monkeypatch: pytest.MonkeyPatch) -> dict[str, Any]:
    seen: dict[str, Any] = {}

    def fake(cmd: list[str], **kwargs: object) -> CaptureResult:
        seen.update(tool_call(run_capture, cmd, **kwargs))
        return CaptureResult(returncode=0, stdout=b"{}", stderr="")

    monkeypatch.setattr(metadata_mod, "run_capture", fake)
    return seen


def test_other_callers_get_the_shared_probe_bound(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    seen = _capture_run(monkeypatch)

    metadata_mod.ffprobe_for_metadata(tmp_path / "a.m4a")

    assert seen["timeout_s"] == audio_identity.PROBE_TIMEOUT_S


def test_a_timed_out_probe_answers_none_or_raises_unavailable_when_asked(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    def slow(cmd: list[str], **kwargs: object) -> NoReturn:
        timeout_s = tool_call(run_capture, cmd, **kwargs)["timeout_s"]
        raise CaptureTimeout(f"ffprobe timed out after {timeout_s}s")

    monkeypatch.setattr(metadata_mod, "run_capture", slow)

    assert metadata_mod.ffprobe_for_metadata(tmp_path / "a.m4a", timeout=5) is None
    with probe_unavailable_raises(), pytest.raises(ProbeUnavailable):
        metadata_mod.ffprobe_for_metadata(tmp_path / "a.m4a", timeout=5)
    with probe_unavailable_raises(), pytest.raises(ProbeUnavailable):
        metadata_mod.get_track_metadata(tmp_path / "a.m4a", timeout=5)


# --- a file inside the library becomes a track in place -------------------------------------------


def _organizer(db: OwnedTestDatabase, root: Path) -> tuple[organizer.Organizer, list[Track]]:
    added: list[Track] = []

    def add(track: Track) -> bool:
        ok = db.add_track(track)
        if ok:
            added.append(track)
        return ok

    org = organizer.Organizer(
        organizer.OrganizerContext(
            music_library_dir=root,
            should_organize_files=True,
            should_copy_files=False,
            add_to_database=add,
            path_in_use=lambda path: db.track_path_in_use(str(path), owner_id=ANY_OWNER),
        )
    )
    return org, added


def test_a_library_file_becomes_a_track_where_it_lies(tmp_path: Path) -> None:
    db = _db(tmp_path)
    root = tmp_path / "owner"
    path = root / "Old" / "song.flac"
    path.parent.mkdir(parents=True)
    path.write_bytes(b"leftover")
    meta = TrackMetaData(
        codec="flac",
        duration=2.0,
        bitrate_kbps=900.0,
        sample_rate_hz=44100,
        channels=2,
        title="Leftover",
        artist="Art",
    )
    org, _added = _organizer(db, root)

    new_uuid = org.register_in_place(path, meta, identity=None)

    assert path.read_bytes() == b"leftover"  # never moved
    track = must(db.get_track_by_uuid(new_uuid))
    assert str(track.file_path) == str(path)
    assert track.metadata.title == "Leftover" and track.metadata.codec == "flac"


def test_a_path_another_track_uses_never_becomes_a_second_track(tmp_path: Path) -> None:
    db = _db(tmp_path)
    root = tmp_path / "owner"
    path = root / "song.m4a"
    root.mkdir()
    path.write_bytes(b"x")
    _add_track(db, path, "Existing", "Art")
    org, added = _organizer(db, root)

    assert org.register_in_place(path, META, identity=None) is None
    assert added == []


def test_a_file_outside_the_root_or_in_an_internal_folder_never_becomes_a_track(
    tmp_path: Path,
) -> None:
    db = _db(tmp_path)
    root = tmp_path / "owner"
    (root / ".staging").mkdir(parents=True)
    inside_internal = root / ".staging" / "x.m4a"
    inside_internal.write_bytes(b"x")
    outside = tmp_path / "elsewhere.m4a"
    outside.write_bytes(b"x")
    org, added = _organizer(db, root)

    for path in (inside_internal, outside):
        assert org.register_in_place(path, META, identity=None) is None
    assert added == []


# --- technical columns follow the file ------------------------------------------------------------


def test_refreshing_the_columns_can_point_the_track_at_another_file(tmp_path: Path) -> None:
    db = _db(tmp_path)
    old = tmp_path / "owner" / "song.m4a"
    new = tmp_path / "owner" / "song.flac"
    track = _add_track(db, old, "T", "Art")
    before = must(db.get_track_by_uuid(track.uuid_id)).revision

    revision = must(
        db.refresh_track_audio_properties(
            track.uuid_id,
            codec="flac",
            bitrate_kbps=900.0,
            sample_rate_hz=48000,
            channels=1,
            duration=None,
            file_path=str(new),
            owner_id=db.owner_id,
            file_size=None,
        )
    )

    after = must(db.get_track_by_uuid(track.uuid_id))
    assert revision > before
    assert str(after.file_path) == str(new)
    assert (
        after.metadata.codec,
        after.metadata.bitrate_kbps,
        after.metadata.sample_rate_hz,
        after.metadata.channels,
    ) == ("flac", 900.0, 48000, 1)
    assert after.metadata.duration == 1.0  # unknown (None) never overwrites a known value


def test_unknown_columns_are_stored_as_unknown(tmp_path: Path) -> None:
    db = _db(tmp_path)
    track = _add_track(db, tmp_path / "owner" / "song.m4a", "T", "Art")

    db.refresh_track_audio_properties(
        track.uuid_id,
        codec=None,
        bitrate_kbps=None,
        sample_rate_hz=None,
        channels=None,
        duration=None,
        owner_id=db.owner_id,
        file_size=None,
    )

    after = must(db.get_track_by_uuid(track.uuid_id))
    assert (
        after.metadata.codec,
        after.metadata.bitrate_kbps,
        after.metadata.sample_rate_hz,
        after.metadata.channels,
    ) == (None, None, None, None)


@pytest.mark.parametrize(
    "returncode,stdout",
    [(-9, "{}"), (-11, ""), (0, "not json"), (0, "")],
    ids=["killed", "crashed", "garbled", "empty"],
)
def test_a_killed_or_garbled_probe_reads_as_unknown_never_refused(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, returncode: int, stdout: str
) -> None:
    """Only a file ffprobe itself refuses is deleted; a probe killed by a signal
    or answering garbage says nothing about the file."""
    path = tmp_path / "a.m4a"
    path.write_bytes(b"x")

    def fake(cmd: list[str], **kwargs: object) -> CaptureResult:
        tool_call(run_capture, cmd, **kwargs)
        return CaptureResult(returncode=returncode, stdout=stdout.encode(), stderr="")

    monkeypatch.setattr(metadata_mod, "run_capture", fake)

    reading = read_audio(path)

    assert reading.probe == PROBE_UNKNOWN
    assert leftover_verdict(reading, OK_A) == LEAVE


def test_a_probe_whose_answer_overflows_its_bound_reads_as_unknown_never_refused(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The probes' stdout is bounded: an answer past the bound says nothing
    ffprobe refused, so nothing may be deleted on it."""
    path = tmp_path / "a.m4a"
    path.write_bytes(b"x")

    def flood(cmd: list[str], **kwargs: object) -> NoReturn:
        max_stdout_bytes = tool_call(run_capture, cmd, **kwargs)["max_stdout_bytes"]
        raise CaptureOverflow(f"ffprobe stdout exceeded {max_stdout_bytes} bytes")

    monkeypatch.setattr(metadata_mod, "run_capture", flood)

    reading = read_audio(path)

    assert reading.probe == PROBE_UNKNOWN
    assert leftover_verdict(reading, OK_A) == LEAVE


# --- a reading that did not finish says nothing about the leftover's content ----------------------


@pytest.mark.parametrize("reason", ["timeout", "killed", "tool_missing", "internal_error"])
def test_leftover_with_transient_hash_failure_is_left(reason: str) -> None:
    """A file whose reading timed out is left in place. A hash the tool or the
    run could not finish is unknown, never "different audio", so the leftover
    never becomes a second track of the same audio."""
    leftover = _reading(exact=ExactUnavailable("failed", reason))

    assert leftover_verdict(leftover, OK_A) == LEAVE


@pytest.mark.parametrize(
    "exact",
    [ExactUnavailable("unsupported", None), ExactUnavailable("failed", "decode_error")],
    ids=["unsupported", "decode-error"],
)
def test_a_leftover_whose_own_content_cannot_be_hashed_still_becomes_a_track(
    exact: ExactUnavailable,
) -> None:
    assert leftover_verdict(_reading(exact=exact), OK_A) == MAKE_TRACK


def _refusing_probe(monkeypatch: pytest.MonkeyPatch) -> None:
    def fake(cmd: list[str], **kwargs: object) -> CaptureResult:
        tool_call(run_capture, cmd, **kwargs)
        return CaptureResult(returncode=1, stdout=b"", stderr="")

    monkeypatch.setattr(metadata_mod, "run_capture", fake)


def test_unopenable_leftover_is_not_unreadable(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """ffprobe exits non-zero for a file it could not open (a permission or disk
    error) as for one it refuses: that is no answer of the file's own, so rule c
    must not delete it."""
    path = tmp_path / "a.m4a"
    path.write_bytes(b"x")
    _refusing_probe(monkeypatch)

    def cannot_open(*args: object, **kwargs: object) -> NoReturn:
        raise PermissionError(13, "Permission denied")

    monkeypatch.setattr(recovery_audio_mod, "open", cannot_open, raising=False)

    reading = read_audio(path)

    assert reading.probe == PROBE_UNKNOWN
    assert leftover_verdict(reading, OK_A) == LEAVE


def test_a_readable_file_ffprobe_refuses_still_reads_as_refused(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    path = tmp_path / "a.m4a"
    path.write_bytes(b"not audio")
    _refusing_probe(monkeypatch)

    reading = read_audio(path)

    assert reading.probe == PROBE_REFUSED
    assert leftover_verdict(reading, OK_A) == UNREADABLE


# --- a refusal counts only for a file read to its end, and only twice -----------------------------

AUDIO_ANSWER = {"streams": [{"codec_type": "audio", "codec_name": "aac"}], "format": {}}
REFUSAL = CaptureResult(returncode=1, stdout=b"", stderr="")
NO_AUDIO = CaptureResult(returncode=0, stdout=b'{"streams": []}', stderr="")


def _probe_answers(monkeypatch: pytest.MonkeyPatch, *answers: CaptureResult) -> list[bool]:
    """The probe gives ``answers`` in turn; the list grows by one at each probe."""
    probes: list[bool] = []

    def fake(cmd: list[str], **kwargs: object) -> CaptureResult:
        tool_call(run_capture, cmd, **kwargs)
        probes.append(True)
        return answers[len(probes) - 1]

    monkeypatch.setattr(metadata_mod, "run_capture", fake)
    monkeypatch.setattr(audio_identity, "compute_exact", lambda *a, **k: _hash("b"))
    return probes


def test_a_read_error_behind_the_first_bytes_leaves_the_leftover(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    class FailsBehindTheStart(io.BytesIO):
        def read(self, size: int | None = -1, /) -> bytes:
            if self.tell():
                raise OSError(errno.EIO, "Input/output error")
            return super().read(size)

    _probe_answers(monkeypatch, REFUSAL, REFUSAL)
    monkeypatch.setattr(
        recovery_audio_mod, "open", lambda *a: FailsBehindTheStart(b"abcd"), raising=False
    )

    reading = read_audio(tmp_path / "a.m4a")

    assert reading.probe == PROBE_UNKNOWN
    assert leftover_verdict(reading, OK_A) == LEAVE


@pytest.mark.parametrize("first", [REFUSAL, NO_AUDIO], ids=["refused", "no-audio"])
def test_a_file_refused_once_and_then_read_takes_the_second_answer(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, first: CaptureResult
) -> None:
    path = tmp_path / "a.m4a"
    path.write_bytes(b"audio")
    answer = CaptureResult(returncode=0, stdout=json.dumps(AUDIO_ANSWER).encode(), stderr="")
    _probe_answers(monkeypatch, first, answer)

    reading = read_audio(path)

    assert reading.probe == PROBE_OK
    assert leftover_verdict(reading, OK_A) == MAKE_TRACK


def test_a_file_read_to_its_end_and_refused_twice_is_unreadable(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    path = tmp_path / "a.m4a"
    path.write_bytes(b"not audio")
    probes = _probe_answers(monkeypatch, REFUSAL, REFUSAL)

    reading = read_audio(path)

    assert len(probes) == 2
    assert leftover_verdict(reading, OK_A) == UNREADABLE
