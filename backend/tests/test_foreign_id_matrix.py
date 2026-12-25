"""Route-derived foreign-ID matrix: every ID a route takes looks absent when it
is another user's.

The required probes are derived from ``app.routes``: every **path parameter**
of every app route, plus every query parameter that carries an ID (``*_id``
and ``cursor``), plus the listed body IDs (``POST /jobs``, ``POST
/tracks/warm``, ``POST /history``). A route or parameter without a probe fails
``test_every_route_derived_id_has_a_probe``; a new ID-taking route adds its
probe here.

The caller is **alex**, a non-first, non-admin user; the victim is **sam**,
another non-admin. Neither is the master admin (user 1), so an endpoint that
silently acts as user 1 cannot pass.
"""

import base64
import json
import sqlite3
import uuid
from collections.abc import Callable, Iterable, Mapping
from pathlib import Path
from typing import Any, TypedDict, Unpack

import httpx
import pytest
from fastapi.routing import APIRoute

from app.library import Library
from app.models.batch_edit import TrackBatchEditRequest
from app.models.history import HistoryEvent
from app.services.encoder_coordinator import PrefetchOutcome
from tests.auth_helpers import create_session
from tests.conftest import AppClient, ConfigureApp, bearer
from tests.owned_database import add_test_user
from tests.rows import MARKER, track_of
from tests.track_removal import delete_track
from tests.upload_recovery_fixtures import WITH_ART, png

# The query and body parameters that carry IDs.
LISTED_QUERY_IDS = {
    ("GET", "/tracks", "artist_id"),
    ("GET", "/tracks", "album_id"),
    ("GET", "/tracks", "cursor"),
    ("GET", "/jobs", "uuid_id"),
    ("GET", "/albums", "artist_id"),
}
# Keyset cursors that carry an upload uuid (``after`` is not an ID
# by name: /history/changes' ``after`` is a revision number).
LISTED_CURSOR_IDS = {
    ("GET", "/tracks/uploads", "after"),
    ("GET", "/tracks/uploads/{batch_uuid:uuid}/items", "after"),
    # The deletion receipt cursor carries an operation uuid.
    ("GET", "/tracks/deletions", "after"),
    # The duplicates list's cursor carries the pair's two track uuids.
    ("GET", "/tracks/duplicates", "after"),
}
LISTED_BODY_IDS = {
    ("POST", "/jobs", "body"),
    ("POST", "/tracks/warm", "body"),
    ("POST", "/history", "body"),
    # The batch edit's album or artist id and track uuids.
    ("POST", "/tracks/batch-edit", "body"),
    # The allocation's batch and item uuids.
    ("POST", "/tracks/uploads", "body"),
    # The commit's acknowledged library tracks and staged items.
    ("POST", "/tracks/uploads/items/{item_uuid:uuid}/commit", "body"),
    # The resolve-duplicate request's chosen track and operation uuid.
    ("POST", "/tracks/uploads/items/{item_uuid:uuid}/resolve-duplicate", "body"),
    # The deletion preview's target uuids.
    ("POST", "/tracks/deletions/preview", "body"),
    # The job's operation uuid and target uuids.
    ("POST", "/tracks/deletions", "body"),
    # The dismissed or restored pair's two track uuids.
    ("POST", "/tracks/duplicates/dismiss", "body"),
    ("POST", "/tracks/duplicates/restore", "body"),
    # The opt-in names the caller's current Last.fm connection.
    ("POST", "/settings/integrations/lastfm/enable", "body"),
    # The Now Playing notice names a track.
    ("POST", "/settings/integrations/lastfm/now-playing", "body"),
}

# Every route that changes data either carries IDs in its body
# (LISTED_BODY_IDS, probed below) or is listed here with the reason it has none.
NO_BODY_IDS = {
    ("POST", "/auth/register"): "a username and a password",
    ("POST", "/auth/login"): "a username and a password",
    ("POST", "/auth/logout"): "no body: ends the caller's own session",
    ("PUT", "/settings/quality"): "a quality name",
    (
        "PATCH",
        "/tracks/{uuid_id:uuid}",
    ): "tag values, a base revision and a write mode; the track is in the path",
    ("DELETE", "/jobs/{job_id}"): "no body; the job is in the path",
    ("POST", "/settings/integrations/lastfm/connect"): "an empty body",
    ("POST", "/settings/integrations/lastfm/complete"): "an empty body",
    ("DELETE", "/settings/integrations/lastfm"): "no body: the caller's own connection",
    (
        "POST",
        "/tracks/uploads/items/{item_uuid:uuid}/retry",
    ): "a review version; the item is in the path",
    ("DELETE", "/tracks/uploads/items/{item_uuid:uuid}"): "no body; the item is in the path",
    (
        "PUT",
        "/tracks/uploads/items/{item_uuid:uuid}/content",
    ): "the file's bytes; the item is in the path",
    (
        "POST",
        "/tracks/uploads/known-files",
    ): (
        "digests and lengths by value, not IDs of rows; changes nothing, and another user's "
        "digests read as unknown (tests/test_known_files_api.py)"
    ),
}
CHANGING_METHODS = {"POST", "PUT", "PATCH", "DELETE"}


def changing_routes(routes: Iterable[object]) -> set[tuple[str, str]]:
    """(method, path) of every app route that changes data."""
    return {
        (method, route.path)
        for route in routes
        if isinstance(route, APIRoute)
        for method in route.methods & CHANGING_METHODS
    }


def unclassified_changing_routes(routes: Iterable[object]) -> set[tuple[str, str]]:
    listed = {(method, path) for method, path, _ in LISTED_BODY_IDS}
    return changing_routes(routes) - listed - set(NO_BODY_IDS)


def _is_id_query(name: str) -> bool:
    return name.endswith("_id") or name == "cursor"


def required_probes(routes: Iterable[object]) -> set[tuple[str, str, str]]:
    """(method, path, parameter) for every ID a route takes."""
    required = set(LISTED_BODY_IDS) | LISTED_CURSOR_IDS
    for route in routes:
        if not isinstance(route, APIRoute):
            continue
        for method in route.methods:
            for name in route.param_convertors:
                required.add((method, route.path, name))
            for param in route.dependant.query_params:
                if _is_id_query(param.name):
                    required.add((method, route.path, param.name))
    return required


# ── the world: sam's data, probed by alex ───────────────────────────────────


def _history_event() -> dict[str, Any]:
    return {
        "event_uuid": str(uuid.uuid4()),
        "kind": "listen",
        "entity_type": "track",
        "entity_ref": "t",
        "occurred_at": 1,
        "seconds_played": 1.0,
        "track_length": 2.0,
    }


class _RecordingCoordinator:
    def __init__(self, outcome: PrefetchOutcome) -> None:
        self.outcome = outcome
        self.enqueued: list[str] = []

    def enqueue_prefetch(
        self, uuid_id: str, quality: str, source_bitrate_kbps: int | None = None
    ) -> PrefetchOutcome:
        self.enqueued.append(uuid_id)
        return self.outcome

    def shutdown(self) -> None:
        pass


class _RequestOptions(TypedDict, total=False):
    json: object
    params: Mapping[str, str | int]


class World:
    def __init__(self, client: AppClient, tmp_path: Path) -> None:
        self.client = client
        db = client.app.state.database
        self.db = db
        admin = client.app.state.admin_user_id
        self.sam_id = add_test_user(db, "sam")
        self.alex_id = add_test_user(db, "alex")
        assert len({admin, self.sam_id, self.alex_id}) == 3
        assert admin not in (self.sam_id, self.alex_id)
        self.sam = Library(db, self.sam_id)
        self.alex = Library(db, self.alex_id)
        # Requests go out as alex only; the fixture's admin header is dropped.
        client.headers.pop("Authorization")
        self.headers = bearer(create_session(db, self.alex_id).token)

        art = tmp_path / "data" / "cover_art" / "theirs.png"
        art.parent.mkdir(parents=True, exist_ok=True)
        art.write_bytes(png("red"))
        self.cover_art_id = db.insert_cover_art(
            sha256="theirs", phash="0" * 16, phash_prefix="00", file_path=str(art)
        )
        self.theirs = track_of(
            tmp_path / "music" / "sam" / "Lucky.flac",
            "Lucky",
            write=MARKER,
            has_album_art=self.cover_art_id is not None,
            cover_art_id=self.cover_art_id,
        )
        mine_art = tmp_path / "data" / "cover_art" / "mine.png"
        mine_art.write_bytes(png("green"))
        self.my_cover_art_id = db.insert_cover_art(
            sha256="mine", phash="1" * 16, phash_prefix="11", file_path=str(mine_art)
        )
        self.mine = track_of(
            tmp_path / "music" / "alex" / "Airbag.flac",
            "Airbag",
            write=MARKER,
            has_album_art=self.my_cover_art_id is not None,
            cover_art_id=self.my_cover_art_id,
        )
        assert self.sam.add_track(self.theirs)
        assert self.alex.add_track(self.mine)
        self.theirs = self.sam.get_track_by_uuid(self.theirs.uuid_id)
        self.artist_id, self.album_id = self.one(
            "SELECT artist_id, album_id FROM trackmetadata WHERE uuid_id = ?",
            (self.theirs.uuid_id,),
        )
        self.my_artist_id, self.my_album_id = self.one(
            "SELECT artist_id, album_id FROM trackmetadata WHERE uuid_id = ?",
            (self.mine.uuid_id,),
        )
        self.job_id = self.sam.insert_conversion_job(self.theirs.uuid_id, "aac", "m4a", 192)
        self.my_job_id = self.alex.insert_conversion_job(self.mine.uuid_id, "aac", "m4a", 192)
        conn = sqlite3.connect(db.context.database_path)
        try:
            conn.execute(
                "UPDATE conversion_jobs SET batch_id = 'sams-batch' WHERE id = ?", (self.job_id,)
            )
            conn.execute(
                "UPDATE conversion_jobs SET batch_id = 'alex-batch' WHERE id = ?", (self.my_job_id,)
            )
            conn.commit()
        finally:
            conn.close()
        self.event = _history_event()
        self.sam.insert_history_events([HistoryEvent(**self.event)])
        # One upload batch each; alex's is the control.
        self.sam_batch, self.sam_item = _allocate(self.sam, "5a")
        self.my_batch, self.my_item = _allocate(self.alex, "a1")

    def rows(self, sql: str, params: tuple[object, ...] = ()) -> list[tuple[Any, ...]]:
        conn = sqlite3.connect(self.db.context.database_path)
        try:
            return conn.execute(sql, params).fetchall()
        finally:
            conn.close()

    def one(self, sql: str, params: tuple[object, ...] = ()) -> tuple[Any, ...]:
        [row] = self.rows(sql, params)
        return row

    def request(self, method: str, path: str, **kwargs: Unpack[_RequestOptions]) -> httpx.Response:
        return self.client.request(method, path, headers=self.headers, **kwargs)

    def sams_title(self) -> str:
        return self.one(
            "SELECT title FROM trackmetadata WHERE uuid_id = ?", (self.theirs.uuid_id,)
        )[0]


def _upload_body(prefix: str, label: str | None = None) -> dict[str, Any]:
    body = {
        "batch_uuid": f"{prefix}000000-0000-4000-8000-000000000001",
        "items": [
            {
                "item_uuid": f"{prefix}000000-0000-4000-8000-000000000002",
                "filename": "Lucky.flac",
                "byte_length": 10,
                "sha256": "ab" * 32,
            }
        ],
    }
    if label is not None:
        body["label"] = label
    return body


def _allocate(library: Library, prefix: str) -> tuple[str, str]:
    from app.models.uploads import AllocationRequest

    body = _upload_body(prefix)
    assert library.allocate_upload_batch(
        AllocationRequest.model_validate(body),
        now=1,
        admit=lambda totals: None,
        default_limit_bytes=None,
    )
    return body["batch_uuid"], body["items"][0]["item_uuid"]


@pytest.fixture
def world(app_client: AppClient, tmp_path: Path) -> World:
    return World(app_client, tmp_path)


@pytest.fixture(scope="module")
def shared_world_box() -> dict[str, World]:
    return {}


@pytest.fixture(scope="module")
def module_app_seed(shared_world_box: dict[str, World]) -> Callable[[AppClient], None]:
    """The world, built once on the module's shared app for the read-only probes."""

    def seed(client: AppClient) -> None:
        shared_world_box["world"] = World(
            client, Path(client.app.state.settings.music_library_dir).parent
        )

    return seed


@pytest.fixture
def shared_world(module_app_client: AppClient, shared_world_box: dict[str, World]) -> World:
    return shared_world_box["world"]


# ── probes: each asserts the 404 shape and that sam's data is intact ──


def _get_track(w: World) -> None:
    assert w.request("GET", f"/tracks/{w.mine.uuid_id}").status_code == 200  # control
    assert w.request("GET", f"/tracks/{w.theirs.uuid_id}").status_code == 404


def _patch_track(w: World) -> None:
    for write_mode in ("db_only", "db_and_master"):
        r = w.request(
            "PATCH",
            f"/tracks/{w.theirs.uuid_id}",
            json={
                "base_revision": w.theirs.revision,
                "title": "Stolen",
                "write_mode": write_mode,
            },
        )
        assert r.status_code == 404, r.text
    assert w.sams_title() == "Lucky"
    mine = w.alex.get_track_by_uuid(w.mine.uuid_id)
    r = w.request(
        "PATCH",
        f"/tracks/{w.mine.uuid_id}",
        json={  # control
            "base_revision": mine.revision,
            "title": "Mine",
            "write_mode": "db_only",
        },
    )
    assert r.status_code == 200, r.text


def _stream(w: World) -> None:
    params = {"quality": "original"}
    assert w.request("GET", f"/tracks/{w.mine.uuid_id}/stream", params=params).status_code == 200
    assert w.request("GET", f"/tracks/{w.theirs.uuid_id}/stream", params=params).status_code == 404


def _cover_art(w: World) -> None:
    assert w.request("GET", f"/cover_art/{w.my_cover_art_id}").status_code == 200  # control
    assert w.request("GET", f"/cover_art/{w.cover_art_id}").status_code == 404


def _delete_job(w: World) -> None:
    r = w.request("DELETE", f"/jobs/{w.job_id}")
    assert (r.status_code, r.json()) == (200, {"cancelled": False})
    assert w.one("SELECT status FROM conversion_jobs WHERE id = ?", (w.job_id,)) == ("queued",)
    r = w.request("DELETE", f"/jobs/{w.my_job_id}")  # control
    assert (r.status_code, r.json()) == (200, {"cancelled": True})


def _my_uuids(response: httpx.Response) -> list[str]:
    assert response.status_code == 200, response.text
    return [t["uuid_id"] for t in response.json()["data"]]


def _tracks_by_artist(w: World) -> None:
    mine = w.request("GET", "/tracks", params={"artist_id": w.my_artist_id})
    assert _my_uuids(mine) == [w.mine.uuid_id]  # control
    r = w.request("GET", "/tracks", params={"artist_id": w.artist_id})
    assert (r.status_code, r.json()["data"]) == (200, [])


def _tracks_by_album(w: World) -> None:
    # album_id alone is a 400 for everyone ("album_id requires artist_id").
    r = w.request("GET", "/tracks", params={"artist_id": w.artist_id, "album_id": w.album_id})
    assert (r.status_code, r.json()["data"]) == (200, [])
    mine = w.request(
        "GET",
        "/tracks",
        params={
            "artist_id": w.my_artist_id,
            "album_id": w.my_album_id,
        },
    )
    assert _my_uuids(mine) == [w.mine.uuid_id]  # control


def _tracks_cursor(w: World) -> None:
    def cursor(uuid_id: str, artist_id: int, album_id: int) -> str:
        return json.dumps(
            {
                "order_parameters": [{"column": "uuid_id", "isAscending": True}],
                "row_filter_parameters": [],
                "search_parameters": [{"column": "uuid_id", "operator": "=", "value": uuid_id}],
                "artist_id": artist_id,
                "album_id": album_id,
            }
        )

    r = w.request(
        "GET",
        "/tracks",
        params={
            "cursor": cursor(w.theirs.uuid_id, w.artist_id, w.album_id),
        },
    )
    assert (r.status_code, r.json()["data"]) == (200, [])
    mine = w.request(
        "GET",
        "/tracks",
        params={
            "cursor": cursor(w.mine.uuid_id, w.my_artist_id, w.my_album_id),
        },
    )
    assert _my_uuids(mine) == [w.mine.uuid_id]  # control


def _jobs_by_uuid(w: World) -> None:
    r = w.request("GET", "/jobs", params={"uuid_id": w.theirs.uuid_id})
    assert (r.status_code, r.json()["data"]) == (200, [])
    mine = w.request("GET", "/jobs", params={"uuid_id": w.mine.uuid_id})
    assert [j["job_id"] for j in mine.json()["data"]] == [w.my_job_id]  # control
    assert [j["job_id"] for j in w.request("GET", "/jobs").json()["data"]] == [w.my_job_id]


def _albums_by_artist(w: World) -> None:
    r = w.request("GET", "/albums", params={"artist_id": w.artist_id})
    assert (r.status_code, r.json()["data"]) == (200, [])
    mine = w.request("GET", "/albums", params={"artist_id": w.my_artist_id})
    assert [a["id"] for a in mine.json()["data"]] == [w.my_album_id]  # control


def _artists_cursor(w: World) -> None:
    cursor = json.dumps(
        {
            "order_parameters": [{"column": "name", "isAscending": True}],
            "row_filter_parameters": [],
        }
    )
    r = w.request("GET", "/artists", params={"cursor": cursor})
    assert r.status_code == 200, r.text
    ids = [a["id"] for a in r.json()["data"]]
    assert ids and w.artist_id not in ids  # alex's own "Radiohead" only


def _albums_cursor(w: World) -> None:
    cursor = json.dumps(
        {
            "order_parameters": [{"column": "name", "isAscending": True}],
            "row_filter_parameters": [],
            "artist_id": w.artist_id,
        }
    )
    r = w.request("GET", "/albums", params={"cursor": cursor})
    assert (r.status_code, r.json()["data"]) == (200, [])
    mine = w.request(
        "GET",
        "/albums",
        params={
            "cursor": cursor.replace(
                f'"artist_id": {w.artist_id}', f'"artist_id": {w.my_artist_id}'
            )
        },
    )
    assert [a["id"] for a in mine.json()["data"]] == [w.my_album_id]  # control


def _jobs_cursor(w: World) -> None:
    for cursor in (0, w.job_id - 1):
        r = w.request("GET", "/jobs", params={"cursor": cursor})
        assert r.status_code == 200
        assert [j["job_id"] for j in r.json()["data"]] == [w.my_job_id]  # never sam's


def _jobs_by_batch(w: World) -> None:
    r = w.request("GET", "/jobs", params={"batch_id": "sams-batch"})
    assert (r.status_code, r.json()["data"]) == (200, [])
    mine = w.request("GET", "/jobs", params={"batch_id": "alex-batch"})
    assert [j["job_id"] for j in mine.json()["data"]] == [w.my_job_id]  # control


def _post_job(w: World) -> None:
    r = w.request(
        "POST",
        "/jobs",
        json={
            "type": "conversion",
            "uuid_id": w.theirs.uuid_id,
            "params": {"target_codec": "aac", "target_bitrate_kbps": 192},
            "base_revision": w.theirs.revision,
        },
    )
    assert r.status_code == 404, r.text
    assert w.rows("SELECT id FROM conversion_jobs ORDER BY id") == [(w.job_id,), (w.my_job_id,)]
    r = w.request(
        "POST",
        "/jobs",
        json={  # control: alex's own track is found (already queued)
            "type": "conversion",
            "uuid_id": w.mine.uuid_id,
            "params": {"target_codec": "aac", "target_bitrate_kbps": 192},
            "base_revision": w.alex.get_track_by_uuid(w.mine.uuid_id).revision,
        },
    )
    assert r.status_code == 409, r.text


def _warm(w: World) -> None:
    w.client.app.state.encoder_coordinator.shutdown()  # stop the real pool before replacing it
    for outcome in (PrefetchOutcome.QUEUED, PrefetchOutcome.ALREADY_CACHED):
        coordinator = _RecordingCoordinator(outcome)
        w.client.app.state.encoder_coordinator = coordinator
        r = w.request(
            "POST",
            "/tracks/warm",
            json={
                "current_index": 0,
                "quality": "128",
                "count": 3,
                "track_uuids": [w.theirs.uuid_id, w.mine.uuid_id, "no-such-track"],
            },
        )
        assert r.status_code == 200, r.text
        assert coordinator.enqueued == [w.mine.uuid_id]
        assert r.json()["prefetch_queued"] + r.json()["prefetch_skipped"] == 1


def _post_history(w: World) -> None:
    before = w.rows("SELECT * FROM history_events ORDER BY event_uuid")
    fresh = _history_event()
    r = w.request("POST", "/history", json={"events": [fresh, w.event]})  # identical payload
    assert r.status_code == 409, r.text
    detail = r.json()["detail"]
    assert detail["error"] == "history_event_conflict"
    assert detail["conflicting_event_uuids"] == [w.event["event_uuid"]]
    # The batch rolled back: alex's fresh event was not stored either.
    assert w.rows("SELECT * FROM history_events ORDER BY event_uuid") == before
    assert w.request("POST", "/history", json={"events": [fresh]}).status_code == 200  # control


def _sams_uploads(w: World) -> list[list[Any]]:
    return [
        w.rows(f"SELECT * FROM {table} WHERE owner_id = ? ORDER BY 2", (w.sam_id,))
        for table in ("upload_batches", "upload_items", "operation_receipts")
    ]


def _allocate_upload(w: World) -> None:
    before = _sams_uploads(w)
    # sam's batch and item uuids, a different body: a fresh allocation for alex.
    r = w.request("POST", "/tracks/uploads", json=_upload_body("5a", label="alex's"))
    assert r.status_code == 201, r.text
    assert r.json()["batch"]["label"] == "alex's"
    assert _sams_uploads(w) == before
    assert w.rows(
        "SELECT owner_id, label FROM upload_batches WHERE batch_uuid = ? ORDER BY owner_id",
        (w.sam_batch,),
    ) == sorted([(w.sam_id, None), (w.alex_id, "alex's")])
    # control: alex's own batch id with a different body conflicts.
    r = w.request("POST", "/tracks/uploads", json=_upload_body("a1", label="changed"))
    assert (r.status_code, r.json()["detail"]["error"]) == (409, "operation_conflict")


UNKNOWN_UPLOAD = "00000000-0000-4000-8000-0000000000ff"


def _same_as_unknown(w: World, method: str, template: str, foreign: str, code: str) -> None:
    theirs = w.request(method, template.format(foreign))
    unknown = w.request(method, template.format(UNKNOWN_UPLOAD))
    assert (theirs.status_code, unknown.status_code) == (404, 404), theirs.text
    assert theirs.json() == unknown.json()
    assert theirs.json()["detail"]["error"] == code


def _get_upload_batch(w: World) -> None:
    _same_as_unknown(w, "GET", "/tracks/uploads/{}", w.sam_batch, "upload_batch_not_found")
    assert w.request("GET", f"/tracks/uploads/{w.my_batch}").status_code == 200  # control


def _get_upload_item(w: World) -> None:
    _same_as_unknown(w, "GET", "/tracks/uploads/items/{}", w.sam_item, "upload_item_not_found")
    assert w.request("GET", f"/tracks/uploads/items/{w.my_item}").status_code == 200  # control


def _upload_cursor(*key: object) -> str:
    raw = json.dumps(list(key), separators=(",", ":")).encode()
    return base64.urlsafe_b64encode(raw).rstrip(b"=").decode()


def _list_uploads_after(w: World) -> None:
    # A cursor at sam's batch key lists alex's own later batches, never sam's.
    for after in (_upload_cursor(0, w.sam_batch), _upload_cursor(1, w.sam_batch)):
        r = w.request("GET", "/tracks/uploads", params={"after": after})
        assert r.status_code == 200, r.text
        assert [b["batch_uuid"] for b in r.json()["batches"]] == [w.my_batch]
    r = w.request("GET", "/tracks/uploads")  # control
    assert [b["batch_uuid"] for b in r.json()["batches"]] == [w.my_batch]


def _list_upload_items(w: World) -> None:
    _same_as_unknown(w, "GET", "/tracks/uploads/{}/items", w.sam_batch, "upload_batch_not_found")
    r = w.request("GET", f"/tracks/uploads/{w.my_batch}/items")  # control
    assert [i["item_uuid"] for i in r.json()["items"]] == [w.my_item]


def _list_upload_items_after(w: World) -> None:
    # A cursor naming sam's item pages through alex's own batch only.
    r = w.request(
        "GET",
        f"/tracks/uploads/{w.my_batch}/items",
        params={"after": _upload_cursor(0, "", w.sam_item)},
    )
    assert r.status_code == 200, r.text
    assert [i["item_uuid"] for i in r.json()["items"]] == [w.my_item]


def _cancel_upload_item(w: World) -> None:
    _same_as_unknown(w, "DELETE", "/tracks/uploads/items/{}", w.sam_item, "upload_item_not_found")
    assert w.rows(
        "SELECT state FROM upload_items WHERE owner_id = ? AND item_uuid = ?",
        (w.sam_id, w.sam_item),
    ) == [("allocated",)]
    r = w.request("DELETE", f"/tracks/uploads/items/{w.my_item}")  # control
    assert (r.status_code, r.json()["state"]) == (200, "cancelled")


def _put_upload_content(w: World) -> None:
    import hashlib

    from tests.upload_stream import put

    data = b"0123456789"  # alex's control item allocates 10 bytes
    conn = sqlite3.connect(w.db.context.database_path)
    try:
        with conn:
            conn.execute(
                "UPDATE upload_items SET expected_sha256 = ? WHERE owner_id = ? AND item_uuid = ?",
                (hashlib.sha256(data).hexdigest(), w.alex_id, w.my_item),
            )
    finally:
        conn.close()
    w.client.headers.update(w.headers)  # the driver sends the client's own header
    try:
        theirs = put(w.client, w.sam_item, [data])
        unknown = put(w.client, UNKNOWN_UPLOAD, [data])
        assert (theirs.status, unknown.status) == (404, 404), theirs.body
        assert theirs.json() == unknown.json()
        assert theirs.error == "upload_item_not_found"
        assert (theirs.reads, unknown.reads) == (0, 0)
        assert w.rows(
            "SELECT state, received_bytes FROM upload_items WHERE owner_id = ? AND item_uuid = ?",
            (w.sam_id, w.sam_item),
        ) == [("allocated", 0)]
        assert w.rows("SELECT * FROM storage_reservations WHERE owner_id = ?", (w.sam_id,)) == []
        mine = put(w.client, w.my_item, [data])  # control
        assert (mine.status, mine.json()["state"]) == (200, "validating"), mine.body
    finally:
        w.client.headers.pop("Authorization", None)


def _retry_upload_item(w: World) -> None:
    # A foreign retry looks exactly like an unknown one and revives nothing.
    conn = sqlite3.connect(w.db.context.database_path)
    try:
        with conn:
            conn.execute(
                "UPDATE upload_items SET state = 'failed', error_code = 'probe_timeout',"
                " error_retryable = 1 WHERE item_uuid IN (?, ?)",
                (w.sam_item, w.my_item),
            )
    finally:
        conn.close()
    body = {"expected_review_version": 0}
    theirs = w.request("POST", f"/tracks/uploads/items/{w.sam_item}/retry", json=body)
    unknown = w.request("POST", f"/tracks/uploads/items/{UNKNOWN_UPLOAD}/retry", json=body)
    assert (theirs.status_code, unknown.status_code) == (404, 404), theirs.text
    assert theirs.json() == unknown.json()
    assert theirs.json()["detail"]["error"] == "upload_item_not_found"
    assert w.rows(
        "SELECT state, review_version FROM upload_items WHERE owner_id = ? AND item_uuid = ?",
        (w.sam_id, w.sam_item),
    ) == [("failed", 0)]
    r = w.request("POST", f"/tracks/uploads/items/{w.my_item}/retry", json=body)  # control
    assert (r.status_code, r.json()["review_version"]) == (200, 1), r.text


def _preview_upload_item(w: World) -> None:
    # sam's review-ready item has no preview for alex; no byte of it leaks.
    from tests.upload_validation_fixtures import make_worker, stage_item

    root = w.client.app.state.upload_receipt.uploads_root
    theirs = stage_item(w.db, root, owner_id=w.sam_id, content=b"sams audio")
    mine = stage_item(w.db, root, owner_id=w.alex_id, content=b"alex audio")
    worker = make_worker(w.db, root)
    worker.process_one()
    worker.process_one()
    foreign = w.request("GET", f"/tracks/uploads/items/{theirs['item_uuid']}/preview")
    unknown = w.request("GET", f"/tracks/uploads/items/{UNKNOWN_UPLOAD}/preview")
    assert (foreign.status_code, unknown.status_code) == (404, 404), foreign.text
    assert foreign.json() == unknown.json()
    assert b"sams audio" not in foreign.content
    r = w.request("GET", f"/tracks/uploads/items/{mine['item_uuid']}/preview")  # control
    assert (r.status_code, r.content) == (200, b"alex audio")


def _upload_item_cover(w: World) -> None:
    # The picture inside sam's review-ready file is no picture for alex.
    from app.services import metadata
    from app.services.ffmpeg_runner import CaptureResult
    from tests.tool_stand_ins import CaptureRunner
    from tests.upload_commit_fixtures import ready_item

    root = w.client.app.state.upload_receipt.uploads_root
    theirs = ready_item(w.db, root, meta=WITH_ART, owner_id=w.sam_id)["item_uuid"]
    mine = ready_item(w.db, root, meta=WITH_ART, owner_id=w.alex_id)["item_uuid"]
    picture = png()
    with pytest.MonkeyPatch.context() as patch:
        runner = CaptureRunner({"ffmpeg": CaptureResult(0, picture, "")})
        patch.setattr(metadata, "run_capture", runner)
        foreign = w.request("GET", f"/tracks/uploads/items/{theirs}/cover")
        unknown = w.request("GET", f"/tracks/uploads/items/{UNKNOWN_UPLOAD}/cover")
        r = w.request("GET", f"/tracks/uploads/items/{mine}/cover")  # control
    assert (foreign.status_code, unknown.status_code) == (404, 404), foreign.text
    assert foreign.json() == unknown.json()
    assert (r.status_code, r.content) == (200, picture)


def _commit_body(**acks: list[str]) -> dict[str, object]:
    return {
        "operation_uuid": str(uuid.uuid4()),
        "base_review_version": 0,
        "edits": {},
        "write_tags": False,
        "acknowledged_duplicates": {"library_tracks": [], "staged_items": [], **acks},
    }


def _ready_items(w: World, owner_id: int, *contents: bytes) -> list[str]:
    from tests.upload_validation_fixtures import make_worker, stage_item

    root = w.client.app.state.upload_receipt.uploads_root
    staged = [stage_item(w.db, root, owner_id=owner_id, content=c) for c in contents]
    worker = make_worker(w.db, root)
    for _ in staged:
        assert worker.process_one() == "review_ready"
    return [s["item_uuid"] for s in staged]


def _commit_upload_item(w: World) -> None:
    # Committing sam's review-ready item looks exactly like an unknown one.
    [theirs] = _ready_items(w, w.sam_id, b"sams audio")
    [mine] = _ready_items(w, w.alex_id, b"alex audio")
    path = "/tracks/uploads/items/{}/commit"
    foreign = w.request("POST", path.format(theirs), json=_commit_body())
    unknown = w.request("POST", path.format(UNKNOWN_UPLOAD), json=_commit_body())
    assert (foreign.status_code, unknown.status_code) == (404, 404), foreign.text
    assert foreign.json() == unknown.json()
    assert foreign.json()["detail"]["error"] == "upload_item_not_found"
    assert w.rows(
        "SELECT state FROM upload_items WHERE owner_id = ? AND item_uuid = ?", (w.sam_id, theirs)
    ) == [("review_ready",)]
    assert w.rows("SELECT COUNT(*) FROM upload_commit_journal") == [(0,)]
    r = w.request("POST", path.format(mine), json=_commit_body())  # control
    assert (r.status_code, r.json()["state"]) == (202, "committing"), r.text


def _commit_upload_item_body(w: World) -> None:
    # sam's track and staged item in alex's acknowledgements answer
    # exactly like unknown ones (frozen as given, inert, never looked up).
    [their_item] = _ready_items(w, w.sam_id, b"sams body audio")
    one, two = _ready_items(w, w.alex_id, b"alex one", b"alex two")
    path = "/tracks/uploads/items/{}/commit"
    foreign = w.request(
        "POST",
        path.format(one),
        json=_commit_body(library_tracks=[w.theirs.uuid_id], staged_items=[their_item]),
    )
    unknown = w.request(
        "POST",
        path.format(two),
        json=_commit_body(library_tracks=[UNKNOWN_UPLOAD], staged_items=[UNKNOWN_UPLOAD]),
    )
    assert (foreign.status_code, unknown.status_code) == (202, 202), foreign.text
    keys = ("state", "review_version", "error", "tag_write_supported")
    assert {k: foreign.json()[k] for k in keys} == {k: unknown.json()[k] for k in keys}
    assert w.rows(
        "SELECT state FROM upload_items WHERE owner_id = ? AND item_uuid = ?",
        (w.sam_id, their_item),
    ) == [("review_ready",)]
    assert w.sam.get_track_by_uuid(w.theirs.uuid_id) is not None


def _resolve_body(track: str, op: str | None = None, version: int = 0) -> dict[str, object]:
    return {
        "operation_uuid": op or str(uuid.uuid4()),
        "expected_review_version": version,
        "existing_track_uuid": track,
    }


def _item_reporting(w: World, owner_id: int, track: str, content: bytes) -> str:
    from tests.identity_worker_fixtures import sql

    [item] = _ready_items(w, owner_id, content)
    report = {
        "v": 1,
        "status": "complete",
        "exact": {
            "subject_state": "current",
            "library_pending": 0,
            "library_failed": 0,
            "library_not_comparable": 0,
        },
        "fingerprint": {
            "subject_state": "current",
            "library_pending": 0,
            "library_failed": 0,
            "library_not_comparable": 0,
        },
        "matches": [
            {"ref": "library_track", "id": track, "kind": "exact", "band": "exact", "score": None}
        ],
    }
    sql(
        w.db,
        "UPDATE upload_items SET duplicate_report = ? WHERE owner_id = ? AND item_uuid = ?",
        (json.dumps(report), owner_id, item),
    )
    return item


def _resolve_duplicate_item(w: World) -> None:
    # Resolving sam's review-ready item looks exactly like an unknown one.
    theirs = _item_reporting(w, w.sam_id, w.theirs.uuid_id, b"sams resolve audio")
    mine = _item_reporting(w, w.alex_id, w.mine.uuid_id, b"alex resolve audio")
    path = "/tracks/uploads/items/{}/resolve-duplicate"
    foreign = w.request("POST", path.format(theirs), json=_resolve_body(w.theirs.uuid_id))
    unknown = w.request("POST", path.format(UNKNOWN_UPLOAD), json=_resolve_body(w.theirs.uuid_id))
    assert (foreign.status_code, unknown.status_code) == (404, 404), foreign.text
    assert foreign.json() == unknown.json()
    assert foreign.json()["detail"]["error"] == "upload_item_not_found"
    assert w.rows(
        "SELECT state FROM upload_items WHERE owner_id = ? AND item_uuid = ?", (w.sam_id, theirs)
    ) == [("review_ready",)]
    r = w.request("POST", path.format(mine), json=_resolve_body(w.mine.uuid_id))  # control
    assert (r.status_code, r.json()["state"]) == (200, "duplicate"), r.text


def _resolve_duplicate_body(w: World) -> None:
    # sam's track named as alex's chosen match answers like an unknown uuid even when
    # alex's report (wrongly) lists it; sam's operation uuid is no handle on alex's operations.
    path = "/tracks/uploads/items/{}/resolve-duplicate"
    one = _item_reporting(w, w.alex_id, w.theirs.uuid_id, b"alex body one")
    two = _item_reporting(w, w.alex_id, UNKNOWN_UPLOAD, b"alex body two")
    foreign = w.request("POST", path.format(one), json=_resolve_body(w.theirs.uuid_id))
    unknown = w.request("POST", path.format(two), json=_resolve_body(UNKNOWN_UPLOAD))
    assert (foreign.status_code, unknown.status_code) == (409, 409), foreign.text
    assert foreign.json() == unknown.json()
    assert foreign.json()["detail"]["error"] == "upload_duplicate_match_unavailable"
    assert w.sam.get_track_by_uuid(w.theirs.uuid_id) is not None
    sams_op = str(uuid.uuid4())
    from tests.identity_worker_fixtures import sql

    sql(
        w.db,
        "INSERT INTO operation_receipts (owner_id, operation_uuid, kind, request_hash, created_at,"
        " result) VALUES (?, ?, 'upload_commit', ?, 0, ?)",
        (w.sam_id, sams_op, "0" * 64, UNKNOWN_UPLOAD),
    )
    [mine] = [_item_reporting(w, w.alex_id, w.mine.uuid_id, b"alex body three")]
    r = w.request(
        "POST", path.format(mine), json=_resolve_body(w.mine.uuid_id, op=sams_op)
    )  # control
    assert (r.status_code, r.json()["state"]) == (200, "duplicate"), r.text


# ── Deletion preview, jobs and receipts ──────────────────


def _deletion_switch_on(w: World) -> None:
    w.client.app.state.settings.library_delete_enabled = True


def _preview_deletion_body(w: World) -> None:
    # sam's live track and sam's tombstone answer exactly like an unknown uuid.
    _deletion_switch_on(w)
    gone = track_of(
        Path(str(w.theirs.file_path)).parent / "Gone.flac",
        "Gone",
        write=MARKER,
        has_album_art=False,
        cover_art_id=None,
    )
    assert w.sam.add_track(gone)
    assert delete_track(w.sam, gone.uuid_id)
    revision = w.theirs.revision
    r = w.request(
        "POST",
        "/tracks/deletions/preview",
        json={
            "targets": [
                {"uuid_id": w.theirs.uuid_id, "base_revision": revision},
                {"uuid_id": gone.uuid_id, "base_revision": revision},
                {"uuid_id": UNKNOWN_UPLOAD, "base_revision": revision},
            ]
        },
    )
    assert r.status_code == 200, r.text
    rows = [{k: v for k, v in row.items() if k != "uuid_id"} for row in r.json()["targets"]]
    assert rows[0] == rows[1] == rows[2]
    assert rows[0]["unknown"] is True and rows[0]["title"] is None
    assert "Lucky" not in r.text and "Gone" not in r.text
    mine = w.alex.get_track_by_uuid(w.mine.uuid_id)
    r = w.request(
        "POST",
        "/tracks/deletions/preview",
        json={
            "targets": [  # control
                {"uuid_id": mine.uuid_id, "base_revision": mine.revision}
            ]
        },
    )
    assert r.json()["targets"][0]["title"] == "Airbag"


def _deletion_job_body(op: str, *targets: tuple[str, int]) -> dict[str, object]:
    return {
        "operation_uuid": op,
        "confirmed_count": len(targets),
        "targets": [{"uuid_id": u, "base_revision": r} for u, r in targets],
    }


def _sams_deletion_job(w: World, op: str) -> None:
    from app.models.deletions import DeletionJobRequest

    request = DeletionJobRequest.model_validate(
        _deletion_job_body(op, (w.theirs.uuid_id, w.theirs.revision))
    )
    assert w.sam.create_deletion_job(request, now=1)


def _create_deletion_job_body(w: World) -> None:
    # sam's track in alex's job is accepted exactly like an unknown uuid (frozen,
    # never looked up), and sam's operation uuid is no handle on sam's job.
    _deletion_switch_on(w)
    sams_op = "5a000000-0000-4000-8000-0000000000d1"
    _sams_deletion_job(w, sams_op)
    sams_rows = w.rows("SELECT * FROM deletion_job_items WHERE owner_id = ?", (w.sam_id,))
    revision = w.theirs.revision
    foreign = w.request(
        "POST", "/tracks/deletions", json=_deletion_job_body(sams_op, (w.theirs.uuid_id, revision))
    )
    unknown_op = "a1000000-0000-4000-8000-0000000000d2"
    unknown = w.request(
        "POST", "/tracks/deletions", json=_deletion_job_body(unknown_op, (UNKNOWN_UPLOAD, revision))
    )
    assert (foreign.status_code, unknown.status_code) == (202, 202), foreign.text

    def masked(
        r: httpx.Response, op: str, target: str
    ) -> str:  # created_at is the request's own clock
        body = {k: v for k, v in r.json().items() if k != "created_at"}
        return json.dumps(body, sort_keys=True).replace(op, "<op>").replace(target, "<t>")

    assert masked(foreign, sams_op, w.theirs.uuid_id) == masked(unknown, unknown_op, UNKNOWN_UPLOAD)
    assert w.rows("SELECT * FROM deletion_job_items WHERE owner_id = ?", (w.sam_id,)) == sams_rows
    assert w.sam.get_track_by_uuid(w.theirs.uuid_id) is not None
    r = w.request(
        "POST",
        "/tracks/deletions",
        json=_deletion_job_body(  # control
            unknown_op, (w.mine.uuid_id, 1)
        ),
    )
    assert (r.status_code, r.json()["detail"]["error"]) == (409, "operation_conflict")


def _get_deletion_job(w: World) -> None:
    # sam's job answers exactly like an unknown one, also with the switch off.
    sams_op = "5a000000-0000-4000-8000-0000000000d3"
    _sams_deletion_job(w, sams_op)
    _same_as_unknown(w, "GET", "/tracks/deletions/{}", sams_op, "deletion_job_not_found")
    from app.models.deletions import DeletionJobRequest

    my_op = "a1000000-0000-4000-8000-0000000000d4"
    assert w.alex.create_deletion_job(
        DeletionJobRequest.model_validate(_deletion_job_body(my_op, (w.mine.uuid_id, 1))), now=1
    )
    assert w.request("GET", f"/tracks/deletions/{my_op}").status_code == 200  # control


def _list_deletions_after(w: World) -> None:
    # A cursor at sam's job key lists alex's own earlier jobs, never sam's.
    sams_op = "5a000000-0000-4000-8000-0000000000d5"
    _sams_deletion_job(w, sams_op)  # created_at 1
    from app.models.deletions import DeletionJobRequest

    my_op = "a1000000-0000-4000-8000-0000000000d6"
    assert w.alex.create_deletion_job(
        DeletionJobRequest.model_validate(_deletion_job_body(my_op, (w.mine.uuid_id, 1))), now=0
    )
    for after in (_upload_cursor(2, sams_op), _upload_cursor(1, sams_op)):
        r = w.request("GET", "/tracks/deletions", params={"after": after})
        assert r.status_code == 200, r.text
        assert [j["operation_uuid"] for j in r.json()["jobs"]] == [my_op]
    r = w.request("GET", "/tracks/deletions")  # control
    assert [j["operation_uuid"] for j in r.json()["jobs"]] == [my_op]


# ── Duplicate pairs ────────────────────────────────────────────────────


def _plant_pair(w: World, owner_id: int, a: str, b: str) -> tuple[str, str]:
    from tests.identity_worker_fixtures import sql

    ua, ub = sorted((a, b))
    sql(
        w.db,
        "INSERT INTO track_duplicate_candidates (owner_id, uuid_a, uuid_b, kind, band_rank, "
        "sort_score, matcher_version, detected_at) VALUES (?, ?, ?, 'exact', 0, 1.0, 'm', 1)",
        (owner_id, ua, ub),
    )
    return ua, ub


def _second_track(w: World, owner_id: int, name: str) -> str:
    from tests.identity_worker_fixtures import add_track

    return add_track(w.db, f"/m/{name}.flac", owner_id=owner_id)


def _duplicate_pairs(w: World) -> tuple[tuple[str, str], tuple[str, str]]:
    """sam's pair and alex's pair; returns (sams, mine)."""
    sams = _plant_pair(w, w.sam_id, w.theirs.uuid_id, _second_track(w, w.sam_id, "sams-copy"))
    mine = _plant_pair(w, w.alex_id, w.mine.uuid_id, _second_track(w, w.alex_id, "my-copy"))
    return sams, mine


def _list_duplicates_after(w: World) -> None:
    # A cursor at (or before) sam's pair key pages through alex's own pairs only.
    sams, mine = _duplicate_pairs(w)
    for after in (_upload_cursor(0, 1.0, *sams), _upload_cursor(0, 2.0, *sams)):
        r = w.request("GET", "/tracks/duplicates", params={"after": after})
        assert r.status_code == 200, r.text
        listed = [(p["uuid_a"], p["uuid_b"]) for p in r.json()["pairs"]]
        assert sams not in listed
        assert set(listed) <= {mine}
    r = w.request("GET", "/tracks/duplicates")  # control
    assert [(p["uuid_a"], p["uuid_b"]) for p in r.json()["pairs"]] == [mine]


def _set_pair_status(w: World, action: str, status_before: str) -> None:
    # sam's pair named by alex answers byte-for-byte like an unknown pair and is untouched;
    # so does a pair of one of alex's tracks with one of sam's.
    from tests.identity_worker_fixtures import sql

    sams, mine = _duplicate_pairs(w)
    sql(w.db, "UPDATE track_duplicate_candidates SET status = ?", (status_before,))
    path = f"/tracks/duplicates/{action}"
    unknown = w.request(
        "POST", path, json={"uuid_a": UNKNOWN_UPLOAD, "uuid_b": UNKNOWN_UPLOAD[:-2] + "fe"}
    )
    assert unknown.status_code == 404, unknown.text
    for a, b in (sams, sams[::-1], (w.mine.uuid_id, w.theirs.uuid_id)):
        foreign = w.request("POST", path, json={"uuid_a": a, "uuid_b": b})
        assert (foreign.status_code, foreign.content) == (404, unknown.content)
    assert w.rows(
        "SELECT status FROM track_duplicate_candidates WHERE owner_id = ?", (w.sam_id,)
    ) == [(status_before,)]
    r = w.request("POST", path, json={"uuid_a": mine[1], "uuid_b": mine[0]})  # control
    assert r.status_code == 200, r.text


def _dismiss_duplicates(w: World) -> None:
    _set_pair_status(w, "dismiss", "open")


def _restore_duplicates(w: World) -> None:
    _set_pair_status(w, "restore", "dismissed")


# ── Last.fm opt-in ────────────────────────────────────────────────────


def _bind_lastfm(library: Library, account: str) -> str:
    from app.services.lastfm_crypto import encrypt
    from tests import lastfm_secrets as planted

    token_enc = encrypt(planted.CREDENTIAL_KEY, f"token-{account}")
    library.store_lastfm_pending_token(token_enc, 2, 1)
    connection_id = str(uuid.uuid4())
    library.bind_lastfm_session(
        token_enc,
        account_name=account,
        session_key_enc=encrypt(planted.CREDENTIAL_KEY, "key"),
        new_connection_id=connection_id,
        now=1,
    )
    return connection_id


def _enable_lastfm(w: World) -> None:
    # sam's connection_id answers byte-for-byte like an unknown one (409: Enable
    # names one code for "not the caller's current one") and sam's row is untouched.
    from app.services.lastfm_accounts import build_lastfm_accounts
    from app.services.lastfm_state import LastfmService, LastfmState

    state = LastfmState(LastfmService.STOPPED, None)  # enable works while stopped; no config needed
    w.client.app.state.lastfm = state
    w.client.app.state.lastfm_accounts = build_lastfm_accounts(state)
    sams = _bind_lastfm(w.sam, "sams-account")
    mine = _bind_lastfm(w.alex, "alexs-account")
    sams_row = w.sam.get_lastfm_connection()
    path = "/settings/integrations/lastfm/enable"
    foreign = w.request("POST", path, json={"connection_id": sams})
    unknown = w.request("POST", path, json={"connection_id": UNKNOWN_UPLOAD})
    assert (foreign.status_code, foreign.content) == (409, unknown.content), foreign.text
    assert foreign.json()["detail"]["error"] == "lastfm_connection_changed"
    assert w.sam.get_lastfm_connection() == sams_row
    assert w.alex.get_lastfm_connection()["opted_in"] is False
    r = w.request("POST", path, json={"connection_id": mine})  # control
    assert r.status_code == 200, r.text
    assert w.alex.get_lastfm_connection()["opted_in"] is True


def _now_playing_lastfm(w: World) -> None:
    # sam's track uuid answers byte-for-byte like an unknown one (202: the route
    # never says whether a notice will be sent). The notice is kept under alex's own id,
    # so the sender's re-read in alex's catalog finds nothing and sends nothing
    # (tests/test_lastfm_now_playing.py::test_another_users_track_or_an_unknown_one_sends_nothing).
    from app.services.lastfm_accounts import LastfmAccounts
    from app.services.lastfm_state import LastfmService, LastfmState
    from app.services.user_cooldown import UserCooldown
    from tests.lastfm_fake import make_config
    from tests.lastfm_routes import RecordingNotices

    noticed = []
    state = LastfmState(LastfmService.RUNNING, make_config())
    w.client.app.state.lastfm = state
    w.client.app.state.lastfm_accounts = LastfmAccounts(
        state,
        client=None,
        gate=None,
        cooldown=UserCooldown(),
        now_ms=lambda: 0,
        notices=RecordingNotices([], noticed),
    )
    path = "/settings/integrations/lastfm/now-playing"
    foreign = w.request("POST", path, json={"track_uuid": w.theirs.uuid_id})
    unknown = w.request("POST", path, json={"track_uuid": str(uuid.uuid4())})
    assert (foreign.status_code, foreign.content) == (202, unknown.content), foreign.text
    assert {owner for owner, _ in noticed} == {w.alex_id}
    r = w.request("POST", path, json={"track_uuid": w.mine.uuid_id})  # control: alike
    assert (r.status_code, r.content) == (202, unknown.content)


def _batch_edit(w: World) -> None:
    # sam's album, artist and track answer alex byte-for-byte like unknown ones.
    mine = w.alex.get_track_by_uuid(w.mine.uuid_id)

    def post(uuid_id: str, revision: int, **target: int) -> httpx.Response:
        body = {
            "batch_id": str(uuid.uuid4()),
            "tracks": [{"uuid_id": uuid_id, "base_revision": revision}],
            "genre": "Stolen",
            **target,
        }
        return w.request("POST", "/tracks/batch-edit", json=body)

    for key, sams in (("album_id", w.album_id), ("artist_id", w.artist_id)):
        foreign = post(mine.uuid_id, mine.revision, **{key: sams})
        unknown = post(mine.uuid_id, mine.revision, **{key: 999_999})
        assert (foreign.status_code, foreign.content) == (404, unknown.content), foreign.text
    foreign = post(w.theirs.uuid_id, w.theirs.revision, album_id=w.my_album_id)
    unknown = post(str(uuid.uuid4()), w.theirs.revision, album_id=w.my_album_id)
    assert (foreign.status_code, foreign.content) == (404, unknown.content), foreign.text
    assert w.sam.get_track_by_uuid(w.theirs.uuid_id) == w.theirs
    r = post(mine.uuid_id, mine.revision, album_id=w.my_album_id)  # control
    assert r.status_code == 200, r.text


def _get_batch_edit(w: World) -> None:
    ids = {}
    for library, track, album in (
        (w.alex, w.mine, w.my_album_id),
        (w.sam, w.theirs, w.album_id),
    ):
        ids[library] = str(uuid.uuid4())
        listed = [{"uuid_id": track.uuid_id, "base_revision": track.revision}]
        body = {"batch_id": ids[library], "tracks": listed, "album_id": album, "genre": "Rock"}
        assert library.accept_batch_edit(TrackBatchEditRequest.model_validate(body)) is None
    path = "/tracks/batch-edit/{}"
    _same_as_unknown(w, "GET", path, ids[w.sam], "batch_edit_not_found")
    assert w.request("GET", path.format(ids[w.alex])).status_code == 200  # control


PROBES = {
    ("POST", "/tracks/batch-edit", "body"): _batch_edit,
    ("GET", "/tracks/batch-edit/{batch_id:uuid}", "batch_id"): _get_batch_edit,
    ("GET", "/tracks/{uuid_id:uuid}", "uuid_id"): _get_track,
    ("PATCH", "/tracks/{uuid_id:uuid}", "uuid_id"): _patch_track,
    ("GET", "/tracks/{uuid_id:uuid}/stream", "uuid_id"): _stream,
    ("GET", "/cover_art/{cover_art_id}", "cover_art_id"): _cover_art,
    ("DELETE", "/jobs/{job_id}", "job_id"): _delete_job,
    ("GET", "/tracks", "artist_id"): _tracks_by_artist,
    ("GET", "/tracks", "album_id"): _tracks_by_album,
    ("GET", "/tracks", "cursor"): _tracks_cursor,
    ("GET", "/jobs", "uuid_id"): _jobs_by_uuid,
    ("GET", "/albums", "artist_id"): _albums_by_artist,
    ("GET", "/albums", "cursor"): _albums_cursor,
    ("GET", "/artists", "cursor"): _artists_cursor,
    ("GET", "/jobs", "cursor"): _jobs_cursor,
    ("GET", "/jobs", "batch_id"): _jobs_by_batch,
    ("POST", "/jobs", "body"): _post_job,
    ("POST", "/tracks/warm", "body"): _warm,
    ("POST", "/history", "body"): _post_history,
    ("POST", "/tracks/uploads", "body"): _allocate_upload,
    ("GET", "/tracks/uploads/{batch_uuid:uuid}", "batch_uuid"): _get_upload_batch,
    ("GET", "/tracks/uploads/items/{item_uuid:uuid}", "item_uuid"): _get_upload_item,
    ("GET", "/tracks/uploads", "after"): _list_uploads_after,
    ("GET", "/tracks/uploads/{batch_uuid:uuid}/items", "batch_uuid"): _list_upload_items,
    ("GET", "/tracks/uploads/{batch_uuid:uuid}/items", "after"): _list_upload_items_after,
    ("DELETE", "/tracks/uploads/items/{item_uuid:uuid}", "item_uuid"): _cancel_upload_item,
    ("PUT", "/tracks/uploads/items/{item_uuid:uuid}/content", "item_uuid"): _put_upload_content,
    ("POST", "/tracks/uploads/items/{item_uuid:uuid}/retry", "item_uuid"): _retry_upload_item,
    ("GET", "/tracks/uploads/items/{item_uuid:uuid}/preview", "item_uuid"): _preview_upload_item,
    ("GET", "/tracks/uploads/items/{item_uuid:uuid}/cover", "item_uuid"): _upload_item_cover,
    ("POST", "/tracks/uploads/items/{item_uuid:uuid}/commit", "item_uuid"): _commit_upload_item,
    ("POST", "/tracks/uploads/items/{item_uuid:uuid}/commit", "body"): _commit_upload_item_body,
    (
        "POST",
        "/tracks/uploads/items/{item_uuid:uuid}/resolve-duplicate",
        "item_uuid",
    ): _resolve_duplicate_item,
    (
        "POST",
        "/tracks/uploads/items/{item_uuid:uuid}/resolve-duplicate",
        "body",
    ): _resolve_duplicate_body,
    # deletions
    ("POST", "/tracks/deletions/preview", "body"): _preview_deletion_body,
    ("POST", "/tracks/deletions", "body"): _create_deletion_job_body,
    ("GET", "/tracks/deletions/{operation_uuid:uuid}", "operation_uuid"): _get_deletion_job,
    ("GET", "/tracks/deletions", "after"): _list_deletions_after,
    # duplicates
    ("GET", "/tracks/duplicates", "after"): _list_duplicates_after,
    ("POST", "/tracks/duplicates/dismiss", "body"): _dismiss_duplicates,
    ("POST", "/tracks/duplicates/restore", "body"): _restore_duplicates,
    # Last.fm opt-in
    ("POST", "/settings/integrations/lastfm/enable", "body"): _enable_lastfm,
    # Last.fm Now Playing
    ("POST", "/settings/integrations/lastfm/now-playing", "body"): _now_playing_lastfm,
}


# Probes that only read the world the module's shared app was seeded with.
READ_ONLY = frozenset(
    {
        ("GET", "/tracks/{uuid_id:uuid}", "uuid_id"),
        ("GET", "/tracks/{uuid_id:uuid}/stream", "uuid_id"),
        ("GET", "/cover_art/{cover_art_id}", "cover_art_id"),
        ("GET", "/tracks", "artist_id"),
        ("GET", "/tracks", "album_id"),
        ("GET", "/tracks", "cursor"),
        ("GET", "/jobs", "uuid_id"),
        ("GET", "/albums", "artist_id"),
        ("GET", "/albums", "cursor"),
        ("GET", "/artists", "cursor"),
        ("GET", "/jobs", "cursor"),
        ("GET", "/jobs", "batch_id"),
        ("GET", "/tracks/uploads/{batch_uuid:uuid}", "batch_uuid"),
        ("GET", "/tracks/uploads/items/{item_uuid:uuid}", "item_uuid"),
        ("GET", "/tracks/uploads", "after"),
        ("GET", "/tracks/uploads/{batch_uuid:uuid}/items", "batch_uuid"),
        ("GET", "/tracks/uploads/{batch_uuid:uuid}/items", "after"),
    }
)


# ── coverage ────────────────────────────────────────────────────────────────


def test_every_route_derived_id_has_a_probe(configure_app: ConfigureApp) -> None:
    app = configure_app().app
    required = required_probes(app.routes)

    assert required >= LISTED_QUERY_IDS  # the derivation finds the listed IDs
    assert set(PROBES) == required


def test_a_new_id_taking_route_without_a_probe_fails_the_coverage(
    configure_app: ConfigureApp,
) -> None:
    app = configure_app().app

    def lyrics(uuid_id: str, translation_id: int | None = None) -> dict[str, object]:
        return {}

    routes = [*app.routes, APIRoute("/tracks/{uuid_id}/lyrics", lyrics, methods=["GET"])]

    missing = required_probes(routes) - set(PROBES)
    assert missing == {
        ("GET", "/tracks/{uuid_id}/lyrics", "uuid_id"),
        ("GET", "/tracks/{uuid_id}/lyrics", "translation_id"),
    }


def test_every_route_that_changes_data_is_classified_for_body_ids(
    configure_app: ConfigureApp,
) -> None:
    app = configure_app().app
    listed = {(method, path) for method, path, _ in LISTED_BODY_IDS}

    assert unclassified_changing_routes(app.routes) == set()
    assert listed.isdisjoint(NO_BODY_IDS)
    assert listed | set(NO_BODY_IDS) <= changing_routes(app.routes)  # no stale entry


def test_a_new_changing_route_without_a_classification_fails(configure_app: ConfigureApp) -> None:
    app = configure_app().app

    def rate(uuid_id: str) -> dict[str, object]:
        return {}

    routes = [*app.routes, APIRoute("/tracks/{uuid_id}/rating", rate, methods=["PUT"])]

    assert unclassified_changing_routes(routes) == {("PUT", "/tracks/{uuid_id}/rating")}


# ── the matrix ──────────────────────────────────────────────────────────────


@pytest.mark.parametrize("probe", sorted(PROBES), ids=" ".join)
def test_another_users_id_looks_absent(
    request: pytest.FixtureRequest, probe: tuple[str, str, str]
) -> None:
    PROBES[probe](request.getfixturevalue("shared_world" if probe in READ_ONLY else "world"))
