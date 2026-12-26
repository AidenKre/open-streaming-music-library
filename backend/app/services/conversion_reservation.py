"""How much disk a conversion reserves before it writes its temporary files."""

import os
from pathlib import Path

from app.core.media_types import is_lossless, is_lossy
from app.library import Library
from app.models.track import Track


def _estimate_output_bytes(
    track: Track, source_size: int, target_codec: str, target_bitrate_kbps: int | None
) -> int:
    meta = track.metadata
    duration = meta.duration or 0.0
    if is_lossy(target_codec) and target_bitrate_kbps and duration > 0:
        return int(duration * target_bitrate_kbps * 1000 / 8)
    if meta.codec is not None and is_lossless(meta.codec):
        return source_size  # lossless -> lossless: roughly the same size
    if duration > 0 and meta.sample_rate_hz and meta.channels:
        return int(duration * meta.sample_rate_hz * meta.channels * 2)  # 16-bit PCM bound
    return source_size * 10


# What one temporary file may hold for a cover picture whose size is not known.
ART_UNKNOWN_BYTES = 16 * 1024 * 1024


def art_bytes(library: Library, track: Track, cover_art_dir: Path) -> int | None:
    """The size of the track's attached picture, read without a tool: 0 when the
    track has none; the size on disk of the stored image (the embedded picture's
    bytes unchanged) when the track has one; None when that is not known."""
    meta = track.metadata
    if not meta.has_album_art:
        return 0
    cover = None if meta.cover_art_id is None else library.get_owned_cover_art(meta.cover_art_id)
    if cover is None:
        return None
    try:
        return os.stat(cover_art_dir / cover.file_name).st_size
    except OSError:
        return None


def reservation_bytes(
    track: Track,
    source: Path,
    target_codec: str,
    target_bitrate_kbps: int | None,
    *,
    cover_bytes: int | None = None,
) -> int:
    """Peak usage is the transcoded temp + the tag-baked temp side by side
    (the final move is a same-filesystem rename, the old master already
    exists), so reserve ~2x the estimated output plus headroom. The picture is
    copied into both temporary files, so it counts twice: ``cover_bytes`` (None:
    not known, so ``ART_UNKNOWN_BYTES`` per file)."""
    try:
        source_size = source.stat().st_size
    except OSError:
        source_size = 0
    estimate = _estimate_output_bytes(track, source_size, target_codec, target_bitrate_kbps)
    art = cover_bytes if cover_bytes is not None else ART_UNKNOWN_BYTES
    return int(estimate * 2.2) + 16 * 1024 * 1024 + art * 2
