"""Cover art after the data folder has moved: the rows were written in the old folder,
the pictures lie in the new one."""

from collections.abc import Callable
from io import BytesIO
from pathlib import Path

import pytest
from PIL import Image

from app.services.cover_art_thumbnails import THUMBNAIL_SIZES, thumbnail_path
from tests.conftest import OpenAppClient
from tests.cover_art_manager_fixtures import OwnedManager, create_manager, files_under
from tests.rows import must, track_of
from tests.upload_recovery_fixtures import png

OPERATION = "00000000-0000-4000-8000-0000000000e1"


def test_covers_are_served_after_a_restart_on_a_moved_data_folder(
    open_app_client: OpenAppClient, tmp_path: Path
) -> None:
    picture = png("#aa0000")
    with open_app_client(data_dir="old") as client:
        state = client.app.state
        art_id = state.cover_art_manager.add_album_art(picture, owner_id=1)
        song = tmp_path / "music" / "admin" / "a.flac"
        assert state.admin_library.add_track(
            track_of(song, "A", has_album_art=True, cover_art_id=art_id)
        )
    (tmp_path / "old").rename(tmp_path / "new")

    with open_app_client(data_dir="new") as client:
        full = client.get(f"/cover_art/{art_id}")
        small = client.get(f"/cover_art/{art_id}?size=128")

    assert (full.status_code, full.content) == (200, picture)
    assert (small.status_code, small.headers["content-type"]) == (200, "image/jpeg")
    with Image.open(BytesIO(small.content)) as thumbnail:
        assert thumbnail.format == "JPEG"


def _moved(manager: OwnedManager, tmp_path: Path) -> OwnedManager:
    """The manager of a server started again after its folder of covers has moved."""
    folder = tmp_path / "moved" / "cover_art"
    folder.parent.mkdir()
    manager.ctx.cover_art_dir.rename(folder)
    return create_manager(folder.parent, database=manager.ctx.database)


@pytest.mark.parametrize(
    "release",
    [
        lambda manager, art_id: manager.release_if_unreferenced(art_id),
        lambda manager, art_id: manager.release_for_commit(
            art_id, owner_id=manager.ctx.database.owner_id, operation_uuid=OPERATION
        ),
    ],
    ids=["track-deleted", "upload-undone"],
)
def test_a_release_after_the_move_removes_the_cover_and_nothing_outside_its_folder(
    tmp_path: Path, release: Callable[[OwnedManager, int], bool]
) -> None:
    before = create_manager(tmp_path)
    art_id = before.add_album_art(png("#aa0000"), owner_id=before.ctx.database.owner_id)
    old = must(before.get_album_art(art_id))
    manager = _moved(before, tmp_path)
    for size in THUMBNAIL_SIZES:
        assert must(manager.get_thumbnail(art_id, size)).is_file()
    # Someone's own files, where the cover and its thumbnails were kept before the move.
    outside = [old, *(thumbnail_path(old, size) for size in THUMBNAIL_SIZES)]
    old.parent.mkdir()
    for path in outside:
        path.write_bytes(b"kept")

    assert release(manager, art_id) is True

    assert files_under(manager.ctx.cover_art_dir) == []
    assert [path.read_bytes() for path in outside] == [b"kept"] * 3


@pytest.mark.parametrize("lost", [False, True], ids=["file-there", "file-lost"])
def test_the_same_picture_added_after_the_move_is_kept_in_the_new_folder_only(
    tmp_path: Path, lost: bool
) -> None:
    before = create_manager(tmp_path)
    owner_id = before.ctx.database.owner_id
    art_id = before.add_album_art(png("#aa0000"), owner_id=owner_id)
    old = must(before.get_album_art(art_id))
    manager = _moved(before, tmp_path)
    moved = manager.ctx.cover_art_dir / old.name
    if lost:
        moved.unlink()

    assert manager.add_album_art(png("#aa0000"), owner_id=owner_id) == art_id

    assert moved.read_bytes() == png("#aa0000")
    assert not old.parent.exists()
