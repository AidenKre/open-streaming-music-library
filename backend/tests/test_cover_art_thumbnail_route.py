"""``GET /cover_art/{id}?size=``: a thumbnail behind the same ownership check as
the full picture, which the request without ``size`` still answers."""

from collections.abc import Callable
from io import BytesIO
from pathlib import Path

import pytest
from PIL import Image

from app.library import Library
from app.services.cover_art_thumbnails import THUMBNAIL_SIZES, thumbnail_path
from tests.conftest import AppClient
from tests.owned_database import add_test_user
from tests.rows import must, track_of

PRIVATE = "private, max-age=31536000, immutable"


@pytest.fixture(scope="module")
def art_ids() -> dict[str, int]:
    """The seeded art ids by name, filled in once by ``module_app_seed``."""
    return {}


@pytest.fixture(scope="module")
def module_app_seed(art_ids: dict[str, int]) -> Callable[[AppClient], None]:
    """mine: the admin's; theirs: only sam's; gone: the admin's, its file lost."""

    def seed(client: AppClient) -> None:
        state = client.app.state
        manager = state.cover_art_manager
        music = manager.ctx.cover_art_dir.parent.parent / "music"
        sam = Library(state.database, add_test_user(state.database, "sam"))
        for name, color in (("mine", "#aa0000"), ("theirs", "#00aa00"), ("gone", "#0000aa")):
            out = BytesIO()
            Image.new("RGB", (900, 600), color).save(out, "PNG")
            art_ids[name] = manager.add_album_art(out.getvalue(), owner_id=1)
            library = sam if name == "theirs" else state.admin_library
            folder = "sam" if name == "theirs" else "admin"
            assert library.add_track(
                track_of(
                    music / folder / f"{name}.flac",
                    name,
                    has_album_art=True,
                    cover_art_id=art_ids[name],
                )
            )
        must(manager.get_album_art(art_ids["gone"])).unlink()

    return seed


@pytest.fixture
def client(module_app_client: AppClient, art_ids: dict[str, int]) -> AppClient:
    """The module's app with no thumbnail on disk yet."""
    for art_id in art_ids.values():
        for size in THUMBNAIL_SIZES:
            thumbnail_path(_original(module_app_client, art_id), size).unlink(missing_ok=True)
    return module_app_client


def _original(client: AppClient, art_id: int) -> Path:
    return must(client.app.state.cover_art_manager.get_album_art(art_id))


@pytest.mark.parametrize(("size", "expected"), [(128, (128, 85)), (512, (512, 341))])
def test_a_thumbnail_is_served_as_a_private_jpeg(
    client: AppClient, art_ids: dict[str, int], size: int, expected: tuple[int, int]
) -> None:
    r = client.get(f"/cover_art/{art_ids['mine']}?size={size}")

    assert r.status_code == 200, r.text
    assert r.headers["content-type"] == "image/jpeg"
    assert r.headers["cache-control"] == PRIVATE
    with Image.open(BytesIO(r.content)) as image:
        assert image.format == "JPEG"
        assert image.width == expected[0]
        assert abs(image.height - expected[1]) <= 1


@pytest.mark.parametrize("size", THUMBNAIL_SIZES)
def test_a_thumbnail_is_produced_once_then_served_from_disk(
    client: AppClient, art_ids: dict[str, int], size: int
) -> None:
    url = f"/cover_art/{art_ids['mine']}?size={size}"
    kept = thumbnail_path(_original(client, art_ids["mine"]), size)

    first = client.get(url)
    assert first.status_code == 200, first.text
    assert kept.read_bytes() == first.content

    kept.write_bytes(b"already on disk")
    assert client.get(url).content == b"already on disk"


def test_the_full_size_request_answers_as_before(
    client: AppClient, art_ids: dict[str, int]
) -> None:
    url = f"/cover_art/{art_ids['mine']}"
    stored = _original(client, art_ids["mine"]).read_bytes()

    r = client.get(url)

    assert r.status_code == 200
    assert r.content == stored
    assert r.headers["content-type"] == "image/png"
    assert r.headers["content-length"] == str(len(stored))
    assert r.headers["cache-control"] == PRIVATE


def test_the_full_size_request_is_the_same_after_thumbnails_exist(
    client: AppClient, art_ids: dict[str, int]
) -> None:
    url = f"/cover_art/{art_ids['mine']}"
    before = client.get(url)
    for size in THUMBNAIL_SIZES:
        assert client.get(f"{url}?size={size}").status_code == 200

    after = client.get(url)

    assert after.status_code == before.status_code == 200
    assert after.content == before.content
    for header in ("content-type", "content-length", "cache-control", "etag", "last-modified"):
        assert after.headers[header] == before.headers[header], header


@pytest.mark.parametrize("name", ["theirs", "unknown"])
def test_a_thumbnail_of_art_the_caller_does_not_use_is_404_and_not_produced(
    client: AppClient, art_ids: dict[str, int], name: str
) -> None:
    r = client.get(f"/cover_art/{art_ids.get(name, 999999)}?size=128")

    assert (r.status_code, r.json()) == (404, {"detail": "Cover art not found"})
    assert not thumbnail_path(_original(client, art_ids["theirs"]), 128).exists()


def test_a_thumbnail_of_a_lost_file_is_404(client: AppClient, art_ids: dict[str, int]) -> None:
    r = client.get(f"/cover_art/{art_ids['gone']}?size=128")

    assert (r.status_code, r.json()) == (404, {"detail": "Cover art not found"})


@pytest.mark.parametrize("size", ["0", "-128", "64", "129", "1024", "large"])
def test_a_size_that_is_not_offered_is_422(
    client: AppClient, art_ids: dict[str, int], size: str
) -> None:
    r = client.get(f"/cover_art/{art_ids['mine']}?size={size}")

    assert r.status_code == 422, r.text


def test_producing_thumbnails_leaves_the_reported_storage_usage_unchanged(
    client: AppClient, art_ids: dict[str, int]
) -> None:
    before = client.get("/tracks/uploads/usage")
    assert before.status_code == 200, before.text

    for size in THUMBNAIL_SIZES:
        assert client.get(f"/cover_art/{art_ids['mine']}?size={size}").status_code == 200
        assert thumbnail_path(_original(client, art_ids["mine"]), size).is_file()

    assert client.get("/tracks/uploads/usage").json() == before.json()
