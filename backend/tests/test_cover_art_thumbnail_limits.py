"""Thumbnails under load and under fault: one decode for many requests, two decodes
at once, and no error for a picture that cannot be decoded or a disk with no room."""

import errno
import json
import time
from concurrent.futures import ThreadPoolExecutor
from io import BytesIO
from pathlib import Path
from threading import Barrier, Lock, Semaphore
from unittest.mock import patch

import pytest
from PIL import Image

from app.services.cover_art_thumbnails import ThumbnailMaker, thumbnail_path
from tests.conftest import AppClient
from tests.cover_art_manager_fixtures import OwnedManager, create_manager
from tests.rows import must, track_of

MANAGER = "app.services.cover_art_manager"
DECODE = "app.services.cover_art_thumbnails.thumbnail_bytes"
# What the app's own test of its cover cache reads too.
CACHE_CONTROL_FILE = Path(__file__).parent / "contracts" / "cover_art_cache_control.json"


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


class _HeldDecodes:
    """Stands in for ``thumbnail_bytes``: each decode lasts until ``finish`` is
    released once; ``most`` is the highest number that ran together."""

    def __init__(self) -> None:
        self.started = Semaphore(0)
        self.finish = Semaphore(0)
        self.most = 0
        self._running = 0
        self._count = Lock()

    def __call__(self, original: Path, size: int) -> bytes:
        with self._count:
            self._running += 1
            self.most = max(self.most, self._running)
        self.started.release()
        self.finish.acquire(timeout=5)
        with self._count:
            self._running -= 1
        return original.name.encode()


def test_two_covers_are_decoded_at_once_also_while_another_file_is_written(
    tmp_path: Path,
) -> None:
    covers = [tmp_path / f"{name}.png" for name in "fedcba"]
    for cover in covers:
        cover.touch()
    files_lock = Lock()
    maker = ThumbnailMaker(files_lock)
    decodes = _HeldDecodes()

    def request(cover: Path) -> Path | None:
        return maker.get(cover, 128, write=Path.write_bytes)

    with patch(DECODE, decodes), ThreadPoolExecutor(len(covers)) as pool:
        try:
            with files_lock:  # held for as long as a cover is being written
                answers = [pool.submit(request, cover) for cover in covers]
                assert decodes.started.acquire(timeout=5)
                assert decodes.started.acquire(timeout=5)
                for _ in covers[2:]:
                    decodes.finish.release()
                    assert decodes.started.acquire(timeout=5)
        finally:
            decodes.finish.release(len(covers))
        paths = [must(answer.result(timeout=5)) for answer in answers]

    assert decodes.most == 2
    assert [path.read_bytes() for path in paths] == [cover.name.encode() for cover in covers]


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
    headers = json.loads(CACHE_CONTROL_FILE.read_text(encoding="utf-8"))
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
    assert r.headers["cache-control"] == headers["full_picture_in_its_place"]

    r = app_client.get(f"/cover_art/{art_id}?size=128")  # the disk has room again

    assert (r.status_code, r.headers["content-type"]) == (200, "image/jpeg")
    assert r.headers["cache-control"] == headers["thumbnail"]
