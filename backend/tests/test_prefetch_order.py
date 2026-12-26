"""The order in which the waiting tracks of a queue are encoded."""

import random
import threading
from collections.abc import Callable, Iterator
from pathlib import Path

import pytest

from app.models import Track, TrackMetaData
from app.services.encoded_cache import EncodedCache, EncodedCacheContext
from app.services.encoder_coordinator import EncoderCoordinator, SourceAudio
from app.services.ffmpeg_runner import NO_OPTIONS, ToolOptions
from tests.conftest import AppClient, OpenAppClient

# Reason: The import alone applies this autouse fixture to the module.
from tests.encoder_pool_fixtures import stop_every_encoder_pool  # noqa: F401  (autouse fixture)


class HeldEncodes:
    """A transcode that writes down each source's name; the source called
    ``held`` keeps its thread until ``release``. ``on_start`` hears each name."""

    def __init__(self) -> None:
        self.names: list[str] = []
        self.holding = threading.Event()
        self.release = threading.Event()
        self.on_start: Callable[[str], object] = lambda _name: None

    def __call__(
        self, source: Path, dest: Path, _bitrate: int, options: ToolOptions = NO_OPTIONS
    ) -> bool:
        if source.stem == "held":
            self.holding.set()
            assert self.release.wait(10)
        else:
            self.names.append(source.stem)
            self.on_start(source.stem)
        dest.write_bytes(b"encoded")
        return True


@pytest.fixture
def encodes() -> Iterator[HeldEncodes]:
    held = HeldEncodes()
    yield held
    held.release.set()


def _coordinator(tmp_path: Path, encodes: HeldEncodes, *, workers: int) -> EncoderCoordinator:
    def source_of(uuid_id: str) -> Path:
        source = tmp_path / f"{uuid_id}.flac"
        source.write_bytes(b"audio")
        return source

    return EncoderCoordinator(
        cache=EncodedCache(
            ctx=EncodedCacheContext(cache_dir=tmp_path / "stream", max_size_bytes=1024**2)
        ),
        source_lookup=source_of,
        workers=workers,
        transcode_fn=encodes,
        owner_lookup=lambda _uuid: 1,
        stored_audio_lookup=lambda _uuid: SourceAudio("flac", 1000),
    )


def _add_track(client: AppClient, tmp_path: Path, name: str) -> str:
    path = tmp_path / f"{name}.flac"
    path.write_bytes(b"audio")
    track = Track(
        file_path=path,
        metadata=TrackMetaData(title=name, duration=1.0, codec="flac", bitrate_kbps=1000),
    )
    assert client.app.state.admin_library.add_track(track=track)
    return track.uuid_id


def test_ten_waiting_tracks_of_a_queue_are_encoded_from_the_nearest_to_the_furthest(
    open_app_client: OpenAppClient, tmp_path: Path, encodes: HeldEncodes
) -> None:
    with open_app_client(env={"ENCODED_CACHE_PREFETCH_WORKERS": "1"}) as client:
        coordinator = client.app.state.encoder_coordinator
        coordinator.transcode_fn = encodes
        # Added in another order than they are played in.
        ids = {name: _add_track(client, tmp_path, name) for name in ["held", *"dajgbichfe"]}

        def warm(names: str | list[str]) -> None:
            body = {
                "session_id": "s",
                "current_index": 0,
                "quality": "192",
                "track_uuids": [ids[name] for name in names],
            }
            assert client.post("/tracks/warm", json=body).json()["prefetch_queued"] == len(names)

        warm(["held"])
        assert encodes.holding.wait(10)
        warm("abcdefghij")
        encodes.release.set()
        coordinator.drain()

    assert encodes.names == list("abcdefghij")


@pytest.mark.parametrize("seed", [1, 2, 3])
def test_the_newest_queue_goes_first_and_each_queue_keeps_its_order(
    tmp_path: Path, encodes: HeldEncodes, seed: int
) -> None:
    """A track that several requests name is encoded once, in its newest place."""
    rng = random.Random(seed)
    requests = [rng.sample("abcdefghijklmnop", rng.randint(1, 8)) for _ in range(12)]
    coordinator = _coordinator(tmp_path, encodes, workers=1)

    coordinator.enqueue_prefetch(["held"], "192")
    assert encodes.holding.wait(10)
    for request in requests:
        coordinator.enqueue_prefetch(request, "192")
    encodes.release.set()
    coordinator.drain()

    newest_first = [name for request in reversed(requests) for name in request]
    assert encodes.names == list(dict.fromkeys(newest_first))


def test_a_track_that_is_being_encoded_does_not_keep_a_second_thread_from_the_next_ones(
    tmp_path: Path, encodes: HeldEncodes
) -> None:
    coordinator = _coordinator(tmp_path, encodes, workers=2)
    last_started = threading.Event()
    encodes.on_start = lambda name: last_started.set() if name == "b" else None

    coordinator.enqueue_prefetch(["held"], "192")
    assert encodes.holding.wait(10)
    coordinator.enqueue_prefetch(["held", "a", "b"], "192")

    assert last_started.wait(10)  # while the first track is still being encoded
    assert encodes.names == ["a", "b"]
