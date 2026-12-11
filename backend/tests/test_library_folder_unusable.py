"""A user's library folder that the server refuses (``app.library.library_root``:
a link that leads outside the music folder) is a typed answer on every route
that reads that user's library, never a crash with a traceback: one stable
error, the same for a browse, a stream, an upload and an edit. Signing in and
the routes that do not read the library keep working, so the person can see
the message. One operator line names the user and the folder, once per
process, never an absolute path. A link to a folder inside the music folder
keeps working as before."""

import contextlib
import errno
import logging
import os
import shutil
import uuid
from collections.abc import Iterator
from pathlib import Path
from typing import TypedDict

import httpx
import pytest

from app.core import permission_refusal
from app.library import Library
from app.models import Track, TrackMetaData
from tests.conftest import AppClient, bearer, log_in

PASSWORD = "correct horse battery"
UNUSABLE = (
    "This account's music folder on the server is not usable. The server's admin needs to fix it."
)
REFUSED = (
    "The server doesn't have permission to read this music. The server's admin needs to fix it."
)


class _Sam(TypedDict):
    revision: int
    id: int
    folder: str
    token: str
    media: str
    track: str
    root: Path


@pytest.fixture
def fresh_names(monkeypatch: pytest.MonkeyPatch) -> None:
    """A fresh record of the paths already named, so a test counts its own lines."""
    monkeypatch.setattr(permission_refusal, "_named", permission_refusal.NamedPaths(limit=1000))


@pytest.fixture
def sam(app_client: AppClient, tmp_path: Path) -> _Sam:
    """Sam, signed up and holding one track in their library."""
    db = app_client.app.state.database
    body = app_client.post("/auth/register", json={"username": "Sam", "password": PASSWORD}).json()
    user_id = body["user"]["id"]
    folder = db.get_user(user_id)["library_folder"]
    source = tmp_path / "music" / folder / "Radiohead" / "Lucky.flac"
    source.parent.mkdir(parents=True, exist_ok=True)
    source.write_bytes(b"not really flac")
    track = Track(
        file_path=source,
        metadata=TrackMetaData(
            title="Lucky",
            artist="Radiohead",
            album="OK Computer",
            codec="flac",
            duration=1.0,
            bitrate_kbps=900.0,
            sample_rate_hz=44100,
            channels=2,
            track_number=1,
            disc_number=1,
        ),
    )
    assert Library(db, user_id).add_track(track)
    revision = db.get_track_by_uuid(track.uuid_id, owner_id=user_id).revision
    return {
        "revision": revision,
        "id": user_id,
        "folder": folder,
        "token": body["token"],
        "media": body["media_token"],
        "track": track.uuid_id,
        "root": tmp_path / "music" / folder,
    }


def _relink(sam: _Sam, target: Path) -> None:
    """Move Sam's library folder to ``target`` and leave a link in its place."""
    sam["root"].rename(target)
    sam["root"].symlink_to(target, target_is_directory=True)


def _requests(app_client: AppClient, sam: _Sam) -> dict[str, httpx.Response]:
    headers = bearer(sam["token"])
    item = str(uuid.uuid4())
    admin = app_client.headers.pop("Authorization", None)  # a stream signs in by its URL
    try:
        stream = app_client.get(
            f"/tracks/{sam['track']}/stream",
            params={"quality": "original", "access_token": sam["media"]},
        )
    finally:
        if admin is not None:
            app_client.headers["Authorization"] = admin
    return {
        "browse": app_client.get("/changes", headers=headers),
        "stream": stream,
        "upload": app_client.post(
            "/tracks/uploads",
            headers=headers,
            json={
                "batch_uuid": str(uuid.uuid4()),
                "items": [
                    {"item_uuid": item, "filename": "a.flac", "byte_length": 3, "sha256": "ab" * 32}
                ],
            },
        ),
        "edit": app_client.patch(
            f"/tracks/{sam['track']}",
            headers=headers,
            json={"base_revision": sam["revision"], "title": "Lucky (live)"},
        ),
    }


def test_a_library_folder_linked_outside_the_music_folder_answers_one_typed_error(
    app_client: AppClient, sam: _Sam, tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    _relink(sam, tmp_path / "outside")

    with caplog.at_level(logging.WARNING, logger="uvicorn.error"):
        answers = _requests(app_client, sam)
        again = app_client.get("/changes", headers=bearer(sam["token"]))

    for name, response in [*answers.items(), ("browse again", again)]:
        assert response.status_code == 503, (name, response.text)
        assert response.json()["detail"] == {
            "error": "library_folder_unusable",
            "message": UNUSABLE,
            "retryable": False,
        }, name
    lines = [
        r
        for r in caplog.records
        if r.name == "uvicorn.error" and "library folder" in r.getMessage()
    ]
    assert len(lines) == 1  # once, not per request
    message = lines[0].getMessage()
    assert str(sam["id"]) in message and sam["folder"] in message
    assert str(tmp_path) not in message
    assert not any(r.exc_info for r in caplog.records)  # no traceback anywhere


def test_signing_in_and_the_account_routes_keep_working(
    app_client: AppClient, sam: _Sam, tmp_path: Path
) -> None:
    _relink(sam, tmp_path / "outside")
    app_client.headers.pop("Authorization")

    signed_in = log_in(app_client, "Sam", PASSWORD)
    headers = bearer(signed_in["token"])

    assert app_client.get("/auth/me", headers=headers).status_code == 200
    assert app_client.get("/app/info", headers=headers).status_code == 200


def test_a_library_folder_linked_inside_the_music_folder_works_as_before(
    app_client: AppClient, sam: _Sam, tmp_path: Path
) -> None:
    _relink(sam, tmp_path / "music" / "zz-real-sam")

    answers = _requests(app_client, sam)

    assert answers["browse"].status_code == 200
    assert answers["edit"].status_code == 200, answers["edit"].text
    assert answers["upload"].status_code == 201, answers["upload"].text
    assert answers["stream"].status_code in (200, 206), answers["stream"].text


def test_a_library_folder_that_is_a_link_loop_answers_the_same_typed_error(
    app_client: AppClient, sam: _Sam, tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    sam["root"].rename(tmp_path / "moved")
    other = tmp_path / "music" / "zz-loop"
    sam["root"].symlink_to(other, target_is_directory=True)
    other.symlink_to(sam["root"], target_is_directory=True)

    with caplog.at_level(logging.WARNING, logger="uvicorn.error"):
        answers = _requests(app_client, sam)

    for name, response in answers.items():
        assert response.status_code == 503, (name, response.text)
        assert response.json()["detail"] == {
            "error": "library_folder_unusable",
            "message": UNUSABLE,
            "retryable": False,
        }, name
    lines = [
        r.getMessage()
        for r in caplog.records
        if r.name == "uvicorn.error" and "library folder" in r.getMessage()
    ]
    assert len(lines) == 1
    assert "loop of symbolic links" in lines[0]
    assert "not a plain folder name" not in lines[0]
    assert str(tmp_path) not in lines[0]
    assert not any(r.exc_info for r in caplog.records)  # no traceback anywhere


@contextlib.contextmanager
def _mode_000(path: Path) -> Iterator[None]:
    """``path`` at mode 000, its mode given back before the test ends."""
    if os.geteuid() == 0:
        pytest.skip("root is not stopped by a folder's mode")
    original = path.stat().st_mode & 0o7777
    path.chmod(0)
    try:
        yield
    finally:
        path.chmod(original)


def _post_job(app_client: AppClient, sam: _Sam) -> httpx.Response:
    return app_client.post(
        "/jobs",
        headers=bearer(sam["token"]),
        json={
            "type": "conversion",
            "uuid_id": sam["track"],
            "params": {"target_codec": "aac", "target_bitrate_kbps": 192},
            "base_revision": sam["revision"],
        },
    )


def test_a_library_folder_at_mode_000_answers_the_permission_sentence_on_every_route(
    app_client: AppClient,
    sam: _Sam,
    tmp_path: Path,
    caplog: pytest.LogCaptureFixture,
    fresh_names: None,
) -> None:
    with _mode_000(sam["root"]), caplog.at_level(logging.WARNING, logger="uvicorn.error"):
        answers = _requests(app_client, sam)
        answers["job"] = _post_job(app_client, sam)

    for name, response in answers.items():
        assert response.status_code == 503, (name, response.text)
        assert response.json()["detail"] == {
            "error": "library_folder_unusable",
            "message": REFUSED,
            "retryable": False,
        }, name
    every = [r.getMessage() for r in caplog.records if r.name == "uvicorn.error"]
    lines = [line for line in every if "Permission refused for user" in line]
    assert lines == [  # once, not per request
        f'Permission refused for user {sam["id"]} on "{sam["folder"]}" in the music folder: the'
        ' server tried to enter the folder, and the system answered "Permission denied".'
    ]
    assert not [line for line in every if "music library folder of user" in line]
    assert not [line for line in every if str(tmp_path) in line]
    assert not any(r.exc_info for r in caplog.records)  # no traceback anywhere


def test_an_unusable_library_folder_is_reported_once_for_each_reason(
    app_client: AppClient,
    sam: _Sam,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    fresh_names: None,
) -> None:
    probe = os.path.join(os.fspath(sam["root"]), ".")
    real_lstat = os.lstat
    headers = bearer(sam["token"])

    def lstat(path: str | os.PathLike[str], *, dir_fd: int | None = None) -> os.stat_result:
        if os.fspath(path) == probe:
            raise PermissionError(errno.EACCES, "Permission denied")
        return real_lstat(path, dir_fd=dir_fd)

    with caplog.at_level(logging.WARNING, logger="uvicorn.error"):
        with monkeypatch.context() as denied:
            denied.setattr(os, "lstat", lstat)
            for _ in range(2):
                assert app_client.get("/changes", headers=headers).status_code == 503

        lines = [
            r.getMessage()
            for r in caplog.records
            if r.name == "uvicorn.error" and "Permission refused for user" in r.getMessage()
        ]
        assert len(lines) == 1
        assert not [r for r in caplog.records if "cannot be entered or read" in r.getMessage()]
        caplog.clear()

        sam["root"].rename(tmp_path / "moved")
        other = tmp_path / "music" / "zz-loop"
        sam["root"].symlink_to(other, target_is_directory=True)
        other.symlink_to(sam["root"], target_is_directory=True)
        for _ in range(2):
            assert app_client.get("/changes", headers=headers).status_code == 503

    lines = [
        r.getMessage()
        for r in caplog.records
        if r.name == "uvicorn.error" and "library folder" in r.getMessage()
    ]
    assert len(lines) == 1
    assert "loop of symbolic links" in lines[0]


def test_a_library_folder_not_made_yet_browses(app_client: AppClient, sam: _Sam) -> None:
    shutil.rmtree(sam["root"])

    assert not sam["root"].exists()
    assert app_client.get("/changes", headers=bearer(sam["token"])).status_code == 200


def test_a_sub_folder_at_mode_000_inside_a_usable_folder_still_browses(
    app_client: AppClient, sam: _Sam
) -> None:
    with _mode_000(sam["root"] / "Radiohead"):
        response = app_client.get("/changes", headers=bearer(sam["token"]))

    assert response.status_code == 200, response.text


@pytest.mark.parametrize(
    "fault",
    [
        NotADirectoryError(errno.ENOTDIR, "Not a directory"),
        OSError(errno.EIO, "Input/output error"),
        OSError(errno.ESTALE, "Stale file handle"),
    ],
    ids=["not a folder", "io fault", "stale handle"],
)
def test_only_a_refused_look_makes_the_library_folder_unusable(
    app_client: AppClient,
    sam: _Sam,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    fault: OSError,
) -> None:
    probe = os.path.join(os.fspath(sam["root"]), ".")
    real_lstat = os.lstat

    def lstat(path: str | os.PathLike[str], *, dir_fd: int | None = None) -> os.stat_result:
        if os.fspath(path) == probe:
            raise fault
        return real_lstat(path, dir_fd=dir_fd)

    monkeypatch.setattr(os, "lstat", lstat)

    with caplog.at_level(logging.WARNING, logger="uvicorn.error"):
        response = app_client.get("/changes", headers=bearer(sam["token"]))

    assert response.status_code == 200, response.text
    assert not [
        r
        for r in caplog.records
        if r.name == "uvicorn.error" and "library folder" in r.getMessage()
    ]
