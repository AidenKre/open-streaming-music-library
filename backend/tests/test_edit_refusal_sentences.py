"""What stops an edit is answered the same for one song and for an album: one status, one
code and one sentence that says nothing was changed."""

import errno
import os
from collections.abc import Callable
from pathlib import Path

import httpx
import pytest

from app.models.track import Track
from app.services.metadata import TagWriteError
from tests.batch_edit_rig import FileRig
from tests.conftest import AppClient

ADMIN_FIXES = "The server's admin needs to fix it. Nothing was changed."
SWITCH_OFF = 'To save it anyway, turn off "Update master file on server".'


@pytest.fixture
def rig(app_client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> FileRig:
    return FileRig(app_client, tmp_path, monkeypatch)


# Each prepares what stops the edit and gives the edit's fields.
type Stop = Callable[[FileRig, list[Track]], dict[str, object]]


def _row_takes_the_path(rig: FileRig, album: list[Track]) -> dict[str, object]:
    # Its file is missing, so only its row says that the path is taken.
    rig.add_file("airbag", album="Sessions", missing=True)
    return {"album": "Sessions"}


def _new_place(rig: FileRig, track: Track) -> Path:
    return rig.folder / "Radiohead" / "OKNOTOK" / Path(track.file_path).name


def _file_takes_the_path(rig: FileRig, album: list[Track]) -> dict[str, object]:
    stray = _new_place(rig, album[0])
    stray.parent.mkdir()
    stray.write_bytes(b"stray")
    return {"album": "OKNOTOK"}


def _folder_refused(rig: FileRig, album: list[Track]) -> dict[str, object]:
    replace = Path.replace
    refused = _new_place(rig, album[0])

    def refuse(source: Path, target: str | os.PathLike[str]) -> Path:
        if Path(target) == refused:
            raise PermissionError(errno.EACCES, "Denied", str(source), None, str(target))
        return replace(source, target)

    rig.patch.setattr(Path, "replace", refuse)
    return {"album": "OKNOTOK"}


def _unreadable(rig: FileRig, album: list[Track]) -> dict[str, object]:
    real_open = os.open
    locked = str(album[0].file_path)

    def refuse(path: str | os.PathLike[str], flags: int, *args: int, **kwargs: int) -> int:
        if str(path) == locked:
            raise PermissionError(errno.EACCES, "Permission denied", str(path))
        return real_open(path, flags, *args, **kwargs)

    rig.patch.setattr(os, "open", refuse)
    return {"genre": "Rock"}


def _write_fails(error: Exception) -> Stop:
    def stop(rig: FileRig, album: list[Track]) -> dict[str, object]:
        rig.writer.fails[Path(album[0].file_path)] = error
        return {"genre": "Rock"}

    return stop


def _no_room(rig: FileRig, album: list[Track]) -> dict[str, object]:
    rig.set_free_space(0)
    return {"genre": "Rock"}


def _room_unknown(rig: FileRig, album: list[Track]) -> dict[str, object]:
    ledger = rig.client.app.state.storage_ledger

    def unread(_path: Path) -> None:
        raise OSError(errno.EIO, "unreadable")

    rig.patch.setattr(ledger, "_disk_usage", unread)
    return {"genre": "Rock"}


def _disk_fills(rig: FileRig, album: list[Track]) -> dict[str, object]:
    error = TagWriteError("tag write failed", category="disk full")
    return _write_fails(error)(rig, album)


STOPS: list[tuple[str, Stop, int, str, str]] = [
    (
        "a_name_another_song_has",
        _row_takes_the_path,
        409,
        "name_in_use",
        'This edit would move the file of "Airbag" to a folder that already has a file'
        f" with that name. Nothing was changed. {SWITCH_OFF}",
    ),
    (
        "a_file_in_the_way",
        _file_takes_the_path,
        409,
        "name_in_use",
        f'A file is already where the file of "Airbag" would go. Nothing was changed. {SWITCH_OFF}',
    ),
    (
        "folder_refused",
        _folder_refused,
        500,
        "track_folder_not_writable",
        "The server doesn't have permission to write to the folder where the file of"
        f' "Airbag" would go. {ADMIN_FIXES}',
    ),
    (
        "unreadable",
        _unreadable,
        500,
        "track_file_unreadable",
        f'The server doesn\'t have permission to read the file of "Airbag". {ADMIN_FIXES}',
    ),
    (
        "never_writable",
        _write_fails(TagWriteError("tag write failed", is_final=True)),
        422,
        "master_write_failed",
        'The new tags can\'t be written to the file of "Airbag". Nothing was changed.',
    ),
    (
        "not_written",
        _write_fails(TagWriteError("tag write failed")),
        500,
        "master_write_failed",
        'The file of "Airbag" could not be written: tag write failed. Nothing was changed.',
    ),
    (
        "no_room",
        _no_room,
        507,
        "insufficient_storage",
        "The server doesn't have enough free space. Nothing was changed.",
    ),
    (
        "room_unknown",
        _room_unknown,
        507,
        "free_space_unknown",
        "The server can't check its free space right now. Nothing was changed.",
    ),
    (
        "disk_fills",
        _disk_fills,
        507,
        "insufficient_storage",
        "The server's disk is full. Nothing was changed.",
    ),
]


def _answer(response: httpx.Response) -> tuple[int, str, str]:
    detail = response.json()["detail"]
    return response.status_code, detail["error"], detail["message"]


@pytest.mark.parametrize(
    ("stop", "status", "error", "sentence"),
    [case[1:] for case in STOPS],
    ids=[case[0] for case in STOPS],
)
def test_one_song_and_an_album_are_refused_with_the_same_words(
    rig: FileRig, stop: Stop, status: int, error: str, sentence: str
) -> None:
    album = [rig.add_file("Airbag"), rig.add_file("Lucky")]
    fields = stop(rig, album)
    before = rig.state()

    single = rig.client.patch(
        f"/tracks/{album[0].uuid_id}",
        json={"base_revision": album[0].revision, "write_mode": "db_and_master", **fields},
    )
    batch = rig.write(album, **fields)

    assert _answer(single) == (status, error, sentence)
    assert _answer(batch) == (status, error, sentence)
    assert rig.state() == before


def test_two_songs_of_one_file_name_joined_into_an_album_name_the_song_and_the_switch(
    rig: FileRig,
) -> None:
    tracks = [rig.add_file("Intro", album="Kid A"), rig.add_file("INTRO", album="Amnesiac")]
    # A batch takes its tracks by uuid: the later one finds the path taken.
    later = max(tracks, key=lambda t: t.uuid_id)

    response = rig.write(tracks, album="Sessions", artist_id=tracks[0].metadata.artist_id)

    assert _answer(response) == (
        409,
        "name_in_use",
        f'This edit would move the file of "{later.metadata.title}" to a folder that already has'
        f" a file with that name. Nothing was changed. {SWITCH_OFF}",
    )


def test_an_edit_that_would_empty_a_song_says_that_nothing_was_changed(rig: FileRig) -> None:
    album = [rig.add_file("Airbag"), rig.add_file("Lucky")]
    blank = {"title": None, "base_revision": album[1].revision}
    assert rig.client.patch(f"/tracks/{album[1].uuid_id}", json=blank).status_code == 200
    tracks = [rig.track(track.uuid_id) for track in album]
    fields: dict[str, object] = {"artist": None, "album": None}
    sentence = (
        "This edit would leave a track with no title, artist, album or album artist."
        " Nothing was changed."
    )

    single = rig.client.patch(
        f"/tracks/{tracks[1].uuid_id}", json={"base_revision": tracks[1].revision, **fields}
    )
    batch = rig.post(rig.body(tracks, **fields))

    assert (single.status_code, single.json()["detail"]) == (422, sentence)
    assert (batch.status_code, batch.json()["detail"]) == (422, sentence)
