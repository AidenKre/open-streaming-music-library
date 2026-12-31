"""A refusal of access by the file system on a path inside a user's library is
one sentence for the person and one operator line that names exactly what
failed: the user, the path inside the music folder (never an absolute path),
what the server tried and the system's own words. Each path is named once per
server start, and the memory of named paths is bounded."""

import errno
import logging
import os
from collections.abc import Callable
from pathlib import Path
from typing import NoReturn

import pytest

from app.core import permission_refusal
from app.core.permission_refusal import (
    CHANGE_FILE_HERE,
    ENTER_FOLDER,
    OPEN_FOR_READING,
    READ_DETAILS,
    NamedPaths,
    permission_refused_error,
    report_permission_refusal,
)
from app.library import Library
from app.models.track import Track
from app.services.encoder_coordinator import EncoderCoordinator, EncodeResult
from app.services.ffmpeg_runner import ToolOptions
from app.services.track_locks import TrackLocks
from tests.chmod_denial import without_access
from tests.refusal_words import CHANGE_FILE_WORDS
from tests.rows import must

DENIED = PermissionError(errno.EACCES, "Permission denied")


def _fresh(monkeypatch: pytest.MonkeyPatch, limit: int = 1000) -> None:
    monkeypatch.setattr(permission_refusal, "_named", NamedPaths(limit=limit))


def _lines(caplog: pytest.LogCaptureFixture) -> list[str]:
    return [r.getMessage() for r in caplog.records if r.name == "uvicorn.error"]


@pytest.mark.parametrize(
    "attempt, phrase",
    [
        (ENTER_FOLDER, "enter the folder"),
        (READ_DETAILS, "read the file's details"),
        (OPEN_FOR_READING, "open the file for reading"),
        (CHANGE_FILE_HERE, CHANGE_FILE_WORDS),
    ],
)
def test_the_line_names_the_user_the_path_inside_the_music_folder_what_was_tried_and_the_error(
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    tmp_path: Path,
    attempt: str,
    phrase: str,
) -> None:
    _fresh(monkeypatch)
    root = tmp_path / "music" / "u7"
    path = root / "Album" / "01 Song.flac"

    with caplog.at_level(logging.WARNING, logger="uvicorn.error"):
        report_permission_refusal(user_id=7, root=root, path=path, attempt=attempt, exc=DENIED)

    assert _lines(caplog) == [
        f'Permission refused for user 7 on "u7/Album/01 Song.flac" in the music folder: the server'
        f' tried to {phrase}, and the system answered "Permission denied".'
    ]
    assert str(tmp_path) not in _lines(caplog)[0]


def test_the_folder_itself_is_named_by_its_name_in_the_music_folder(
    monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture, tmp_path: Path
) -> None:
    _fresh(monkeypatch)
    root = tmp_path / "music" / "u7"

    with caplog.at_level(logging.WARNING, logger="uvicorn.error"):
        report_permission_refusal(user_id=7, root=root, path=root, attempt=ENTER_FOLDER, exc=DENIED)

    [line] = _lines(caplog)
    assert 'on "u7" in the music folder' in line


def test_a_path_is_named_once_per_start_whatever_was_tried(
    monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture, tmp_path: Path
) -> None:
    _fresh(monkeypatch)
    root = tmp_path / "music" / "u7"
    other_root = tmp_path / "music" / "u8"

    with caplog.at_level(logging.WARNING, logger="uvicorn.error"):
        for attempt in (READ_DETAILS, READ_DETAILS, OPEN_FOR_READING):
            report_permission_refusal(
                user_id=7, root=root, path=root / "a.flac", attempt=attempt, exc=DENIED
            )
        assert len(_lines(caplog)) == 1
        report_permission_refusal(
            user_id=7, root=root, path=root / "b.flac", attempt=READ_DETAILS, exc=DENIED
        )
        assert len(_lines(caplog)) == 2
        # The same name inside the music folder, met for another user, is its own path.
        report_permission_refusal(
            user_id=8, root=other_root, path=root / "a.flac", attempt=READ_DETAILS, exc=DENIED
        )

    lines = _lines(caplog)
    assert len(lines) == 3
    assert lines[2].startswith('Permission refused for user 8 on "u7/a.flac"')


def test_the_record_is_bounded_and_says_so_once(
    monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture, tmp_path: Path
) -> None:
    _fresh(monkeypatch, limit=2)
    root = tmp_path / "music" / "u7"

    with caplog.at_level(logging.WARNING, logger="uvicorn.error"):
        for name in ("a", "b", "c", "d"):
            report_permission_refusal(
                user_id=7, root=root, path=root / name, attempt=READ_DETAILS, exc=DENIED
            )
        lines = _lines(caplog)
        assert len(lines) == 3
        assert lines[0].startswith('Permission refused for user 7 on "u7/a"')
        assert lines[1].startswith('Permission refused for user 7 on "u7/b"')
        assert lines[2] == (
            "The server was refused permission on 2 paths since it started;"
            " further refused paths are not named until the next start."
        )
        caplog.clear()
        report_permission_refusal(
            user_id=7, root=root, path=root / "e", attempt=READ_DETAILS, exc=DENIED
        )

    assert _lines(caplog) == []


def test_a_control_character_in_a_name_cannot_break_the_line(
    monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture, tmp_path: Path
) -> None:
    _fresh(monkeypatch)
    root = tmp_path / "music" / "u7"

    with caplog.at_level(logging.WARNING, logger="uvicorn.error"):
        report_permission_refusal(
            user_id=7, root=root, path=root / "a\nb\x7f.flac", attempt=OPEN_FOR_READING, exc=DENIED
        )

    [line] = _lines(caplog)
    assert 'on "u7/a\\nb\\x7f.flac" in the music folder' in line
    assert "\n" not in line


def test_a_line_separator_or_a_direction_mark_in_a_name_is_written_escaped(
    monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture, tmp_path: Path
) -> None:
    _fresh(monkeypatch)
    root = tmp_path / "music" / "u7"
    name = "a\u2028b\u202ec\nd.flac"

    with caplog.at_level(logging.WARNING, logger="uvicorn.error"):
        report_permission_refusal(
            user_id=7, root=root, path=root / name, attempt=READ_DETAILS, exc=DENIED
        )

    [line] = _lines(caplog)
    assert 'on "u7/a\\u2028b\\u202ec\\nd.flac" in the music folder' in line


def test_a_path_outside_the_music_folder_is_never_shown(
    monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture, tmp_path: Path
) -> None:
    _fresh(monkeypatch)
    root = tmp_path / "music" / "u7"

    with caplog.at_level(logging.WARNING, logger="uvicorn.error"):
        report_permission_refusal(
            user_id=7,
            root=root,
            path=tmp_path / "elsewhere" / "x.flac",
            attempt=OPEN_FOR_READING,
            exc=DENIED,
        )

    [line] = _lines(caplog)
    assert 'on "(a path outside the music folder)" in the music folder' in line
    assert str(tmp_path) not in line


def test_the_error_text_falls_back_to_the_errno_text_then_the_type(
    monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture, tmp_path: Path
) -> None:
    _fresh(monkeypatch)
    root = tmp_path / "music" / "u7"

    with caplog.at_level(logging.WARNING, logger="uvicorn.error"):
        report_permission_refusal(
            user_id=7,
            root=root,
            path=root / "a",
            attempt=READ_DETAILS,
            exc=PermissionError(errno.EPERM, None),
        )
        report_permission_refusal(
            user_id=7, root=root, path=root / "b", attempt=READ_DETAILS, exc=PermissionError()
        )

    first, second = _lines(caplog)
    assert first.endswith(f'and the system answered "{os.strerror(errno.EPERM)}".')
    assert second.endswith('and the system answered "PermissionError".')


def test_a_refusal_is_found_in_the_cause_chain_and_only_a_refusal() -> None:
    find = permission_refusal.permission_refusal
    eacces = PermissionError(errno.EACCES, "Permission denied")
    eperm = PermissionError(errno.EPERM, "Operation not permitted")
    assert find(eacces) is eacces
    assert find(eperm) is eperm

    caused = RuntimeError("wrapped")
    caused.__cause__ = eacces
    assert find(caused) is eacces
    during = RuntimeError("while handling")
    during.__context__ = eperm
    assert find(during) is eperm

    assert find(OSError(errno.EIO, "x")) is None
    assert find(FileNotFoundError()) is None
    first, second = RuntimeError("one"), RuntimeError("two")
    first.__cause__, second.__cause__ = second, first
    assert find(first) is None


def test_the_answer_is_the_sentence_and_final() -> None:
    error = permission_refused_error(503, "track_file_unreadable")

    assert error.status_code == 503
    assert error.detail == {
        "error": "track_file_unreadable",
        "message": "The server doesn't have permission to read this music. The server's admin"
        " needs to fix it.",
        "retryable": False,
    }


def test_folder_entry_refusal_is_the_refusal_or_none(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    from app.library import folder_entry_refusal

    root = tmp_path / "music" / "u7"
    root.mkdir(parents=True)
    probe = os.path.join(os.fspath(root), ".")
    real_lstat: Callable[..., os.stat_result] = os.lstat
    fault: dict[str, OSError] = {}

    def lstat(path: str | os.PathLike[str], *args: object, **kwargs: object) -> os.stat_result:
        if os.fspath(path) == probe and "error" in fault:
            raise fault["error"]
        return real_lstat(path, *args, **kwargs)

    monkeypatch.setattr(os, "lstat", lstat)

    assert folder_entry_refusal(root) is None
    refused = PermissionError(errno.EACCES, "Permission denied")
    fault["error"] = refused
    assert folder_entry_refusal(root) is refused
    for other in (
        NotADirectoryError(errno.ENOTDIR, "Not a directory"),
        OSError(errno.EIO, "Input/output error"),
        FileNotFoundError(errno.ENOENT, "No such file or directory"),
    ):
        fault["error"] = other
        assert folder_entry_refusal(root) is None, other


# ── a file the server may not open ──────────────────────────────────────────
# A file at mode 000 inside a folder the server may enter passes every look at
# its details; only an open for reading meets the refusal a tool would meet.


def _song(tmp_path: Path, name: str = "song.flac") -> Path:
    song = tmp_path / name
    song.write_bytes(b"not really flac")
    return song


def test_a_file_the_server_may_not_open_answers_its_refusal(tmp_path: Path) -> None:
    song = _song(tmp_path)

    assert permission_refusal.read_refusal(song) is None
    with without_access(song):
        refused = permission_refusal.read_refusal(song)

    assert isinstance(refused, PermissionError)
    assert refused.errno in (errno.EACCES, errno.EPERM)


def test_a_missing_file_or_another_fault_is_not_a_refusal(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    song = _song(tmp_path)
    real_open: Callable[..., int] = os.open

    def failing(path: Path, *args: object, **kwargs: object) -> int:
        if os.fspath(path) == os.fspath(song):
            raise OSError(errno.EIO, "Input/output error")
        return real_open(path, *args, **kwargs)

    assert permission_refusal.read_refusal(tmp_path / "gone.flac") is None
    monkeypatch.setattr(os, "open", failing)
    assert permission_refusal.read_refusal(song) is None


def test_the_look_closes_what_it_opened_and_never_waits_on_a_pipe(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    pipe = tmp_path / "pipe.flac"
    os.mkfifo(pipe)
    real_open: Callable[..., int] = os.open
    real_close: Callable[[int], None] = os.close
    opened: list[tuple[int, int]] = []
    closed: list[int] = []

    def recording_open(path: Path, flags: int, *args: object, **kwargs: object) -> int:
        fd = real_open(path, flags, *args, **kwargs)
        opened.append((fd, flags))
        return fd

    def recording_close(fd: int) -> None:
        closed.append(fd)
        real_close(fd)

    monkeypatch.setattr(os, "open", recording_open)
    monkeypatch.setattr(os, "close", recording_close)

    # With nobody writing to it, an open that may block would never return.
    assert permission_refusal.read_refusal(pipe) is None

    assert [fd for fd, _ in opened] == closed
    [(_, flags)] = opened
    assert flags & os.O_NONBLOCK
    assert flags & (os.O_WRONLY | os.O_RDWR) == 0


def _recording_coordinator(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> tuple[EncoderCoordinator, list[tuple[str, Path]]]:
    from app.services import encoder_coordinator as encoder_module
    from app.services.encoded_cache import EncodedCache, EncodedCacheContext
    from app.services.encoder_coordinator import EncoderCoordinator

    started: list[tuple[str, Path]] = []

    def probe(path: Path, *args: object, **kwargs: object) -> int:
        started.append(("probe", path))
        return 900

    def transcode(src: Path, dst: Path, bitrate: int, options: ToolOptions) -> bool:
        started.append(("transcode", src))
        dst.parent.mkdir(parents=True, exist_ok=True)
        dst.write_bytes(b"encoded" * 10)
        return True

    monkeypatch.setattr(encoder_module, "get_audio_bitrate_kbps", probe)
    cache = EncodedCache(
        ctx=EncodedCacheContext(cache_dir=tmp_path / "cache", max_size_bytes=10 * 1024 * 1024)
    )
    coordinator = EncoderCoordinator(
        cache=cache, source_lookup=lambda uuid_id: None, workers=1, transcode_fn=transcode
    )
    return coordinator, started


def _encode(
    coordinator: EncoderCoordinator, song: Path, quality: str = "192", hint: int | None = None
) -> EncodeResult | None:
    from app.services.encoder_coordinator import EncodeCause, SourceAudio
    from app.services.ffmpeg_runner import ToolLane

    return coordinator.encode_for_stream(
        "a",
        quality,
        source_audio=SourceAudio(None, hint),
        source_path=song,
        owner_id=1,
        cause=EncodeCause.STREAM,
        held=ToolLane.PLAYBACK,
    )


@pytest.mark.parametrize("hint", [None, 900])
def test_an_encode_of_a_file_the_server_may_not_open_starts_no_tool(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, hint: int | None
) -> None:
    from app.services.encoder_coordinator import SourceRefused, SourceUnavailable

    coordinator, started = _recording_coordinator(tmp_path, monkeypatch)
    song = _song(tmp_path)

    with without_access(song), pytest.raises(SourceRefused) as raised:
        _encode(coordinator, song, hint=hint)

    assert started == []
    assert not isinstance(raised.value, SourceUnavailable)
    assert isinstance(raised.value.error, PermissionError)
    assert raised.value.__cause__ is raised.value.error


def test_a_cache_hit_and_direct_play_of_a_file_the_server_may_not_open_make_no_new_look(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    coordinator, started = _recording_coordinator(tmp_path, monkeypatch)
    song = _song(tmp_path)
    first = must(_encode(coordinator, song, hint=900))
    assert first.transcoded and started == [("transcode", song)]
    from app.services import encoder_coordinator as encoder_module

    looks: list[Path] = []
    monkeypatch.setattr(encoder_module, "read_refusal", looks.append)

    with without_access(song):
        cached = must(_encode(coordinator, song, hint=900))
        direct = must(_encode(coordinator, song, quality="original", hint=900))
        passthrough = must(_encode(coordinator, song, quality="320", hint=256))

    assert cached.path == first.path and cached.transcoded
    assert direct.path == song and not direct.transcoded
    assert passthrough.path == song and not passthrough.transcoded
    assert started == [("transcode", song)]
    assert looks == []


# ── the operator reads one line per refused path ────────────────────────────


def _warnings(caplog: pytest.LogCaptureFixture) -> list[str]:
    return [r.getMessage() for r in caplog.records if r.levelno >= logging.WARNING]


def test_two_paths_that_differ_only_by_a_control_character_are_two_entries(
    monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture, tmp_path: Path
) -> None:
    _fresh(monkeypatch)
    root = tmp_path / "music" / "u7"

    with caplog.at_level(logging.WARNING, logger="uvicorn.error"):
        for name in ("a\nb", "a?b", "a\nb", "a?b"):
            report_permission_refusal(
                user_id=7, root=root, path=root / name, attempt=READ_DETAILS, exc=DENIED
            )

    lines = _lines(caplog)
    assert len(lines) == 2
    assert [line.split('"')[1] for line in lines] == ["u7/a\\nb", "u7/a?b"]
    assert all("\n" not in line for line in lines)


def test_each_admitted_path_counts_once_toward_the_bound_whatever_its_display(
    monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture, tmp_path: Path
) -> None:
    import threading

    _fresh(monkeypatch, limit=3)
    root = tmp_path / "music" / "u7"
    names = ["a\nb", "a?b", "c", "d", "e"]
    barrier = threading.Barrier(2)

    def report(name: str) -> None:
        barrier.wait(timeout=10)
        report_permission_refusal(
            user_id=7, root=root, path=root / name, attempt=READ_DETAILS, exc=DENIED
        )

    with caplog.at_level(logging.WARNING, logger="uvicorn.error"):
        for name in names:
            threads = [threading.Thread(target=report, args=(name,)) for _ in range(2)]
            for thread in threads:
                thread.start()
            for thread in threads:
                thread.join(timeout=10)
            barrier.reset()

    lines = _lines(caplog)
    assert len(lines) == 4
    assert [line for line in lines if line.startswith("Permission refused")] == lines[:3]
    assert lines[3] == (
        "The server was refused permission on 3 paths since it started;"
        " further refused paths are not named until the next start."
    )
    assert [line.split('"')[1] for line in lines[:3]] == ["u7/a\\nb", "u7/a?b", "u7/c"]
    assert str(tmp_path) not in "".join(lines)


def _owner_with_track(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> tuple[Library, Track, EncoderCoordinator]:
    import tests.conversion_fixtures as conv
    from app.library import Library

    db = conv._db(tmp_path)
    root = tmp_path / "music" / "u1"
    song = root / "Album" / "song.flac"
    song.parent.mkdir(parents=True)
    song.write_bytes(b"not really flac")
    track = conv._add_track(db, song, codec="flac")
    library = Library(db, db.owner_id, root=root)
    coordinator, _ = _recording_coordinator(tmp_path, monkeypatch)
    return library, track, coordinator


def test_the_same_refused_open_twice_writes_one_warning_in_all(
    monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture, tmp_path: Path
) -> None:
    from app.services import track_source

    _fresh(monkeypatch)
    library, track, coordinator = _owner_with_track(tmp_path, monkeypatch)

    def refused(path: Path) -> NoReturn:
        raise PermissionError(errno.EACCES, "Permission denied")

    monkeypatch.setattr(track_source, "_open_source", refused)

    with caplog.at_level(logging.WARNING):
        for _ in range(2):
            with pytest.raises(track_source.StreamFileRefused):
                track_source.open_track_source(
                    library,
                    track.uuid_id,
                    "original",
                    coordinator=coordinator,
                    track_locks=TrackLocks(),
                )

    [line] = _warnings(caplog)
    assert line.startswith("Permission refused for user")
    assert '"u1/Album/song.flac"' in line


def test_an_open_that_fails_for_another_reason_keeps_its_own_warning(
    monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture, tmp_path: Path
) -> None:
    from app.services import track_source

    _fresh(monkeypatch)
    library, track, coordinator = _owner_with_track(tmp_path, monkeypatch)

    def failing(path: Path) -> NoReturn:
        raise OSError(errno.EIO, "Input/output error")

    monkeypatch.setattr(track_source, "_open_source", failing)

    with caplog.at_level(logging.WARNING), pytest.raises(track_source.TrackSourceError):
        track_source.open_track_source(
            library,
            track.uuid_id,
            "original",
            coordinator=coordinator,
            track_locks=TrackLocks(),
        )

    assert _warnings(caplog) == ["track file could not be opened: OSError"]


def test_the_same_refused_swap_twice_writes_one_warning_in_all(
    monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture, tmp_path: Path
) -> None:
    from app.services import conversion as conversion_module
    from tests.conversion_fixtures import _add_track, _lib, _make_orchestrator, _run_submitted
    from tests.conversion_stand_ins import install_conversion_tools, write_master

    _fresh(monkeypatch)
    db, orch, coordinator = _make_orchestrator(tmp_path)
    install_conversion_tools(monkeypatch, orch)
    source = tmp_path / "owner" / "song.mp3"
    write_master(source, "mp3_192")
    track = _add_track(db, source, codec="mp3", bitrate_kbps=192.0)
    real_replace: Callable[..., None] = os.replace
    refusals: list[Path] = []

    def replace(src: Path, dst: Path, *args: object, **kwargs: object) -> None:
        if ".tagged." in str(src):
            refusals.append(src)
            raise PermissionError(errno.EACCES, "Permission denied")
        return real_replace(src, dst, *args, **kwargs)

    monkeypatch.setattr(conversion_module.os, "replace", replace)

    with caplog.at_level(logging.WARNING):
        for _ in range(2):
            current = must(db.get_track_by_uuid(track.uuid_id))
            job_id = orch.enqueue(_lib(orch), track.uuid_id, "mp3", 128, current.revision)
            _run_submitted(coordinator)
            assert must(db.get_conversion_job(job_id))["status"] == "failed"

    assert len(refusals) == 2
    [line] = _warnings(caplog)
    assert line.startswith("Permission refused for user")
    assert '"owner/song.mp3"' in line


def test_a_swap_that_fails_for_another_reason_keeps_its_own_warning(
    monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture, tmp_path: Path
) -> None:
    from app.services import conversion as conversion_module
    from tests.conversion_fixtures import _add_track, _lib, _make_orchestrator, _run_submitted
    from tests.conversion_stand_ins import install_conversion_tools, write_master

    _fresh(monkeypatch)
    db, orch, coordinator = _make_orchestrator(tmp_path)
    install_conversion_tools(monkeypatch, orch)
    source = tmp_path / "owner" / "song.mp3"
    write_master(source, "mp3_192")
    track = _add_track(db, source, codec="mp3", bitrate_kbps=192.0)
    real_replace: Callable[..., None] = os.replace

    def replace(src: Path, dst: Path, *args: object, **kwargs: object) -> None:
        if ".tagged." in str(src):
            raise OSError(errno.EIO, "Input/output error")
        return real_replace(src, dst, *args, **kwargs)

    monkeypatch.setattr(conversion_module.os, "replace", replace)
    orch.enqueue(_lib(orch), track.uuid_id, "mp3", 128, track.revision)

    with caplog.at_level(logging.WARNING):
        _run_submitted(coordinator)

    assert [m for m in _warnings(caplog) if "could not replace" in m] == [
        f"conversion of {track.uuid_id}: the converted file could not replace the original"
        " (OSError)"
    ]
