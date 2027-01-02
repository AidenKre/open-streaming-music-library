"""Streaming quality is per caller, and the pre-warm tier (``default_cache``)
belongs to the master admin alone.

A friend's ``PUT /settings/quality`` writes only the friend's own
``user_settings`` row. It never changes ``EncoderCoordinator.default_quality``
(the admin's), so it neither deletes nor re-warms either cache tier.
"""

from pathlib import Path

import pytest
from fastapi import HTTPException
from fastapi.testclient import TestClient

from app.library import Library
from app.models import Track, TrackMetaData
from app.routers.qualities import requested_quality
from app.services.encoded_cache import CACHE_FILE_SUFFIX, EncodedCache
from app.services.encoder_coordinator import EncoderCoordinator
from tests.conftest import AppClient, ConfigureApp, OpenAppClient, bearer
from tests.owned_database import add_test_user
from tests.quality_fixtures import _store_quality
from tests.test_default_quality import (
    _install_fake_coordinator,
    _stored_quality,
)

PASSWORD = "correct horse battery"


@pytest.fixture
def client(app_client: AppClient) -> AppClient:
    return app_client


def _register(client: AppClient, username: str) -> tuple[int, dict[str, str]]:
    response = client.post("/auth/register", json={"username": username, "password": PASSWORD})
    assert response.status_code == 201, response.text
    body = response.json()
    return body["user"]["id"], bearer(body["token"])


def _cache_files(cache: EncodedCache) -> list[str]:
    return sorted(p.name for p in cache.ctx.cache_dir.iterdir() if p.is_file())


class TestPerCallerQuality:
    def test_a_friends_put_does_not_change_the_admins_default(self, client: AppClient) -> None:
        coordinator = _install_fake_coordinator(client)
        assert client.put("/settings/quality", json={"quality": "192"}).status_code == 200
        _, sam = _register(client, "sam")

        response = client.put("/settings/quality", json={"quality": "128"}, headers=sam)

        assert response.status_code == 200
        assert response.json() == {"quality": "128", "warming": False}
        assert coordinator.default_quality == "192"
        assert _stored_quality(client) == "192"

    def test_a_friends_put_persists_to_the_friends_own_settings(self, client: AppClient) -> None:
        _install_fake_coordinator(client)
        sam_id, sam = _register(client, "sam")

        client.put("/settings/quality", json={"quality": "128"}, headers=sam)

        assert _stored_quality(client, user_id=sam_id) == "128"
        assert client.get("/settings/quality", headers=sam).json()["quality"] == "128"
        # The admin has chosen none and still reads the server's default.
        assert _stored_quality(client) is None
        assert client.get("/settings/quality").json()["quality"] == "original"

    def test_a_friends_put_touches_neither_cache_tier(
        self, client: AppClient, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        coordinator = _install_fake_coordinator(client)
        assert client.put("/settings/quality", json={"quality": "192"}).status_code == 200
        _, sam = _register(client, "sam")
        default_before = _cache_files(client.app.state.default_cache)
        stream_before = _cache_files(client.app.state.encoded_cache)
        submitted = []
        monkeypatch.setattr(
            coordinator._executor, "submit", lambda fn, *a, **kw: submitted.append(fn)
        )

        client.put("/settings/quality", json={"quality": "320"}, headers=sam)

        assert submitted == []  # no cache-file deletion, no warm task
        assert _cache_files(client.app.state.default_cache) == default_before
        assert _cache_files(client.app.state.encoded_cache) == stream_before

    def test_a_friends_quality_stays_when_the_admin_changes_the_one_both_chose(
        self, client: AppClient
    ) -> None:
        coordinator = _install_fake_coordinator(client)
        sam_id, sam = _register(client, "sam")
        assert _stored_quality(client) is None
        assert client.put("/settings/quality", json={"quality": "256"}).status_code == 200
        response = client.put("/settings/quality", json={"quality": "256"}, headers=sam)
        assert response.json() == {"quality": "256", "warming": False}

        assert client.put("/settings/quality", json={"quality": "320"}).status_code == 200

        assert coordinator.default_quality == "320"
        assert _stored_quality(client) == "320"
        assert _stored_quality(client, user_id=sam_id) == "256"
        assert client.get("/settings/quality", headers=sam).json() == {"quality": "256"}

    def test_a_friends_invalid_put_is_rejected_and_stores_nothing(self, client: AppClient) -> None:
        sam_id, sam = _register(client, "sam")

        response = client.put("/settings/quality", json={"quality": "bogus"}, headers=sam)

        assert response.status_code == 422
        assert _stored_quality(client, user_id=sam_id) is None

    def test_the_admins_put_still_changes_the_default(self, client: AppClient) -> None:
        coordinator = _install_fake_coordinator(client)
        coordinator.all_uuids_fn = lambda: ["uuid-a"]
        submitted = []
        coordinator._submit_warm = lambda uuid_id, quality, generation: submitted.append(
            (uuid_id, quality)
        )
        _register(client, "sam")

        response = client.put("/settings/quality", json={"quality": "256"})

        assert response.json() == {"quality": "256", "warming": True}
        assert submitted == [("uuid-a", "256")]
        assert coordinator.default_quality == "256"

    def test_the_admins_later_put_of_the_friends_value_still_persists(
        self, client: AppClient
    ) -> None:
        """After a friend's PUT 128, the admin's PUT 128 still answers
        ``warming: true`` and persists."""
        coordinator = _install_fake_coordinator(client)
        coordinator.all_uuids_fn = lambda: ["uuid-a"]
        submitted = []
        coordinator._submit_warm = lambda uuid_id, quality, generation: submitted.append(
            (uuid_id, quality)
        )
        _, sam = _register(client, "sam")
        client.put("/settings/quality", json={"quality": "128"}, headers=sam)

        response = client.put("/settings/quality", json={"quality": "128"})

        assert response.json() == {"quality": "128", "warming": True}
        assert submitted == [("uuid-a", "128")]
        assert _stored_quality(client) == "128"
        assert coordinator.default_quality == "128"
        assert client.get("/settings/quality").json()["quality"] == "128"


# ── the server's default, for whoever has chosen none ────────────────────────


def _default(quality: str) -> dict[str, str]:
    return {"DEFAULT_STREAMING_QUALITY": quality}


def test_everyone_without_a_choice_gets_a_changed_server_default(
    open_app_client: OpenAppClient,
) -> None:
    with open_app_client(env=_default("320")) as client:
        _, sam = _register(client, "sam")
        assert client.get("/settings/quality").json() == {"quality": "320"}

    with open_app_client(env=_default("128")) as client:
        assert client.get("/settings/quality").json() == {"quality": "128"}
        assert client.get("/settings/quality", headers=sam).json() == {"quality": "128"}
        assert client.app.state.encoder_coordinator.default_quality == "128"


def test_a_choice_of_the_current_default_stays_when_the_default_changes(
    open_app_client: OpenAppClient,
) -> None:
    with open_app_client(env=_default("320")) as client:
        assert _stored_quality(client) is None
        assert client.put("/settings/quality", json={"quality": "320"}).status_code == 200

    with open_app_client(env=_default("128")) as client:
        assert client.get("/settings/quality").json() == {"quality": "320"}
        assert client.app.state.encoder_coordinator.default_quality == "320"


def test_an_unknown_quality_gets_one_answer_from_every_route(client: AppClient) -> None:
    with pytest.raises(HTTPException) as refused:
        requested_quality("999")
    assert (refused.value.status_code, refused.value.detail) == (
        422,
        "Unsupported quality preset: 999",
    )
    assert requested_quality(None) == "original"

    answers = [
        client.post("/tracks/warm", json={"track_uuids": [], "quality": "999"}),
        client.put("/settings/quality", json={"quality": "999"}),
        client.get("/tracks/00000000-0000-0000-0000-000000000000/stream?quality=999"),
    ]

    for answer in answers:
        assert answer.status_code == 422
        assert answer.json() == {"detail": "Unsupported quality preset: 999"}


# ── cache contents: default_cache holds only the admin's tracks ──────────────


def _add_owned_track(
    client: AppClient | TestClient, tmp_path: Path, library: Library, name: str
) -> str:
    path = tmp_path / name
    path.write_bytes(b"audio-source" * 100)
    track = Track(
        file_path=path,
        metadata=TrackMetaData(title=name, duration=1.0, codec="mp3", bitrate_kbps=320.0),
    )
    assert library.add_track(track=track)
    return track.uuid_id


def _drain(client: AppClient) -> None:
    assert client.app.state.work_pool.wait_idle(10)
    client.app.state.encoder_coordinator.drain()


def _uuids_in(cache: EncodedCache, quality: str) -> set[str]:
    suffix = f"__q{quality}{CACHE_FILE_SUFFIX}"
    return {
        p.name[: -len(suffix)]
        for p in cache.ctx.cache_dir.iterdir()
        if p.is_file() and p.name.endswith(suffix)
    }


@pytest.fixture
def two_users(client: AppClient, tmp_path: Path) -> tuple[dict, str, str]:
    """The admin and sam each own one track; the admin's quality is 192."""
    _install_fake_coordinator(client)
    sam_id, sam = _register(client, "sam")
    admin_track = _add_owned_track(client, tmp_path, client.app.state.admin_library, "admin.mp3")
    sam_track = _add_owned_track(
        client, tmp_path, Library(client.app.state.database, sam_id), "sam.mp3"
    )
    assert client.put("/settings/quality", json={"quality": "192"}).status_code == 200
    _drain(client)
    _install_fake_coordinator(client)  # a fresh pool, same caches and default
    return sam, admin_track, sam_track


class TestCacheContents:
    def test_streams_at_the_admins_quality_prewarm_only_the_admins_track(
        self, client: AppClient, two_users: tuple[dict, str, str]
    ) -> None:
        sam, admin_track, sam_track = two_users

        assert client.get(f"/tracks/{admin_track}/stream?quality=192").status_code == 200
        assert client.get(f"/tracks/{sam_track}/stream?quality=192", headers=sam).status_code == 200

        assert _uuids_in(client.app.state.default_cache, "192") == {admin_track}
        assert _uuids_in(client.app.state.encoded_cache, "192") == {sam_track}

    def test_a_friends_warm_at_the_admins_quality_goes_to_the_stream_cache(
        self, client: AppClient, two_users: tuple[dict, str, str]
    ) -> None:
        sam, _admin_track, sam_track = two_users

        response = client.post(
            "/tracks/warm",
            json={"track_uuids": [sam_track], "quality": "192"},
            headers=sam,
        )
        _drain(client)

        assert response.json()["prefetch_queued"] == 1
        assert _uuids_in(client.app.state.encoded_cache, "192") == {sam_track}
        assert sam_track not in _uuids_in(client.app.state.default_cache, "192")

    def test_an_admin_quality_change_rewarms_only_the_admins_tracks(
        self, client: AppClient, two_users: tuple[dict, str, str]
    ) -> None:
        _sam, admin_track, _sam_track = two_users
        assert _uuids_in(client.app.state.default_cache, "192") == {admin_track}

        assert client.put("/settings/quality", json={"quality": "256"}).json()["warming"]
        _drain(client)

        assert _uuids_in(client.app.state.default_cache, "192") == set()
        assert _uuids_in(client.app.state.default_cache, "256") == {admin_track}
        assert _uuids_in(client.app.state.encoded_cache, "256") == set()

    def test_a_friends_quality_change_touches_neither_tier(
        self, client: AppClient, two_users: tuple[dict, str, str]
    ) -> None:
        sam, _admin_track, sam_track = two_users
        client.get(f"/tracks/{sam_track}/stream?quality=192", headers=sam)
        default_before = _cache_files(client.app.state.default_cache)
        stream_before = _cache_files(client.app.state.encoded_cache)

        client.put("/settings/quality", json={"quality": "256"}, headers=sam)
        _drain(client)

        assert _cache_files(client.app.state.default_cache) == default_before
        assert _cache_files(client.app.state.encoded_cache) == stream_before


def test_startup_prewarms_only_the_admins_tracks(
    configure_app: ConfigureApp, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    with TestClient(configure_app().app) as c:
        sam_id = add_test_user(c.app.state.database, "sam")
        admin_track = _add_owned_track(c, tmp_path, c.app.state.admin_library, "a.mp3")
        _add_owned_track(c, tmp_path, Library(c.app.state.database, sam_id), "s.mp3")
        _store_quality(c, "192")
    warmed = []
    monkeypatch.setattr(
        EncoderCoordinator,
        "_warm_one",
        lambda self, slot, uuid_id, quality, generation: warmed.append((uuid_id, quality)),
    )

    with TestClient(configure_app().app) as c:
        assert c.app.state.work_pool.wait_idle(10)
        c.app.state.encoder_coordinator.drain()

    assert warmed == [(admin_track, "192")]
