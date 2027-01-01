"""The encoder coordinator the tests build: a stream cache, an unlimited default
cache, a work pool and a transcode that only writes a small file."""

from collections.abc import Callable
from pathlib import Path
from typing import TypedDict, Unpack

from app.services.encoded_cache import EncodedCache, EncodedCacheContext
from app.services.encoder_coordinator import (
    AllUuidsFn,
    EncoderCoordinator,
    SourceAudio,
    SourceLookup,
    TranscodeFn,
)
from app.services.ffmpeg_runner import ToolOptions
from app.services.warm_up_room import WarmUpRoom
from app.services.work_pool import WorkPool

# The master admin's id: only its tracks are routed to default_cache.
ADMIN = 1
SAM = 2


def writing_transcode(
    calls: list[int] | None = None, *, payload: bytes = b"encoded" * 10
) -> TranscodeFn:
    """A transcode that writes ``payload`` and records each bitrate in ``calls``."""

    def transcode(src: Path, dst: Path, bitrate: int, options: ToolOptions | None = None) -> bool:
        if calls is not None:
            calls.append(bitrate)
        dst.parent.mkdir(parents=True, exist_ok=True)
        dst.write_bytes(payload)
        return True

    return transcode


class EncoderOptions(TypedDict, total=False):
    """What a test sets differently; each is the coordinator's field of that name."""

    cache: EncodedCache
    source_lookup: SourceLookup
    workers: int
    transcode_fn: TranscodeFn
    default_cache: EncodedCache | None
    default_quality: str
    all_uuids_fn: AllUuidsFn | None
    admin_owner_id: int | None
    owner_lookup: Callable[[str], int | None] | None
    pool: WorkPool | None
    stored_audio_lookup: Callable[[str], SourceAudio | None] | None
    warm_up_room: WarmUpRoom


def build_encoder(folder: Path, **options: Unpack[EncoderOptions]) -> EncoderCoordinator:
    """A coordinator under ``folder``. Without a ``source_lookup`` every track's
    source is ``source.mp3`` there. The library knows a source at 1000 kbps, so no
    bitrate is probed."""
    source = folder / "source.mp3"
    if "source_lookup" not in options:
        source.write_bytes(b"audio" * 100)
    workers = options.get("workers", 2)
    settings: EncoderOptions = {
        "source_lookup": lambda _: source,
        "workers": workers,
        "transcode_fn": writing_transcode(),
        "default_quality": "192",
        "admin_owner_id": ADMIN,
        "stored_audio_lookup": lambda _: SourceAudio(None, 1000),
    }
    settings.update(options)
    if "cache" not in settings:
        settings["cache"] = EncodedCache(
            ctx=EncodedCacheContext(cache_dir=folder / "stream", max_size_bytes=10 * 1024 * 1024)
        )
    if "default_cache" not in settings:
        settings["default_cache"] = EncodedCache(
            ctx=EncodedCacheContext(cache_dir=folder / "default", max_size_bytes=0)
        )
    if "pool" not in settings:
        settings["pool"] = WorkPool(hard_maximum=workers, base_budget=workers)
    return EncoderCoordinator(**settings)
