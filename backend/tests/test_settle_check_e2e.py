"""Settling a partly copied import, end to end through the real app.

A loose FLAC is imported while its copy is paused for longer than the quiet
window (the partial file passes every check), the admin's pre-warm encodes
the partial file, then the copy resumes into the moved library file. After
the settle window (an injected clock, no real waits) the row's duration and
bitrate equal a reference import of the whole file, the admin's cache entry
is rebuilt from the whole file and a friend's track is never put into
``default_cache``.

No audio tool runs. The file is a small fixed payload written in two parts;
ffprobe's answers (a recorded FLAC answer, shaped per part), the exact audio
hash and the warm-up's encode stand in at our own boundaries, and each answers
only the payload's exact bytes. The encode writes the duration of the bytes it
read into its output, which the real cache then holds.
"""

import functools
import json
import shutil
import threading
from collections.abc import Callable, Iterator, Mapping
from contextlib import contextmanager
from pathlib import Path
from types import ModuleType
from typing import TypedDict, Unpack

import pytest

from app.library import Library
from app.models import Track, TrackMetaData
from app.services import audio_identity, ingestion
from app.services import metadata as metadata_mod
from app.services.audio_identity import ExactAudioHash
from app.services.encoder_coordinator import EncoderCoordinator, TranscodeFn
from app.services.ffmpeg_runner import NO_OPTIONS, CaptureResult, ToolOptions
from app.services.file_watcher import FileWatcher
from app.services.import_outcome import ImportOutcome, file_signature
from app.services.metadata import tool_options
from app.services.settle_check import SETTLE_WINDOW_S, SettleCheck
from app.services.waiting_work import LOOK_INTERVAL_S, WaitingWork
from app.services.work_pool import Slot, WorkLevel
from tests.conftest import AppClient, ConfigureApp
from tests.manual_clock import ManualClock
from tests.owned_database import add_test_user
from tests.quality_fixtures import _store_quality
from tests.rows import must, stored_tracks
from tests.sqlite_helpers import sqlite_error
from tests.tool_stand_ins import CaptureRunner
from tests.track_paths import set_track_path
from tests.track_removal import delete_track

pytestmark = [
    pytest.mark.usefixtures("fast_stability_poll"),
]

WATCH = {"ENABLE_FILE_WATCHER": "true", "WORK_POOL_ADAPTIVE": "false"}
QUALITY = "128"


class _EnvOverride(TypedDict, total=False):
    env: Mapping[str, str] | None


# The file a copy writes in two parts: an import made while the copy is paused
# reads the first part only.
_PART = b"fLaC" + bytes(range(4, 64))
_REST = bytes(range(64, 256)) * 3
_WHOLE = _PART + _REST

# What the tools would say of each payload: (duration in s, bitrate in kbps,
# exact PCM digest). Both bitrates are above the 128 kbps pre-warm.
_AUDIO = {
    _PART: (1.0, 256, "aa" * 32),
    _WHOLE: (4.0, 768, "bb" * 32),
}

# The payload behind each output of the encode, which is the payload's duration.
_ENCODED = {str(seconds).encode(): payload for payload, (seconds, _, _) in _AUDIO.items()}

# One real ffprobe answer (-show_streams -show_format -of json) for a tagged
# FLAC, recorded once: the template of every full probe's answer below.
_TAGGED_FLAC = json.loads(
    (Path(__file__).parent / "fixtures" / "ffprobe_flac_tagged.json").read_text()
)

_QUICK_CHECK = [
    "ffprobe",
    "-v",
    "error",
    "-select_streams",
    "a",
    "-hide_banner",
    "-show_entries",
    "stream=codec_type",
    "-read_intervals",
    "0%+#20",
    "-of",
    "json",
]
_FULL_PROBE = [
    "ffprobe",
    "-v",
    "error",
    "-hide_banner",
    "-show_streams",
    "-show_format",
    "-of",
    "json",
]
_BITRATE_PROBE = [
    "ffprobe",
    "-v",
    "quiet",
    "-select_streams",
    "a:0",
    "-show_entries",
    "stream=bit_rate",
    "-of",
    "default=noprint_wrappers=1:nokey=1",
]


def _cover_art_cmd(path: str, threads: list[str]) -> list[str]:
    return [
        "ffmpeg",
        *threads,
        "-i",
        path,
        "-an",
        "-vcodec",
        "copy",
        "-frames:v",
        "1",
        *threads,
        "-f",
        "image2pipe",
        "-",
    ]


def _known(path: str | Path, unexpected: list[str]) -> bytes:
    """The payload at ``path``; any other content is recorded and fails."""
    content = Path(path).read_bytes()
    if content not in _AUDIO:
        unexpected.append(f"unexpected content in {Path(path).name}")
        raise AssertionError(unexpected[-1])
    return content


def _probe_json(content: bytes) -> bytes:
    seconds, kbps, _ = _AUDIO[content]
    answer = json.loads(json.dumps(_TAGGED_FLAC))
    answer["streams"][0]["duration"] = f"{seconds:.6f}"
    answer["format"].update(
        duration=f"{seconds:.6f}", size=str(len(content)), bit_rate=str(kbps * 1000)
    )
    answer["format"]["tags"] = {"title": "Lucky", "artist": "Radiohead", "album": "OK Computer"}
    return json.dumps(answer).encode()


class _AudioProbes(CaptureRunner):
    """``run_capture`` at the quick check and the metadata probes: answers the
    quick check, the full probe (of an encode's output too) and the encoder's bitrate
    probe (by the file's exact bytes) and the cover-art read (no picture); any other command shape
    is recorded and fails."""

    def __init__(self, unexpected: list[str]) -> None:
        super().__init__({})
        self.unexpected = unexpected

    def __call__(self, cmd: list[str], **kwargs: object) -> CaptureResult:
        *head, last = cmd
        if head == _QUICK_CHECK:
            _known(last, self.unexpected)
            answer = CaptureResult(0, b'{"streams": [{"codec_type": "audio"}]}', "")
        elif head == _FULL_PROBE:
            payload = _ENCODED.get(Path(last).read_bytes()) or _known(last, self.unexpected)
            answer = CaptureResult(0, _probe_json(payload), "")
        elif head == _BITRATE_PROBE:
            answer = CaptureResult(
                0, f"{_AUDIO[_known(last, self.unexpected)][1] * 1000}\n".encode(), ""
            )
        elif "-i" in cmd and any(
            cmd == _cover_art_cmd(cmd[cmd.index("-i") + 1], threads)
            for threads in ([], ["-threads", "1"])
        ):
            _known(cmd[cmd.index("-i") + 1], self.unexpected)
            answer = CaptureResult(0, b"", "")
        else:
            self.unexpected.append(f"unexpected command shape {cmd[:4]}")
            raise AssertionError(self.unexpected[-1])
        self.answers = {cmd[0]: answer}
        return super().__call__(cmd, **kwargs)


def _exact_stand_in(unexpected: list[str]) -> Callable[..., ExactAudioHash]:
    def compute_exact(
        path: Path, codec_hint: str | None, *, options: ToolOptions = NO_OPTIONS
    ) -> ExactAudioHash:
        content = _known(path, unexpected)
        return ExactAudioHash("pcm_sha256", _AUDIO[content][2], 44100, 1, 16)

    return compute_exact


def _encode_stand_in(unexpected: list[str]) -> TranscodeFn:
    """The warm-up's transcode: under a live warm-up slot at the pre-warm's
    bitrate, it writes the duration of the bytes it read as its output."""

    def encode(source: Path, scratch: Path, bitrate: int, *, options: ToolOptions) -> bool:
        held = options.held
        if bitrate != 128 or not isinstance(held, Slot) or held.released or held.source != "warmup":
            unexpected.append(f"unexpected encode at {bitrate} under {held!r}")
            raise AssertionError(unexpected[-1])
        Path(scratch).write_text(str(_AUDIO[_known(source, unexpected)][0]))
        return True

    return encode


def _encoded_seconds(path: Path) -> float:
    return float(path.read_text())


_job = threading.local()  # the warms asked for while an import job holds its slot


def _warm_in_step(self: EncoderCoordinator, uuid_id: str, quality: str, generation: int) -> None:
    """Library warm-up on the work pool, waited for: at once, or, when an
    import job holds its slot, once the job has given it back (a waiting job
    would keep the slot the warm needs)."""
    warm = must(self.pool).submit(
        WorkLevel.MAINTENANCE,
        self._warm_one,
        uuid_id,
        quality,
        generation,
        source="warmup",
    )
    held = getattr(_job, "warms", None)
    if held is None:
        warm.result(timeout=60)
    else:
        held.append(warm)


@contextmanager
def _import_job(c: AppClient) -> Iterator[None]:
    """A direct ingest run as the folder watcher runs it: under one bulk slot
    of the work pool, its tool starts carrying that slot."""
    slot = c.app.state.work_pool.acquire(
        WorkLevel.BULK, source="import_folder", should_stop=lambda: False
    )
    assert slot is not None
    _job.warms = []
    try:
        with slot, tool_options(ToolOptions(held=slot, low_priority=True)):
            yield
    finally:
        warms, _job.warms = _job.warms, None
    for warm in warms:
        warm.result(timeout=60)


@pytest.fixture
def app(
    configure_app: ConfigureApp, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> Iterator[tuple[AppClient, int, ManualClock, Path]]:
    unexpected: list[str] = []
    probes = _AudioProbes(unexpected)
    monkeypatch.setattr(ingestion, "run_capture", probes)
    monkeypatch.setattr(metadata_mod, "run_capture", probes)
    monkeypatch.setattr(audio_identity, "compute_exact", _exact_stand_in(unexpected))
    # Start-up's tool discovery: the version is known, the encoders are given.
    monkeypatch.setattr(audio_identity, "_tool_versions_cache", "ffmpeg 7.1")
    encode = _encode_stand_in(unexpected)

    def configured(**overrides: Unpack[_EnvOverride]) -> ModuleType:
        main = configure_app(encoders={"aac"}, **overrides)
        monkeypatch.setattr(
            main, "EncoderCoordinator", functools.partial(EncoderCoordinator, transcode_fn=encode)
        )
        return main

    with AppClient(configured().app) as c:
        sam = add_test_user(c.app.state.database, "sam")
        _store_quality(c, QUALITY)
    # Deterministic: the test drives the check, the list of waiting work and the warm pool itself.
    monkeypatch.setattr(SettleCheck, "start", lambda self: None)
    monkeypatch.setattr(WaitingWork, "start", lambda self: None)
    # The watchers are built (the test calls their on_file) but never observe
    # the folders: a real watcher would race the direct ingests.
    monkeypatch.setattr(FileWatcher, "start_file_watcher", lambda self: None)
    monkeypatch.setattr(EncoderCoordinator, "_submit_warm", _warm_in_step)
    with AppClient(configured(env=WATCH).app) as c:
        clock = ManualClock(now=1000.0)
        c.app.state.settle_check.clock = clock
        c.app.state.waiting_work._clock = clock
        yield c, sam, clock, tmp_path
    assert unexpected == []


def test_the_fixture_runs_no_real_file_watcher(
    app: tuple[AppClient, int, ManualClock, Path],
) -> None:
    """A real watcher would race the direct ingest calls
    below (its stable check ingests the file first, the direct call then
    meets an existing destination). The test drives every ingest itself."""
    c, *_ = app
    for watcher in (c.app.state.file_watcher, c.app.state.user_file_watcher):
        assert watcher.observer is None or not watcher.observer.is_alive()


def test_the_fixture_warms_an_import_through_the_work_pool(
    app: tuple[AppClient, int, ManualClock, Path],
) -> None:
    """Start-up runs library warm-up on the work pool, one slot per track; the
    fixture keeps it in step with the import but must draw the same slot, or
    the import itself fails."""
    c, _, _, tmp = app
    (tmp / "import" / "ref.flac").write_bytes(_WHOLE)
    before = c.app.state.work_pool.snapshot().finished["warmup"]
    with _import_job(c):
        assert (
            c.app.state.ingestor.ingest(
                tmp / "import" / "ref.flac", imported_dir=tmp / "import" / ".imported"
            )
            is ImportOutcome.IMPORTED
        )
    assert c.app.state.work_pool.snapshot().finished["warmup"] == before + 1


def _only_track(library: Library, title_file: str) -> Track:
    (track,) = [t for t in stored_tracks(library) if Path(t.file_path).name == title_file]
    return track


def test_a_partial_import_is_corrected_after_the_copy_resumes(
    app: tuple[AppClient, int, ManualClock, Path],
) -> None:
    c, sam, clock, tmp = app
    admin = c.app.state.admin_library
    friend = Library(c.app.state.database, sam)
    default_cache = c.app.state.default_cache

    # Reference imports of the whole file (another name: not a duplicate).
    (tmp / "import" / "ref.flac").write_bytes(_WHOLE)
    with _import_job(c):
        assert (
            c.app.state.ingestor.ingest(
                tmp / "import" / "ref.flac", imported_dir=tmp / "import" / ".imported"
            )
            is ImportOutcome.IMPORTED
        )
    (tmp / "import-users" / "sam" / "ref.flac").write_bytes(_WHOLE)
    with _import_job(c):
        c.app.state.user_file_watcher.on_file(tmp / "import-users" / "sam" / "ref.flac")
    admin_ref = _only_track(admin, "ref.flac")
    friend_ref = _only_track(friend, "ref.flac")

    # The copy pauses after a quarter: the partial file is imported.
    (tmp / "import" / "loose.flac").write_bytes(_PART)
    with _import_job(c):
        assert (
            c.app.state.ingestor.ingest(
                tmp / "import" / "loose.flac", imported_dir=tmp / "import" / ".imported"
            )
            is ImportOutcome.IMPORTED
        )
    (tmp / "import-users" / "sam" / "loose.flac").write_bytes(_PART)
    with _import_job(c):
        c.app.state.user_file_watcher.on_file(tmp / "import-users" / "sam" / "loose.flac")
    admin_partial = _only_track(admin, "loose.flac")
    friend_partial = _only_track(friend, "loose.flac")

    # Preconditions: the partial import is wrong and so is the admin's warm.
    assert admin_partial.metadata.bitrate_kbps != admin_ref.metadata.bitrate_kbps
    warmed = default_cache.get(admin_partial.uuid_id, QUALITY)
    assert warmed is not None
    assert _encoded_seconds(warmed) < must(admin_ref.metadata.duration) - 1
    assert not default_cache.has(friend_partial.uuid_id, QUALITY)

    # The copy resumes into the moved library files.
    for track in (admin_partial, friend_partial):
        with open(track.file_path, "ab") as f:
            f.write(_REST)

    clock.now += SETTLE_WINDOW_S - 1
    c.app.state.settle_check.run_due()
    assert admin.get_track_by_uuid(admin_partial.uuid_id).metadata.bitrate_kbps == (
        admin_partial.metadata.bitrate_kbps
    ), "nothing happens before the settle window"

    clock.now += 2
    c.app.state.settle_check.run_due()

    for library, partial, ref in (
        (admin, admin_partial, admin_ref),
        (friend, friend_partial, friend_ref),
    ):
        fixed = library.get_track_by_uuid(partial.uuid_id)
        assert fixed.metadata.duration == ref.metadata.duration
        assert fixed.metadata.bitrate_kbps == ref.metadata.bitrate_kbps
        assert fixed.metadata.codec == ref.metadata.codec
        assert fixed.metadata.title == "Lucky"
        assert fixed.revision > partial.revision  # clients sync the correction

    rebuilt = default_cache.get(admin_partial.uuid_id, QUALITY)
    assert rebuilt is not None
    assert abs(_encoded_seconds(rebuilt) - must(admin_ref.metadata.duration)) < 0.2
    assert not default_cache.has(friend_partial.uuid_id, QUALITY)
    assert not any(friend_partial.uuid_id in p.name for p in default_cache.ctx.cache_dir.iterdir())

    # One more quiet window ends the check for every track.
    clock.now += SETTLE_WINDOW_S + 1
    c.app.state.settle_check.run_due()
    assert c.app.state.settle_check.pending() == []


def test_a_refresh_the_full_database_refused_is_handed_back_by_the_waiting_list(
    app: tuple[AppClient, int, ManualClock, Path], monkeypatch: pytest.MonkeyPatch
) -> None:
    """In the app: a refresh the database refused for a full disk waits on the
    application's list of waiting work, whose look hands it back to the check;
    the check's next pass refreshes the row. No audio tool runs: the probe is a
    fake, and so is the warm-up."""
    c, _, clock, tmp = app
    database = c.app.state.database
    admin = c.app.state.admin_user_id
    path = tmp / "partial.m4a"
    path.write_bytes(b"partial")
    track = Track(
        file_path=path,
        metadata=TrackMetaData(
            codec="aac",
            duration=1.0,
            bitrate_kbps=128.0,
            sample_rate_hz=44100,
            channels=2,
            title="Lucky",
            artist="Radiohead",
        ),
    )
    assert database.add_track(track, owner_id=admin)
    reread = TrackMetaData(
        codec="aac", duration=2.0, bitrate_kbps=256.0, sample_rate_hz=48000, channels=2
    )
    monkeypatch.setattr("app.services.settle_check.get_track_metadata", lambda p: reread)
    monkeypatch.setattr(c.app.state.encoder_coordinator, "warm_imported", lambda *a: None)
    real = database.refresh_track_audio_properties
    calls = []

    def refused_once(*args: object, **kwargs: object) -> int | None:
        calls.append(args)
        if len(calls) == 1:
            raise sqlite_error("database or disk is full")
        return real(*args, **kwargs)

    monkeypatch.setattr(database, "refresh_track_audio_properties", refused_once)
    check = c.app.state.settle_check
    check.schedule(track.uuid_id, admin, path, file_signature(path))
    with open(path, "ab") as f:
        f.write(b" more")

    clock.now += SETTLE_WINDOW_S
    check.run_due()
    assert len(calls) == 1
    assert check.pending() == [track.uuid_id]
    assert c.app.state.admin_library.get_track_by_uuid(track.uuid_id).metadata.duration == 1.0

    # The list's look, one interval after the refusal (on the same clock).
    clock.now += LOOK_INTERVAL_S
    c.app.state.waiting_work.pass_due(clock())
    check.run_due()
    assert len(calls) == 2
    assert c.app.state.admin_library.get_track_by_uuid(track.uuid_id).metadata.duration == 2.0


def test_a_track_deleted_during_the_window_is_skipped(
    app: tuple[AppClient, int, ManualClock, Path],
) -> None:
    c, _sam, clock, tmp = app
    (tmp / "import" / "loose.flac").write_bytes(_PART)
    with _import_job(c):
        assert (
            c.app.state.ingestor.ingest(
                tmp / "import" / "loose.flac", imported_dir=tmp / "import" / ".imported"
            )
            is ImportOutcome.IMPORTED
        )
    track = _only_track(c.app.state.admin_library, "loose.flac")
    with open(track.file_path, "ab") as f:
        f.write(_REST)
    assert delete_track(c.app.state.admin_library, track.uuid_id)

    clock.now += SETTLE_WINDOW_S + 1
    c.app.state.settle_check.run_due()

    assert c.app.state.admin_library.get_track_by_uuid(track.uuid_id) is None
    assert not c.app.state.default_cache.has(track.uuid_id, QUALITY)
    assert c.app.state.settle_check.pending() == []


def test_a_track_relocated_by_an_edit_during_the_window_is_skipped(
    app: tuple[AppClient, int, ManualClock, Path], monkeypatch: pytest.MonkeyPatch
) -> None:
    c, _sam, clock, tmp = app
    (tmp / "import" / "loose.flac").write_bytes(_PART)
    with _import_job(c):
        assert (
            c.app.state.ingestor.ingest(
                tmp / "import" / "loose.flac", imported_dir=tmp / "import" / ".imported"
            )
            is ImportOutcome.IMPORTED
        )
    track = _only_track(c.app.state.admin_library, "loose.flac")
    old_path = Path(track.file_path)
    # The row now points elsewhere (as after an edit that re-organized it),
    # while something still grows the old path.
    moved = old_path.with_name("elsewhere.flac")
    shutil.copy(old_path, moved)
    set_track_path(c, track.uuid_id, moved)
    with open(old_path, "ab") as f:
        f.write(_REST)
    refreshed = c.app.state.admin_library.get_track_by_uuid(track.uuid_id)

    clock.now += SETTLE_WINDOW_S + 1
    c.app.state.settle_check.run_due()

    after = c.app.state.admin_library.get_track_by_uuid(track.uuid_id)
    assert after.revision == refreshed.revision
    assert after.metadata.bitrate_kbps == track.metadata.bitrate_kbps
    assert c.app.state.settle_check.pending() == []
