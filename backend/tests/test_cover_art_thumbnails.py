"""Cover art thumbnails: how one is produced and kept, and that it goes when its
cover goes."""

from io import BytesIO
from pathlib import Path

import pytest
from PIL import Image

from app.services.cover_art_thumbnails import THUMBNAIL_SIZES, thumbnail_path
from tests.cover_art_manager_fixtures import OwnedManager, create_manager
from tests.rows import must, track_of

OPERATION = "00000000-0000-4000-8000-0000000000e1"


@pytest.fixture
def manager(tmp_path: Path) -> OwnedManager:
    return create_manager(tmp_path)


def _add(manager: OwnedManager, width: int, height: int, color: str = "#336699") -> int:
    out = BytesIO()
    Image.new("RGB", (width, height), color).save(out, "PNG")
    return manager.add_album_art(out.getvalue(), owner_id=manager.ctx.database.owner_id)


def _original(manager: OwnedManager, art_id: int) -> Path:
    return must(manager.get_album_art(art_id))


def _thumbnails(original: Path) -> list[Path]:
    return [thumbnail_path(original, size) for size in THUMBNAIL_SIZES]


def _produce_both(manager: OwnedManager, art_id: int) -> list[Path]:
    paths = [must(manager.get_thumbnail(art_id, size)) for size in THUMBNAIL_SIZES]
    assert all(path.is_file() for path in paths)
    return paths


@pytest.mark.parametrize(
    ("original", "size", "expected"),
    [
        ((1000, 500), 128, (128, 64)),
        ((1000, 500), 512, (512, 256)),
        ((600, 1200), 128, (64, 128)),
        ((600, 1200), 512, (256, 512)),
        ((40, 30), 128, (40, 30)),
        ((300, 300), 512, (300, 300)),
    ],
)
def test_a_thumbnail_is_a_jpeg_that_fits_the_size_and_is_never_enlarged(
    manager: OwnedManager, original: tuple[int, int], size: int, expected: tuple[int, int]
) -> None:
    art_id = _add(manager, *original)

    path = must(manager.get_thumbnail(art_id, size))

    assert path == thumbnail_path(_original(manager, art_id), size)
    with Image.open(path) as image:
        assert (image.format, image.size) == ("JPEG", expected)


@pytest.mark.parametrize("size", THUMBNAIL_SIZES)
def test_a_thumbnail_is_produced_once_then_read_from_disk(manager: OwnedManager, size: int) -> None:
    art_id = _add(manager, 800, 800)
    path = must(manager.get_thumbnail(art_id, size))
    path.write_bytes(b"already on disk")

    assert manager.get_thumbnail(art_id, size) == path
    assert path.read_bytes() == b"already on disk"


def test_producing_thumbnails_leaves_the_stored_picture_as_it_was(manager: OwnedManager) -> None:
    art_id = _add(manager, 700, 700)
    original = _original(manager, art_id)
    before = original.read_bytes()

    _produce_both(manager, art_id)

    assert original.read_bytes() == before


@pytest.mark.parametrize("size", [0, 64, 256, 1024])
def test_a_size_that_is_not_offered_is_refused(manager: OwnedManager, size: int) -> None:
    art_id = _add(manager, 800, 800)

    with pytest.raises(ValueError):
        manager.get_thumbnail(art_id, size)

    assert not thumbnail_path(_original(manager, art_id), size).exists()


def test_an_unknown_id_has_no_thumbnail(manager: OwnedManager) -> None:
    assert manager.get_thumbnail(999, 128) is None


def test_a_cover_whose_file_is_gone_has_no_thumbnail(manager: OwnedManager) -> None:
    art_id = _add(manager, 800, 800)
    original = _original(manager, art_id)
    original.unlink()

    assert manager.get_thumbnail(art_id, 128) is None
    assert not thumbnail_path(original, 128).exists()


def test_releasing_a_cover_removes_its_thumbnails_and_no_other(manager: OwnedManager) -> None:
    gone, kept = _add(manager, 800, 800), _add(manager, 800, 800, "#993366")
    gone_original = _original(manager, gone)
    gone_thumbnails = _produce_both(manager, gone)
    kept_thumbnails = _produce_both(manager, kept)

    assert manager.release_if_unreferenced(gone) is True

    assert not any(path.exists() for path in [gone_original, *gone_thumbnails])
    assert all(path.exists() for path in kept_thumbnails)


def test_a_commits_release_removes_the_thumbnails(manager: OwnedManager) -> None:
    art_id = _add(manager, 800, 800)
    original = _original(manager, art_id)
    thumbnails = _produce_both(manager, art_id)

    released = manager.release_for_commit(
        art_id, owner_id=manager.ctx.database.owner_id, operation_uuid=OPERATION
    )

    assert released is True
    assert not any(path.exists() for path in [original, *thumbnails])


def test_a_cover_a_track_still_uses_keeps_its_thumbnails(manager: OwnedManager) -> None:
    art_id = _add(manager, 800, 800)
    assert manager.ctx.database.add_track(
        track_of("/music/uses-art.flac", has_album_art=True, cover_art_id=art_id)
    )
    thumbnails = _produce_both(manager, art_id)

    assert manager.release_if_unreferenced(art_id) is False

    assert all(path.exists() for path in thumbnails)
