"""Every tool process a server start runs names the start-up lane.

The rule (``ffmpeg_runner.require_held``) is switched on before the server
starts, so a start-up tool call without a slot or a lane would be refused and
fail the start. A recording runner shows which lane each call carried: the
version probes, the encoder probe, the process listing, the recovery of an
interrupted edit and of an interrupted import, a file registered where it lies,
and the cover-art backfill.

No tool runs: each start is answered with what the real tools printed once for
these files (``fixtures/startup_lane_answers.json``), and the rule's own tests
run the real runner over a stand-in child that has already exited."""

import base64
import json
import os
import subprocess
import sys
from collections.abc import Callable
from pathlib import Path
from types import SimpleNamespace
from typing import NoReturn

import pytest
from fastapi.testclient import TestClient

from app.database.track_writes import JournalRow
from app.models.track import Track
from app.services import audio_identity, ffmpeg_runner, upload_validation
from app.services.ffmpeg_runner import CaptureResult, ToolLane, ToolNotHeld, ToolOptions
from app.services.file_watcher import FileWatcher
from app.services.settle_check import Refresh, SettleCheck
from app.services.transcoder import probe_available_encoders as REAL_PROBE
from tests.conftest import ConfigureApp, OpenAppClient
from tests.identity_worker_fixtures import sql
from tests.rows import track_of
from tests.tool_call_capture import tool_call
from tests.upload_commit_fixtures import library_root
from tests.upload_publish_fixtures import prepared_commit

# What ffmpeg 9.1, ffprobe and fpcalc 1.6.2 printed once for these files (an
# AAC sine of 0.3 s, with or without a 16x16 cover; an invalid FLAC); a
# metadata answer's ``{path}`` is the probed file.
ANSWERS = json.loads((Path(__file__).parent / "fixtures" / "startup_lane_answers.json").read_text())
# The cached ``ffmpeg -version`` answer of a start that is not under test.
SEED_VERSIONS = "ffmpeg 9.1"

ENV = {
    "MUSIC_LIBRARY_DIR": "music",
    "APP_DATA_DIR": "data",
    "IMPORT_DIR": "import",
    "USER_IMPORT_DIR": "import-users",
}


def _track(path: Path, content: bytes, *, art: bool = False) -> Track:
    """A track at ``path`` whose file holds only ``content``."""
    return track_of(
        path,
        "T",
        artist="Art",
        album=None,
        write=content,
        codec="aac",
        duration=0.3,
        bitrate_kbps=128.0,
        sample_rate_hz=44100,
        channels=2,
        track_number=None,
        disc_number=None,
        has_album_art=art,
    )


def _answers(
    files: dict[str, dict[str, str | bool]], *, fpcalc: Path | None = None
) -> Callable[[list[str]], CaptureResult]:
    """The recorded answer to a tool start. ``files`` maps each file's path to
    its answers by kind (``metadata``, ``streams``, ``hash``, ``picture``); a
    start without a recorded answer fails the test instead of running a tool."""

    def ok(stdout: str | bytes) -> CaptureResult:
        return CaptureResult(
            returncode=0, stdout=stdout.encode() if isinstance(stdout, str) else stdout, stderr=""
        )

    def answer(cmd: list[str]) -> CaptureResult:
        if cmd == ["ffmpeg", "-version"]:
            return ok(ANSWERS["ffmpeg_version"])
        if fpcalc is not None and cmd == [str(fpcalc), "-version"]:
            return ok(ANSWERS["fpcalc_version"])
        if cmd[:3] == ["ffmpeg", "-hide_banner", "-encoders"]:
            return ok(ANSWERS["encoders"])
        if cmd[0] == "ps":
            return ok("")
        paths = [arg for arg in cmd if arg in files]
        if len(paths) == 1:
            path, known = paths[0], files[paths[0]]
            if cmd[0] == "ffprobe" and "-show_format" in cmd and "metadata" in known:
                return ok(ANSWERS["metadata"][known["metadata"]].replace("{path}", path))
            if cmd[0] == "ffprobe" and "-show_entries" in cmd and "streams" in known:
                return ok(ANSWERS["streams"][known["streams"]])
            if cmd[0] == "ffmpeg" and "hash" in cmd and "hash" in known:
                return ok(ANSWERS["hashes"][known["hash"]])
            if cmd[0] == "ffmpeg" and "-an" in cmd and known.get("picture"):
                return ok(base64.b64decode(ANSWERS["picture_base64"]))
        raise AssertionError(f"no recorded answer for {cmd}")

    return answer


def _record_tool_starts(
    monkeypatch: pytest.MonkeyPatch, answer: Callable[[list[str]], CaptureResult]
) -> list[tuple[list[str], object]]:
    """Stand in for ``run_capture`` and ``run_ffmpeg`` wherever ``app`` imported
    them (and for ``probe_upload``'s default runner): each start is bound to the
    real runner's signature, recorded as ``(command, held)`` and answered by
    ``answer(command)``."""
    starts = []

    def recording(real: Callable[..., object]) -> Callable[..., CaptureResult]:
        def run(*args: object, **kwargs: object) -> CaptureResult:
            call = tool_call(real, *args, **kwargs)
            cmd = [str(arg) for arg in call["cmd"]]
            starts.append((cmd, call["held"]))
            return answer(cmd)

        return run

    originals = {name: getattr(ffmpeg_runner, name) for name in ("run_capture", "run_ffmpeg")}
    for module in list(sys.modules.values()):
        if not getattr(module, "__name__", "").startswith("app."):
            continue
        for name, original in originals.items():
            if getattr(module, name, None) is original:
                monkeypatch.setattr(module, name, recording(original))
    monkeypatch.setitem(
        upload_validation.probe_upload.__kwdefaults__, "run", recording(originals["run_capture"])
    )
    return starts


def _starts_on(
    starts: list[tuple[list[str], object]],
    path: Path,
    *,
    tool: str | None = None,
    flag: str | None = None,
) -> list[object]:
    return [
        held
        for cmd, held in starts
        if str(path) in cmd and (tool is None or cmd[0] == tool) and (flag is None or flag in cmd)
    ]


def test_every_start_up_tool_call_names_the_startup_lane(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    open_app_client: OpenAppClient,
    configure_app: ConfigureApp,
) -> None:
    monkeypatch.chdir(tmp_path)
    # An executable file at the configured path, so the start asks it its
    # version; the recorded answer replies.
    fpcalc = tmp_path / "fpcalc"
    fpcalc.write_bytes(b"fpcalc stand-in\n")
    fpcalc.chmod(0o755)
    env = {**ENV, "AUDIO_FINGERPRINT_BACKEND": "fpcalc", "FPCALC_PATH": str(fpcalc)}
    music = tmp_path / "music"
    edited = music / "admin" / "Art" / "song.m4a"
    leftover = music / "admin" / "Art" / "other.m4a"
    uncovered = music / "admin" / "Cover" / "cover.m4a"
    final = None

    def answer(cmd: list[str]) -> CaptureResult:
        return _answers(
            {
                str(edited): {"metadata": "plain", "streams": "aac", "hash": "edited"},
                str(leftover): {
                    "metadata": "with_art",
                    "streams": "aac",
                    "hash": "leftover",
                    "picture": True,
                },
                str(uncovered): {"picture": True},
                str(final): {"streams": "invalid_flac"},
            },
            fpcalc=fpcalc,
        )(cmd)

    starts = _record_tool_starts(monkeypatch, answer)

    # A first start builds the state a crash leaves behind.
    monkeypatch.setattr(audio_identity, "_tool_versions_cache", SEED_VERSIONS)
    with open_app_client(env=ENV, encoders=()) as client:
        database = client.app.state.database
        library = client.app.state.admin_library
        track = _track(edited, b"edited audio")
        leftover.write_bytes(b"leftover audio with a cover")
        assert library.add_track(track)
        assert library.add_track(_track(uncovered, b"uncovered audio with a cover", art=True))
        # An interrupted edit: the track's file is in place and another file of
        # other audio lies at the path the edit was moving it to.
        database.insert_journal_entries(
            [JournalRow("relocate", track.uuid_id, str(edited), str(leftover), None)],
            owner_id=library.owner_id,
        )
        # An interrupted import: its final file is in the library, its staged
        # work file is gone, and its digest is to be checked.
        commit = prepared_commit(database, music, owner_id=library.owner_id)
        final = library_root(database, music, commit["owner_id"]) / "Final" / "final.flac"
        final.parent.mkdir(parents=True, exist_ok=True)
        final.write_bytes(b"audio-A")
        sql(
            database,
            "UPDATE upload_commit_journal SET final_path = ?, digest_check = 'verified',"
            " final_metadata = json_set(final_metadata, '$.codec', 'flac')"
            " WHERE owner_id = ? AND operation_uuid = ?",
            (str(final), commit["owner_id"], commit["op"]),
        )

    # The second start runs under the rule, with the real probes and the real
    # process listing (the ``ps`` branch: no process tree to read).
    assert starts == [], "the first start ran a tool"
    monkeypatch.setattr(ffmpeg_runner, "_PROC_ROOT", tmp_path / "no-proc")
    monkeypatch.setattr(audio_identity, "_tool_versions_cache", None)
    main = configure_app(env=env, real_process_list=True)
    monkeypatch.setattr(main, "probe_available_encoders", REAL_PROBE)
    ffmpeg_runner.require_held(True)

    with TestClient(main.app):
        pass

    assert starts, "no tool started"
    assert all(held is ToolLane.STARTUP for _, held in starts)
    assert any(cmd[:2] == ["ffmpeg", "-version"] for cmd, _ in starts)
    assert any(cmd[:2] == [str(fpcalc), "-version"] for cmd, _ in starts)
    assert any(cmd[:3] == ["ffmpeg", "-hide_banner", "-encoders"] for cmd, _ in starts)
    assert any(cmd[0] == "ps" for cmd, _ in starts)
    # The edit's recovery reads the leftover: a probe, a hash, and the art of the
    # file that then becomes a track where it lies.
    assert _starts_on(starts, leftover, tool="ffprobe")
    assert _starts_on(starts, leftover, tool="ffmpeg", flag="-an")
    assert len(_starts_on(starts, leftover, tool="ffmpeg")) >= 2
    # The import's digest check of its final file.
    assert _starts_on(starts, final)
    # The backfill's extraction of a cover.
    assert _starts_on(starts, uncovered, tool="ffmpeg", flag="-an")


def test_a_settle_refresh_in_a_started_server_probes_under_its_bulk_slot(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, open_app_client: OpenAppClient
) -> None:
    """The settle check runs after start-up, outside the start-up lane: with
    the rule on, its probe runs under the slot the refresh takes."""
    # The test drives the check itself; no watcher observes the folders.
    monkeypatch.setattr(SettleCheck, "start", lambda self: None)
    monkeypatch.setattr(FileWatcher, "start_file_watcher", lambda self: None)

    song = tmp_path / "music" / "admin" / "Art" / "settle.m4a"
    starts = _record_tool_starts(monkeypatch, _answers({str(song): {"metadata": "plain"}}))
    monkeypatch.setattr(audio_identity, "_tool_versions_cache", SEED_VERSIONS)

    with open_app_client(env={"ENABLE_FILE_WATCHER": "true"}, encoders=()) as client:
        library = client.app.state.admin_library
        track = _track(song, b"settled audio")
        assert library.add_track(track)
        assert starts == [], "the start ran a tool"
        ffmpeg_runner.require_held(True)

        assert (
            client.app.state.settle_check._refresh(track.uuid_id, library.owner_id, song)
            is Refresh.KEEP_CHECKING
        )

    held = _starts_on(starts, song, tool="ffprobe")
    assert held, "the refresh did not probe"
    assert all(getattr(h, "source", None) == "settle_check" for h in held)


class _ExitedChild:
    """A child that has already exited 0: both pipes at end of file."""

    def __init__(self) -> None:
        self.stdout = self.stderr = None
        pipes = []
        try:
            for _ in range(2):
                read, write = os.pipe()
                try:
                    os.close(write)
                    # Reason: the stand-in hands out open pipes, as Popen does
                    pipes.append(open(read, "rb", buffering=0))  # noqa: SIM115
                except BaseException:
                    os.close(read)
                    raise
        except BaseException:
            for pipe in pipes:
                pipe.close()
            raise
        self.stdout, self.stderr = pipes
        self.returncode = 0

    def poll(self) -> int:
        return self.returncode

    def wait(self, timeout: float | None = None) -> int:
        return self.returncode


def _start(held: ToolLane | None, children: list[list[str]]) -> CaptureResult:
    """One tool start under ``held`` through the real runner; the child it
    makes is an ``_ExitedChild``, noted in ``children``, on a clock that stands still."""

    def popen(argv: list[str], **kwargs: object) -> _ExitedChild:
        child = _ExitedChild()
        children.append(argv)
        return child

    with pytest.MonkeyPatch.context() as patch:
        patch.setattr(
            ffmpeg_runner, "subprocess", SimpleNamespace(**{**vars(subprocess), "Popen": popen})
        )
        patch.setattr(ffmpeg_runner, "time", SimpleNamespace(monotonic=lambda: 0.0))
        return ffmpeg_runner.run_capture(
            [sys.executable, "-c", "pass"],
            timeout_s=30,
            max_stdout_bytes=1024,
            options=ToolOptions(held=held),
        )


def _rule_off_and_lane_open() -> None:
    # The switch off: a start without a slot or lane runs; the lane open: a
    # start on it runs, also once the switch is on again.
    children = []
    assert _start(None, children).returncode == 0
    assert _start(ToolLane.STARTUP, children).returncode == 0
    ffmpeg_runner.require_held(True)
    assert _start(ToolLane.STARTUP, children).returncode == 0
    assert len(children) == 3


def test_a_server_started_has_the_switch_on_and_the_startup_lane_closed(
    configure_app: ConfigureApp, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(audio_identity, "_tool_versions_cache", SEED_VERSIONS)
    main = configure_app(encoders=())
    children = []

    with TestClient(main.app):
        with pytest.raises(ToolNotHeld):
            _start(None, children)
        with pytest.raises(ToolNotHeld):
            _start(ToolLane.STARTUP, children)
        assert children == []
        assert _start(ToolLane.PLAYBACK, children).returncode == 0
        assert len(children) == 1


def test_a_server_started_and_stopped_leaves_the_switch_off_and_the_lane_open(
    configure_app: ConfigureApp, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(audio_identity, "_tool_versions_cache", SEED_VERSIONS)
    main = configure_app(encoders=())

    with TestClient(main.app):
        pass

    _rule_off_and_lane_open()


def test_a_start_up_that_fails_part_way_leaves_the_switch_off_and_the_lane_open(
    configure_app: ConfigureApp, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(audio_identity, "_tool_versions_cache", SEED_VERSIONS)
    main = configure_app(encoders=())

    def fails(*args: object, **kwargs: object) -> NoReturn:
        raise RuntimeError("a start-up step failed")

    monkeypatch.setattr(main, "_build_matching_helper", fails)

    with pytest.raises(RuntimeError, match="a start-up step failed"), TestClient(main.app):
        pass

    _rule_off_and_lane_open()
