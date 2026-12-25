"""The exact answers of the routes tested here.

Characterization tests: each one asserts the exact status and the exact JSON
body (or header) a route answers. A failure arm is reached by replacing a
method on an object or class (the app's Database instance, ``TrackEditor``,
``ConversionOrchestrator``); every such test also asserts the replacement was
called.
"""

import sqlite3
from pathlib import Path
from types import SimpleNamespace

import pytest
from fastapi.testclient import TestClient

from app.core.api_errors import database_busy_error
from app.core.storage_purposes import CONVERSION
from app.database import (
    ConversionJobActive,
    EmptyTrackEdit,
    RevisionConflict,
    TrackNotFound,
    TrackPendingDeletion,
)
from app.database.database import Database
from app.models import Track, TrackMetaData
from app.services.conversion import (
    ConversionOrchestrator,
    ConversionRequestInvalid,
    InsufficientDiskSpace,
    MasterNotFound,
    NoOpConversion,
    PendingRecovery,
    TargetPathTaken,
)
from app.services.ffmpeg_runner import NO_OPTIONS, ToolOptions
from app.services.metadata import TagWriteError, write_metadata_tags
from app.services.track_edit_errors import NewFolderRefused
from app.services.track_editor import MasterSwapPending, MasterWriteError, NameInUse, TrackEditor
from tests.conftest import AppClient, OpenAppClient
from tests.jobs_api_fixtures import _hold_worker, _post_job
from tests.pending_deletion import mark_pending_deletion
from tests.sqlite_helpers import sqlite_error
from tests.test_api import add_tracks_to_client
from tests.test_jobs_api import _add_track_with_file as _add_convertible_track
from tests.test_track_source import _install_coordinator
from tests.tool_call_capture import bound_to
from tests.tool_stand_ins import copying_tags

UNKNOWN = "00000000-0000-4000-8000-000000000000"
SOME_UUID = "00000000-0000-4000-8000-000000000001"

BUSY = {"detail": database_busy_error().detail}
PENDING_DELETION = {
    "detail": {
        "error": "track_pending_deletion",
        "message": "This track is being deleted.",
        "retryable": True,
    }
}
TOO_LARGE = {
    "detail": {
        "error": "request_too_large",
        "message": "Request body exceeds the size limit.",
        "retryable": False,
    }
}
REVISION_CONFLICT_7 = b'{"detail":{"error":"revision_conflict","current_revision":7}}'

# A JSON body one byte over the 64 KiB cap of these routes.
OVERSIZED_BODY = b'{"x":"' + b"a" * (64 * 1024 + 1 - 8) + b'"}'
assert len(OVERSIZED_BODY) == 64 * 1024 + 1


@pytest.fixture
def client(app_client: AppClient) -> AppClient:
    return app_client


def _replace(
    monkeypatch: pytest.MonkeyPatch, owner: object, name: str, outcome: object
) -> list[tuple[tuple[object, ...], dict[str, object]]]:
    """Replace ``owner.name`` by a fake that records each call and raises
    ``outcome`` when it is an exception, else returns it."""
    calls: list[tuple[tuple[object, ...], dict[str, object]]] = []

    def fake(*args: object, **kwargs: object) -> object:
        calls.append((args, kwargs))
        if isinstance(outcome, BaseException):
            raise outcome
        return outcome

    monkeypatch.setattr(owner, name, fake)
    return calls


def _db(client: AppClient) -> Database:
    """The app's Database instance; every Library call goes through it."""
    return client.app.state.database


# ── GET / ────────────────────────────────────────────────────────────────────


def test_root_answers_healthy(module_app_client: AppClient) -> None:
    client = module_app_client
    r = client.get("/")

    assert r.status_code == 200
    assert r.json() == {"message": "Healthy"}


# ── GET /tracks ──────────────────────────────────────────────────────────────


@pytest.mark.parametrize(
    ("cursor", "detail"),
    [
        ("not json", "Cursor could not be decoded for json"),
        ("[1, 2]", "Cursor did not decode to a dict"),
        ("{}", "Cursor could not be decoded for json"),
        ('{"order_parameters": []}', "Invalid dictionary keys for the cursor_dict"),
    ],
)
def test_tracks_bad_cursor_is_400(module_app_client: AppClient, cursor: str, detail: str) -> None:
    client = module_app_client
    r = client.get("/tracks", params={"cursor": cursor})

    assert r.status_code == 400
    assert r.json() == {"detail": detail}


def test_tracks_album_without_artist_is_422(module_app_client: AppClient) -> None:
    client = module_app_client
    r = client.get("/tracks", params={"album_id": 1})

    assert r.status_code == 422
    assert r.json() == {"detail": "album_id requires artist_id"}


def test_tracks_limit_zero_is_422(module_app_client: AppClient) -> None:
    client = module_app_client
    r = client.get("/tracks", params={"limit": 0})

    assert r.status_code == 422
    assert r.json() == {
        "detail": [
            {
                "type": "greater_than_equal",
                "loc": ["query", "limit"],
                "msg": "Input should be greater than or equal to 1",
                "input": "0",
                "ctx": {"ge": 1},
            }
        ]
    }


# ── GET /changes ─────────────────────────────────────────────────────────────


def test_changes_fetch_failure_is_500(client: AppClient, monkeypatch: pytest.MonkeyPatch) -> None:
    calls = _replace(monkeypatch, _db(client), "get_changes", RuntimeError("boom"))
    quiet = TestClient(client.app, raise_server_exceptions=False)
    quiet.headers.update({"Authorization": client.headers["Authorization"]})

    r = quiet.get("/changes")

    assert calls
    assert r.status_code == 500
    assert r.text == "Internal Server Error"


def test_changes_negative_revision_is_422(module_app_client: AppClient) -> None:
    client = module_app_client
    r = client.get("/changes", params={"after_revision": -1})

    assert r.status_code == 422
    assert r.json() == {
        "detail": [
            {
                "type": "greater_than_equal",
                "loc": ["query", "after_revision"],
                "msg": "Input should be greater than or equal to 0",
                "input": "-1",
                "ctx": {"ge": 0},
            }
        ]
    }


# ── GET /artists ─────────────────────────────────────────────────────────────


@pytest.mark.parametrize(
    ("cursor", "detail"),
    [
        ("not json", "Cursor could not be decoded as JSON"),
        ("[1, 2]", "Cursor did not decode to a dict"),
        ('{"order_parameters": []}', "Invalid dictionary keys for the cursor"),
    ],
)
def test_artists_bad_cursor_is_400(module_app_client: AppClient, cursor: str, detail: str) -> None:
    client = module_app_client
    r = client.get("/artists", params={"cursor": cursor})

    assert r.status_code == 400
    assert r.json() == {"detail": detail}


# ── GET /albums ──────────────────────────────────────────────────────────────


@pytest.mark.parametrize(
    ("cursor", "detail"),
    [
        ("not json", "Cursor could not be decoded as JSON"),
        ("[1, 2]", "Cursor did not decode to a dict"),
        ('{"order_parameters": []}', "Invalid dictionary keys for the cursor"),
    ],
)
def test_albums_bad_cursor_is_400(module_app_client: AppClient, cursor: str, detail: str) -> None:
    client = module_app_client
    r = client.get("/albums", params={"cursor": cursor})

    assert r.status_code == 400
    assert r.json() == {"detail": detail}


def test_albums_limit_over_max_is_422(module_app_client: AppClient) -> None:
    client = module_app_client
    r = client.get("/albums", params={"limit": 1001})

    assert r.status_code == 422
    assert r.json() == {
        "detail": [
            {
                "type": "less_than_equal",
                "loc": ["query", "limit"],
                "msg": "Input should be less than or equal to 1000",
                "input": "1001",
                "ctx": {"le": 1000},
            }
        ]
    }


# ── GET /search ──────────────────────────────────────────────────────────────


def test_search_no_valid_types_is_400(module_app_client: AppClient) -> None:
    client = module_app_client
    r = client.get("/search", params={"q": "x", "types": "songs,people"})

    assert r.status_code == 400
    assert r.json() == {"detail": "No valid types specified"}


@pytest.mark.parametrize(
    ("params", "error"),
    [
        (
            {},
            {"type": "missing", "loc": ["query", "q"], "msg": "Field required", "input": None},
        ),
        (
            {"q": ""},
            {
                "type": "string_too_short",
                "loc": ["query", "q"],
                "msg": "String should have at least 1 character",
                "input": "",
                "ctx": {"min_length": 1},
            },
        ),
        (
            {"q": "x", "limit": 51},
            {
                "type": "less_than_equal",
                "loc": ["query", "limit"],
                "msg": "Input should be less than or equal to 50",
                "input": "51",
                "ctx": {"le": 50},
            },
        ),
    ],
    ids=["q-missing", "q-empty", "limit-51"],
)
def test_search_validation_is_422(
    module_app_client: AppClient, params: dict[str, str | int], error: dict[str, object]
) -> None:
    client = module_app_client
    r = client.get("/search", params=params)

    assert r.status_code == 422
    assert r.json() == {"detail": [error]}


# ── GET /cover_art/{id} ──────────────────────────────────────────────────────


def _own_art(client: AppClient, tmp_path: Path, name: str, data: bytes | None) -> int:
    """A cover art row at ``data/cover_art/<name>`` referenced by one of the
    admin's tracks; the file is written only when ``data`` is given."""
    state = client.app.state
    path = tmp_path / "data" / "cover_art" / name
    path.parent.mkdir(parents=True, exist_ok=True)
    if data is not None:
        path.write_bytes(data)
    art_id = state.database.insert_cover_art(
        sha256=name, phash="0" * 16, phash_prefix="00", file_path=str(path)
    )
    track = Track(
        file_path=tmp_path / "music" / "admin" / f"{name}.flac",
        metadata=TrackMetaData(
            title=name,
            artist="A",
            album="B",
            codec="flac",
            duration=1.0,
            has_album_art=True,
            cover_art_id=art_id,
        ),
    )
    assert state.admin_library.add_track(track)
    return art_id


def test_cover_art_own_row_with_missing_file_is_404(client: AppClient, tmp_path: Path) -> None:
    art_id = _own_art(client, tmp_path, "gone.png", None)

    r = client.get(f"/cover_art/{art_id}")

    assert r.status_code == 404
    assert r.json() == {"detail": "Cover art not found"}


@pytest.mark.parametrize(
    ("name", "content_type"),
    [("art.png", "image/png"), ("art.dat", "image/jpeg")],
)
def test_cover_art_content_type_and_cache_control(
    client: AppClient, tmp_path: Path, name: str, content_type: str
) -> None:
    art_id = _own_art(client, tmp_path, name, b"image-bytes")

    r = client.get(f"/cover_art/{art_id}")

    assert r.status_code == 200
    assert r.content == b"image-bytes"
    assert r.headers["content-type"] == content_type
    assert r.headers["cache-control"] == "private, max-age=31536000, immutable"


def test_cover_art_busy_is_503(client: AppClient, monkeypatch: pytest.MonkeyPatch) -> None:
    calls = _replace(
        monkeypatch,
        _db(client),
        "get_owned_cover_art",
        sqlite_error("database is locked"),
    )

    r = client.get("/cover_art/1")

    assert calls
    assert r.status_code == 503
    assert r.json() == BUSY


# ── GET /tracks/{uuid}/stream ────────────────────────────────────────────────


def _add_stream_track(
    client: AppClient,
    tmp_path: Path,
    name: str,
    codec: str | None,
    bitrate_kbps: float | None = None,
) -> Track:
    path = tmp_path / name
    path.write_bytes(b"source-bytes" * 20)
    track = Track(
        file_path=path,
        metadata=TrackMetaData(title=name, duration=1.0, codec=codec, bitrate_kbps=bitrate_kbps),
    )
    assert client.app.state.admin_library.add_track(track=track)
    return client.app.state.admin_library.get_track_by_uuid(track.uuid_id)


def test_stream_unsupported_quality_is_422(module_app_client: AppClient) -> None:
    client = module_app_client
    r = client.get(f"/tracks/{UNKNOWN}/stream", params={"quality": "999"})

    assert r.status_code == 422
    assert r.json() == {"detail": "Unsupported quality preset: 999"}


def test_stream_unknown_track_is_404(module_app_client: AppClient) -> None:
    client = module_app_client
    r = client.get(f"/tracks/{UNKNOWN}/stream")

    assert r.status_code == 404
    assert r.json() == {"detail": f"Could not find track with uuid: {UNKNOWN}"}


def test_stream_encode_failure_is_500(client: AppClient, tmp_path: Path) -> None:
    calls: list = []

    def failing_transcode(
        src: Path, dst: Path, bitrate: int, options: ToolOptions = NO_OPTIONS
    ) -> bool:
        calls.append(bitrate)
        return False

    _install_coordinator(client, failing_transcode)
    track = _add_stream_track(client, tmp_path, "song.mp3", "mp3", 320.0)

    r = client.get(f"/tracks/{track.uuid_id}/stream", params={"quality": "128"})

    assert calls
    assert r.status_code == 500
    assert r.json() == {"detail": f"Unable to encode track {track.uuid_id} at quality 128"}


def test_stream_pending_deletion_is_410(client: AppClient, tmp_path: Path) -> None:
    track = _add_stream_track(client, tmp_path, "song.mp3", "mp3", 320.0)
    mark_pending_deletion(Path(_db(client).context.database_path), track.uuid_id)

    r = client.get(f"/tracks/{track.uuid_id}/stream")

    assert r.status_code == 410
    assert r.json() == PENDING_DELETION


def test_stream_unknown_codec_no_suffix_falls_back(client: AppClient, tmp_path: Path) -> None:
    track = _add_stream_track(client, tmp_path, "song", None)

    r = client.get(f"/tracks/{track.uuid_id}/stream", params={"quality": "original"})

    assert r.status_code == 200
    assert r.content == b"source-bytes" * 20
    assert r.headers["content-type"] == "audio/octet-stream"
    assert r.headers["x-audio-extension"] == "audio"
    assert r.headers["x-audio-codec"] == ""
    assert r.headers["x-track-revision"] == str(track.revision)
    assert "x-audio-bitrate-kbps" not in r.headers


def test_stream_unmapped_codec_uses_source_suffix(client: AppClient, tmp_path: Path) -> None:
    track = _add_stream_track(client, tmp_path, "song.opus", "opus", 96.0)

    r = client.get(f"/tracks/{track.uuid_id}/stream")

    assert r.status_code == 200
    assert r.headers["content-type"] == "audio/opus"
    assert r.headers["x-audio-extension"] == "opus"
    assert r.headers["x-audio-codec"] == "opus"
    assert r.headers["x-audio-bitrate-kbps"] == "96"
    assert r.headers["x-track-revision"] == str(track.revision)


def test_stream_transcoded_headers(client: AppClient, tmp_path: Path) -> None:
    calls: list = []

    def transcode(src: Path, dst: Path, bitrate: int, options: ToolOptions = NO_OPTIONS) -> bool:
        calls.append(bitrate)
        Path(dst).parent.mkdir(parents=True, exist_ok=True)
        Path(dst).write_bytes(b"encoded")
        return True

    _install_coordinator(client, transcode)
    track = _add_stream_track(client, tmp_path, "song.mp3", "mp3", 320.0)

    r = client.get(f"/tracks/{track.uuid_id}/stream", params={"quality": "128"})

    assert calls == [128]
    assert r.status_code == 200
    assert r.content == b"encoded"
    assert r.headers["content-type"] == "audio/mp4"
    assert r.headers["x-audio-extension"] == "m4a"
    assert r.headers["x-audio-codec"] == "aac"
    assert r.headers["x-audio-bitrate-kbps"] == "128"
    assert r.headers["x-track-revision"] == str(track.revision)


# ── POST /tracks/warm ────────────────────────────────────────────────────────


def test_warm_too_many_uuids_is_422(module_app_client: AppClient) -> None:
    client = module_app_client
    body = {"current_index": 0, "quality": "128", "track_uuids": [UNKNOWN] * 501}

    r = client.post("/tracks/warm", json=body)

    assert r.status_code == 422
    assert r.json() == {"detail": "Too many track_uuids: max 500"}


def test_warm_unsupported_quality_is_422(module_app_client: AppClient) -> None:
    client = module_app_client
    body = {"current_index": 0, "quality": "999", "track_uuids": [UNKNOWN]}

    r = client.post("/tracks/warm", json=body)

    assert r.status_code == 422
    assert r.json() == {"detail": "Unsupported quality preset: 999"}


def test_warm_body_validation_is_422(module_app_client: AppClient) -> None:
    client = module_app_client
    r = client.post("/tracks/warm", json={"current_index": 0, "track_uuids": []})

    assert r.status_code == 422
    assert r.json() == {
        "detail": [{"type": "missing", "loc": ["body", "quality"], "msg": "Field required"}]
    }


# ── GET/PUT /settings/quality ────────────────────────────────────────────────


def test_get_quality_default(module_app_client: AppClient) -> None:
    client = module_app_client
    r = client.get("/settings/quality")

    assert r.status_code == 200
    assert r.json() == {"quality": "original"}


def test_put_quality_unsupported_is_422(module_app_client: AppClient) -> None:
    client = module_app_client
    r = client.put("/settings/quality", json={"quality": "999"})

    assert r.status_code == 422
    assert r.json() == {"detail": "Unsupported quality preset: 999"}


def test_put_quality_persist_failure_is_500(
    client: AppClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    calls = _replace(monkeypatch, _db(client), "set_user_setting", RuntimeError("boom"))

    r = client.put("/settings/quality", json={"quality": "192"})

    assert calls
    assert r.status_code == 500
    assert r.json() == {"detail": "Failed to persist default quality setting"}


def test_put_quality_ok(client: AppClient, monkeypatch: pytest.MonkeyPatch) -> None:
    coordinator = client.app.state.encoder_coordinator
    submitted = []
    monkeypatch.setattr(coordinator, "all_uuids_fn", lambda: ["uuid-a"])
    monkeypatch.setattr(
        coordinator,
        "_submit_warm",
        lambda uuid_id, quality, generation: submitted.append((uuid_id, quality)),
    )

    r = client.put("/settings/quality", json={"quality": "192"})

    assert r.status_code == 200
    # The master admin's default moved off "original" and the library has a track:
    # a warm pass is submitted.
    assert r.json() == {"quality": "192", "warming": True}
    assert submitted == [("uuid-a", "192")]


def test_put_quality_with_an_empty_library_is_not_warming(client: AppClient) -> None:
    r = client.put("/settings/quality", json={"quality": "192"})

    assert r.status_code == 200
    # Nothing to warm: no warm pass is submitted, so none is reported.
    assert r.json() == {"quality": "192", "warming": False}


# ── GET /tracks/{uuid} ───────────────────────────────────────────────────────


def test_get_track_unknown_is_404(module_app_client: AppClient) -> None:
    client = module_app_client
    r = client.get(f"/tracks/{UNKNOWN}")

    assert r.status_code == 404
    assert r.json() == {"detail": "Track not found"}


def test_get_track_ok(client: AppClient) -> None:
    track = add_tracks_to_client(client)[0]

    r = client.get(f"/tracks/{track.uuid_id}")

    assert r.status_code == 200
    body = r.json()
    assert set(body) == {
        "uuid_id",
        "metadata",
        "created_at",
        "last_updated",
        "revision",
        "master_size",
        "bits_per_sample",
        "file_version",
    }
    assert body["uuid_id"] == track.uuid_id
    stored = client.app.state.admin_library.get_track_by_uuid(track.uuid_id)
    assert body["revision"] == stored.revision


# ── PATCH /tracks/{uuid} ─────────────────────────────────────────────────────


@pytest.mark.parametrize(
    ("raised", "status", "body"),
    [
        (TrackNotFound(SOME_UUID), 404, {"detail": "Track not found"}),
        (TrackPendingDeletion(SOME_UUID), 409, PENDING_DELETION),
        (
            EmptyTrackEdit(),
            422,
            {"detail": "Edit would leave the track with no title, artist, album, or album artist"},
        ),
        (TagWriteError("tags"), 500, {"detail": "Master file write failed: tags"}),
        (
            TagWriteError("tags", is_final=True),
            422,
            {
                "detail": {
                    "error": "master_write_failed",
                    "message": "The new tags can't be written to this track's file."
                    " Nothing was changed.",
                    "retryable": False,
                }
            },
        ),
        (MasterWriteError("move"), 500, {"detail": "Master file write failed: move"}),
        (
            NewFolderRefused(),
            500,
            {
                "detail": {
                    "error": "track_folder_not_writable",
                    "message": "The server doesn't have permission to write to the folder where"
                    " this track's file would go. The server's admin needs to fix it."
                    " Nothing was changed.",
                    "retryable": False,
                }
            },
        ),
        (sqlite_error("database is locked"), 503, BUSY),
    ],
    ids=[
        "not-found",
        "pending-deletion",
        "empty-edit",
        "tag-write",
        "tag-write-final",
        "master-write",
        "new-folder-refused",
        "busy",
    ],
)
def test_patch_error_answers(
    client: AppClient,
    monkeypatch: pytest.MonkeyPatch,
    raised: Exception,
    status: int,
    body: dict[str, object],
) -> None:
    calls = _replace(monkeypatch, TrackEditor, "apply_edit", raised)

    r = client.patch(f"/tracks/{SOME_UUID}", json={"base_revision": 1, "title": "T"})

    assert len(calls) == 1
    assert r.status_code == status
    assert r.json() == body


def test_patch_with_a_pending_master_swap_answers_the_saved_revision(
    client: AppClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    calls = _replace(monkeypatch, TrackEditor, "apply_edit", MasterSwapPending(8))

    r = client.patch(f"/tracks/{SOME_UUID}", json={"base_revision": 7, "title": "T"})

    assert len(calls) == 1
    assert r.status_code == 200
    assert r.json() == {
        "uuid_id": SOME_UUID,
        "revision": 8,
        "master_written": False,
        "master_pending": True,
    }


def test_patch_name_in_use_answers_409_with_its_own_code(
    client: AppClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    calls = _replace(monkeypatch, TrackEditor, "apply_edit", NameInUse())

    r = client.patch(f"/tracks/{SOME_UUID}", json={"base_revision": 1, "title": "T"})

    assert len(calls) == 1
    assert r.status_code == 409
    assert r.json() == {
        "detail": {
            "error": "name_in_use",
            "message": "Another track in your library already has this file name.",
            "retryable": False,
        }
    }
    # Not the revision-conflict body the edit outbox reads.
    assert r.content != REVISION_CONFLICT_7
    assert set(r.json()["detail"]) == {"error", "message", "retryable"}


def test_patch_unrelated_file_at_the_new_path_is_refused_for_good(
    client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    # The real editor: an unrelated file (no track's row names it) stands where
    # the edit would put the master. An answer worth repeating would be repeated forever.
    monkeypatch.setattr(
        "app.services.track_editor.write_metadata_tags", bound_to(write_metadata_tags)(copying_tags)
    )
    audio = tmp_path / "music" / "admin" / "Old" / "song.m4a"
    audio.parent.mkdir(parents=True)
    audio.write_bytes(b"master")
    occupied = tmp_path / "music" / "admin" / "New" / "song.m4a"
    occupied.parent.mkdir(parents=True)
    occupied.write_bytes(b"someone else's file")
    track = Track(
        file_path=audio,
        metadata=TrackMetaData(
            codec="aac",
            duration=1.0,
            bitrate_kbps=128.0,
            sample_rate_hz=44100,
            channels=2,
            title="T",
            artist="Old",
        ),
    )
    owner = client.app.state.admin_library.owner_id
    assert _db(client).add_track(track, owner_id=owner)
    master_bytes = audio.read_bytes()

    r = client.patch(
        f"/tracks/{track.uuid_id}",
        json={"base_revision": 1, "write_mode": "db_and_master", "artist": "New"},
    )

    assert r.status_code == 409
    assert r.json()["detail"] == {
        "error": "name_in_use",
        "message": "A file is already where a track's file would go. Nothing was changed.",
        "retryable": False,
    }
    assert occupied.read_bytes() == b"someone else's file"
    assert audio.read_bytes() == master_bytes


def test_patch_revision_conflict_bytes(client: AppClient, monkeypatch: pytest.MonkeyPatch) -> None:
    calls = _replace(monkeypatch, TrackEditor, "apply_edit", RevisionConflict(SOME_UUID, 1, 7))

    r = client.patch(f"/tracks/{SOME_UUID}", json={"base_revision": 1, "title": "T"})

    assert len(calls) == 1
    assert r.status_code == 409
    assert r.content == REVISION_CONFLICT_7


def test_patch_other_operational_error_propagates(
    client: AppClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    calls = _replace(
        monkeypatch, TrackEditor, "apply_edit", sqlite3.OperationalError("disk I/O error")
    )

    with pytest.raises(sqlite3.OperationalError, match="disk I/O error"):
        client.patch(f"/tracks/{SOME_UUID}", json={"base_revision": 1, "title": "T"})

    assert len(calls) == 1


def test_patch_replaced_success_body(client: AppClient, monkeypatch: pytest.MonkeyPatch) -> None:
    calls = _replace(monkeypatch, TrackEditor, "apply_edit", (5, True))

    r = client.patch(f"/tracks/{SOME_UUID}", json={"base_revision": 1, "title": "T"})

    assert len(calls) == 1
    assert r.status_code == 200
    assert r.json() == {
        "uuid_id": SOME_UUID,
        "revision": 5,
        "master_written": True,
        "master_pending": False,
    }


def test_patch_real_db_only_edit(client: AppClient) -> None:
    track = add_tracks_to_client(client)[0]
    before = client.app.state.admin_library.get_track_by_uuid(track.uuid_id)

    r = client.patch(
        f"/tracks/{track.uuid_id}",
        json={"base_revision": before.revision, "title": "New title"},
    )

    after = client.app.state.admin_library.get_track_by_uuid(track.uuid_id)
    assert after.revision != before.revision
    assert after.metadata.title == "New title"
    assert r.status_code == 200
    assert r.json() == {
        "uuid_id": track.uuid_id,
        "revision": after.revision,
        "master_written": False,
        "master_pending": False,
    }


# ── POST /jobs ───────────────────────────────────────────────────────────────


@pytest.mark.parametrize(
    ("raised", "status", "body"),
    [
        (TrackNotFound(SOME_UUID), 404, {"detail": "Track not found"}),
        (TrackPendingDeletion(SOME_UUID), 409, PENDING_DELETION),
        (MasterNotFound(SOME_UUID), 404, {"detail": "Master file not found"}),
        (
            ConversionJobActive(SOME_UUID, 42),
            409,
            {"detail": {"error": "job_active", "job_id": 42}},
        ),
        (
            TargetPathTaken(taken_by="file"),
            409,
            {"detail": {"error": "target_exists", "taken_by": "file"}},
        ),
        (
            TargetPathTaken(taken_by="track"),
            409,
            {"detail": {"error": "target_exists", "taken_by": "track"}},
        ),
        (PendingRecovery(SOME_UUID), 409, {"detail": {"error": "pending_recovery"}}),
        (
            NoOpConversion(SOME_UUID),
            422,
            {"detail": "Target codec is the same lossless codec as the source"},
        ),
        (ConversionRequestInvalid("some text"), 422, {"detail": "some text"}),
        (
            InsufficientDiskSpace(
                "insufficient_storage",
                "Not enough free disk space on the server: 1.0 KB needed.",
                needed=1000,
                available=10,
            ),
            507,
            {
                "detail": {
                    "error": "insufficient_storage",
                    "message": "Not enough free disk space on the server: 1.0 KB needed.",
                    "retryable": True,
                    "needed": 1000,
                }
            },
        ),
        (
            InsufficientDiskSpace(
                "free_space_unknown",
                "Free disk space could not be determined.",
                needed=1000,
                available=None,
            ),
            507,
            {
                "detail": {
                    "error": "free_space_unknown",
                    "message": "Free disk space could not be determined.",
                    "retryable": True,
                    "needed": 1000,
                }
            },
        ),
        (sqlite_error("database is locked"), 503, BUSY),
    ],
    ids=[
        "not-found",
        "pending-deletion",
        "master-not-found",
        "job-active",
        "target-exists-file",
        "target-exists-track",
        "pending-recovery",
        "no-op",
        "request-invalid",
        "insufficient-storage",
        "free-space-unknown",
        "busy",
    ],
)
def test_post_job_error_answers(
    client: AppClient,
    monkeypatch: pytest.MonkeyPatch,
    raised: Exception,
    status: int,
    body: dict[str, object],
) -> None:
    calls = _replace(monkeypatch, ConversionOrchestrator, "enqueue", raised)

    r = _post_job(client, SOME_UUID, "aac", 1, 192)

    assert len(calls) == 1
    assert r.status_code == status
    assert r.json() == body


def test_a_conversion_short_of_disk_names_the_size_in_units(
    client: AppClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    ledger = client.app.state.storage_ledger
    monkeypatch.setattr(ledger, "_disk_usage", lambda _p: SimpleNamespace(free=0))
    monkeypatch.setattr(ledger, "_floor", 1)
    owner = client.app.state.admin_library.owner_id

    with pytest.raises(InsufficientDiskSpace) as refused:
        ledger.check(owner_id=owner, purpose=CONVERSION, nbytes=734003200)

    assert refused.value.message == "Not enough free disk space on the server: 700.0 MB needed."
    assert refused.value.needed == 734003200


def test_post_job_revision_conflict_bytes(
    client: AppClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    calls = _replace(
        monkeypatch, ConversionOrchestrator, "enqueue", RevisionConflict(SOME_UUID, 1, 7)
    )

    r = _post_job(client, SOME_UUID, "aac", 1, 192)

    assert len(calls) == 1
    assert r.status_code == 409
    assert r.content == REVISION_CONFLICT_7


def test_post_job_other_operational_error_propagates(
    client: AppClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    calls = _replace(
        monkeypatch, ConversionOrchestrator, "enqueue", sqlite3.OperationalError("disk I/O error")
    )

    with pytest.raises(sqlite3.OperationalError, match="disk I/O error"):
        _post_job(client, SOME_UUID, "aac", 1, 192)

    assert len(calls) == 1


def test_post_job_queued_job_full_body(client: AppClient, tmp_path: Path) -> None:
    held = _hold_worker(client)
    track = _add_convertible_track(client, tmp_path, codec="flac")

    r = _post_job(client, track.uuid_id, "aac", track.revision, 192)

    assert r.status_code == 200, r.text
    assert len(held.submitted) == 1
    body = r.json()
    row = client.app.state.admin_library.get_conversion_job(body["job_id"])
    assert r.json() == {
        "job_id": row["id"],
        "type": "conversion",
        "uuid_id": track.uuid_id,
        "target_codec": "aac",
        "target_container": "m4a",
        "target_bitrate": 192,
        "status": "queued",
        "error_text": None,
        "retryable": None,
        "created_at": row["created_at"],
        "updated_at": row["updated_at"],
    }


# ── GET /jobs, DELETE /jobs/{id} ─────────────────────────────────────────────


@pytest.mark.parametrize(
    ("params", "detail"),
    [
        ({"type": "x"}, "unsupported job type: x"),
        ({"status": "queued,bogus"}, "unsupported job status: queued,bogus"),
        ({"status": ","}, "unsupported job status: ,"),
    ],
)
def test_jobs_bad_filter_is_422(
    module_app_client: AppClient, params: dict[str, str], detail: str
) -> None:
    client = module_app_client
    r = client.get("/jobs", params=params)

    assert r.status_code == 422
    assert r.json() == {"detail": detail}


def test_jobs_busy_is_503(client: AppClient, monkeypatch: pytest.MonkeyPatch) -> None:
    calls = _replace(
        monkeypatch,
        _db(client),
        "list_conversion_jobs",
        sqlite_error("database is locked"),
    )

    r = client.get("/jobs")

    assert calls
    assert r.status_code == 503
    assert r.json() == BUSY


def test_jobs_negative_cursor_is_422(module_app_client: AppClient) -> None:
    client = module_app_client
    r = client.get("/jobs", params={"cursor": -1})

    assert r.status_code == 422
    assert r.json() == {
        "detail": [
            {
                "type": "greater_than_equal",
                "loc": ["query", "cursor"],
                "msg": "Input should be greater than or equal to 0",
                "input": "-1",
                "ctx": {"ge": 0},
            }
        ]
    }


def test_jobs_empty(module_app_client: AppClient) -> None:
    client = module_app_client
    r = client.get("/jobs")

    assert r.status_code == 200
    assert r.json() == {"data": [], "nextCursor": None}


def test_delete_unknown_job(module_app_client: AppClient) -> None:
    client = module_app_client
    r = client.delete("/jobs/999999")

    assert r.status_code == 200
    assert r.json() == {"cancelled": False}


# ── 413 on every JSON-body route ─────────────────────────────────────────────


@pytest.mark.parametrize(
    ("method", "path"),
    [
        ("POST", "/tracks/warm"),
        ("PUT", "/settings/quality"),
        ("PATCH", f"/tracks/{SOME_UUID}"),
        ("POST", "/jobs"),
    ],
)
def test_oversized_body_is_413(module_app_client: AppClient, method: str, path: str) -> None:
    client = module_app_client
    r = client.request(
        method, path, content=OVERSIZED_BODY, headers={"Content-Type": "application/json"}
    )

    assert r.status_code == 413
    assert r.json() == TOO_LARGE


# ── each app answers with its own settings ───────────────────────────────────


def _app_folders(name: str) -> dict:
    return {
        "data_dir": f"data-{name}",
        "music_dir": f"music-{name}",
        "import_dir": f"import-{name}",
    }


def test_two_apps_in_one_process_each_advertise_their_own_signup_switch(
    open_app_client: OpenAppClient,
) -> None:
    """The test fixture imports ``app.main`` and ``app.config`` afresh for each
    app while router modules stay loaded: a route that kept the settings of the
    first app it met would answer the second app with the first app's values."""
    answers = []
    for name, signup in (("one", "true"), ("two", "false")):
        with open_app_client(**_app_folders(name), env={"OSML_SIGNUP_ENABLED": signup}) as client:
            answers.append(client.get("/app/info").json()["auth"]["signup_enabled"])

    assert answers == [True, False]


def test_two_apps_in_one_process_each_answer_their_own_configured_quality(
    open_app_client: OpenAppClient,
) -> None:
    """As above, for the configured default quality a user without a stored
    setting gets (the master admin's is stored at start-up)."""
    answers = []
    for name, quality in (("one", "original"), ("two", "192")):
        with open_app_client(
            **_app_folders(name), env={"DEFAULT_STREAMING_QUALITY": quality}
        ) as client:
            registered = client.post(
                "/auth/register", json={"username": "sam", "password": "correct horse battery"}
            )
            assert registered.status_code == 201, registered.text
            sam = {"Authorization": f"Bearer {registered.json()['token']}"}
            answers.append(client.get("/settings/quality", headers=sam).json())

    assert answers == [{"quality": "original"}, {"quality": "192"}]


# ── /jobs numbers larger than SQLite's integer ───────────────────────────────


@pytest.mark.parametrize("job_id", ["99999999999999999999", "-99999999999999999999"])
def test_delete_job_with_an_id_beyond_sqlite_integers_is_a_no_op(
    module_app_client: AppClient, job_id: str
) -> None:
    r = module_app_client.delete(f"/jobs/{job_id}")

    assert r.status_code == 200
    assert r.json() == {"cancelled": False}


def test_jobs_cursor_beyond_sqlite_integers_is_422(module_app_client: AppClient) -> None:
    r = module_app_client.get("/jobs", params={"cursor": "99999999999999999999"})

    assert r.status_code == 422
    assert r.json()["detail"][0]["loc"] == ["query", "cursor"]
