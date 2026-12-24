"""Disk-backed LRU cache for transcoded audio files.

The cache is keyed by (uuid_id, quality_preset). On lookup hits we touch the
file's mtime so it bubbles up the LRU. When the directory exceeds the size
budget, oldest files (by mtime) are evicted.
"""

import contextlib
import os
from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path
from threading import Lock
from typing import Protocol

from app.services.transcoder import QUALITY_BITRATES_KBPS

CACHE_FILE_SUFFIX = ".m4a"


@dataclass(frozen=True)
class EncodedCacheContext:
    cache_dir: Path
    max_size_bytes: int


def _quality_ending(quality: str) -> str:
    return f"__q{quality}{CACHE_FILE_SUFFIX}"


def _encoded_path(cache_dir: Path, uuid_id: str, quality: str) -> Path:
    # uuid_id and quality are constrained values; use directly to keep cache
    # files debuggable.
    safe_uuid = uuid_id.replace("/", "_")
    return cache_dir / f"{safe_uuid}{_quality_ending(quality)}"


def remove_encoded_files(cache_dir: Path, uuid_id: str) -> None:
    """Remove every cached quality of one track.

    Names the files instead of listing the folder: insert's only caller
    caches only the qualities of QUALITY_BITRATES_KBPS."""
    for quality in QUALITY_BITRATES_KBPS:
        _encoded_path(cache_dir, uuid_id, quality).unlink(missing_ok=True)


class TrackCaches(Protocol):
    def remove_all_for_uuid(self, uuid_id: str, /) -> None: ...


class EncodedCache:
    def __init__(self, ctx: EncodedCacheContext) -> None:
        self.ctx = ctx
        self.ctx.cache_dir.mkdir(parents=True, exist_ok=True)
        # Guards the generations and makes insert's check-and-replace atomic
        # against remove_all_for_uuid and clear. Held only briefly: every
        # encode start reads generation(), so no folder scan of insert's runs
        # under it.
        self._lock = Lock()
        # Taken before _lock by insert only: inserts and their prunes run one at
        # a time, so a prune never sees another insert's just-replaced file.
        self._prune_lock = Lock()
        # Bumped by remove_all_for_uuid. An encode captures it before reading
        # its source; insert() drops the result if the uuid was evicted in
        # between (it was encoded from a master that has since been replaced),
        # which matters most for the never-pruned default cache.
        self._uuid_generations: dict[str, int] = {}

    def path_for(self, uuid_id: str, quality: str) -> Path:
        return _encoded_path(self.ctx.cache_dir, uuid_id, quality)

    def get(self, uuid_id: str, quality: str) -> Path | None:
        path = self.path_for(uuid_id, quality)
        if not path.exists():
            return None
        # Touch atime+mtime so this entry becomes the most-recently-used.
        with contextlib.suppress(OSError):
            os.utime(path, None)
        return path

    def has(self, uuid_id: str, quality: str) -> bool:
        return self.path_for(uuid_id, quality).exists()

    def generation(self, uuid_id: str) -> int:
        with self._lock:
            return self._uuid_generations.get(uuid_id, 0)

    def insert(
        self,
        uuid_id: str,
        quality: str,
        source_path: Path,
        expected_generation: int | None = None,
    ) -> Path | None:
        """Move ``source_path`` into the cache and prune if over budget.
        Returns None (and deletes ``source_path``) when ``expected_generation``
        is given and the uuid has been evicted since it was captured."""
        target = self.path_for(uuid_id, quality)
        with self._prune_lock:
            with self._lock:
                if (
                    expected_generation is not None
                    and self._uuid_generations.get(uuid_id, 0) != expected_generation
                ):
                    source_path.unlink(missing_ok=True)
                    return None
                target.parent.mkdir(parents=True, exist_ok=True)
                os.replace(source_path, target)
            self._prune_locked(protect=target)
        return target

    def remove(self, uuid_id: str, quality: str) -> bool:
        target = self.path_for(uuid_id, quality)
        try:
            target.unlink()
            return True
        except FileNotFoundError:
            return False

    def remove_all_for_uuid(self, uuid_id: str) -> None:
        """Remove every cached quality for a single uuid (e.g. after that
        track's master changed and all its encodes are now stale)."""
        with self._lock:
            self._uuid_generations[uuid_id] = self._uuid_generations.get(uuid_id, 0) + 1
            remove_encoded_files(self.ctx.cache_dir, uuid_id)

    def clear(self) -> None:
        with self._lock:
            for entry in self.ctx.cache_dir.iterdir():
                if entry.is_file() and entry.name.endswith(CACHE_FILE_SUFFIX):
                    entry.unlink(missing_ok=True)

    def remove_other_qualities(self, current: Callable[[], str | None]) -> None:
        """Delete every file of another quality than ``current()``, all of them when
        it gives None. It is asked again for each file, so a change during the scan
        never deletes a file of the newer quality. A file that cannot be deleted is
        skipped."""
        for entry in self.ctx.cache_dir.iterdir():
            if not entry.is_file() or not entry.name.endswith(CACHE_FILE_SUFFIX):
                continue
            quality = current()
            if quality is not None and entry.name.endswith(_quality_ending(quality)):
                continue
            with contextlib.suppress(OSError):
                entry.unlink()

    def total_size_bytes(self) -> int:
        total = 0
        for entry in self.ctx.cache_dir.iterdir():
            if entry.is_file() and entry.name.endswith(CACHE_FILE_SUFFIX):
                try:
                    total += entry.stat().st_size
                except OSError:
                    continue
        return total

    def _prune_locked(self, protect: Path | None = None) -> None:
        """Evict the oldest files until under budget. Runs under _prune_lock, not _lock."""
        if self.ctx.max_size_bytes <= 0:
            return
        entries = []
        for entry in self.ctx.cache_dir.iterdir():
            if not entry.is_file() or not entry.name.endswith(CACHE_FILE_SUFFIX):
                continue
            try:
                stat = entry.stat()
            except OSError:
                continue
            entries.append((stat.st_mtime, stat.st_size, entry))

        total = sum(size for _, size, _ in entries)
        if total <= self.ctx.max_size_bytes:
            return

        # Oldest first.
        entries.sort(key=lambda item: item[0])
        for _, size, entry in entries:
            if total <= self.ctx.max_size_bytes:
                break
            if protect is not None and entry == protect:
                # Keep the just-inserted file even when its size alone exceeds
                # the cap — otherwise insert() would return a path to a file
                # that was deleted before the caller could open it.
                # TODO: when production-ready logging is implemented, log that
                # this file exceeded the configured cache size cap.
                continue
            try:
                entry.unlink()
            except FileNotFoundError:
                pass  # removed beside this prune (remove_all_for_uuid, clear): freed all the same
            except OSError:
                continue
            total -= size


def evict_track_caches(uuid_id: str, cache: TrackCaches, default_cache: TrackCaches | None) -> None:
    """Drop every encoded entry of a track whose master changed
    or is gone (conversion, settle refresh, deletion)."""
    cache.remove_all_for_uuid(uuid_id)
    if default_cache is not None:
        default_cache.remove_all_for_uuid(uuid_id)
