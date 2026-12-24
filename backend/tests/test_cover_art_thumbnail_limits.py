"""Thumbnails under load and under fault: one decode for many requests, and no
error for a picture that cannot be decoded or a disk with no room."""

import errno
import time
from concurrent.futures import ThreadPoolExecutor
from io import BytesIO
from pathlib import Path
from threading import Barrier
from unittest.mock import patch

import pytest
from PIL import Image

from app.services.cover_art_thumbnails import thumbnail_path
from tests.conftest import AppClient
from tests.cover_art_manager_fixtures import OwnedManager, create_manager
from tests.rows import must, track_of

MANAGER = "app.services.cover_art_manager"
DECODE = "app.services.cover_art_thumbnails.thumbnail_bytes"


@pytest.fixture
def manager(tmp_path: Path) -> OwnedManager:
    return create_manager(tmp_path)


def _add(manager: OwnedManager) -> int:
    out = BytesIO()
    Image.new("RGB", (800, 800), "#336699").save(out, "PNG")
    return manager.add_album_art(out.getvalue(), owner_id=manager.ctx.database.owner_id)


def test_concurrent_requests_for_one_thumbnail_decode_once(manager: OwnedManager) -> None:
    art_id = _add(manager)
    workers = 8
    start = Barrier(workers)

    def slow_decode(original: Path, size: int) -> bytes:
        # Long enough for every other request to arrive while this one decodes.
        time.sleep(0.05)
        return b"picture"

    def request(_: int) -> Path | None:
        start.wait(timeout=5)
        return manager.get_thumbnail(art_id, 128)

    with patch(DECODE, side_effect=slow_decode) as decode, ThreadPoolExecutor(workers) as pool:
        paths = list(pool.map(request, range(workers)))

    assert decode.call_count == 1
    assert len(set(paths)) == 1
    assert must(paths[0]).read_bytes() == b"picture"


def test_a_picture_that_cannot_be_decoded_has_no_thumbnail(manager: OwnedManager) -> None:
    art_id = _add(manager)
    original = must(manager.get_album_art(art_id))
    original.write_bytes(b"not a picture")

    assert manager.get_thumbnail(art_id, 128) is None
    assert not thumbnail_path(original, 128).exists()


def test_a_disk_with_no_room_answers_the_picture_itself(manager: OwnedManager) -> None:
    art_id = _add(manager)
    original = must(manager.get_album_art(art_id))
    full = OSError(errno.ENOSPC, "No space left on device")

    with patch(f"{MANAGER}._write_whole", side_effect=full):
        assert manager.get_thumbnail(art_id, 128) == original

    assert not thumbnail_path(original, 128).exists()


def test_a_disk_with_no_room_serves_the_full_picture_uncached(app_client: AppClient) -> None:
    state = app_client.app.state
    out = BytesIO()
    Image.new("RGB", (800, 800), "#336699").save(out, "PNG")
    art_id = state.cover_art_manager.add_album_art(out.getvalue(), owner_id=1)
    music = state.cover_art_manager.ctx.cover_art_dir.parent.parent / "music"
    assert state.admin_library.add_track(
        track_of(music / "admin" / "a.flac", "a", has_album_art=True, cover_art_id=art_id)
    )
    full = OSError(errno.ENOSPC, "No space left on device")

    with patch(f"{MANAGER}._write_whole", side_effect=full):
        r = app_client.get(f"/cover_art/{art_id}?size=128")

    assert (r.status_code, r.content) == (200, out.getvalue())
    assert r.headers["content-type"] == "image/png"
    assert r.headers["cache-control"] == "no-store"
