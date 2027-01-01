"""A database error on the single-track read is not "no such track".

The app takes a 404 as proof that the track is gone: it skips the playing
track, reverts a saved edit, and on an edit conflict resolved as "take server"
deletes its local row and its download. A database error must reach the caller
as an error; a missing, foreign or deleted track still reads as None and
answers 404.
"""

import contextlib
import errno
import logging
import os
import pathlib
import sqlite3
from collections.abc import Callable, Iterator, Mapping
from contextlib import contextmanager
from pathlib import Path
from typing import TYPE_CHECKING, Literal, NoReturn, TypedDict, Unpack

import pytest
from fastapi.testclient import TestClient
from httpx import Response

from app.core import permission_refusal
from app.core.api_errors import database_busy_error
from app.core.owner import ANY_OWNER
from app.library import Library
from app.models import Track
from app.services import conversion as conversion_module
from app.services import track_source as track_source_module
from app.services.conversion import TRACK_CHANGED_ERROR
from app.services.encoder_coordinator import EncodeResult
from tests.auth_helpers import flac_track
from tests.chmod_denial import without_access
from tests.conftest import AppClient
from tests.conversion_fixtures import (
    _add_track,
    _lib,
    _make_orchestrator,
    _root,
    _run_submitted,
    _staging_files,
)
from tests.database_fixtures import OwnedTestDatabase
from tests.lossy_conversion_fixtures import install_lossy_conversion_tools
from tests.owned_database import add_test_user
from tests.replace_matrix_rig import master
from tests.rows import must
from tests.sqlite_helpers import sql_rows, sqlite_error
from tests.track_removal import delete_track

if TYPE_CHECKING:
    from _typeshed import SupportsLenAndGetItem

UNKNOWN_UUID = "6b1f6b39-5d0d-4a4a-9d3c-0d6c5d6f0001"
_Which = Literal["unknown", "theirs", "gone"]


class _ConnectionOptions(TypedDict, total=False):
    commit: bool
    timeout: float
    immediate: bool


class _Rows(TypedDict):
    database: OwnedTestDatabase
    admin: Library
    sam: int
    mine: Track
    theirs: str
    gone: str


class _World(_Rows):
    client: AppClient


class _AlbumTrack(TypedDict):
    folder: Path
    track: Track


class _BusyOn[C: sqlite3.Connection | sqlite3.Cursor]:
    """A connection whose statements containing ``fragment`` find the database
    locked (SQLite's own error); every other statement runs normally, so the
    sign-in read and the pending-deletion check still work."""

    def __init__(self, conn: C, fragment: str) -> None:
        self._conn = conn
        self._fragment = fragment

    def execute(
        self, sql: str, *args: "SupportsLenAndGetItem[object] | Mapping[str, object]"
    ) -> sqlite3.Cursor:
        if self._fragment in sql:
            raise sqlite_error("database is locked")
        return self._conn.execute(sql, *args)

    def cursor(self: "_BusyOn[sqlite3.Connection]") -> "_BusyOn[sqlite3.Cursor]":
        return _BusyOn(self._conn.cursor(), self._fragment)

    def __getattr__(self, name: str) -> object:
        return getattr(self._conn, name)


def _busy_track_reads(
    monkeypatch: pytest.MonkeyPatch, database: OwnedTestDatabase, armed: list[bool] | None = None
) -> None:
    """Every statement that reads track metadata finds the database locked
    (only while ``armed`` is non-empty, when a list is given)."""
    real: Callable[..., contextlib.AbstractContextManager[sqlite3.Connection]] = type(
        database
    )._connection

    @contextmanager
    def connection(
        self: OwnedTestDatabase, **kwargs: Unpack[_ConnectionOptions]
    ) -> Iterator[_BusyOn[sqlite3.Connection] | sqlite3.Connection]:
        with real(self, **kwargs) as conn:
            yield _BusyOn(conn, "trackmetadata") if armed is None or armed else conn

    monkeypatch.setattr(type(database), "_connection", connection)


def _seed_rows(database: OwnedTestDatabase, admin: Library, tmp_path: Path) -> _Rows:
    """An own track, another user's track and a deleted track of the admin."""
    mine = flac_track(tmp_path / "music" / "admin" / "Airbag.flac", "Airbag")
    assert admin.add_track(mine)
    sam = add_test_user(database, "sam")
    theirs = flac_track(tmp_path / "music" / "sam" / "Lucky.flac", "Lucky")
    assert Library(database, sam).add_track(theirs)
    gone = flac_track(tmp_path / "music" / "admin" / "Gone.flac", "Gone")
    assert admin.add_track(gone)
    assert delete_track(admin, gone.uuid_id)
    return {
        "database": database,
        "admin": admin,
        "sam": sam,
        "mine": must(admin.get_track_by_uuid(mine.uuid_id)),
        "theirs": theirs.uuid_id,
        "gone": gone.uuid_id,
    }


@pytest.fixture
def world(app_client: AppClient, tmp_path: Path) -> _World:
    database, admin_id = app_client.app.state.database, app_client.app.state.admin_user_id
    admin = Library(database, admin_id, root=tmp_path / "music" / "admin")
    rows = _seed_rows(database, admin, tmp_path)
    return {"client": app_client, **rows}


@pytest.fixture
def db_world(db: OwnedTestDatabase, tmp_path: Path) -> _Rows:
    """The same rows on a bare test database, for the reads that need no app."""
    admin = Library(db, db.owner_id, root=tmp_path / "music" / "admin")
    return _seed_rows(db, admin, tmp_path)


def _quiet_client(client: AppClient) -> TestClient:
    """The same started app, answering an unhandled error with a 500 instead
    of raising it into the test (no ``with``: a second lifespan would refuse)."""
    quiet = TestClient(client.app, raise_server_exceptions=False)
    quiet.headers.update({"Authorization": client.headers["Authorization"]})
    return quiet


# ── the read itself ─────────────────────────────────────────────────────────


def test_a_locked_database_raises_instead_of_reading_as_no_track(
    db_world: _Rows, monkeypatch: pytest.MonkeyPatch
) -> None:
    _busy_track_reads(monkeypatch, db_world["database"])

    with pytest.raises(sqlite3.OperationalError, match="database is locked"):
        db_world["admin"].get_track_by_uuid(db_world["mine"].uuid_id)


def test_a_locked_database_raises_for_the_any_owner_read_too(
    db_world: _Rows, monkeypatch: pytest.MonkeyPatch
) -> None:
    _busy_track_reads(monkeypatch, db_world["database"])

    with pytest.raises(sqlite3.OperationalError, match="database is locked"):
        db_world["database"].get_track_by_uuid(db_world["mine"].uuid_id, owner_id=ANY_OWNER)


def test_an_own_track_reads_whole(db_world: _Rows) -> None:
    track = db_world["admin"].get_track_by_uuid(db_world["mine"].uuid_id)

    assert track.uuid_id == db_world["mine"].uuid_id
    assert track.metadata.title == "Airbag"
    assert track.metadata.codec == "flac"
    assert track.owner_id == db_world["admin"].owner_id
    assert track.revision == db_world["mine"].revision


@pytest.mark.parametrize("which", ["unknown", "theirs", "gone"])
def test_a_missing_foreign_or_deleted_track_still_reads_none(
    db_world: _Rows, which: _Which
) -> None:
    uuid_id = UNKNOWN_UUID if which == "unknown" else db_world[which]

    assert db_world["admin"].get_track_by_uuid(uuid_id) is None


def test_any_owner_still_finds_another_users_track(db_world: _Rows) -> None:
    track = db_world["database"].get_track_by_uuid(db_world["theirs"], owner_id=ANY_OWNER)

    assert track is not None
    assert track.owner_id == db_world["sam"]
    assert track.metadata.title == "Lucky"


# ── what a client sees ──────────────────────────────────────────────────────


def test_get_track_answers_an_error_not_404_when_the_database_is_locked(
    world: _World, monkeypatch: pytest.MonkeyPatch
) -> None:
    client = _quiet_client(world["client"])
    _busy_track_reads(monkeypatch, world["database"])

    response = client.get(f"/tracks/{world['mine'].uuid_id}")

    assert response.status_code == 503, response.text
    assert response.json() == {"detail": database_busy_error().detail}


def test_a_stream_open_answers_an_error_not_404_when_the_database_is_locked(
    world: _World, monkeypatch: pytest.MonkeyPatch
) -> None:
    client = _quiet_client(world["client"])
    _busy_track_reads(monkeypatch, world["database"])

    response = client.get(f"/tracks/{world['mine'].uuid_id}/stream?quality=original")

    assert response.status_code >= 500, response.text


def test_a_file_edit_answers_503_not_404_when_the_database_is_locked(
    world: _World, monkeypatch: pytest.MonkeyPatch
) -> None:
    client = _quiet_client(world["client"])
    _busy_track_reads(monkeypatch, world["database"])

    response = client.patch(
        f"/tracks/{world['mine'].uuid_id}",
        json={
            "base_revision": world["mine"].revision,
            "write_mode": "db_and_master",
            "title": "Renamed",
        },
    )

    assert response.status_code == 503, response.text
    assert response.json() == {"detail": database_busy_error().detail}


@pytest.mark.parametrize("which", ["unknown", "theirs", "gone"])
def test_a_missing_foreign_or_deleted_track_still_answers_404(world: _World, which: _Which) -> None:
    client = world["client"]
    uuid_id = UNKNOWN_UUID if which == "unknown" else world[which]

    assert client.get(f"/tracks/{uuid_id}").status_code == 404
    assert client.get(f"/tracks/{uuid_id}/stream?quality=original").status_code == 404
    edit = client.patch(
        f"/tracks/{uuid_id}",
        json={"base_revision": 0, "write_mode": "db_and_master", "title": "Mine now"},
    )
    assert edit.status_code == 404, edit.text


# ── a conversion job ────────────────────────────────────────────────
# A job whose track read meets a busy database fails, but never with a
# sentence that says the track or its file is gone or changed. (Only what the
# text must not say is pinned.)


def _reservations(db: OwnedTestDatabase) -> list[tuple]:
    return sql_rows(db, "SELECT id FROM storage_reservations")


def test_a_busy_read_at_the_start_of_a_job_is_not_master_not_found(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, orch, coordinator = _make_orchestrator(tmp_path)
    source = _root(tmp_path) / "song.flac"
    source.write_bytes(b"fake")
    track = _add_track(db, source, codec="flac")
    job_id = orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision)
    _busy_track_reads(monkeypatch, db)

    _run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert job["status"] == "failed"
    assert job["error_text"] not in (
        "The track's file is missing on the server, so it was not converted.",
        TRACK_CHANGED_ERROR,
    )
    assert source.read_bytes() == b"fake"
    assert _staging_files(tmp_path) == []
    assert _reservations(db) == []


def test_a_busy_read_at_the_commit_check_is_not_track_changed(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, orch, coordinator = _make_orchestrator(tmp_path)
    install_lossy_conversion_tools(monkeypatch, orch)
    source = _root(tmp_path) / "song.flac"
    source.write_bytes(master("F", "T", "Art") + b"#" * 40)
    track = _add_track(db, source, codec="flac")
    original = source.read_bytes()
    job_id = orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision)
    armed = []
    _busy_track_reads(monkeypatch, db, armed)
    real_fsync = conversion_module.fsync_file

    def fsync_then_busy(path: Path) -> None:
        # The last step before the commit check takes the track lock and
        # re-reads the row: from here on, track reads find the database busy.
        real_fsync(path)
        armed.append(True)

    monkeypatch.setattr(conversion_module, "fsync_file", fsync_then_busy)

    _run_submitted(coordinator)

    assert armed, "the job never reached the commit check"
    armed.clear()
    job = must(db.get_conversion_job(job_id))
    assert job["status"] == "failed"
    assert job["error_text"] != TRACK_CHANGED_ERROR
    assert source.read_bytes() == original
    assert must(db.get_track_by_uuid(track.uuid_id)).metadata.codec == "flac"
    assert not (_root(tmp_path) / "song.m4a").exists()
    assert db.list_journal_entries() == []
    assert _staging_files(tmp_path) == []
    assert _reservations(db) == []


# ── a file that cannot be examined ──────────────────────────────────────────
# An album sub-folder at mode 000 inside a usable library folder: the folder
# itself can be entered, but a look at the track's file is refused.

UNUSABLE_FOLDER = {
    "error": "library_folder_unusable",
    "message": "This account's music folder on the server is not usable. The server's admin"
    " needs to fix it.",
    "retryable": False,
}
FILE_NOT_OPENED = "The track's file could not be opened right now"
# A refusal of access by the file system reads the one permission sentence.
PERMISSION_SENTENCE = (
    "The server doesn't have permission to read this music. The server's admin needs to fix it."
)
REFUSED_TRACK = {
    "error": "track_file_unreadable",
    "message": PERMISSION_SENTENCE,
    "retryable": False,
}


def _refused_edit(
    track: Track, error: str, message: str, *, retryable: bool = False
) -> dict[str, object]:
    return {"error": error, "message": message, "retryable": retryable, "uuid_id": track.uuid_id}


def _unreadable_for_the_edit(track: Track) -> dict[str, object]:
    return _refused_edit(
        track,
        "track_file_unreadable",
        'The server doesn\'t have permission to read the file of "Song". '
        "The server's admin needs to fix it. Nothing was changed.",
    )


REFUSED_FOLDER = {
    "error": "library_folder_unusable",
    "message": PERMISSION_SENTENCE,
    "retryable": False,
}


@pytest.fixture
def fresh_names(monkeypatch: pytest.MonkeyPatch) -> None:
    """A fresh record of the paths already named, so a test counts its own lines."""
    monkeypatch.setattr(permission_refusal, "_named", permission_refusal.NamedPaths(limit=1000))


@pytest.fixture
def album_track(world: _World, tmp_path: Path) -> _AlbumTrack:
    """The admin's track, its file in an album sub-folder of the library."""
    admin = world["admin"]
    album = tmp_path / "music" / "admin" / "Album"
    track = flac_track(album / "Song.flac", "Song")
    assert admin.add_track(track)
    return {"folder": album, "track": admin.get_track_by_uuid(track.uuid_id)}


def _edit(client: TestClient, track: Track, **extra: object) -> Response:
    return client.patch(
        f"/tracks/{track.uuid_id}",
        json={
            "base_revision": track.revision,
            "write_mode": "db_and_master",
            "title": "Renamed",
            **extra,
        },
    )


def _refusing_looks_below(monkeypatch: pytest.MonkeyPatch, root: Path) -> None:
    """Every look at a name under ``root`` is refused, as a folder at mode 000
    does, whichever folder it is (the fault at our own boundary)."""
    real_exists = pathlib.Path.exists
    real_is_symlink = pathlib.Path.is_symlink

    def exists(self: Path, *a: object, **k: object) -> bool:
        if self.is_relative_to(root):
            raise PermissionError(errno.EACCES, "Permission denied")
        return real_exists(self, *a, **k)

    def is_symlink(self: Path) -> bool:
        if self.is_relative_to(root):
            raise PermissionError(errno.EACCES, "Permission denied")
        return real_is_symlink(self)

    monkeypatch.setattr(pathlib.Path, "exists", exists)
    monkeypatch.setattr(pathlib.Path, "is_symlink", is_symlink)


@pytest.mark.parametrize("quality", ["original", "256"])
def test_a_stream_of_a_file_under_a_folder_at_mode_000_answers_503(
    world: _World, album_track: _AlbumTrack, quality: str
) -> None:
    client = _quiet_client(world["client"])

    with without_access(album_track["folder"]):
        response = client.get(f"/tracks/{album_track['track'].uuid_id}/stream?quality={quality}")

    assert response.status_code == 503, response.text
    assert response.json() == {"detail": REFUSED_TRACK}


def test_a_master_edit_of_a_file_under_a_folder_at_mode_000_is_refused_and_writes_nothing(
    world: _World, album_track: _AlbumTrack
) -> None:
    client = _quiet_client(world["client"])
    track = album_track["track"]

    with without_access(album_track["folder"]):
        response = _edit(client, track)

    assert response.status_code == 500, response.text
    assert response.json() == {"detail": _unreadable_for_the_edit(track)}
    after = world["admin"].get_track_by_uuid(track.uuid_id)
    assert after.revision == track.revision
    assert after.metadata.title == "Song"


@pytest.mark.parametrize("quality", ["original", "256"])
def test_a_stream_answers_the_folder_refusal_when_the_folder_cannot_be_entered(
    world: _World, album_track: _AlbumTrack, monkeypatch: pytest.MonkeyPatch, quality: str
) -> None:
    client = _quiet_client(world["client"])
    probed = []

    def unusable(root: Path) -> PermissionError:
        probed.append(pathlib.Path(root))
        return PermissionError(errno.EACCES, "Permission denied")

    # The folder fails after the request's own folder check passed.
    monkeypatch.setattr(track_source_module, "folder_entry_refusal", unusable)
    _refusing_looks_below(monkeypatch, album_track["folder"])

    response = client.get(f"/tracks/{album_track['track'].uuid_id}/stream?quality={quality}")

    assert response.status_code == 503, response.text
    assert response.json()["detail"] == REFUSED_FOLDER
    assert probed == [world["admin"].root]


def test_a_master_edit_answers_the_folder_refusal_when_the_folder_cannot_be_entered(
    world: _World, album_track: _AlbumTrack, monkeypatch: pytest.MonkeyPatch
) -> None:
    client = _quiet_client(world["client"])
    track = album_track["track"]
    probed = []

    def unusable(root: Path) -> PermissionError:
        probed.append(pathlib.Path(root))
        return PermissionError(errno.EACCES, "Permission denied")

    monkeypatch.setattr(conversion_module, "folder_entry_refusal", unusable)
    _refusing_looks_below(monkeypatch, album_track["folder"])

    response = _edit(client, track)

    assert response.status_code == 503, response.text
    assert response.json()["detail"] == REFUSED_FOLDER
    assert probed == [world["admin"].root]
    assert world["admin"].get_track_by_uuid(track.uuid_id).revision == track.revision


def test_a_master_edit_of_a_missing_master_still_falls_back_to_a_database_edit(
    world: _World, album_track: _AlbumTrack
) -> None:
    client = _quiet_client(world["client"])
    track = album_track["track"]
    track.file_path.unlink()

    response = _edit(client, track)

    assert response.status_code == 200, response.text
    assert response.json()["master_written"] is False
    assert world["admin"].get_track_by_uuid(track.uuid_id).metadata.title == "Renamed"


def test_a_stream_of_a_missing_master_still_answers_404(
    world: _World, album_track: _AlbumTrack
) -> None:
    client = _quiet_client(world["client"])
    album_track["track"].file_path.unlink()

    response = client.get(f"/tracks/{album_track['track'].uuid_id}/stream?quality=original")

    assert response.status_code == 404, response.text


def _refusal_lines(caplog: pytest.LogCaptureFixture) -> list[str]:
    return [
        r.getMessage()
        for r in caplog.records
        if r.name == "uvicorn.error" and "Permission refused for user" in r.getMessage()
    ]


def test_a_stream_of_a_file_the_server_may_not_open_answers_503_before_any_tool(
    world: _World,
    album_track: _AlbumTrack,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    fresh_names: None,
) -> None:
    from app.services import encoder_coordinator as encoder_module

    client = _quiet_client(world["client"])
    coordinator = world["client"].app.state.encoder_coordinator
    started = []

    def probe(path: object, *args: object, **kwargs: object) -> int:
        started.append("probe")
        return 900

    def transcode(src: object, dst: object, bitrate: object, options: object | None = None) -> bool:
        started.append("transcode")
        return False

    monkeypatch.setattr(encoder_module, "get_audio_bitrate_kbps", probe)
    monkeypatch.setattr(coordinator, "transcode_fn", transcode)
    track = album_track["track"]

    with without_access(track.file_path), caplog.at_level(logging.WARNING, logger="uvicorn.error"):
        response = client.get(f"/tracks/{track.uuid_id}/stream?quality=256")

    assert response.status_code == 503, response.text
    assert response.json() == {"detail": REFUSED_TRACK}
    assert started == []
    lines = _refusal_lines(caplog)
    assert len(lines) == 1, lines
    assert "the server tried to open the file for reading" in lines[0]
    assert 'on "admin/Album/Song.flac" in the music folder' in lines[0]


def test_a_master_edit_of_a_file_the_server_may_not_open_is_refused_before_any_tool(
    world: _World,
    album_track: _AlbumTrack,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    fresh_names: None,
) -> None:
    from app.services import track_editor as track_editor_module

    client = _quiet_client(world["client"])
    track = album_track["track"]
    started = []

    def write_tags(*args: object, **kwargs: object) -> NoReturn:
        started.append("write")
        raise track_editor_module.TagWriteError("the tool could not read the file")

    monkeypatch.setattr(track_editor_module, "write_metadata_tags", write_tags)

    with without_access(track.file_path), caplog.at_level(logging.WARNING, logger="uvicorn.error"):
        response = _edit(client, track)

    assert response.status_code == 500, response.text
    assert response.json() == {"detail": _unreadable_for_the_edit(track)}
    assert started == []
    after = world["admin"].get_track_by_uuid(track.uuid_id)
    assert after.revision == track.revision
    assert after.metadata.title == "Song"
    lines = _refusal_lines(caplog)
    assert len(lines) == 1, lines
    assert "the server tried to open the file for reading" in lines[0]
    assert 'on "admin/Album/Song.flac" in the music folder' in lines[0]


def test_a_wav_master_edit_in_a_folder_at_mode_000_is_a_database_edit(
    world: _World, tmp_path: Path
) -> None:
    client = _quiet_client(world["client"])
    admin = world["admin"]
    album = tmp_path / "music" / "admin" / "Wave"
    added = flac_track(album / "Song.wav", "Song")
    assert admin.add_track(added)
    track = admin.get_track_by_uuid(added.uuid_id)

    with without_access(album):
        response = _edit(client, track)

    assert response.status_code == 200, response.text
    assert response.json()["master_written"] is False
    assert admin.get_track_by_uuid(track.uuid_id).metadata.title == "Renamed"


def test_a_failed_write_of_the_encode_is_not_answered_as_a_file_that_cannot_be_opened(
    world: _World, album_track: _AlbumTrack, monkeypatch: pytest.MonkeyPatch
) -> None:
    client = _quiet_client(world["client"])

    def disk_full(*args: object, **kwargs: object) -> NoReturn:
        raise OSError(errno.ENOSPC, "No space left on device")

    monkeypatch.setattr(client.app.state.encoder_coordinator, "encode_for_stream", disk_full)

    response = client.get(f"/tracks/{album_track['track'].uuid_id}/stream?quality=256")

    assert response.status_code == 500, response.text
    assert FILE_NOT_OPENED not in response.text


def _unreadable_file_lines(caplog: pytest.LogCaptureFixture) -> list[str]:
    return [
        r.getMessage()
        for r in caplog.records
        if "track file" in r.getMessage() and "cannot be read" in r.getMessage()
    ]


def _refused_lines(caplog: pytest.LogCaptureFixture) -> list[str]:
    return [r.getMessage() for r in caplog.records if "Permission refused" in r.getMessage()]


def test_refused_streams_of_one_file_write_one_line(
    world: _World,
    album_track: _AlbumTrack,
    tmp_path: Path,
    caplog: pytest.LogCaptureFixture,
    fresh_names: None,
) -> None:
    client = _quiet_client(world["client"])
    url = f"/tracks/{album_track['track'].uuid_id}/stream?quality=original"

    with caplog.at_level(logging.WARNING), without_access(album_track["folder"]):
        answers = [client.get(url), client.get(url)]

    assert [a.status_code for a in answers] == [503, 503]
    lines = [
        r.getMessage() for r in caplog.records if "Permission refused for user" in r.getMessage()
    ]
    assert lines == [
        f'Permission refused for user {world["admin"].owner_id} on "admin/Album/Song.flac" in the'
        " music folder: the server tried to read the file's details, and the system answered"
        ' "Permission denied".'
    ]
    assert str(tmp_path) not in lines[0]
    assert not any("cannot be read by the server" in r.getMessage() for r in caplog.records)


def test_the_folder_refusal_writes_no_line_about_a_track_file(
    world: _World,
    album_track: _AlbumTrack,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    fresh_names: None,
) -> None:
    monkeypatch.setattr(
        track_source_module,
        "folder_entry_refusal",
        lambda root: PermissionError(errno.EACCES, "Permission denied"),
    )
    _refusing_looks_below(monkeypatch, album_track["folder"])
    client = _quiet_client(world["client"])

    with caplog.at_level(logging.WARNING):
        response = client.get(f"/tracks/{album_track['track'].uuid_id}/stream?quality=original")

    assert response.json()["detail"] == REFUSED_FOLDER
    lines = _refused_lines(caplog)
    assert len(lines) == 1
    assert 'on "admin" in the music folder: the server tried to enter the folder' in lines[0]
    assert not any("Song.flac" in r.getMessage() for r in caplog.records)


def test_a_direct_stream_of_a_file_the_server_may_not_open_answers_the_permission_sentence(
    world: _World,
    album_track: _AlbumTrack,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    fresh_names: None,
) -> None:
    client = _quiet_client(world["client"])

    def refused(path: object) -> NoReturn:
        raise PermissionError(errno.EACCES, "Permission denied")

    monkeypatch.setattr(track_source_module, "_open_source", refused)

    with caplog.at_level(logging.WARNING):
        response = client.get(f"/tracks/{album_track['track'].uuid_id}/stream?quality=original")

    assert response.status_code == 503, response.text
    assert response.json() == {"detail": REFUSED_TRACK}
    lines = _refused_lines(caplog)
    assert len(lines) == 1
    assert "the server tried to open the file for reading" in lines[0]
    assert '"admin/Album/Song.flac"' in lines[0]


def test_a_refused_open_of_a_cached_encode_answers_as_before(
    world: _World,
    album_track: _AlbumTrack,
    monkeypatch: pytest.MonkeyPatch,
    tmp_path: Path,
    caplog: pytest.LogCaptureFixture,
    fresh_names: None,
) -> None:
    client = _quiet_client(world["client"])
    encoded = EncodeResult(path=tmp_path / "cache" / "song.m4a", bitrate_kbps=256, transcoded=True)
    monkeypatch.setattr(
        client.app.state.encoder_coordinator, "encode_for_stream", lambda *a, **k: encoded
    )

    def refused(path: object) -> NoReturn:
        raise PermissionError(errno.EACCES, "Permission denied")

    monkeypatch.setattr(track_source_module, "_open_source", refused)

    with caplog.at_level(logging.WARNING):
        response = client.get(f"/tracks/{album_track['track'].uuid_id}/stream?quality=256")

    assert response.status_code == 503, response.text
    assert response.json() == {"detail": FILE_NOT_OPENED}
    assert _refused_lines(caplog) == []


def _faulting_looks_below(monkeypatch: pytest.MonkeyPatch, root: Path, *, name: str) -> None:
    """Every look at a name under ``root`` through ``name`` meets an I/O fault,
    not a refusal of access (the fault at our own boundary)."""
    real = getattr(pathlib.Path, name)

    def look(self: Path, *a: object, **k: object) -> object:
        if self.is_relative_to(root):
            raise OSError(errno.EIO, "Input/output error")
        return real(self, *a, **k)

    monkeypatch.setattr(pathlib.Path, name, look)


def test_a_stream_of_a_file_unexaminable_for_another_reason_answers_as_before(
    world: _World,
    album_track: _AlbumTrack,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    fresh_names: None,
) -> None:
    monkeypatch.setattr(track_source_module, "_reported_unreadable_files", set())
    _faulting_looks_below(monkeypatch, album_track["folder"], name="is_symlink")
    client = _quiet_client(world["client"])

    with caplog.at_level(logging.WARNING):
        response = client.get(f"/tracks/{album_track['track'].uuid_id}/stream?quality=original")

    assert response.status_code == 503, response.text
    assert response.json() == {"detail": FILE_NOT_OPENED}
    assert _refused_lines(caplog) == []
    lines = _unreadable_file_lines(caplog)
    assert len(lines) == 1
    assert "cannot be read by the server (OSError)" in lines[0]


def test_a_master_edit_of_a_file_unexaminable_for_another_reason_says_it_was_not_written(
    world: _World, album_track: _AlbumTrack, monkeypatch: pytest.MonkeyPatch
) -> None:
    client = _quiet_client(world["client"])
    track = album_track["track"]
    _faulting_looks_below(monkeypatch, album_track["folder"], name="exists")

    response = _edit(client, track)

    assert response.status_code == 500, response.text
    assert response.json() == {
        "detail": _refused_edit(
            track,
            "master_write_failed",
            "The file of \"Song\" could not be written: the server can't read this track's file."
            " Nothing was changed.",
            retryable=True,
        )
    }
    after = world["admin"].get_track_by_uuid(track.uuid_id)
    assert after.revision == track.revision
    assert after.metadata.title == "Song"


def test_a_master_edit_whose_move_the_system_refuses_names_the_folder(
    world: _World,
    album_track: _AlbumTrack,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    fresh_names: None,
) -> None:
    from app.services import metadata
    from app.services import track_editor as track_editor_module
    from tests.tool_call_capture import bound_to

    client = _quiet_client(world["client"])
    track = album_track["track"]
    library_root = tmp_path / "music" / "admin"

    @bound_to(metadata.write_metadata_tags)
    def copying_tags(source: Path, dest: Path, tags: object, **kwargs: object) -> None:
        pathlib.Path(dest).write_bytes(pathlib.Path(source).read_bytes())

    real_replace = pathlib.Path.replace
    refused = []

    def replace(self: Path, target: str | os.PathLike[str]) -> Path:
        if pathlib.Path(target).is_relative_to(library_root):
            refused.append(pathlib.Path(target))
            # As the system raises it: the refusal names the staged copy first.
            raise PermissionError(errno.EACCES, "Permission denied", str(self), None, str(target))
        return real_replace(self, target)

    monkeypatch.setattr(track_editor_module, "write_metadata_tags", copying_tags)
    monkeypatch.setattr(pathlib.Path, "replace", replace)

    with caplog.at_level(logging.WARNING):
        response = _edit(client, track)

    assert len(refused) == 1
    assert response.status_code == 500, response.text
    assert response.json() == {
        "detail": _refused_edit(
            track,
            "track_folder_not_writable",
            "The server doesn't have permission to write to the folder where the file of "
            '"Song" would go. The server\'s admin needs to fix it. Nothing was changed.',
        )
    }
    lines = _refused_lines(caplog)
    # The line names the album folder's path, never the staged copy.
    shown = refused[0].relative_to(tmp_path / "music").as_posix()
    assert ".staging" not in shown
    assert lines == [
        f'Permission refused for user {world["admin"].owner_id} on "{shown}" in the'
        " music folder: the server tried to open the file for writing, and the system answered"
        ' "Permission denied".'
    ]
    assert str(tmp_path) not in lines[0]
    # No generic line beside the named one.
    assert [r.getMessage() for r in caplog.records if "could not place" in r.getMessage()] == []
    after = world["admin"].get_track_by_uuid(track.uuid_id)
    assert after.revision == track.revision
    assert pathlib.Path(after.file_path) == track.file_path
    assert track.file_path.exists()


def _swap_pending_answer(track: Track, revision: int) -> dict[str, object]:
    """The edit is saved: the answer is its revision, with the file not written yet."""
    return {
        "uuid_id": track.uuid_id,
        "revision": revision,
        "master_written": False,
        "master_pending": True,
    }


def _placed_track(admin: Library, tmp_path: Path) -> Track:
    """The admin's track, its file already where its tags place it, so a
    title-only edit is made in place."""
    added = flac_track(
        tmp_path / "music" / "admin" / "Radiohead" / "OK Computer" / "Song.flac", "Song"
    )
    assert admin.add_track(added)
    return must(admin.get_track_by_uuid(added.uuid_id))


def _copying_tags(monkeypatch: pytest.MonkeyPatch) -> None:
    from app.services import metadata
    from app.services import track_editor as track_editor_module
    from tests.tool_call_capture import bound_to

    @bound_to(metadata.write_metadata_tags)
    def copying_tags(source: Path, dest: Path, tags: object, **kwargs: object) -> None:
        pathlib.Path(dest).write_bytes(pathlib.Path(source).read_bytes())

    monkeypatch.setattr(track_editor_module, "write_metadata_tags", copying_tags)


def _failing_swaps(
    monkeypatch: pytest.MonkeyPatch,
    error: Callable[[str | os.PathLike[str], str | os.PathLike[str]], BaseException],
) -> list[Path]:
    """The tag editor's swap of the staged copy over the master raises
    ``error(src, dst)`` (the fault at our own boundary); the swap that the
    kept journal row redoes at the track's next edit is the real one."""
    from app.services import track_editor as track_editor_module

    swaps = []

    class _Os:
        def __getattr__(self, name: str) -> object:
            return getattr(os, name)

        @staticmethod
        def replace(src: str | os.PathLike[str], dst: str | os.PathLike[str]) -> NoReturn:
            swaps.append(pathlib.Path(dst))
            raise error(src, dst)

    monkeypatch.setattr(track_editor_module, "os", _Os())
    return swaps


def test_an_in_place_edit_whose_swap_the_system_refuses_stays_saved_and_names_the_master_once(
    world: _World,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    fresh_names: None,
) -> None:
    client = _quiet_client(world["client"])
    admin = world["admin"]
    track = _placed_track(admin, tmp_path)
    _copying_tags(monkeypatch)
    # As the system raises it: the refusal names the staged copy first.
    swaps = _failing_swaps(
        monkeypatch,
        lambda src, dst: PermissionError(
            errno.EACCES, "Permission denied", str(src), None, str(dst)
        ),
    )

    with caplog.at_level(logging.WARNING):
        first = _edit(client, track)
        saved = admin.get_track_by_uuid(track.uuid_id)
        kept = world["database"].list_journal_entries(owner_id=admin.owner_id)
        staged_was_kept = len(kept) == 1 and pathlib.Path(kept[0]["temp_path"]).exists()
        second = _edit(client, saved, title="Renamed again")

    assert swaps == [track.file_path, track.file_path]
    assert first.status_code == 200, first.text
    assert first.json() == _swap_pending_answer(track, saved.revision)
    assert saved.metadata.title == "Renamed"
    assert saved.revision > track.revision
    assert [(k["intent"], k["old_path"]) for k in kept] == [("inplace", str(track.file_path))]
    assert staged_was_kept
    assert second.status_code == 200, second.text
    assert second.json() == _swap_pending_answer(
        track, admin.get_track_by_uuid(track.uuid_id).revision
    )
    assert admin.get_track_by_uuid(track.uuid_id).metadata.title == "Renamed again"
    lines = _refused_lines(caplog)
    assert lines == [
        f'Permission refused for user {admin.owner_id} on "admin/Radiohead/OK Computer/Song.flac"'
        " in the music folder: the server tried to open the file for writing, and the system"
        ' answered "Permission denied".'
    ]
    assert str(tmp_path) not in lines[0]
    assert not any("could not swap in the new master" in r.getMessage() for r in caplog.records)


def test_an_in_place_edit_whose_swap_fails_for_another_reason_logs_as_before(
    world: _World,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    fresh_names: None,
) -> None:
    client = _quiet_client(world["client"])
    admin = world["admin"]
    track = _placed_track(admin, tmp_path)
    _copying_tags(monkeypatch)
    _failing_swaps(monkeypatch, lambda src, dst: OSError(errno.EIO, "Input/output error"))

    with caplog.at_level(logging.WARNING):
        response = _edit(client, track)

    assert response.status_code == 200, response.text
    assert response.json() == _swap_pending_answer(
        track, admin.get_track_by_uuid(track.uuid_id).revision
    )
    assert admin.get_track_by_uuid(track.uuid_id).metadata.title == "Renamed"
    kept = world["database"].list_journal_entries(owner_id=admin.owner_id)
    assert [k["intent"] for k in kept] == ["inplace"]
    assert _refused_lines(caplog) == []
    assert [
        r.getMessage()
        for r in caplog.records
        if "could not swap in the new master" in r.getMessage()
    ] == [f"could not swap in the new master of {track.uuid_id}: OSError"]
