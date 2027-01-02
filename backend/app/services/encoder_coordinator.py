"""Coordinates synchronous + asynchronous transcoding requests.

`encode_for_stream` produces an encoded file for the streaming endpoint, using
the cache when possible. `enqueue_prefetch` queues background encodes used by
the queue-prefetch API. We dedupe in-flight work via per-key locks so two
concurrent requests for the same (uuid, quality) only encode once.

Two-tier cache
--------------
There are two cache instances:

``cache``         — stream cache. LRU, capped at ``encoded_cache_size_gb``.
                   Holds on-demand and non-default encodes.
``default_cache`` — default-quality cache. Holds pre-warmed encodes at the
                   server's configured default quality; never evicted by
                   on-demand traffic, so it grows only while the disk has room.

Lookup order for ``encode_for_stream``:
  - If quality == default_quality: check default_cache first, then cache.
  - Otherwise: check cache only.

New encodes always land in the cache that matches the quality:
  - owner is the master admin AND quality == default_quality
    AND the disk has room                                    → default_cache
  - everything else                                          → cache (stream cache, subject to LRU)
(``default_cache`` only ever holds admin entries, so lookups stay owner-free.)
"""

import contextlib
import enum
import logging
import queue as _queue
import threading
import uuid as uuid_lib
from collections.abc import Callable, Iterable
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, NamedTuple

from app.core.media_types import is_lossy
from app.core.operator_log import operator_logger
from app.core.permission_refusal import read_refusal
from app.services.encoded_cache import EncodedCache
from app.services.ffmpeg_runner import FfmpegProcessRegistry, ToolLane, ToolOptions
from app.services.import_outcome import file_signature
from app.services.keyed_locks import KeyedLocks
from app.services.metadata import get_audio_bitrate_kbps
from app.services.transcoder import (
    ORIGINAL_QUALITY,
    QUALITY_BITRATES_KBPS,
    transcode_to_aac_m4a,
)
from app.services.warm_up_room import WarmUpRoom
from app.services.work_pool import Slot, WorkLevel, WorkPool, WorkSource, submit_for


class PrefetchOutcome(enum.Enum):
    """What [EncoderCoordinator.enqueue_prefetch] did for one track, so that callers
    count only the encodes that were really queued."""

    QUEUED = "queued"
    ALREADY_CACHED = "already_cached"
    SKIPPED_ORIGINAL = "skipped_original"
    INVALID = "invalid"


logger = logging.getLogger(__name__)


SourceLookup = Callable[[str], Path | None]
TranscodeFn = Callable[..., bool]
AllUuidsFn = Callable[[], list[str]]

# The folder under the stream cache's folder where an encode writes before it
# is cached; start-up's orphan sweep names it too.
SCRATCH_DIR_NAME = "_scratch"


class SourceUnavailable(Exception):
    """The track's source file could not be resolved or no longer exists.

    Distinct from a transcode failure (which returns ``None``): callers can map
    this to a 404 ("the source is gone, stop retrying") instead of a 500.
    """


class SourceChanged(Exception):
    """The source was replaced or written to while the tool read it. A new encode
    reads it as it is now."""


class SourceRefused(Exception):
    """The system refuses to open the source; no tool was started."""

    def __init__(self, uuid_id: str, error: PermissionError) -> None:
        super().__init__(uuid_id)
        self.error = error


def _refuse_a_linked_master(uuid_id: str, source: Path) -> None:
    """A master that is itself a symbolic link is never served (imports refuse
    links); only the last component: a linked library folder works. One lstat."""
    try:
        linked = source.is_symlink()
    except PermissionError as refused:
        raise SourceRefused(uuid_id, refused) from refused
    if linked:
        raise SourceUnavailable(uuid_id)


def _refuse_a_missing_master(uuid_id: str, source: Path) -> None:
    """The master must still exist; a refused look is :class:`SourceRefused`,
    like the open probe after it."""
    try:
        present = source.exists()
    except PermissionError as refused:
        raise SourceRefused(uuid_id, refused) from refused
    if not present:
        raise SourceUnavailable(uuid_id)


@dataclass(frozen=True)
class EncodeResult:
    """Outcome of encode_for_stream.

    ``transcoded=True``  — an AAC m4a was produced; ``path`` points to it.
    ``transcoded=False`` — the source file is returned as-is (ORIGINAL_QUALITY
    was requested, or a lossy source's bitrate was already ≤ the requested
    bitrate, making transcoding pointless). Callers must use the source codec's MIME
    type, not ``audio/mp4``, when ``transcoded`` is False.
    """

    path: Path
    # None when the source's bitrate is unknown (passthrough of a file
    # ffprobe reported no bitrate for).
    bitrate_kbps: int | None
    transcoded: bool


class SourceAudio(NamedTuple):
    """What the library knows of a track's own file; None: unknown."""

    codec: str | None
    bitrate_kbps: int | None


@dataclass(frozen=True)
class GenerationToken:
    """An encode cache's per-uuid generation, captured before the row is read."""

    cache: EncodedCache
    uuid_id: str
    generation: int

    def moved(self) -> bool:
        return self.cache.generation(self.uuid_id) != self.generation


# ── Priority pool ─────────────────────────────────────────────────────────────


@dataclass(order=True)
class _Task:
    priority: int
    neg_request: int  # negated, so that the newest request goes first
    position: int  # within its request
    fn: Any = field(compare=False, default=None)  # None = shutdown sentinel
    args: tuple = field(compare=False, default_factory=tuple)


class _PriorityPool:
    """Thread pool with two priority levels.

    Priority 0 (PRIORITY_HIGH)       — prefetch / queue-warm: encode tasks for
                                        tracks the user is about to play
                                        (enqueue_prefetch).
    Priority 1 (PRIORITY_LOW)        — removing the default cache's files of
                                        other qualities (runs no tool).
    Conversions and library warm-up run on the work pool (submit_conversion,
    _submit_warm), not here.
    Within each level the newest request runs first, its tasks in their order.
    """

    PRIORITY_HIGH = 0
    PRIORITY_LOW = 1

    def __init__(self, max_workers: int) -> None:
        self._q: _queue.PriorityQueue[_Task] = _queue.PriorityQueue()
        self._requests = 0
        self._requests_lock = threading.Lock()
        self._threads = [
            threading.Thread(target=self._loop, daemon=True, name=f"encoder-{i}")
            for i in range(max(1, max_workers))
        ]
        for t in self._threads:
            t.start()

    def submit(
        self, fn: Callable[..., object], *args: object, priority: int = PRIORITY_LOW
    ) -> None:
        self.submit_in_order(fn, [args], priority=priority)

    def submit_in_order(
        self, fn: Callable[..., object], calls: Iterable[tuple], *, priority: int
    ) -> None:
        """One request: a call of ``fn`` with each of ``calls``, the first one first."""
        with self._requests_lock:
            self._requests += 1
            request = self._requests
        for position, args in enumerate(calls):
            self._q.put(_Task(priority, -request, position, fn, args))

    def _loop(self) -> None:
        while True:
            task = self._q.get()
            if task.fn is None:  # shutdown sentinel
                return
            try:
                task.fn(*task.args)
            # Reason: One failed task must not end the pool thread; only the type is logged, as the
            # text may name a file.
            except Exception as e:  # noqa: BLE001
                logger.warning("encoder pool task failed: %s", type(e).__name__)

    def shutdown(self, wait: bool = True, *, cancel_pending: bool = False) -> None:
        """Stop the worker threads.

        By default the sentinels sort after every queued task, so the pool
        drains its queue before stopping. With ``cancel_pending`` they sort
        ahead of every task: each thread exits after the task it is running
        now, and nothing only queued (or submitted later) starts."""
        priority = self.PRIORITY_HIGH - 1 if cancel_pending else 10**9
        for _ in self._threads:
            self._q.put(_Task(priority, neg_request=0, position=0))
        if wait:
            for t in self._threads:
                t.join()


# ── Coordinator ───────────────────────────────────────────────────────────────


@dataclass
class EncoderCoordinator:
    # Two-tier cache: default_cache has no size limit and holds the server default
    # quality; cache is the LRU stream cache for on-demand requests.
    cache: EncodedCache
    default_cache: EncodedCache
    default_quality: str
    source_lookup: SourceLookup
    # Every track's uuid; warm-up reads it.
    all_uuids_fn: AllUuidsFn
    # uuid -> owning user id (or None); used by background prefetch workers.
    owner_lookup: Callable[[str], int | None]
    # What the library knows of a track's file; it spares a background encode the probe.
    stored_audio_lookup: Callable[[str], SourceAudio | None]
    # The master admin's user id; only their encodes at the default quality
    # land in default_cache.
    admin_owner_id: int
    workers: int
    # Conversions and warm-up run on it; a stream's or
    # prefetch's transcode counts on it as playback.
    pool: WorkPool
    # Every encode's tool runs in it. Closed by whoever passed it.
    registry: FfmpegProcessRegistry
    warm_up_room: WarmUpRoom
    transcode_fn: TranscodeFn = transcode_to_aac_m4a
    _executor: _PriorityPool = field(init=False)
    # Per-(uuid, quality) encode locks (shared keyed-lock utility). The guard
    # below is NOT the lock registry's internal guard — it protects the
    # default-quality/warm-generation state snapshots.
    _key_locks: KeyedLocks[tuple[str, str]] = field(init=False, default_factory=KeyedLocks)
    _key_locks_guard: threading.Lock = field(init=False, default_factory=threading.Lock)
    _default_quality_update_lock: threading.Lock = field(init=False, default_factory=threading.Lock)
    _scratch_dir: Path = field(init=False)
    _warm_generation: int = field(init=False, default=0)

    def __post_init__(self) -> None:
        self._executor = _PriorityPool(max_workers=max(1, self.workers))
        self._scratch_dir = self.cache.ctx.cache_dir / SCRATCH_DIR_NAME
        self._scratch_dir.mkdir(parents=True, exist_ok=True)

    def shutdown(self) -> None:
        """Drop the queued work; does not wait. A running encode's tool ends when the
        registry is closed."""
        self._executor.shutdown(wait=False, cancel_pending=True)

    def drain(self) -> None:
        """Run every queued task, then stop the worker threads and wait for
        them. For tests and tools; the server stops with ``shutdown``, which
        drops the queued work."""
        self._executor.shutdown(wait=True)

    @property
    def warm_generation(self) -> int:
        """The warm generation: each default-quality change bumps it, and a
        queued warm task of an older generation does nothing."""
        with self._key_locks_guard:
            return self._warm_generation

    def submit_conversion(self, fn: Callable[[Slot], None]) -> None:
        """Submit one conversion call to the work pool at interactive level:
        ``fn(slot)`` runs on a pool thread under one slot, ahead of warm-up and
        of all bulk work. The call names no job; it claims one when granted."""
        submit_for(self.pool, WorkSource.CONVERSION, fn)

    def startup(self) -> None:
        """Called once at app startup before any requests are served.

        1. Cleans up orphaned scratch files from interrupted transcodes.
        2. Queues a prune of the default cache's files of every other quality
           (a cleanup queued by a default change is lost on stop or crash).
        3. Resumes warming: submits tasks only for tracks missing from the
           default cache (diff-based, avoids spamming the pool with no-ops).
        """
        if self._scratch_dir.exists():
            for f in self._scratch_dir.iterdir():
                with contextlib.suppress(OSError):
                    f.unlink(missing_ok=True)

        default_quality, gen = self._snapshot_default_state()

        self._executor.submit(self._delete_default_cache_files, priority=_PriorityPool.PRIORITY_LOW)

        if default_quality == ORIGINAL_QUALITY:
            return

        uuids = self._library_uuids()
        if uuids is None:
            return
        for uuid_id in set(uuids):
            if not self.default_cache.has(uuid_id, default_quality):
                self._submit_warm(uuid_id, default_quality, gen)

    def warm_imported(self, uuid_id: str, owner_id: int) -> None:
        """Warm a freshly imported track at the default quality (admin only).
        A no-op for other owners, at original quality, or when the
        track is already cached."""
        if owner_id != self.admin_owner_id:
            return
        default_quality, gen = self._snapshot_default_state()
        if default_quality == ORIGINAL_QUALITY:
            return
        if self.default_cache.has(uuid_id, default_quality):
            return
        self._submit_warm(uuid_id, default_quality, gen)

    def _submit_warm(self, uuid_id: str, quality: str, generation: int) -> None:
        submit_for(
            self.pool,
            WorkSource.WARMUP,
            self._warm_one,
            uuid_id,
            quality,
            generation,
        )

    # ── Cache tier helpers ────────────────────────────────────────────────

    def _snapshot_default_state(self) -> tuple[str, int]:
        """Snapshot ``(default_quality, _warm_generation)`` under the
        guard lock so cache-tier decisions and warm-generation reads are
        consistent across concurrent ``set_default_quality`` mutations.
        """
        with self._key_locks_guard:
            return self.default_quality, self._warm_generation

    def _write_cache(self, quality: str, owner_id: int) -> EncodedCache:
        """Return the cache to write new encodes into for this quality/owner."""
        default_quality, _ = self._snapshot_default_state()
        if (
            quality == default_quality
            and owner_id == self.admin_owner_id
            and self.warm_up_room.enough(self.default_cache.ctx.cache_dir)
        ):
            return self.default_cache
        return self.cache

    def _lookup_cached(self, uuid_id: str, quality: str) -> Path | None:
        """Check caches in priority order and return a hit, or None."""
        default_quality, _ = self._snapshot_default_state()
        if quality == default_quality:
            hit = self.default_cache.get(uuid_id, quality)
            if hit is not None:
                return hit
        return self.cache.get(uuid_id, quality)

    def _has_cached(self, uuid_id: str, quality: str) -> bool:
        default_quality, _ = self._snapshot_default_state()
        if quality == default_quality and self.default_cache.has(uuid_id, quality):
            return True
        return self.cache.has(uuid_id, quality)

    def capture_generation(self, uuid_id: str, quality: str, *, owner_id: int) -> GenerationToken:
        """Capture the target cache's generation; call before resolving the row."""
        cache = self._write_cache(quality, owner_id)
        return GenerationToken(cache, uuid_id, cache.generation(uuid_id))

    # ── Per-key lock helpers ──────────────────────────────────────────────

    def _key_lock(self, uuid_id: str, quality: str) -> threading.Lock:
        return self._key_locks.lock_for((uuid_id, quality))

    # ── Public API ────────────────────────────────────────────────────────

    def encode_for_stream(
        self,
        uuid_id: str,
        quality: str,
        source_audio: SourceAudio | None = None,
        source_path: Path | None = None,
        *,
        owner_id: int,
        generation: GenerationToken | None = None,
        held: Slot | ToolLane,
    ) -> EncodeResult | None:
        """Return an EncodeResult for streaming, transcoding if needed.

        Raises :class:`SourceUnavailable` when the source file can't be found,
        is a symbolic link or no longer exists, :class:`SourceRefused` when the
        system refuses to open it, and :class:`SourceChanged`; returns ``None``
        when transcoding fails or an eviction dropped its result.

        ``source_audio`` is what the caller's own read of the track row says of
        the source; without it the library is asked. A bitrate unknown there is
        looked for in the file.

        ``source_path`` lets callers that already hold the source path (e.g. the
        streaming endpoint, which just queried the track row) skip the redundant
        ``source_lookup`` DB query. Background workers pass None and fall back to
        ``source_lookup``.

        ``owner_id`` (required) is the track row's owner; it only decides the
        write tier (:meth:`_write_cache`).

        ``held`` is what the encoder's tools run under: the ``playback`` lane for
        a stream and a prefetch, which count as playback on the work pool while
        they transcode; a pool slot for a warm-up, which does not. A slot at bulk or
        maintenance level runs its tools at low priority; the lane never does.

        ORIGINAL_QUALITY always returns the source file directly.
        """
        if quality == ORIGINAL_QUALITY:
            source = source_path or self.source_lookup(uuid_id)
            if source is None:
                raise SourceUnavailable(uuid_id)
            _refuse_a_linked_master(uuid_id, source)
            _refuse_a_missing_master(uuid_id, source)
            return EncodeResult(
                path=source,
                bitrate_kbps=None if source_audio is None else source_audio.bitrate_kbps,
                transcoded=False,
            )

        bitrate = QUALITY_BITRATES_KBPS.get(quality)
        if bitrate is None:
            return None

        # A caller that serves (it passes the master's path) is refused a link
        # master before any cached encode of it; the prefetch and warm-up pass
        # none and serve nothing, so a cache hit reads no row for them.
        if source_path is not None:
            _refuse_a_linked_master(uuid_id, source_path)
        cached = self._lookup_cached(uuid_id, quality)
        if cached is not None:
            return EncodeResult(path=cached, bitrate_kbps=bitrate, transcoded=True)

        lock = self._key_lock(uuid_id, quality)
        with lock:
            if source_path is not None:
                _refuse_a_linked_master(uuid_id, source_path)
            cached = self._lookup_cached(uuid_id, quality)
            if cached is not None:
                return EncodeResult(path=cached, bitrate_kbps=bitrate, transcoded=True)

            if generation is not None:
                # Captured by the caller before it read the row.
                target_cache = generation.cache
                expected = generation.generation
            else:
                target_cache = self._write_cache(quality, owner_id)
                # Captured before the source is read: a conversion that replaces
                # the master and evicts this uuid mid-encode invalidates it.
                expected = target_cache.generation(uuid_id)
            source = source_path or self.source_lookup(uuid_id)
            if source is None:
                raise SourceUnavailable(uuid_id)
            _refuse_a_linked_master(uuid_id, source)
            _refuse_a_missing_master(uuid_id, source)
            options = self._tool_options(held)
            audio = source_audio or self._stored_audio(uuid_id)
            sent_at = self._sent_as_it_is(uuid_id, source, bitrate, audio, options)
            if sent_at is not None:
                return EncodeResult(path=source, bitrate_kbps=sent_at, transcoded=False)

            scratch = self._scratch_dir / f"{uuid_lib.uuid4().hex}.m4a"
            signature_before = file_signature(source)
            if not self._transcode_counted(source, scratch, bitrate, options):
                if scratch.exists():
                    scratch.unlink(missing_ok=True)
                return None
            # A source still being copied would be cached as a partial encode.
            signature_after = file_signature(source)
            if signature_before is None or signature_before != signature_after:
                scratch.unlink(missing_ok=True)
                raise SourceChanged(uuid_id)

            cached_path = target_cache.insert(
                uuid_id, quality, scratch, expected_generation=expected
            )
            if cached_path is None:
                return None  # encoded from a since-replaced master; the client retries
            return EncodeResult(path=cached_path, bitrate_kbps=bitrate, transcoded=True)

    def _sent_as_it_is(
        self,
        uuid_id: str,
        source: Path,
        preset_kbps: int,
        audio: SourceAudio,
        options: ToolOptions,
    ) -> int | None:
        """The bitrate of a source that is sent as it is at ``preset_kbps``, or None:
        it is converted. A lossy source (or one of unknown codec) at or below the
        preset would gain nothing. Any other is converted, however low its bitrate:
        not every device plays its codec. Runs under the key's lock: one probe at
        most. Raises :class:`SourceRefused` before a tool would start on it."""
        codec, source_kbps = audio
        may_pass = codec is None or is_lossy(codec)
        # Known to pass: no tool starts, so there is no look at the file.
        if may_pass and source_kbps and source_kbps <= preset_kbps:
            return source_kbps
        refused = read_refusal(source)
        if refused is not None:
            raise SourceRefused(uuid_id, refused) from refused
        if may_pass and source_kbps is None:
            source_kbps = get_audio_bitrate_kbps(source, options=options)
            if source_kbps and source_kbps <= preset_kbps:
                return source_kbps
        return None

    def _stored_audio(self, uuid_id: str) -> SourceAudio:
        return self.stored_audio_lookup(uuid_id) or SourceAudio(None, None)

    def _tool_options(self, held: Slot | ToolLane) -> ToolOptions:
        """One encode's tool options: registered for the stop, at low priority
        under a slot at bulk or maintenance level."""
        return ToolOptions(
            registry=self.registry,
            job_id=uuid_lib.uuid4().hex,
            held=held,
            low_priority=isinstance(held, Slot)
            and held.level in (WorkLevel.BULK, WorkLevel.MAINTENANCE),
        )

    def _transcode_counted(
        self, source: Path, scratch: Path, bitrate: int, options: ToolOptions
    ) -> bool:
        """Run the transcode; in the playback lane it counts as playback on the
        work pool while it runs."""
        is_playback = options.held is ToolLane.PLAYBACK
        if is_playback:
            self.pool.playback_started()
        try:
            return self.transcode_fn(source, scratch, bitrate, options=options)
        finally:
            if is_playback:
                self.pool.playback_ended()

    def enqueue_prefetch(self, uuids: list[str], quality: str) -> list[PrefetchOutcome]:
        """Schedule the background encodes of one request, the track that is
        needed first at the front, and answer each track's outcome."""
        outcomes = [self._prefetch_outcome(uuid_id, quality) for uuid_id in uuids]
        self._executor.submit_in_order(
            self._prefetch_one,
            [
                (uuid_id, quality)
                for uuid_id, outcome in zip(uuids, outcomes, strict=True)
                if outcome is PrefetchOutcome.QUEUED
            ],
            priority=_PriorityPool.PRIORITY_HIGH,
        )
        return outcomes

    def _prefetch_outcome(self, uuid_id: str, quality: str) -> PrefetchOutcome:
        if quality == ORIGINAL_QUALITY:
            return PrefetchOutcome.SKIPPED_ORIGINAL
        if quality not in QUALITY_BITRATES_KBPS:
            return PrefetchOutcome.INVALID
        if self._has_cached(uuid_id, quality):
            return PrefetchOutcome.ALREADY_CACHED
        return PrefetchOutcome.QUEUED

    def set_default_quality(self, new_quality: str) -> bool:
        """Change the default streaming quality. Returns True if warming was submitted.

        No-ops when ``new_quality`` equals the current default. Otherwise:
        1. Bumps the warm generation counter to invalidate pending warm tasks.
        2. Removes the default cache's files of every other quality (background).
        3. Submits one warm request per UUID to the work pool at maintenance level.
        """
        # Mutate default_quality and _warm_generation atomically under the
        # guard lock so concurrent encoders/readers cannot observe a partially
        # updated state (e.g. new quality with stale generation).
        with self._key_locks_guard:
            if new_quality == self.default_quality:
                return False
            self.default_quality = new_quality
            self._warm_generation += 1
            gen = self._warm_generation

        self._executor.submit(self._delete_default_cache_files, priority=_PriorityPool.PRIORITY_LOW)

        return new_quality != ORIGINAL_QUALITY and self._submit_warm_tasks(new_quality, gen)

    def persist_and_set_default_quality(
        self,
        new_quality: str,
        persist: Callable[[str], None],
        read_stored: Callable[[], str | None] | None = None,
    ) -> tuple[bool, bool]:
        """Persist ``new_quality`` then update in-memory default, serialized.

        Returns ``(changed, warming)``. ``changed`` is False when the new
        quality already matches the current default (no live change, no
        warm). In that case ``read_stored``, when given, returns the stored
        value; if it differs (for example an invalid row the live default
        fell back from), ``new_quality`` is persisted to repair it. Without
        ``read_stored`` nothing is persisted. ``warming`` mirrors
        :meth:`set_default_quality`.

        ``persist`` is invoked under :attr:`_default_quality_update_lock`
        before any in-memory mutation. If it raises, neither the persisted
        store nor the coordinator's live state are updated for this call.
        The update lock serializes compare/persist/live-update across
        concurrent callers so the final live state always matches the last
        successful persist.
        """
        with self._default_quality_update_lock:
            if new_quality == self.default_quality:
                if read_stored is not None and read_stored() != new_quality:
                    persist(new_quality)
                return False, False
            persist(new_quality)
            warming = self.set_default_quality(new_quality)
            return True, warming

    # ── Background workers ────────────────────────────────────────────────

    def _prefetch_one(
        self,
        uuid_id: str,
        quality: str,
    ) -> None:
        try:
            # Nobody waits for a prefetch, so it does not wait for a running encode.
            if self._key_lock(uuid_id, quality).locked():
                return
            owner = self.owner_lookup(uuid_id)
            if owner is None:
                return
            self.encode_for_stream(
                uuid_id,
                quality,
                owner_id=owner,
                held=ToolLane.PLAYBACK,
            )
        # Reason: A background prefetch must never propagate into the caller.
        except Exception as e:  # noqa: BLE001
            logger.warning("prefetch failed: %s", type(e).__name__)

    def _delete_default_cache_files(self) -> None:
        """Delete every default-cache file whose quality is not the current
        default (all of them when the default is ``original``).

        Safe to call while a file is open: on Unix the inode stays alive until
        all file descriptors are closed, so in-flight streams finish normally.
        """

        def current() -> str | None:
            quality, _ = self._snapshot_default_state()
            return None if quality == ORIGINAL_QUALITY else quality

        try:
            self.default_cache.remove_other_qualities(current)
        # Reason: A failed default-cache clean-up is logged and must not stop the caller.
        except Exception as e:  # noqa: BLE001
            logger.warning("default cache clean-up failed: %s", type(e).__name__)

    def _submit_warm_tasks(self, quality: str, generation: int) -> bool:
        """Submit one warm request per UUID to the work pool. Returns whether
        anything was queued."""
        uuids = self._library_uuids()
        if uuids is None:
            return False
        for uuid_id in uuids:
            self._submit_warm(uuid_id, quality, generation)
        return bool(uuids)

    def _library_uuids(self) -> list[str] | None:
        """Every track's uuid; None, with a line for the operator, when the
        library cannot be read."""
        try:
            return list(self.all_uuids_fn())
        # Reason: Any library read failure skips the warming with a line for the operator.
        except Exception as e:  # noqa: BLE001
            operator_logger.warning(
                "default-quality warming skipped: the library could not be read (%s)",
                type(e).__name__,
            )
            return None

    def _warm_one(self, slot: Slot, uuid_id: str, quality: str, generation: int) -> None:
        """Encode one track at ``quality`` into the default cache, under the pool slot
        it was granted (at maintenance level: its tools run at low priority).

        Does nothing if the default quality changed again meanwhile or the disk has no room.
        """
        if generation != self.warm_generation:
            return
        if not self.warm_up_room.enough_to_warm(
            self.default_cache.ctx.cache_dir,
            generation,
            make_room=self._delete_default_cache_files,
        ):
            return
        try:
            self.encode_for_stream(
                uuid_id,
                quality,
                owner_id=self.admin_owner_id,
                held=slot,
            )
        # Reason: No caller reads the warm-up future, so log the failed encode here or it is lost.
        except Exception as e:  # noqa: BLE001
            logger.debug("warm-up encode failed: %s", type(e).__name__)
