"""A stream address names the version of the file it was made for (``v``): a byte
range of one file is never answered with the bytes of another."""

import errno
import os
from pathlib import Path
from typing import NoReturn

import httpx
import pytest

from app.models.track import Track
from app.services import track_editor, track_source
from app.services.encoder_coordinator import EncodeResult
from app.services.journal_settle import reconcile_journal
from tests.batch_edit_rig import FileRig, written
from tests.conftest import AppClient
from tests.replace_matrix_rig import fake_read

FAR = 1_000_000


@pytest.fixture
def rig(app_client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> FileRig:
    return FileRig(app_client, tmp_path, monkeypatch)


def _long_track(rig: FileRig, name: str = "Airbag") -> Track:
    """A track whose file reaches past ``FAR``."""
    track = rig.add_file(name)
    Path(track.file_path).write_bytes(bytes(range(97, 122)) * 48_000 + b"|{}")
    return track


def _version(rig: FileRig, track: Track) -> int:
    return rig.client.get(f"/tracks/{track.uuid_id}").json()["file_version"]


def _retitle(rig: FileRig, track: Track, title: str, *, write_mode: str) -> None:
    response = rig.client.patch(
        f"/tracks/{track.uuid_id}",
        json={
            "base_revision": rig.track(track.uuid_id).revision,
            "title": title,
            "write_mode": write_mode,
        },
    )
    assert response.status_code == 200, response.text


def _refuse(*_paths: object) -> NoReturn:
    raise OSError(errno.EIO, "refused")


def _retitle_without_the_file(rig: FileRig, track: Track) -> None:
    """The edit is saved, but its file still waits in its staged copy."""
    with rig.patch.context() as patch:
        patch.setattr(os, "replace", _refuse)
        _retitle(rig, track, "A longer title than before", write_mode="db_and_master")


def _stream(rig: FileRig, track: Track, version: int | None, start: int = FAR) -> httpx.Response:
    return rig.client.get(
        f"/tracks/{track.uuid_id}/stream",
        params={} if version is None else {"v": version},
        headers={"Range": f"bytes={start}-"},
    )


def _assert_refused(response: httpx.Response) -> None:
    assert response.status_code == 409
    assert response.json()["detail"] == {
        "error": "track_file_changed",
        "message": "The track's file on the server is another one now.",
        "retryable": False,
    }


def test_a_range_of_the_file_before_a_retag_is_refused(rig: FileRig) -> None:
    track = _long_track(rig)
    assert _version(rig, track) == 1
    assert _stream(rig, track, 1).status_code == 206

    _retitle(rig, track, "A longer title than before", write_mode="db_and_master")

    assert _version(rig, track) == 2
    _assert_refused(_stream(rig, track, 1))
    _assert_refused(_stream(rig, track, 3))
    now = rig.path(track).read_bytes()
    for version in (2, None):
        response = _stream(rig, track, version)
        assert (response.status_code, response.content) == (206, now[FAR:])
    [entry] = rig.client.get("/changes").json()["changes"]
    assert entry["track"]["file_version"] == 2


def test_an_edit_of_the_library_alone_keeps_the_version(rig: FileRig) -> None:
    track = _long_track(rig)

    _retitle(rig, track, "Lucky", write_mode="db_only")

    assert _version(rig, track) == 1
    assert _stream(rig, track, 1).status_code == 206
    assert _stream(rig, track, None).status_code == 206


def test_a_batch_counts_each_file_it_writes_once(rig: FileRig) -> None:
    tracks = [rig.add_file(name) for name in ("Airbag", "Lucky", "Electioneering")]
    not_written = rig.add_file("Fitter Happier", suffix=".wav")
    _retitle(rig, tracks[1], "Lucky", write_mode="db_and_master")
    listed = [rig.track(t.uuid_id) for t in (*tracks, not_written)]

    response = rig.write(listed, genre="Rock")

    assert sum(written(response).values()) == 3
    assert [_version(rig, t) for t in listed] == [2, 3, 2, 1]


def test_a_batch_that_moves_the_files_counts_them_too(rig: FileRig) -> None:
    tracks = [rig.add_file(name) for name in ("Airbag", "Lucky")]

    assert sum(written(rig.write(tracks, album="OKNOTOK")).values()) == 2

    assert [_version(rig, t) for t in tracks] == [2, 2]


def test_a_saved_retag_whose_file_is_not_in_place_streams_the_old_file_as_an_older_one(
    rig: FileRig,
) -> None:
    track = _long_track(rig)
    for title in ("Lucky", "Electioneering", "Let Down"):
        _retitle(rig, track, title, write_mode="db_only")
    assert rig.track(track.uuid_id).revision == 4
    before = rig.path(track).read_bytes()

    _retitle_without_the_file(rig, track)

    assert rig.track(track.uuid_id).revision == 5
    for version in (None, 2):
        response = _stream(rig, track, version, start=0)
        assert (response.status_code, response.content) == (206, before)
        assert response.headers["X-Track-Revision"] == "4"


@pytest.mark.parametrize("recovery", ["running", "start-up"])
def test_a_retagged_file_put_in_place_later_is_another_version(rig: FileRig, recovery: str) -> None:
    track = _long_track(rig)
    _retitle_without_the_file(rig, track)
    old = _stream(rig, track, 2, start=0).content
    with rig.patch.context() as patch:
        patch.setattr(os, "replace", _refuse)
        rig.recover()
    assert _version(rig, track) == 2
    known = rig.client.get("/changes").json()["latestRevision"]

    if recovery == "running":
        rig.recover()
    else:
        reconcile_journal(rig.db, rig.music, read_audio=fake_read)

    assert _version(rig, track) == 3
    _assert_refused(_stream(rig, track, 2))
    assert b"A longer title than before" not in old
    assert b"A longer title than before" in _stream(rig, track, 3, start=0).content
    [entry] = rig.client.get("/changes", params={"after_revision": known}).json()["changes"]
    assert entry["track"]["file_version"] == 3


def test_a_batch_that_swaps_a_file_after_the_wait_counts_it_again(rig: FileRig) -> None:
    """A request gave up its wait for that file, and got the old one, before the swap."""
    tracks = [rig.add_file(name) for name in ("Airbag", "Lucky", "Electioneering")]
    now = [100.0]
    swap = os.replace

    def slow(source: str | Path, dest: str | Path) -> None:
        swap(source, dest)
        if Path(dest) in {rig.path(t) for t in tracks}:
            now[0] += 1.0

    rig.patch.setattr(os, "replace", slow)
    rig.patch.setattr(track_editor, "monotonic", lambda: now[0])

    assert sum(written(rig.write(tracks, genre="Rock")).values()) == 3

    # After 1, 2 and 3 seconds; a request waits for 2.
    assert sorted(_version(rig, t) for t in tracks) == [2, 3, 3]


def test_a_transcoded_stream_stays_transcoded_while_the_new_file_waits(
    rig: FileRig, tmp_path: Path
) -> None:
    track = _long_track(rig)
    encoded = tmp_path / "encoded.m4a"
    encoded.write_bytes(b"encoded")
    _retitle_without_the_file(rig, track)
    result = EncodeResult(path=encoded, bitrate_kbps=128, transcoded=True)
    rig.patch.setattr(
        rig.client.app.state.encoder_coordinator, "encode_for_stream", lambda *a, **k: result
    )

    response = _stream(rig, track, _version(rig, track), start=0)

    assert (response.status_code, response.content) == (206, b"encoded")
    # New tags are no new sound: this download is not outdated.
    assert response.headers["X-Track-Revision"] == str(rig.track(track.uuid_id).revision)


def test_a_retag_while_the_file_is_being_opened_is_noticed(rig: FileRig) -> None:
    track = _long_track(rig)
    reads: list[Track] = []

    def retag_once(row: Track) -> None:
        reads.append(row)
        if len(reads) == 1:
            _retitle(rig, track, "A longer title than before", write_mode="db_and_master")

    rig.patch.setattr(track_source, "_after_row_read", retag_once)

    _assert_refused(_stream(rig, track, 1))
    assert len(reads) == 1
