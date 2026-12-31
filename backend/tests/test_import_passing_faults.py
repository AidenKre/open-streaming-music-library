"""An import that meets a fault that may pass waits for its next try with nothing moved,
and the operator's line says what stopped it."""

import dataclasses
import errno
import logging
import os
from pathlib import Path
from unittest.mock import Mock, patch

import pytest

from app.services import cover_art_manager, organizer
from app.services.file_ops import MoveResult, OpenedSource
from app.services.import_outcome import ImportOutcome
from app.services.metadata import CoverArtTooLarge
from tests.name_clash_rig import META, ImportRig

OPERATOR = "uvicorn.error"
PICTURE = (Path(__file__).parent / "fixtures" / "attached-picture.jpg").read_bytes()


@pytest.fixture
def rig(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> ImportRig:
    return ImportRig(tmp_path, monkeypatch)


def _operator_lines(caplog: pytest.LogCaptureFixture) -> list[str]:
    return [r.getMessage() for r in caplog.records if r.name == OPERATOR]


@pytest.mark.parametrize("fault", ["killed", "timeout", RuntimeError("boom")])
def test_a_song_whose_sound_cannot_be_read_now_waits_and_is_then_found_to_be_a_duplicate(
    rig: ImportRig, caplog: pytest.LogCaptureFixture, fault: str | Exception
) -> None:
    caplog.set_level(logging.INFO)
    rig.seed_track("song.flac", b"one|tags")
    dropped = rig.import_folder / "song.flac"
    rig.failures[dropped] = fault

    assert rig.drop("song.flac", b"one|changed tags") is ImportOutcome.TOOL_UNAVAILABLE
    assert rig.waiting() == ["song.flac"]
    assert rig.names() == rig.track_names() == ["song.flac"]
    assert "import deferred: the audio of the new file cannot be read now" in caplog.messages

    del rig.failures[dropped]
    assert rig.look_at(dropped) is ImportOutcome.DUPLICATE
    assert rig.names() == rig.track_names() == ["song.flac"]


def test_a_song_met_by_the_servers_stop_waits_when_its_name_is_taken(rig: ImportRig) -> None:
    rig.seed_track("song.flac", b"one|tags")
    rig.organizer.ctx = dataclasses.replace(rig.organizer.ctx, should_stop=Mock(return_value=True))

    assert rig.drop("song.flac", b"one|changed tags") is ImportOutcome.STOPPED

    assert rig.waiting() == ["song.flac"]
    assert rig.names() == ["song.flac"]


@pytest.mark.parametrize("for_good", ["decode_error", ("unsupported", None)])
def test_only_a_taken_name_and_a_fault_that_may_pass_make_a_song_wait(
    rig: ImportRig, for_good: str | tuple[str, None]
) -> None:
    rig.seed_track("song.flac", b"one|tags")
    dropped = rig.import_folder / "song.flac"
    rig.failures[dropped] = "timeout"
    assert rig.drop("song.flac", b"one|changed tags") is ImportOutcome.TOOL_UNAVAILABLE

    rig.failures[rig.import_folder / "free.flac"] = "timeout"
    assert rig.drop("free.flac", b"two|tags") is ImportOutcome.IMPORTED
    assert rig.names() == ["free.flac", "song.flac"]

    rig.failures[dropped] = for_good
    assert rig.look_at(dropped) is ImportOutcome.IMPORTED
    assert rig.names() == ["free.flac", "song (2).flac", "song.flac"]


def test_the_very_same_bytes_need_no_wait_for_the_sound(rig: ImportRig) -> None:
    rig.seed_track("song.flac", b"two|tags")
    rig.seed_track("song (2).flac", b"one|tags")
    rig.failures[rig.import_folder / "song.flac"] = "timeout"

    assert rig.drop("song.flac", b"one|changed tags") is ImportOutcome.TOOL_UNAVAILABLE
    assert rig.drop("song.flac", b"one|tags") is ImportOutcome.DUPLICATE


@pytest.mark.parametrize("error", [errno.EACCES, errno.EIO])
def test_a_song_waits_while_the_folder_it_goes_to_cannot_be_listed(
    rig: ImportRig,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    error: int,
) -> None:
    rig.seed_track("song.flac", b"two|tags")
    (rig.folder / "song (3).flac").write_bytes(b"one|a file without a track")
    list_folder = os.listdir

    def listdir(path: str | os.PathLike[str] = ".") -> list[str]:
        if Path(path) == rig.folder:
            raise OSError(error, os.strerror(error))
        return list_folder(path)

    with monkeypatch.context() as unlisted:
        unlisted.setattr(os, "listdir", listdir)
        assert rig.drop("song.flac", b"one|tags") is ImportOutcome.TOOL_UNAVAILABLE
    assert _operator_lines(caplog) == [
        f'import deferred: "Artist/Album" cannot be listed: {os.strerror(error)}'
    ]
    assert rig.waiting() == ["song.flac"]
    assert rig.names() == ["song (3).flac", "song.flac"]
    assert rig.track_names() == ["song.flac"]

    # A file in the folder's place is no folder that may be listed later.
    (rig.root / "Artist" / "Other").write_bytes(b"")
    other = META.model_copy(update={"album": "Other"})
    dropped = rig.import_folder / "song.flac"
    assert rig.look_at(dropped, meta=other) is ImportOutcome.MOVE_FAILED

    assert rig.look_at(dropped) is ImportOutcome.DUPLICATE


def test_a_move_refused_by_permission_names_the_song_the_place_and_the_reason(
    rig: ImportRig, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    caplog.set_level(logging.INFO)
    answer = MoveResult(moved=False)

    def move(
        file_path: Path, destination_path: Path, source: OpenedSource | None = None
    ) -> MoveResult:
        return answer

    monkeypatch.setattr(organizer, "move_file", move)

    assert rig.drop("so\nng.flac", b"one|tags") is ImportOutcome.MOVE_FAILED
    assert _operator_lines(caplog) == []

    answer = MoveResult(moved=False, refusal=PermissionError(errno.EACCES, "Permission denied"))
    assert rig.look_at(rig.import_folder / "so\nng.flac") is ImportOutcome.MOVE_FAILED
    assert _operator_lines(caplog) == [
        f'"so\\nng.flac" of user {rig.db.owner_id} could not be moved to '
        '"Artist/Album/so_ng.flac": Permission denied'
    ]
    assert rig.waiting() == ["so\nng.flac"]


@pytest.mark.parametrize(
    ("extracted", "reason"),
    [
        (CoverArtTooLarge(), "is too large"),
        (PICTURE, "is too large"),
        (b"no picture", "is not an image this server can read"),
    ],
    ids=["bytes", "pixels", "content"],
)
def test_a_picture_that_can_never_be_used_is_named_once_with_no_second_try(
    rig: ImportRig,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    extracted: bytes | Exception,
    reason: str,
) -> None:
    caplog.set_level(logging.INFO)
    monkeypatch.setattr(cover_art_manager, "COVER_ART_MAX_PIXELS", 1)
    song = rig.source("a", "song.flac", b"one|tags")

    with (
        patch(
            "app.services.organizer.get_track_metadata",
            return_value=META.model_copy(update={"has_album_art": True}),
        ),
        patch("app.services.organizer.extract_cover_art_bytes", side_effect=[extracted]),
    ):
        assert rig.organizer.organize(song) is ImportOutcome.IMPORTED

    assert _operator_lines(caplog) == [
        f'Art of "song.flac" of user {rig.db.owner_id} {reason}; the track is imported without it'
    ]
    [track] = rig.tracks()
    assert track.metadata.cover_art_id is None
