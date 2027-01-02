"""Builds an encoder coordinator for a test, and stops the worker threads of every
one it builds.

A coordinator starts its pool when it is made, and the threads wait on the
queue until the coordinator is drained or shut down. A test that never does
(or fails before it does) would leave them running for the rest of the run.
Import ``stop_every_encoder_pool`` into a test module to apply it there."""

import dataclasses
from collections.abc import Callable, Iterator
from pathlib import Path

import pytest

from app.services.encoded_cache import EncodedCache, EncodedCacheContext
from app.services.encoder_coordinator import (
    AllUuidsFn,
    EncoderCoordinator,
    SourceAudio,
    SourceLookup,
    TranscodeFn,
)
from app.services.ffmpeg_runner import NO_OPTIONS, FfmpegProcessRegistry, ToolOptions
from app.services.warm_up_room import WarmUpRoom
from app.services.work_pool import WorkPool
from tests.conftest import AppClient

# The master admin's id: only its tracks are routed to the default cache.
ADMIN_OWNER = 1


def write_an_encode(
    _source: Path, dest: Path, _bitrate: int, options: ToolOptions = NO_OPTIONS
) -> bool:
    dest.write_bytes(b"encoded" * 10)
    return True


def make_encoder(
    folder: Path,
    *,
    source_lookup: SourceLookup | None = None,
    transcode_fn: TranscodeFn = write_an_encode,
    workers: int = 1,
    default_quality: str = "192",
    all_uuids_fn: AllUuidsFn = list,
    owner_lookup: Callable[[str], int | None] = lambda _uuid: ADMIN_OWNER,
    stored_audio_lookup: Callable[[str], SourceAudio | None] = lambda _uuid: SourceAudio(
        "flac", 1000
    ),
    pool: WorkPool | None = None,
    warm_up_room: WarmUpRoom | None = None,
) -> EncoderCoordinator:
    """An encoder that keeps its files in ``folder``. Without other parts the library
    lists no track, and each one asked for is the admin's lossless ``source.flac`` there."""
    source = folder / "source.flac"
    if source_lookup is None:
        source.write_bytes(b"audio" * 100)
    return EncoderCoordinator(
        cache=EncodedCache(
            ctx=EncodedCacheContext(cache_dir=folder / "stream", max_size_bytes=10 * 1024 * 1024)
        ),
        default_cache=EncodedCache(
            ctx=EncodedCacheContext(cache_dir=folder / "default", max_size_bytes=0)
        ),
        source_lookup=source_lookup or (lambda _uuid: source),
        transcode_fn=transcode_fn,
        workers=workers,
        default_quality=default_quality,
        all_uuids_fn=all_uuids_fn,
        admin_owner_id=ADMIN_OWNER,
        owner_lookup=owner_lookup,
        stored_audio_lookup=stored_audio_lookup,
        pool=pool or WorkPool(hard_maximum=workers, base_budget=workers),
        registry=FfmpegProcessRegistry(),
        warm_up_room=warm_up_room or WarmUpRoom(),
    )


def replace_app_encoder(client: AppClient, **parts: object) -> EncoderCoordinator:
    """The app's encoder, made anew with ``parts`` in place of its own."""
    old: EncoderCoordinator = client.app.state.encoder_coordinator
    encoder = dataclasses.replace(old, **parts)
    old.shutdown()
    client.app.state.encoder_coordinator = encoder
    return encoder


@pytest.fixture(autouse=True)
def stop_every_encoder_pool(monkeypatch: pytest.MonkeyPatch) -> Iterator[None]:
    made: list[EncoderCoordinator] = []
    start_pool = EncoderCoordinator.__post_init__

    def recording(self: EncoderCoordinator) -> None:
        start_pool(self)
        made.append(self)

    monkeypatch.setattr(EncoderCoordinator, "__post_init__", recording)
    yield
    for coordinator in made:
        coordinator.shutdown()  # harmless after a drain or an earlier shutdown
