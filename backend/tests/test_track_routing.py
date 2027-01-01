"""Every parameterized track route uses the UUID path converter, so a literal
child of ``/tracks`` (``warm``, ``uploads``, ``deletions``, ``duplicates``)
is never read as a track ID, whatever the declaration order. A UUID still
reaches the track route; a non-UUID segment answers 404; a well-formed but
unknown UUID answers exactly as before."""

import threading
import uuid
from collections.abc import Callable
from typing import TYPE_CHECKING

import pytest
from fastapi.routing import APIRoute
from httpx import Response

from app.models import Track, TrackMetaData
from app.services.encoder_coordinator import EncodeResult
from tests.conftest import AppClient
from tests.rows import MARKER, library_track

if TYPE_CHECKING:
    from app.library import Library

UNKNOWN = "00000000-0000-4000-8000-000000000000"


def _add_track(client: AppClient, title: str = "Lucky") -> Track:
    library = client.app.state.admin_library
    folder = client.app.state.settings.music_library_dir / "admin"
    return library_track(library, folder / "Radiohead" / f"{title}.flac", title=title, write=MARKER)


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
        source = client.app.state.settings.music_library_dir / "sam" / "Theirs.flac"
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


# ── literal children reach their own routes ────────────────────────────────


def _telltale(response: Response) -> object:
    """What tells one route's answer from another's: the fields a body lacks,
    the refusal's code, or the answer's own fields."""
    body = response.json()
    if response.status_code == 422:
        return [error["loc"][-1] for error in body["detail"]]
    if response.status_code == 403:
        return body["detail"]["error"]
    return sorted(body)


_WARM = {"quality": "128", "count": 1, "track_uuids": []}
_BANDS = ["bands", "coverage", "fingerprinter"]
_USAGE = [
    "background_paused",
    "library_bytes",
    "library_sizes_unknown",
    "limit_bytes",
    "queued_bytes",
    "waiting_bytes",
    "waiting_to_check",
]
_OFF = "library_delete_disabled"


@pytest.mark.parametrize(
    "method, path, body, status, telltale",
    [
        ("POST", "/tracks/batch-edit", {}, 422, ["batch_id", "tracks"]),
        ("GET", "/tracks/deletions", None, 200, ["jobs", "next_after"]),
        ("POST", "/tracks/deletions", {}, 403, _OFF),
        ("POST", "/tracks/deletions/preview", {}, 403, _OFF),
        ("GET", "/tracks/duplicates", None, 200, ["next_after", "pairs"]),
        ("GET", "/tracks/duplicates/summary", None, 200, _BANDS),
        ("POST", "/tracks/duplicates/dismiss", {}, 422, ["uuid_a", "uuid_b"]),
        ("POST", "/tracks/duplicates/restore", {}, 422, ["uuid_a", "uuid_b"]),
        ("GET", "/tracks/uploads", None, 200, ["batches", "next_after"]),
        ("POST", "/tracks/uploads", {}, 422, ["batch_uuid", "items"]),
        ("POST", "/tracks/uploads/known-files", {}, 422, ["files"]),
        ("GET", "/tracks/uploads/usage", None, 200, _USAGE),
        ("POST", "/tracks/warm", _WARM, 200, ["accepted", "prefetch_queued", "prefetch_skipped"]),
    ],
)
def test_a_literal_address_under_tracks_answers_from_its_own_route(
    module_app_client: AppClient,
    method: str,
    path: str,
    body: dict | None,
    status: int,
    telltale: object,
) -> None:
    response = module_app_client.request(method, path, json=body)

    assert (response.status_code, _telltale(response)) == (status, telltale)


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
# children, covered by the literal-address test above.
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


# ── a well-formed unknown UUID ─────────────────────────────────────────────


def test_an_unknown_uuid_is_not_found_once_the_request_is_valid(
    module_app_client: AppClient,
) -> None:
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
        route.path
        for route in app_client.app.routes
        if isinstance(route, APIRoute) and route.path.startswith("/tracks/")
    }

    assert not {path for path in paths if "{uuid_id}" in path}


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
        locks.lock_for,
    )

    def encode(uuid_id: str, *args: object, **kwargs: object) -> EncodeResult | None:
        seen["encode"].append(uuid_id)
        return real_encode(uuid_id, *args, **kwargs)

    def edit(library: "Library", *, uuid_id: str, **kwargs: object) -> tuple[int, bool]:
        seen["edit"].append(uuid_id)
        return real_edit(library, uuid_id=uuid_id, **kwargs)

    def lock(uuid_id: str) -> threading.Lock:
        seen["lock"].append(uuid_id)
        return real_lock(uuid_id)

    monkeypatch.setattr(coordinator, "encode_for_stream", encode)
    monkeypatch.setattr(editor, "apply_edit", edit)
    monkeypatch.setattr(locks, "lock_for", lock)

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
