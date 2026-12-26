"""Tags read one way everywhere: a blank one is unknown, one audio stream is described,
one album has one folder, a probe that could not run says nothing about the file, and a
general error of the tag tool is tried once more."""

import json
from collections.abc import Mapping
from pathlib import Path
from typing import NoReturn
from unittest.mock import Mock

import pytest

import app.services.conversion as conv_mod
import tests.conversion_fixtures as conv
from app.library import Library
from app.models import TrackMetaData
from app.models.write_mode import WriteMode
from app.services import metadata
from app.services import uploads as upload_rules
from app.services.audio_identity import AudioIdentity, ExactUnavailable
from app.services.conversion_texts import AUDIO_CHECK_STOPPED_ERROR, PROBE_FAILED_ERROR
from app.services.ffmpeg_runner import (
    NO_OPTIONS,
    CaptureResult,
    CaptureTimeout,
    FfmpegError,
    ToolOptions,
)
from app.services.metadata import ProbeUnavailable, TagWriteError
from app.services.organizer import sanitized_destination_path
from app.services.settle_check import Refresh, make_settle_refresh
from app.services.track_editor import TrackEditor
from app.services.track_locks import TrackLocks
from app.services.transcoder import TranscodeResult, transcode
from tests.batch_edit_rig import Rig
from tests.conftest import AppClient, OpenAppClient
from tests.conversion_stand_ins import install_real_tag_writer, probe_master, write_master
from tests.rows import must, track_of
from tests.tool_call_capture import bound_to
from tests.track_editor_fixtures import _db, _lib
from tests.upload_commit_fixtures import ready_item
from tests.upload_validation_fixtures import detected

# Taken before any test replaces it.
_REAL_PROBE = metadata.ffprobe_for_metadata


def _probed(tags: dict[str, str], *streams: Mapping[str, object]) -> TrackMetaData:
    audio = [{"codec_type": "audio", "codec_name": "flac"}]
    data = {"streams": list(streams) or audio, "format": {"tags": tags}}
    return must(metadata.build_track_metadata(data))


def test_a_tag_of_only_white_space_in_a_file_is_unknown() -> None:
    meta = _probed(
        {
            "title": "  \t ",
            "artist": "\u00a0",
            "album": "",
            "album_artist": " Band ",
            "genre": "\n",
            "date": "  ",
        }
    )

    assert (meta.title, meta.artist, meta.album, meta.genre, meta.date) == (None,) * 5
    assert meta.album_artist == " Band "


def test_an_edit_to_only_spaces_clears_the_tag(app_client: AppClient, tmp_path: Path) -> None:
    rig = Rig(app_client, tmp_path)
    track = rig.add("Airbag", album="Album")

    response = app_client.patch(
        f"/tracks/{track.uuid_id}",
        json={
            "base_revision": track.revision,
            "write_mode": "db_only",
            "title": "   ",
            "album": " \t",
            "genre": " Rock ",
        },
    )

    assert response.status_code == 200, response.text
    saved = rig.track(track.uuid_id).metadata
    assert (saved.title, saved.album, saved.genre) == (None, None, " Rock ")


def test_tags_stored_blank_are_unknown_after_the_next_start(
    open_app_client: OpenAppClient, tmp_path: Path
) -> None:
    with open_app_client() as client:
        rig = Rig(client, tmp_path)
        blank = rig.add("   ", artist="Band", album="\t", album_artist=" ")
        clean = rig.add("Lucky", artist="Band", album="Album")
        rig.sql(f"UPDATE trackmetadata SET genre = '' WHERE uuid_id = '{blank.uuid_id}'")

    with open_app_client() as client:
        after = Rig(client, tmp_path)
        cleared, kept = after.track(blank.uuid_id), after.track(clean.uuid_id)

    tags = cleared.metadata
    assert (tags.title, tags.album, tags.album_artist, tags.genre) == (None,) * 4
    assert tags.artist == "Band"
    # Clients are sent the changed track, and only that one.
    assert must(cleared.revision) > must(clean.revision)
    assert kept.revision == clean.revision


def test_album_names_that_differ_by_white_space_in_front_share_a_folder(tmp_path: Path) -> None:
    folders = {
        sanitized_destination_path(
            "a.flac", TrackMetaData(artist="Band", album=album), tmp_path
        ).parent
        for album in ("Blue", " Blue", "\tBlue\t")
    }

    assert folders == {tmp_path / "Band" / "Blue"}


def test_the_first_of_two_audio_streams_is_the_one_described() -> None:
    first = {"codec_type": "audio", "codec_name": "alac", "duration": "61.0", "bit_rate": "900000"}
    second = {"codec_type": "audio", "codec_name": "aac", "duration": "30.0", "bit_rate": "128000"}

    meta = _probed({}, first, second)

    assert (meta.codec, meta.duration, meta.bitrate_kbps) == ("alac", 61.0, 900.0)


def _timed_out(cmd: list[str], **kwargs: object) -> NoReturn:
    raise CaptureTimeout("ffprobe timed out")


def test_a_probe_that_could_not_run_raises_and_the_file_is_checked_again(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(metadata, "run_capture", _timed_out)
    db = _db(tmp_path)
    path = tmp_path / "song.flac"
    path.write_bytes(b"audio")
    track = track_of(path, "Lucky")
    assert db.add_track(track)

    with pytest.raises(ProbeUnavailable):
        metadata.ffprobe_for_metadata(path)
    refresh = make_settle_refresh(
        database=db,
        track_locks=TrackLocks(),
        cache=Mock(),
        default_cache=Mock(),
        encoder_coordinator=Mock(),
    )

    assert refresh(track.uuid_id, db.owner_id, path) is Refresh.KEEP_CHECKING


def _times_out_once(
    monkeypatch: pytest.MonkeyPatch, unprobed: str, at: int, converted_codec: str
) -> None:
    """Conversions probe for real; the tool times out the ``at``-th time it is asked for a
    path that holds ``unprobed``."""
    asked: list[str] = []

    def run(cmd: list[str], **kwargs: object) -> CaptureResult:
        if unprobed in cmd[-1]:
            asked.append(cmd[-1])
            if len(asked) == at:
                raise CaptureTimeout("ffprobe timed out")
        codec = converted_codec if ".tagged." in cmd[-1] else "alac"
        stream = {"codec_type": "audio", "codec_name": codec, "duration": "1.0"}
        answer = json.dumps({"streams": [stream], "format": {}})
        return CaptureResult(returncode=0, stdout=answer.encode(), stderr="")

    monkeypatch.setattr(conv_mod, "ffprobe_for_metadata", _REAL_PROBE)
    monkeypatch.setattr(metadata, "run_capture", run)


def test_a_conversion_whose_probe_could_not_run_fails_and_keeps_the_original(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    def converted(src: Path, dest: Path, *args: object, **kwargs: object) -> TranscodeResult:
        dest.write_bytes(b"converted")
        return TranscodeResult(ok=True)

    def copied(src: Path, dest: Path, *args: object, **kwargs: object) -> None:
        dest.write_bytes(src.read_bytes())

    monkeypatch.setattr(conv_mod, "transcode", bound_to(transcode)(converted))
    monkeypatch.setattr(conv_mod, "write_metadata_tags", copied)

    # A lossy target has no audio check: the lengths of both files are compared.
    for folder_name, target, unprobed, at, text in (
        ("copy", "alac", ".tagged.", 1, PROBE_FAILED_ERROR),
        ("source", "alac", "song.flac", 1, AUDIO_CHECK_STOPPED_ERROR),
        ("length of source", "mp3", "song.flac", 1, AUDIO_CHECK_STOPPED_ERROR),
        ("length of copy", "mp3", ".tagged.", 2, AUDIO_CHECK_STOPPED_ERROR),
    ):
        folder = tmp_path / folder_name
        folder.mkdir()
        db, orch, coordinator = conv._make_orchestrator(folder)
        orch.compute_identity = lambda *a, **k: AudioIdentity(
            exact=ExactUnavailable("failed", None), tool_versions=None, computed_at=0
        )
        source = conv._root(folder) / "song.flac"
        source.write_bytes(b"original")
        track = conv._add_track(db, source, codec="flac")
        bitrate = 192 if target == "mp3" else None
        job_id = orch.enqueue(conv._lib(orch), track.uuid_id, target, bitrate, track.revision)
        _times_out_once(monkeypatch, unprobed, at, target)

        conv._run_submitted(coordinator)

        job = must(db.get_conversion_job(job_id))
        assert (job["status"], job["error_text"]) == ("failed", text), folder_name
        assert source.read_bytes() == b"original"


def _old_result() -> dict:
    result = detected()
    result["tags"] |= {
        "title": "x" * 1001,
        "artist": "   ",
        "track_number": 2_147_483_648,
        "disc_number": 3,
        "year": 1997,
    }
    return result


def _cut_tags() -> dict:
    return detected()["tags"] | {
        "title": "x" * 1000,
        "artist": None,
        "track_number": None,
        "disc_number": 3,
        "year": 1997,
    }


def test_a_stored_check_result_is_cut_when_the_item_is_read(tmp_path: Path) -> None:
    db = _db(tmp_path)
    staged = ready_item(db, tmp_path / "uploads", meta=_old_result())

    item = upload_rules.get_item(Library(db, db.owner_id), staged["item_uuid"])

    assert must(item.detected_metadata)["tags"] == _cut_tags()


def _failing_writes(monkeypatch: pytest.MonkeyPatch, category: str, failures: int) -> list[int]:
    """The tag tool fails ``failures`` times with ``category``, then writes. One entry
    is added per run."""
    install_real_tag_writer(monkeypatch)
    write = metadata.run_ffmpeg
    runs: list[int] = []

    def faulty(
        cmd: list[str], output_path: Path, timeout: float, *, options: ToolOptions = NO_OPTIONS
    ) -> None:
        runs.append(1)
        if len(runs) <= failures:
            raise FfmpegError("ffmpeg failed", category=category)
        write(cmd, output_path, timeout, options=options)

    monkeypatch.setattr(metadata, "run_ffmpeg", faulty)
    return runs


def test_a_general_error_of_the_tag_tool_is_tried_once_more(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    runs = _failing_writes(monkeypatch, "exit 1", 1)
    music = tmp_path / "music"
    audio = music / "owner" / "Art" / "song.flac"
    write_master(audio, "flac", title="Old", artist="Art")
    db = _db(tmp_path)
    track = track_of(audio, "Old", artist="Art")
    assert db.add_track(track)

    TrackEditor(music, music / ".staging").apply_edit(
        _lib(db), track.uuid_id, {"title": "New"}, track.revision, WriteMode.db_and_master
    )

    saved = must(db.get_track_by_uuid(track.uuid_id))
    assert saved.metadata.title == "New"
    assert must(probe_master(saved.file_path))["format"]["tags"]["title"] == "New"
    assert len(runs) == 2

    # Only the general error is tried again, and only once.
    for category, tried, final in (
        ("exit 1", 2, True),
        ("exit 183", 1, True),
        ("killed", 1, False),
    ):
        with monkeypatch.context() as patch:
            runs = _failing_writes(patch, category, 2)
            with pytest.raises(TagWriteError) as refused:
                metadata.write_metadata_tags(
                    Path(saved.file_path), tmp_path / "copy.flac", {"title": "Other"}
                )
        assert (len(runs), refused.value.is_final) == (tried, final), category
