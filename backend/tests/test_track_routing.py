"""Every parameterized track route uses the UUID path converter, so a literal
child of ``/tracks`` (``warm``, ``uploads``, ``deletions``, ``duplicates``)
is never read as a track ID, whatever the declaration order. A UUID still
reaches the track route; a non-UUID segment answers 404; a well-formed but
unknown UUID answers exactly as before."""

import uuid
from collections.abc import Callable, Iterator
from contextlib import AbstractContextManager
from typing import TYPE_CHECKING

import pytest
from fastapi import FastAPI
from fastapi.routing import APIRoute

from app.models import Track, TrackMetaData
from app.services.encoder_coordinator import EncodeResult
from tests.conftest import AppClient
from tests.rows import MARKER, library_track

if TYPE_CHECKING:
    from app.library import Library

UNKNOWN = "00000000-0000-4000-8000-000000000000"


def _add_track(client: AppClient, title: str = "Lucky") -> Track:
    library = client.app.state.admin_library
    return library_track(
        library, library.root / "Radiohead" / f"{title}.flac", title=title, write=MARKER
    )


@pytest.fixture(scope="module")
def seeded() -> dict:
    return {}


@pytest.fixture(scope="module")
def module_app_seed(seeded: dict) -> Callable[[AppClient], None]:
    def seed(client: AppClient) -> None:
        from app.library import Library
        from tests.owned_database import add_test_user

        seeded["lucky"] = _add_track(client)
        db = client.app.state.database
        sam = Library(db, add_test_user(db, "sam"))
        source = client.app.state.admin_library.root.parent / "sam" / "Theirs.flac"
        source.parent.mkdir(parents=True, exist_ok=True)
        source.write_bytes(b"sam's bytes")
        theirs = Track(
            file_path=source,
            metadata=TrackMetaData(title="Theirs", artist="Sam", codec="flac", duration=1.0),
        )
        assert sam.add_track(theirs)
        seeded["sam"] = sam
        seeded["theirs"] = theirs

    return seed


@pytest.fixture
def routes_restored(module_app_client: AppClient) -> Iterator[AppClient]:
    """The shared app with its route order put back after the test."""
    routes = module_app_client.app.router.routes
    saved = list(routes)
    yield module_app_client
    routes[:] = saved


def _place_uploads_list(app: FastAPI, *, first: bool) -> None:
    """Move the real ``GET /tracks/uploads`` to the front or the end of
    the app's routes, so the test holds whatever the declaration order."""
    routes = app.router.routes
    [route] = [
        r
        for r in routes
        if isinstance(r, APIRoute) and r.path == "/tracks/uploads" and "GET" in r.methods
    ]
    routes.remove(route)
    if first:
        routes.insert(0, route)
    else:
        routes.append(route)


# ── literal children reach their own routes ────────────────────────────────


@pytest.mark.parametrize("first", [True, False], ids=["declared-first", "declared-last"])
def test_a_literal_child_reaches_its_route_in_either_order(
    routes_restored: AppClient, first: bool
) -> None:
    app_client = routes_restored
    _place_uploads_list(app_client.app, first=first)

    response = app_client.get("/tracks/uploads")

    assert (response.status_code, response.json()) == (200, {"batches": [], "next_after": None})


def _place_routes_under(app: FastAPI, prefix: str, *, first: bool) -> None:
    """Move every route under ``prefix`` to the front or the end of
    the app's routes, keeping their relative order."""
    routes = app.router.routes
    moved = [r for r in routes if isinstance(r, APIRoute) and r.path.startswith(prefix)]
    assert moved, f"no routes under {prefix}"
    for route in moved:
        routes.remove(route)
    if first:
        routes[0:0] = moved
    else:
        routes.extend(moved)


# ``deletions`` is a literal child, not in the non-UUID 404 list below. With
# the switch off (the default) both deletion routes answer the switch's 403,
# which only the deletions router gives.
@pytest.mark.parametrize("first", [True, False], ids=["declared-first", "declared-last"])
@pytest.mark.parametrize("path", ["/tracks/deletions", "/tracks/deletions/preview"])
def test_the_deletions_literal_reaches_its_router_in_either_order(
    routes_restored: AppClient, first: bool, path: str
) -> None:
    app_client = routes_restored
    _place_routes_under(app_client.app, "/tracks/deletions", first=first)

    response = app_client.post(path, json={})

    assert response.status_code == 403, response.text
    assert response.json()["detail"]["error"] == "library_delete_disabled"
    # A GET or PATCH on the literal is not read as a track ID either: GET
    # /tracks/deletions is the receipt list, readable with the switch off.
    assert app_client.get(path).status_code == (200 if path == "/tracks/deletions" else 405)
    assert app_client.patch(path, json={}).status_code == 405


# ``duplicates`` is a literal child too. Its router lists the caller's pairs
# (no switch: duplicate review needs none).
@pytest.mark.parametrize("first", [True, False], ids=["declared-first", "declared-last"])
def test_the_duplicates_literal_reaches_its_router_in_either_order(
    routes_restored: AppClient, first: bool
) -> None:
    app_client = routes_restored
    _place_routes_under(app_client.app, "/tracks/duplicates", first=first)

    response = app_client.get("/tracks/duplicates")

    assert response.status_code == 200, response.text
    assert response.json() == {"pairs": [], "next_after": None}
    assert app_client.patch("/tracks/duplicates", json={}).status_code == 405


def test_the_warm_literal_is_never_read_as_a_track_id(module_app_client: AppClient) -> None:
    app_client = module_app_client
    # warm is a POST route; a GET or PATCH on its path must not be captured by
    # the track routes.
    assert app_client.get("/tracks/warm").status_code == 405
    assert app_client.patch("/tracks/warm", json={}).status_code == 405
    response = app_client.post(
        "/tracks/warm", json={"current_index": 0, "quality": "128", "count": 1, "track_uuids": []}
    )
    assert response.status_code == 200, response.text


# ── a UUID still reaches the track routes ──────────────────────────────────


def test_a_uuid_reaches_the_track_routes(app_client: AppClient) -> None:
    track = _add_track(app_client)

    got = app_client.get(f"/tracks/{track.uuid_id}")
    assert got.status_code == 200, got.text
    assert got.json()["uuid_id"] == track.uuid_id

    patched = app_client.patch(
        f"/tracks/{track.uuid_id}",
        json={"base_revision": track.revision, "title": "Renamed", "write_mode": "db_only"},
    )
    assert patched.status_code == 200, patched.text
    assert patched.json()["uuid_id"] == track.uuid_id  # a plain string

    streamed = app_client.get(f"/tracks/{track.uuid_id}/stream", params={"quality": "original"})
    assert streamed.status_code == 200, streamed.text
    assert streamed.content == b"not really flac"


def test_the_handlers_receive_the_canonical_string(
    module_app_client: AppClient, seeded: dict
) -> None:
    app_client = module_app_client
    track = seeded["lucky"]
    spelled = str(uuid.UUID(track.uuid_id)).upper()

    response = app_client.get(f"/tracks/{spelled}")

    assert response.status_code == 200, response.text
    assert response.json()["uuid_id"] == track.uuid_id


# ── non-UUID segments answer 404 ───────────────────────────────────────────


# ``uploads`` and ``deletions`` are not in this list: they are real literal
# children (tests/test_uploads_api.py), covered by the literal-child tests above.
@pytest.mark.parametrize("segment", ["nope", "123", UNKNOWN + "x"])
def test_a_non_uuid_segment_answers_404_on_every_track_route(
    module_app_client: AppClient, segment: str
) -> None:
    app_client = module_app_client
    assert app_client.get(f"/tracks/{segment}").status_code == 404
    assert app_client.get(f"/tracks/{segment}/stream").status_code == 404
    valid_body = {"base_revision": 1, "title": "x", "write_mode": "db_only"}
    assert app_client.patch(f"/tracks/{segment}", json=valid_body).status_code == 404
    # The route never matches, so the body is never validated.
    assert app_client.patch(f"/tracks/{segment}", json={"bogus": 1}).status_code == 404


def test_a_bad_quality_on_a_non_uuid_stream_answers_404(module_app_client: AppClient) -> None:
    app_client = module_app_client
    response = app_client.get("/tracks/nope/stream", params={"quality": "bogus"})

    assert response.status_code == 404


# ── a well-formed unknown UUID: behavior unchanged ─────────────────────────


def test_an_unknown_uuid_answers_as_before(module_app_client: AppClient) -> None:
    app_client = module_app_client
    assert app_client.get(f"/tracks/{UNKNOWN}").json() == {"detail": "Track not found"}
    assert app_client.get(f"/tracks/{UNKNOWN}").status_code == 404

    patched = app_client.patch(
        f"/tracks/{UNKNOWN}", json={"base_revision": 1, "title": "x", "write_mode": "db_only"}
    )
    assert (patched.status_code, patched.json()) == (404, {"detail": "Track not found"})

    streamed = app_client.get(f"/tracks/{UNKNOWN}/stream")
    assert (streamed.status_code, streamed.json()) == (
        404,
        {"detail": f"Could not find track with uuid: {UNKNOWN}"},
    )

    bad_quality = app_client.get(f"/tracks/{UNKNOWN}/stream", params={"quality": "bogus"})
    assert bad_quality.status_code == 422
    assert app_client.patch(f"/tracks/{UNKNOWN}", json={"bogus": 1}).status_code == 422


def test_the_track_routes_declare_the_uuid_converter(module_app_client: AppClient) -> None:
    app_client = module_app_client
    paths = {
        (method, route.path)
        for route in app_client.app.routes
        if isinstance(route, APIRoute) and route.path.startswith("/tracks/")
        for method in route.methods
    }

    assert {
        ("GET", "/tracks/{uuid_id:uuid}"),
        ("PATCH", "/tracks/{uuid_id:uuid}"),
        ("GET", "/tracks/{uuid_id:uuid}/stream"),
    } <= paths
    assert not {p for _, p in paths if "{uuid_id}" in p}


# ── every accepted spelling is keyed by the canonical id ───────────────────


def _spellings(canonical: str) -> list[str]:
    value = uuid.UUID(canonical)
    return [canonical, str(value).upper(), value.hex, value.hex.upper()]


def test_every_spelling_reaches_downstream_as_the_canonical_id(
    app_client: AppClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    # Cache keys, encoded-file names, track locks and the edit path all key on
    # the string the handler passes on; two spellings must never make two keys.
    track = _add_track(app_client)
    coordinator = app_client.app.state.encoder_coordinator
    editor = app_client.app.state.track_editor
    locks = app_client.app.state.track_locks
    seen = {"encode": [], "edit": [], "lock": []}
    real_encode, real_edit, real_lock = (
        coordinator.encode_for_stream,
        editor.apply_edit,
        locks.lock,
    )

    def encode(uuid_id: str, *args: object, **kwargs: object) -> EncodeResult | None:
        seen["encode"].append(uuid_id)
        return real_encode(uuid_id, *args, **kwargs)

    def edit(library: "Library", *, uuid_id: str, **kwargs: object) -> tuple[int, bool]:
        seen["edit"].append(uuid_id)
        return real_edit(library, uuid_id=uuid_id, **kwargs)

    def lock(uuid_id: str) -> AbstractContextManager[None]:
        seen["lock"].append(uuid_id)
        return real_lock(uuid_id)

    monkeypatch.setattr(coordinator, "encode_for_stream", encode)
    monkeypatch.setattr(editor, "apply_edit", edit)
    monkeypatch.setattr(locks, "lock", lock)

    revision = track.revision
    for spelling in _spellings(track.uuid_id):
        got = app_client.get(f"/tracks/{spelling}")
        assert (got.status_code, got.json()["uuid_id"]) == (200, track.uuid_id)
        streamed = app_client.get(f"/tracks/{spelling}/stream", params={"quality": "original"})
        assert streamed.status_code == 200, streamed.text
        patched = app_client.patch(
            f"/tracks/{spelling}",
            json={"base_revision": revision, "title": f"T{revision}", "write_mode": "db_only"},
        )
        assert patched.status_code == 200, patched.text
        assert patched.json()["uuid_id"] == track.uuid_id
        revision = patched.json()["revision"]

    assert set(seen["encode"]) == {track.uuid_id} and len(seen["encode"]) == 4
    assert set(seen["edit"]) == {track.uuid_id} and len(seen["edit"]) == 4
    assert set(seen["lock"]) == {track.uuid_id}


def test_a_foreign_track_in_any_spelling_looks_absent(
    module_app_client: AppClient, seeded: dict
) -> None:
    app_client = module_app_client
    sam, theirs = seeded["sam"], seeded["theirs"]

    for spelling in _spellings(theirs.uuid_id):
        assert app_client.get(f"/tracks/{spelling}").status_code == 404
        assert (
            app_client.get(f"/tracks/{spelling}/stream", params={"quality": "original"}).status_code
            == 404
        )
        r = app_client.patch(
            f"/tracks/{spelling}",
            json={"base_revision": 1, "title": "Stolen", "write_mode": "db_only"},
        )
        assert r.status_code == 404
    assert sam.get_track_by_uuid(theirs.uuid_id).metadata.title == "Theirs"
