"""``POST /tracks/batch-edit`` with ``write_mode`` ``db_and_master``: every file's
copy is prepared before the one database save, and a failure changes nothing."""

import errno
import os
import shutil
import sqlite3
import uuid
from collections import Counter
from collections.abc import Callable, Iterator
from contextlib import contextmanager
from pathlib import Path
from typing import NoReturn, cast

import httpx
import pytest

from app.core import permission_refusal
from app.database.track_writes import JournalRow
from app.models.track import Track
from app.routers import request_slot
from app.routers import tracks as tracks_router
from app.services import file_ops, master_replace, track_editor
from app.services.conversion import LibraryFolderUnusable
from app.services.disk_marks import MARK_FILE
from app.services.metadata import TagWriteError
from app.services.storage_ledger import InsufficientStorage
from app.services.track_editor import TAG_WRITE_HEADROOM_BYTES
from tests.batch_edit_rig import Body, FileRig, written
from tests.conftest import AppClient
from tests.identity_editor_fixtures import _identity, _settle
from tests.pending_deletion import mark_pending_deletion
from tests.rows import must
from tests.sqlite_helpers import sqlite_error, trace_connections

NOT_ENOUGH_SPACE = {
    "error": "insufficient_storage",
    "message": "Not enough space. Nothing was changed.",
    "retryable": True,
}


def _stopped_by(
    track: Track, error: str, message: str, *, retryable: bool = False
) -> dict[str, object]:
    """The answer to a batch that the file of ``track`` stopped."""
    return {
        "error": error,
        "message": message,
        "retryable": retryable,
        "uuid_id": track.uuid_id,
    }


def _file_in_the_way(track: Track) -> dict[str, object]:
    return _stopped_by(
        track,
        "name_in_use",
        f'A file is already where the file of "{track.metadata.title}" would go.'
        " Nothing was changed.",
    )


@pytest.fixture
def rig(app_client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> FileRig:
    return FileRig(app_client, tmp_path, monkeypatch)


def _album(rig: FileRig) -> list[Track]:
    """Three tracks of one album, in the order a batch takes them."""
    names = ("Airbag", "Lucky", "Electioneering")
    return sorted((rig.add_file(name) for name in names), key=lambda t: t.uuid_id)


# --- a batch that goes through ----------------------------------------------------


def test_a_batch_moves_the_files_whose_folder_changes_and_rewrites_the_others_in_place(
    rig: FileRig,
) -> None:
    stays, *moves = [
        rig.add_file("Airbag"),
        rig.add_file("Creep", album="Pablo Honey"),
        rig.add_file("Optimistic", album="Kid A"),
    ]
    tracks = [stays, *moves]
    for track in tracks:
        _settle(rig.db, track.uuid_id)
    woken: list[object] = []
    wakeup = rig.client.app.state.identity_wakeup
    rig.patch.setattr(wakeup, "notify", lambda: woken.append(rig.sql("SELECT * FROM edit_journal")))

    response = rig.write(
        tracks, artist_id=stays.metadata.artist_id, album="OK Computer", genre="Rock"
    )

    assert written(response) == {t.uuid_id: True for t in tracks}
    folder = rig.folder / "Radiohead" / "OK Computer"
    assert [rig.path(t) for t in tracks] == [
        folder / "Airbag.flac",
        folder / "Creep.flac",
        folder / "Optimistic.flac",
    ]
    for track in tracks:
        tags = rig.tags(track)
        assert (tags["title"], tags["album"], tags["genre"]) == (
            track.metadata.title,
            "OK Computer",
            "Rock",
        )
        size = rig.path(track).stat().st_size
        assert rig.sql(f"SELECT file_size FROM tracks WHERE uuid_id = '{track.uuid_id}'") == [
            (size,)
        ]
        # Marked once: the hash of the file is checked again.
        assert must(_identity(rig.db, track.uuid_id))["generation"] == 4
    assert woken == [[]]  # once, after the last file
    # The old files, their folders and the staged copies are gone.
    assert {path.name for path in rig.folder.rglob("*")} == {
        "Radiohead",
        "OK Computer",
        "Airbag.flac",
        "Creep.flac",
        "Optimistic.flac",
    }
    assert rig.staged() == []
    assert rig.sql("SELECT * FROM edit_journal") == []
    assert rig.sql("SELECT * FROM storage_reservations") == []


def test_a_wav_and_a_missing_file_are_edited_in_the_database_only(rig: FileRig) -> None:
    flac = rig.add_file("Airbag")
    wav = rig.add_file("Lucky", suffix=".wav")
    missing = rig.add_file("Electioneering", missing=True)
    tracks = [flac, wav, missing]

    response = rig.write(tracks, album="OKNOTOK")

    assert written(response) == {flac.uuid_id: True, wav.uuid_id: False, missing.uuid_id: False}
    # Neither of the two is still to be written.
    assert response.json()["files_pending"] == 0
    assert {rig.track(t.uuid_id).metadata.album for t in tracks} == {"OKNOTOK"}
    assert [rig.path(t) for t in (wav, missing)] == [wav.file_path, missing.file_path]
    assert rig.tags(wav) == {}
    assert rig.tags(flac)["album"] == "OKNOTOK"
    assert rig.writer.sources == [flac.file_path]


def test_a_batch_takes_one_tag_edit_slot_before_its_locks_and_only_when_it_writes_files(
    rig: FileRig,
) -> None:
    album = _album(rig)
    state = rig.client.app.state
    asked: list[tuple[object, bool]] = []
    real = cast("Callable[..., object]", request_slot.acquire_for)

    def acquire_for(pool: object, source: object, **kwargs: object) -> object:
        locked = any(state.track_locks.lock_for(t.uuid_id).locked() for t in album)
        asked.append((source, locked))
        return real(pool, source, **kwargs)

    rig.patch.setattr(request_slot, "acquire_for", acquire_for)

    assert written(rig.write(album, genre="Rock")) == {t.uuid_id: True for t in album}

    assert asked == [("tag_edit", False)]
    [slot] = set(rig.writer.slots)
    assert slot is not None and slot.released
    # At the user's cap a batch that writes files is refused; a database-only one is not.
    for _ in range(tracks_router.TAG_EDITS_PER_USER):
        assert state.tag_edit_counts.take(rig.owner)
    now = [rig.track(t.uuid_id) for t in album]
    refused = rig.write(now, genre="Jazz")
    assert (refused.status_code, refused.json()["detail"]["error"]) == (503, "server_busy")
    only_database = rig.post(rig.body(now, genre="Pop", write_mode="db_only"))
    assert written(only_database) == {t.uuid_id: False for t in album}
    assert {rig.tags(t)["genre"] for t in album} == {"Rock"}
    assert len(asked) == 1


# --- no room ----------------------------------------------------------------------


def _full_at_the_reservation(rig: FileRig, album: list[Track]) -> None:
    rig.set_free_space(0)


def _full_at_a_copy(rig: FileRig, album: list[Track]) -> None:
    error = TagWriteError("tag write failed", category="disk full")
    rig.writer.fails[Path(album[1].file_path)] = error


def _full_at_the_save(rig: FileRig, album: list[Track]) -> None:
    def full(*args: object, **kwargs: object) -> NoReturn:
        raise sqlite_error("database or disk is full")

    # The receipt's result is the last write of the save.
    rig.patch.setattr(type(rig.db), "_set_operation_result_in", staticmethod(full))


@pytest.mark.parametrize("edit", [{"genre": "Rock"}, {"album": "OKNOTOK"}], ids=["stay", "move"])
@pytest.mark.parametrize(
    "fill",
    [_full_at_the_reservation, _full_at_a_copy, _full_at_the_save],
    ids=["reservation", "copy", "save"],
)
def test_a_full_disk_changes_nothing_and_says_so(
    rig: FileRig, fill: Callable[[FileRig, list[Track]], None], edit: dict[str, str]
) -> None:
    album = _album(rig)
    before = rig.state()
    fill(rig, album)

    response = rig.write(album, **edit)

    assert response.status_code == 507, response.text
    assert response.json()["detail"] == NOT_ENOUGH_SPACE
    assert rig.state() == before


def _held_at_each_copy(rig: FileRig) -> list[object]:
    """Filled with the reservations there are each time a copy begins."""
    held: list[object] = []
    copy = cast("Callable[..., None]", rig.writer)

    def watched(*args: object, **kwargs: object) -> None:
        held.append(rig.sql("SELECT purpose, bytes FROM storage_reservations"))
        copy(*args, **kwargs)

    rig.patch.setattr(track_editor, "write_metadata_tags", watched)
    return held


def test_room_for_every_copy_is_reserved_before_the_first_one(rig: FileRig) -> None:
    album = _album(rig)
    needed = sum(Path(t.file_path).stat().st_size for t in album) + TAG_WRITE_HEADROOM_BYTES
    held = _held_at_each_copy(rig)
    rig.set_free_space(needed - 1)

    assert rig.write(album, genre="Rock").status_code == 507
    assert held == []

    rig.set_free_space(needed)
    assert written(rig.write(album, genre="Rock")) == {t.uuid_id: True for t in album}
    assert held[0] == [("tag_write", needed)]
    assert len(held) == 3


def test_the_room_held_falls_by_the_size_of_each_finished_copy(rig: FileRig) -> None:
    album = _album(rig)
    first, second, third = (Path(t.file_path).stat().st_size for t in album)
    falling = [
        [("tag_write", TAG_WRITE_HEADROOM_BYTES + size)]
        for size in (first + second + third, second + third, third)
    ]
    # Room is given back for a group of files at a time: here one each.
    rig.patch.setattr(master_replace, "FILES_PER_GROUP", 1)
    held = _held_at_each_copy(rig)
    save = cast("Callable[..., object]", rig.db.apply_batch_metadata_edit)

    def watched(*args: object, **kwargs: object) -> object:
        held.append(rig.sql("SELECT purpose, bytes FROM storage_reservations"))
        return save(*args, **kwargs)

    rig.patch.setattr(rig.db, "apply_batch_metadata_edit", watched)
    _failed_tag_write(rig, album[2])

    assert rig.write(album, genre="Rock").status_code == 500

    assert held == falling
    assert rig.sql("SELECT * FROM storage_reservations") == []
    rig.writer.fails.clear()
    held.clear()

    assert written(rig.write(album, genre="Rock")) == {t.uuid_id: True for t in album}

    assert held == [*falling, [("tag_write", TAG_WRITE_HEADROOM_BYTES)]]
    assert rig.sql("SELECT * FROM storage_reservations") == []
    # Room that cannot be given back yet stays held; that ends no batch.
    rig.sql(
        "CREATE TRIGGER no_change BEFORE UPDATE ON storage_reservations"
        " BEGIN SELECT RAISE(ABORT, 'no change'); END"
    )
    again = rig.write([rig.track(t.uuid_id) for t in album], genre="Jazz")
    assert written(again) == {t.uuid_id: True for t in album}
    assert rig.sql("SELECT * FROM storage_reservations") == []


def test_a_full_disk_while_the_moves_are_recorded_leaves_no_copy_behind(rig: FileRig) -> None:
    album = _album(rig)
    before = rig.state()
    staged: list[int] = []

    def full(rows: list[object], **_kwargs: object) -> NoReturn:
        staged.append(len(rig.staged()))
        assert len(rows) == len(album)
        raise sqlite_error("database or disk is full")

    rig.patch.setattr(rig.db, "insert_journal_entries", full)

    response = rig.write(album, album="OKNOTOK")

    assert response.status_code == 507, response.text
    assert response.json()["detail"] == NOT_ENOUGH_SPACE
    assert staged == [3]
    assert rig.state() == before


# --- refused as the single edit is --------------------------------------------------


def _storage_limit(rig: FileRig, track: Track) -> None:
    def reserve(**kwargs: object) -> NoReturn:
        raise InsufficientStorage(
            "storage_limit_exceeded", "Past its storage limit.", needed=1, available=0
        )

    rig.patch.setattr(rig.client.app.state.storage_ledger, "reserve", reserve)


def _unknown_free_space(rig: FileRig, track: Track) -> None:
    def unreadable(_path: object) -> NoReturn:
        raise OSError(errno.EIO, "unreadable")

    rig.patch.setattr(rig.client.app.state.storage_ledger, "_disk_usage", unreadable)


def _unusable_folder(rig: FileRig, track: Track) -> None:
    real = cast("Callable[..., bool]", track_editor.master_is_there)

    def master_is_there(source: Path, *args: object, **kwargs: object) -> bool:
        if source == track.file_path:
            raise LibraryFolderUnusable
        return real(source, *args, **kwargs)

    rig.patch.setattr(track_editor, "master_is_there", master_is_there)


def _unreadable_file(rig: FileRig, track: Track) -> None:
    real = track_editor.read_refusal
    refusal = PermissionError(errno.EACCES, "refused", str(track.file_path))
    rig.patch.setattr(
        track_editor, "read_refusal", lambda p: refusal if p == track.file_path else real(p)
    )


def _failed_tag_write(rig: FileRig, track: Track) -> None:
    rig.writer.fails[Path(track.file_path)] = TagWriteError("tag write failed")


def _unfinished_operation(rig: FileRig, track: Track) -> None:
    # An earlier move whose old file only the next start may delete.
    old = rig.folder / "old.flac"
    old.write_bytes(b"old|{}")
    rig.db.insert_journal_entries(
        [JournalRow("relocate", track.uuid_id, str(old), str(track.file_path))],
        owner_id=rig.owner,
    )


def _refusal(response: httpx.Response) -> tuple[int, object]:
    detail = response.json()["detail"]
    if isinstance(detail, dict):
        detail.pop("needed", None)  # a batch needs more bytes than one track
    return response.status_code, detail


@pytest.mark.parametrize(
    ("break_track", "status", "error"),
    [
        (_storage_limit, 507, "storage_limit_exceeded"),
        (_unknown_free_space, 507, "free_space_unknown"),
        (_unusable_folder, 503, "library_folder_unusable"),
    ],
    ids=["limit", "free_space", "folder"],
)
def test_one_bad_track_refuses_the_batch_with_the_single_edits_answer(
    rig: FileRig, break_track: Callable[[FileRig, Track], None], status: int, error: str
) -> None:
    album = _album(rig)
    bad = album[-1]
    break_track(rig, bad)
    before = rig.state()
    single = rig.client.patch(
        f"/tracks/{bad.uuid_id}",
        json={"base_revision": bad.revision, "write_mode": "db_and_master", "genre": "Rock"},
    )

    response = rig.write(album, genre="Rock")

    assert _refusal(response) == _refusal(single)
    detail = response.json()["detail"]
    assert response.status_code == status
    assert (detail["error"] if isinstance(detail, dict) else detail) == error
    assert rig.state() == before


@pytest.mark.parametrize(
    ("break_track", "error", "message", "retryable"),
    [
        (
            _unreadable_file,
            "track_file_unreadable",
            'The server doesn\'t have permission to read the file of "Lucky". '
            "The server's admin needs to fix it. Nothing was changed.",
            False,
        ),
        (
            _failed_tag_write,
            "master_write_failed",
            'The file of "Lucky" could not be written: tag write failed. Nothing was changed.',
            True,
        ),
        (
            _unfinished_operation,
            "master_write_failed",
            'The file of "Lucky" could not be written: an earlier file operation on this track'
            " could not be finished. Nothing was changed.",
            True,
        ),
    ],
    ids=["unreadable", "tag_write", "unfinished"],
)
def test_a_batch_that_one_file_stops_names_the_track(
    rig: FileRig,
    break_track: Callable[[FileRig, Track], None],
    error: str,
    message: str,
    retryable: bool,
) -> None:
    album = [rig.add_file("Airbag"), rig.add_file("Lucky"), rig.add_file("Electioneering")]
    break_track(rig, album[1])
    before = rig.state()

    response = rig.write(album, genre="Rock")

    assert (response.status_code, response.json()["detail"]) == (
        500,
        _stopped_by(album[1], error, message, retryable=retryable),
    )
    assert rig.state() == before


def test_a_track_without_a_title_that_stops_a_batch_is_named_by_its_uuid(rig: FileRig) -> None:
    album = [rig.add_file("Airbag"), rig.add_file("Lucky")]
    rig.sql(f"UPDATE trackmetadata SET title = NULL WHERE uuid_id = '{album[1].uuid_id}'")
    _failed_tag_write(rig, album[1])

    response = rig.write(album, genre="Rock")

    assert response.json()["detail"] == _stopped_by(
        album[1],
        "master_write_failed",
        "The file of a track could not be written: tag write failed. Nothing was changed.",
        retryable=True,
    )


def _stale(rig: FileRig, body: Body) -> None:
    body["tracks"][-1]["base_revision"] -= 1


def _being_deleted(rig: FileRig, body: Body) -> None:
    mark_pending_deletion(rig.db.context.database_path, body["tracks"][-1]["uuid_id"])


def _unknown(rig: FileRig, body: Body) -> None:
    body["tracks"].append({"uuid_id": str(uuid.uuid4()), "base_revision": 1})


@pytest.mark.parametrize(
    ("spoil", "status"),
    [(_stale, 409), (_being_deleted, 409), (_unknown, 404)],
    ids=["stale", "deleting", "unknown"],
)
def test_a_batch_the_save_would_refuse_is_refused_before_any_copy(
    rig: FileRig, spoil: Callable[[FileRig, Body], None], status: int
) -> None:
    body = rig.body(_album(rig), genre="Rock", write_mode="db_and_master")
    spoil(rig, body)
    before = rig.state()

    response = rig.post(body)

    assert response.status_code == status, response.text
    assert rig.writer.sources == []
    assert rig.state() == before


# --- two tracks, one path -----------------------------------------------------------


def _two_of_the_batch(rig: FileRig) -> tuple[list[Track], int | None]:
    tracks = [rig.add_file("Intro", album="Kid A"), rig.add_file("INTRO", album="Amnesiac")]
    # A batch takes its tracks by uuid: the later one finds the path taken.
    return sorted(tracks, key=lambda t: t.uuid_id, reverse=True), tracks[0].metadata.artist_id


def _a_track_outside_the_batch(rig: FileRig) -> tuple[list[Track], int | None]:
    # Its file is missing, so only its row says that the path is taken.
    rig.add_file("airbag", album="Sessions", missing=True)
    return [rig.add_file("Airbag"), rig.add_file("Lucky")], None


@pytest.mark.parametrize(
    "make", [_two_of_the_batch, _a_track_outside_the_batch], ids=["both_listed", "one_listed"]
)
def test_a_path_two_tracks_would_have_refuses_the_batch_before_any_copy(
    rig: FileRig, make: Callable[[FileRig], tuple[list[Track], int | None]]
) -> None:
    tracks, artist_id = make(rig)
    target = {} if artist_id is None else {"artist_id": artist_id}
    before = rig.state()

    response = rig.write(tracks, album="Sessions", **target)

    assert response.status_code == 409, response.text
    assert response.json()["detail"] == _stopped_by(
        tracks[0],
        "name_in_use",
        f'Another track already has the file name "{tracks[0].metadata.title}" would get.'
        " Nothing was changed.",
    )
    assert rig.writer.sources == []
    assert rig.state() == before


# --- a failure while the files move ---------------------------------------------------


def _new_place(rig: FileRig, track: Track) -> Path:
    """Where the track's file goes when its album becomes "OKNOTOK"."""
    return rig.folder / "Radiohead" / "OKNOTOK" / Path(track.file_path).name


def _folder_in_its_folder(place: Path) -> None:
    place.mkdir(parents=True)


def _file_in_its_folder(place: Path) -> None:
    place.parent.mkdir()
    place.touch()


def _file_named_like_its_folder(place: Path) -> None:
    place.parent.touch()


@pytest.mark.parametrize(
    ("put_in_the_way", "stopped"),
    # The file in place of the folder is in the way of every track, the first one too.
    [(_file_in_its_folder, 1), (_folder_in_its_folder, 1), (_file_named_like_its_folder, 0)],
    ids=["file", "folder", "file_named_like_its_folder"],
)
def test_anything_that_lies_at_one_new_place_refuses_the_batch_before_any_copy(
    rig: FileRig, put_in_the_way: Callable[[Path], None], stopped: int
) -> None:
    album = _album(rig)
    put_in_the_way(_new_place(rig, album[1]))
    before = rig.state()

    response = rig.write(album, album="OKNOTOK")

    assert response.status_code == 409, response.text
    assert response.json()["detail"] == _file_in_the_way(album[stopped])
    assert rig.writer.sources == []
    assert rig.state() == before


def _put_there_during_the_copies(rig: FileRig, stray: Path) -> None:
    """A file no track names comes to lie at ``stray`` once the batch copies its files."""
    copy = cast("Callable[..., None]", rig.writer)

    def copied(*args: object, **kwargs: object) -> None:
        copy(*args, **kwargs)
        stray.write_bytes(b"stray")

    rig.patch.setattr(track_editor, "write_metadata_tags", copied)


def test_a_failed_placement_takes_every_placed_copy_back(rig: FileRig) -> None:
    album = _album(rig)
    stray = _new_place(rig, album[-1])
    stray.parent.mkdir()
    body = rig.body(album, album="OKNOTOK", write_mode="db_and_master")
    before = rig.state()
    _put_there_during_the_copies(rig, stray)

    response = rig.post(body)

    assert response.status_code == 409, response.text
    assert response.json()["detail"] == _file_in_the_way(album[-1])
    assert len(rig.writer.sources) == 3
    assert stray.read_bytes() == b"stray"
    rig.patch.setattr(track_editor, "write_metadata_tags", rig.writer)
    stray.unlink()
    assert (rig.snapshot(), rig.files()) == before
    assert written(rig.post(body)) == {t.uuid_id: True for t in album}


def test_a_file_that_comes_to_lie_where_the_new_folder_goes_refuses_the_batch_the_same_way(
    rig: FileRig,
) -> None:
    album = _album(rig)
    in_the_way = _new_place(rig, album[0]).parent
    before = rig.snapshot()
    _put_there_during_the_copies(rig, in_the_way)

    response = rig.write(album, album="OKNOTOK")

    assert response.status_code == 409, response.text
    assert response.json()["detail"] == _file_in_the_way(album[0])
    assert len(rig.writer.sources) == 3
    assert in_the_way.read_bytes() == b"stray"
    assert (rig.snapshot(), rig.staged()) == (before, [])


def test_the_moves_are_recorded_in_one_commit_and_each_folder_is_synced_once(
    rig: FileRig,
) -> None:
    tracks = [
        rig.add_file("Airbag"),
        rig.add_file("Lucky"),
        rig.add_file("Optimistic", album="Kid A"),
    ]
    statements: list[str] = []
    rig.patch.setattr(
        "app.database.core.sqlite3.connect", trace_connections(sqlite3.connect, statements)
    )
    new = rig.folder / "On a Friday"
    synced: Counter[Path] = Counter()
    placed: set[tuple[int, int]] = set()

    def sync(folder: Path) -> None:
        synced[folder] += 1
        saved = rig.sql("SELECT COUNT(*) FROM trackmetadata WHERE artist = 'On a Friday'")
        placed.add((len(list(new.rglob("*.flac"))), saved[0][0]))

    rig.patch.setattr(file_ops, "fsync_dir", sync)

    response = rig.write(tracks, artist_id=tracks[0].metadata.artist_id, artist="On a Friday")

    assert written(response) == {t.uuid_id: True for t in tracks}
    # After the last move, before the save.
    assert placed == {(3, 0)}
    assert synced == {
        new / "OK Computer": 1,
        new / "Kid A": 1,
        new: 1,
        rig.folder: 1,
        rig.music / ".staging": 1,
    }
    ends = [s for s in statements if s == "COMMIT" or s.startswith("INSERT INTO edit_journal")]
    journal = [n for n, s in enumerate(ends) if s != "COMMIT"]
    assert journal == list(range(journal[0], journal[0] + 3))
    assert ends[journal[-1] + 1] == "COMMIT"


def test_a_failed_save_takes_every_placed_copy_back(rig: FileRig) -> None:
    album = _album(rig)
    # Fails the update of whichever track comes third: two are already written.
    rig.sql(
        "CREATE TRIGGER forced_failure BEFORE UPDATE ON trackmetadata"
        " WHEN (SELECT COUNT(*) FROM trackmetadata WHERE album = 'OKNOTOK') >= 2"
        " BEGIN SELECT RAISE(ABORT, 'forced failure'); END"
    )
    before = rig.state()
    placed: list[bool] = []
    save = cast("Callable[..., object]", rig.db.apply_batch_metadata_edit)

    def watched(*args: object, **kwargs: object) -> object:
        new = rig.folder / "Radiohead" / "OKNOTOK"
        placed.extend((new / Path(t.file_path).name).is_file() for t in album)
        placed.extend(Path(t.file_path).is_file() for t in album)
        return save(*args, **kwargs)

    rig.patch.setattr(rig.db, "apply_batch_metadata_edit", watched)

    with pytest.raises(sqlite3.IntegrityError, match="forced failure"):
        rig.write(album, album="OKNOTOK")

    assert placed == [True] * 6  # old and new files were there when the save began
    assert rig.state() == before


def test_a_copy_that_cannot_be_taken_back_does_not_keep_the_others(rig: FileRig) -> None:
    album = _album(rig)
    new = rig.folder / "Radiohead" / "OKNOTOK"
    stuck = new / Path(album[0].file_path).name
    replace = cast("Callable[..., None]", os.replace)
    unlink = Path.unlink

    def refuse_replace(source: Path, target: Path, **kwargs: object) -> None:
        if Path(source) == stuck:
            raise OSError(errno.EBUSY, "busy")
        replace(source, target, **kwargs)

    def refuse_unlink(path: Path, missing_ok: bool = False) -> None:
        if path == stuck:
            raise OSError(errno.EBUSY, "busy")
        unlink(path, missing_ok)

    rig.patch.setattr(os, "replace", refuse_replace)
    rig.patch.setattr(Path, "unlink", refuse_unlink)
    _full_at_the_save(rig, album)
    before = [rig.track(t.uuid_id) for t in album]

    with pytest.raises(OSError, match="busy"):
        rig.write(album, album="OKNOTOK")

    assert [rig.track(t.uuid_id) for t in album] == before
    assert [rig.tags(t) for t in album] == [{}] * 3
    assert list(new.iterdir()) == [stuck]
    # Its row stays, for the next start to remove it.
    assert rig.sql("SELECT uuid_id, new_path FROM edit_journal") == [(album[0].uuid_id, str(stuck))]


def test_an_old_file_that_cannot_be_deleted_leaves_every_track_playable(rig: FileRig) -> None:
    album = _album(rig)
    kept = album[0]
    unlink = Path.unlink

    def refuse(path: Path, missing_ok: bool = False) -> None:
        if path == kept.file_path:
            raise OSError(errno.EBUSY, "busy")
        unlink(path, missing_ok)

    rig.patch.setattr(Path, "unlink", refuse)

    response = rig.write(album, album="OKNOTOK")

    assert written(response) == {t.uuid_id: t != kept for t in album}
    assert [rig.tags(t)["album"] for t in album] == ["OKNOTOK"] * 3
    assert [Path(t.file_path).exists() for t in album] == [True, False, False]


def _fail_nth_write(rig: FileRig, nth: int) -> list[str]:
    """Fails the ``nth`` database write from now on, once; the names of the
    writes made are added to the answer."""
    made: list[str] = []

    def failing(name: str, real: Callable[..., object]) -> Callable[..., object]:
        def call(*args: object, **kwargs: object) -> object:
            made.append(name)
            if len(made) == nth:
                raise sqlite_error("database is locked")
            return real(*args, **kwargs)

        return call

    for name in (
        "insert_journal_entries",
        "apply_batch_metadata_edit",
        "finish_swaps",
        "delete_journal_entries",
        "make_durable",
    ):
        rig.patch.setattr(rig.db, name, failing(name, getattr(type(rig.db), name).__get__(rig.db)))
    return made


@pytest.mark.parametrize("field", ["album", "genre"], ids=["move", "stay"])
def test_a_database_failure_at_any_step_leaves_all_of_the_batch_or_none(
    rig: FileRig, field: str
) -> None:
    album = _album(rig)
    assert written(rig.write(album, **{field: "Take 0"})) == {t.uuid_id: True for t in album}
    value, nth, statuses = "Take 0", 0, set()

    while True:
        nth += 1
        made = _fail_nth_write(rig, nth)
        response = rig.write([rig.track(t.uuid_id) for t in album], **{field: f"Take {nth}"})
        failed = len(made) >= nth

        statuses.add(response.status_code)
        if response.status_code == 200:
            value = f"Take {nth}"
        rows = [rig.track(t.uuid_id).metadata for t in album]
        assert [getattr(row, field) for row in rows] == [value] * 3, made
        # Whatever failed, every row names its file at once, with the row's tags.
        assert [rig.tags(t)[field] for t in album] == [value] * 3, made
        _fail_nth_write(rig, 0)
        rig.recover()
        assert rig.sql("SELECT * FROM edit_journal") == [], made
        assert rig.staged() == [], made
        files = [name for name, data in rig.files().items() if data is not None]
        assert len(files) == 4 and MARK_FILE in files, made
        if not failed:
            break

    assert statuses == {200, 503}


# --- a swap that fails after the save, and a lost answer --------------------------------


def test_a_failed_swap_is_finished_by_the_running_server(rig: FileRig) -> None:
    album = _album(rig)
    late = album[0]
    replace = cast("Callable[..., None]", os.replace)

    def refuse(source: Path, target: Path, **kwargs: object) -> None:
        if Path(target) == late.file_path:
            raise OSError(errno.EBUSY, "busy")
        replace(source, target, **kwargs)

    rig.patch.setattr(os, "replace", refuse)
    body = rig.body(album, genre="Rock", write_mode="db_and_master")

    response = rig.post(body)

    assert written(response) == {t.uuid_id: t != late for t in album}
    assert {rig.track(t.uuid_id).metadata.genre for t in album} == {"Rock"}
    assert rig.tags(late) == {}
    assert response.json()["files_pending"] == 1
    assert rig.post(body).json() == response.json()
    rig.patch.setattr(os, "replace", replace)

    rig.recover()

    assert [rig.tags(t)["genre"] for t in album] == ["Rock"] * 3
    finished = rig.post(body)
    assert written(finished) == {t.uuid_id: True for t in album}
    assert finished.json()["files_pending"] == 0
    assert len(rig.writer.sources) == 3


def _earlier_change_refused(track: Track) -> dict[str, object]:
    return _stopped_by(
        track,
        "track_folder_not_writable",
        "The server doesn't have permission to finish an earlier change to the file of "
        f'"{track.metadata.title}". The server\'s admin needs to fix it. Nothing was changed.',
    )


def _now(rig: FileRig, tracks: list[Track]) -> list[Track]:
    return [rig.track(t.uuid_id) for t in tracks]


def test_a_swap_refused_for_lack_of_permission_is_told_until_the_server_may_write(
    rig: FileRig, caplog: pytest.LogCaptureFixture
) -> None:
    album = _album(rig)
    late = album[0]
    replace = cast("Callable[..., None]", os.replace)

    def refuse(source: Path, target: Path, **kwargs: object) -> None:
        if Path(target) == late.file_path:
            raise PermissionError(errno.EACCES, "Permission denied")
        replace(source, target, **kwargs)

    rig.patch.setattr(os, "replace", refuse)
    assert written(rig.write(album, genre="Rock")) == {t.uuid_id: t != late for t in album}
    # As after a restart: the operator has not been told of the file.
    rig.patch.setattr(permission_refusal, "_named", permission_refusal.NamedPaths(limit=10))
    caplog.clear()

    batch = rig.write(_now(rig, album), genre="Jazz")
    body = {"base_revision": rig.track(late.uuid_id).revision, "write_mode": "db_and_master"}
    single = rig.client.patch(f"/tracks/{late.uuid_id}", json=body | {"genre": "Jazz"})

    assert (batch.status_code, batch.json()["detail"]) == (500, _earlier_change_refused(late))
    detail = single.json()["detail"]
    assert (single.status_code, detail["error"], detail["retryable"]) == (
        500,
        "track_folder_not_writable",
        False,
    )
    assert "Permission refused" in caplog.text and Path(late.file_path).name in caplog.text
    assert {t.metadata.genre for t in _now(rig, album)} == {"Rock"}

    rig.patch.setattr(os, "replace", replace)
    after = rig.write(_now(rig, album), genre="Jazz")

    assert written(after) == {t.uuid_id: True for t in album}
    assert [rig.tags(t)["genre"] for t in album] == ["Jazz"] * 3
    assert rig.staged() == []
    assert rig.sql("SELECT * FROM edit_journal") == []


@contextmanager
def _deletion_refused(kept: Path) -> Iterator[None]:
    """The server may not delete the file at ``kept``."""
    unlink = Path.unlink

    def refuse(path: Path, missing_ok: bool = False) -> None:
        if path == kept:
            raise PermissionError(errno.EACCES, "Permission denied")
        unlink(path, missing_ok)

    with pytest.MonkeyPatch.context() as patch:
        patch.setattr(Path, "unlink", refuse)
        yield


def test_an_old_file_that_may_not_be_deleted_goes_with_the_next_edit_that_may(
    rig: FileRig,
) -> None:
    album = _album(rig)
    kept = album[0]

    with _deletion_refused(Path(kept.file_path)):
        moved = rig.write(album, album="OKNOTOK")
        assert written(moved) == {t.uuid_id: t != kept for t in album}

        refused = rig.write(_now(rig, album), genre="Rock")

    assert (refused.status_code, refused.json()["detail"]) == (500, _earlier_change_refused(kept))

    # The admin repairs the rights of the folder and its files, which changes ctime.
    os.chmod(kept.file_path, 0o640)
    after = rig.write(_now(rig, album), genre="Rock")

    assert written(after) == {t.uuid_id: True for t in album}
    assert not Path(kept.file_path).exists()
    assert rig.sql("SELECT * FROM edit_journal") == []


def test_an_old_file_goes_when_its_rights_were_repaired_before_the_next_edit(
    rig: FileRig,
) -> None:
    album = _album(rig)
    kept = album[0]

    with _deletion_refused(Path(kept.file_path)):
        rig.write(album, album="OKNOTOK")

    # The repair changes ctime. No edit has been refused in between.
    os.chmod(kept.file_path, 0o640)
    after = rig.write(_now(rig, album), genre="Rock")

    assert written(after) == {t.uuid_id: True for t in album}
    assert not Path(kept.file_path).exists()


def _other_size(path: Path) -> None:
    path.write_bytes(b"someone else's file")


def _other_time(path: Path) -> None:
    os.utime(path, ns=(0, 0))


def _other_file(path: Path) -> None:
    other = path.with_name("other-" + path.name)
    shutil.copy2(path, other)
    other.replace(path)


@pytest.mark.parametrize("change", [_other_size, _other_time, _other_file])
def test_another_file_in_place_of_one_that_could_not_be_deleted_is_never_deleted(
    rig: FileRig, change: Callable[[Path], None]
) -> None:
    album = _album(rig)
    kept = Path(album[0].file_path)

    with _deletion_refused(kept):
        rig.write(album, album="OKNOTOK")
    change(kept)

    refused = rig.write(_now(rig, album), genre="Rock")

    assert refused.status_code == 500, refused.text
    assert kept.exists()
    assert len(rig.sql("SELECT * FROM edit_journal")) == 1


def test_a_resend_is_answered_from_the_receipt_without_touching_a_file(rig: FileRig) -> None:
    album = [rig.add_file("Airbag"), rig.add_file("Lucky", suffix=".wav")]
    body = rig.body(album, album="OKNOTOK", write_mode="db_and_master")
    first = rig.post(body)
    assert written(first) == {album[0].uuid_id: True, album[1].uuid_id: False}
    # Any look at a file, any reservation and any copy would now fail.
    _storage_limit(rig, album[0])
    for track in album:
        _unusable_folder(rig, rig.track(track.uuid_id))
    copies = list(rig.writer.sources)
    before = rig.state()

    again = rig.post(body)

    assert (again.status_code, again.json()) == (200, first.json())
    assert rig.writer.sources == copies
    assert rig.state() == before


# --- a link out of the library ----------------------------------------------------


def _linked_out(rig: FileRig, tmp_path: Path, track: Track) -> None:
    """Moves the track's file out of the library and leaves a linked folder to reach it."""
    outside = tmp_path / "outside"
    outside.mkdir()
    source = rig.path(track)
    source.rename(outside / source.name)
    linked = rig.folder / "Linked"
    linked.symlink_to(outside, target_is_directory=True)
    rig.sql(
        f"UPDATE tracks SET file_path = '{linked / source.name}' WHERE uuid_id = '{track.uuid_id}'"
    )


@pytest.mark.parametrize("route", ["batch", "single"])
def test_a_file_behind_a_link_out_of_the_library_is_refused_by_name(
    rig: FileRig, tmp_path: Path, route: str
) -> None:
    tracks = _album(rig)
    linked = tracks[1]
    _linked_out(rig, tmp_path, linked)
    before = rig.state()

    if route == "batch":
        response = rig.write(tracks, genre="Rock")
    else:
        edit = {"base_revision": linked.revision, "write_mode": "db_and_master", "genre": "Rock"}
        response = rig.client.patch(f"/tracks/{linked.uuid_id}", json=edit)

    assert response.status_code == 422, response.text
    assert response.json()["detail"] == _stopped_by(
        linked,
        "track_outside_library",
        f'The file of "{linked.metadata.title}" is outside the library folder.'
        " Nothing was changed.",
    )
    assert rig.state() == before


def test_a_new_folder_that_is_a_link_out_of_the_library_is_refused_by_name(
    rig: FileRig, tmp_path: Path
) -> None:
    tracks = _album(rig)
    (tmp_path / "outside").mkdir()
    (rig.folder / "Radiohead" / "Kid A").symlink_to(tmp_path / "outside", target_is_directory=True)
    before = rig.state()

    response = rig.write(tracks, album="Kid A")

    assert response.status_code == 422, response.text
    assert response.json()["detail"] == _stopped_by(
        tracks[0],
        "track_outside_library",
        f'The place where the file of "{tracks[0].metadata.title}" would go is outside the '
        "library folder. Nothing was changed.",
    )
    assert rig.state() == before
