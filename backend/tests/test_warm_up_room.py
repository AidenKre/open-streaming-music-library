"""Preparing the library in the default quality leaves the disk room."""

import logging
import threading
from pathlib import Path
from types import SimpleNamespace

import pytest

from app.core.storage_purposes import UPLOAD_RECEIVE
from app.models import Track, TrackMetaData
from app.services.encoded_cache import EncodedCache, EncodedCacheContext
from app.services.encoder_coordinator import (
    EncodeCause,
    EncoderCoordinator,
    SourceAudio,
)
from app.services.ffmpeg_runner import NO_OPTIONS, ToolLane, ToolOptions
from app.services.warm_up_room import WarmUpRoom
from app.services.work_pool import WorkPool
from tests.conftest import OpenAppClient

# Reason: The import alone applies this autouse fixture to the module.
from tests.encoder_pool_fixtures import stop_every_encoder_pool  # noqa: F401  (autouse fixture)
from tests.rows import must

ADMIN = 1
GIB = 1024**3


class Disk:
    """A disk with ``free`` bytes; None: the system cannot say."""

    def __init__(self, free: int | None) -> None:
        self.free = free

    def __call__(self, _path: Path) -> SimpleNamespace:
        if self.free is None:
            raise OSError(5, "I/O error")
        return SimpleNamespace(free=self.free)


def _encode(_src: Path, dest: Path, _bitrate: int, options: ToolOptions = NO_OPTIONS) -> bool:
    dest.write_bytes(b"encoded")
    return True


def _coordinator(tmp_path: Path, disk: Disk) -> EncoderCoordinator:
    source = tmp_path / "source.flac"
    source.write_bytes(b"audio")
    return EncoderCoordinator(
        cache=EncodedCache(
            ctx=EncodedCacheContext(cache_dir=tmp_path / "stream", max_size_bytes=1024**2)
        ),
        default_cache=EncodedCache(
            ctx=EncodedCacheContext(cache_dir=tmp_path / "default", max_size_bytes=0)
        ),
        source_lookup=lambda _uuid: source,
        transcode_fn=_encode,
        all_uuids_fn=lambda: ["a", "b", "c"],
        admin_owner_id=ADMIN,
        owner_lookup=lambda _uuid: ADMIN,
        stored_audio_lookup=lambda _uuid: SourceAudio("flac", 1000),
        pool=WorkPool(hard_maximum=2, base_budget=2),
        warm_up_room=WarmUpRoom(floor_bytes=GIB, disk_usage=disk),
    )


def _prepared(coordinator: EncoderCoordinator, quality: str) -> list[str]:
    """The tracks in the default cache, once the warm-up has come to rest."""
    assert must(coordinator.pool).wait_idle(10)
    cache = must(coordinator.default_cache)
    return [uuid_id for uuid_id in "abcde" if cache.has(uuid_id, quality)]


def _lines(caplog: pytest.LogCaptureFixture) -> list[str]:
    return [r.getMessage() for r in caplog.records if r.name == "uvicorn.error"]


@pytest.mark.parametrize(
    ("free", "reason"),
    [
        (GIB - 1, "less than 1.00 GB is free"),
        (None, "the free space could not be read"),
    ],
)
def test_without_known_room_no_track_is_prepared_and_one_line_says_why(
    tmp_path: Path, caplog: pytest.LogCaptureFixture, free: int | None, reason: str
) -> None:
    coordinator = _coordinator(tmp_path, Disk(free))

    with caplog.at_level(logging.INFO, logger="uvicorn.error"):
        coordinator.set_default_quality("192")
        assert _prepared(coordinator, "192") == []
        coordinator.warm_imported("d", ADMIN)
        assert _prepared(coordinator, "192") == []

    [line] = _lines(caplog)
    assert reason in line


def test_a_later_import_is_prepared_once_there_is_room_again(tmp_path: Path) -> None:
    disk = Disk(GIB - 1)
    coordinator = _coordinator(tmp_path, disk)
    coordinator.set_default_quality("192")
    assert _prepared(coordinator, "192") == []

    disk.free = GIB
    coordinator.warm_imported("d", ADMIN)

    assert _prepared(coordinator, "192") == ["d"]


def test_a_new_quality_is_prepared_in_the_room_that_the_former_ones_files_took(
    tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    coordinator = _coordinator(tmp_path, Disk(GIB))
    coordinator.set_default_quality("192")
    assert _prepared(coordinator, "192") == ["a", "b", "c"]
    default_cache = must(coordinator.default_cache)

    def full_of_the_former_quality(_path: Path) -> SimpleNamespace:
        former = any(default_cache.has(uuid_id, "192") for uuid_id in "abc")
        return SimpleNamespace(free=GIB - 1 if former else GIB)

    coordinator.warm_up_room.disk_usage = full_of_the_former_quality
    # Every background thread is busy, so the clean-up of the change has to wait.
    all_busy = threading.Barrier(coordinator.workers + 1)
    release = threading.Event()

    def held(src: Path, dest: Path, bitrate: int, options: ToolOptions = NO_OPTIONS) -> bool:
        if bitrate == 128:
            all_busy.wait(10)
            assert release.wait(10)
        return _encode(src, dest, bitrate, options)

    coordinator.transcode_fn = held
    coordinator.enqueue_prefetch(["d", "e"], "128")
    all_busy.wait(10)
    try:
        with caplog.at_level(logging.INFO, logger="uvicorn.error"):
            coordinator.set_default_quality("320")
            assert _prepared(coordinator, "320") == ["a", "b", "c"]
    finally:
        release.set()
    assert _lines(caplog) == []


def test_each_choice_of_a_quality_says_once_that_there_is_no_room(
    tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    coordinator = _coordinator(tmp_path, Disk(0))

    with caplog.at_level(logging.INFO, logger="uvicorn.error"):
        for quality in ["192", "320"]:
            coordinator.set_default_quality(quality)
            assert _prepared(coordinator, quality) == []

    assert len(_lines(caplog)) == 2


def test_without_room_a_track_that_is_asked_for_goes_to_the_cache_with_a_limit(
    tmp_path: Path,
) -> None:
    coordinator = _coordinator(tmp_path, Disk(GIB - 1))
    coordinator.set_default_quality("192")
    assert _prepared(coordinator, "192") == []

    streamed = coordinator.encode_for_stream(
        "a", "192", owner_id=ADMIN, cause=EncodeCause.STREAM, held=ToolLane.PLAYBACK
    )
    coordinator.enqueue_prefetch(["b"], "192")
    coordinator.drain()

    assert must(streamed).path.read_bytes() == b"encoded"
    assert [coordinator.cache.has(uuid_id, "192") for uuid_id in "abc"] == [True, True, False]
    assert _prepared(coordinator, "192") == []


@pytest.mark.parametrize(("upload_floor", "free"), [(256 * 1024**2, 3 * GIB), (50 * GIB, 53 * GIB)])
def test_the_library_is_no_longer_prepared_while_an_upload_still_fits(
    open_app_client: OpenAppClient, tmp_path: Path, upload_floor: int, free: int
) -> None:
    source = tmp_path / "song.flac"
    source.write_bytes(b"audio")
    track = Track(
        file_path=source,
        metadata=TrackMetaData(title="Song", duration=1.0, codec="flac", bitrate_kbps=1000),
    )
    with open_app_client(env={"STORAGE_FREE_SPACE_FLOOR_BYTES": str(upload_floor)}) as client:
        state = client.app.state
        assert state.admin_library.add_track(track=track)
        state.encoder_coordinator.transcode_fn = _encode
        state.encoder_coordinator.warm_up_room.disk_usage = Disk(free)
        state.storage_ledger._disk_usage = Disk(free)

        assert client.put("/settings/quality", json={"quality": "192"}).json()["warming"] is True
        assert state.work_pool.wait_idle(10)

        assert not state.default_cache.has(track.uuid_id, "192")
        # Raises when the upload is refused.
        state.storage_ledger.check(
            owner_id=state.admin_user_id, purpose=UPLOAD_RECEIVE, nbytes=2 * GIB
        )
        stream = client.get(f"/tracks/{track.uuid_id}/stream", params={"quality": "192"})
        assert (stream.status_code, stream.content) == (200, b"encoded")
