"""The encoder coordinator's thread safety.

- ``_warm_generation`` and ``default_quality`` are changed under one lock and
  read by ``encode_for_stream`` / ``_warm_one`` from worker threads: concurrent
  ``set_default_quality`` calls or a PUT racing with an in-flight encode must
  not land entries in the wrong tier or skip valid warm tasks.

- One transcode per (uuid, quality), however many callers race for it.
"""

from __future__ import annotations

import logging
import threading
import time
from collections.abc import Callable, Iterator
from pathlib import Path
from types import SimpleNamespace
from typing import NoReturn, TypedDict, Unpack

import pytest

from app.services.encoded_cache import EncodedCache, EncodedCacheContext
from app.services.encoder_coordinator import (
    AllUuidsFn,
    EncodeCause,
    EncoderCoordinator,
    SourceUnavailable,
    TranscodeFn,
)
from app.services.ffmpeg_runner import ToolLane, ToolOptions
from app.services.transcoder import ORIGINAL_QUALITY
from app.services.work_pool import Slot, WorkLevel, WorkPool
from tests.database_fixtures import OwnedTestDatabase
from tests.encoder_pool_fixtures import stop_every_encoder_pool  # noqa: F401  (autouse fixture)
from tests.rows import must

Opts = ToolOptions | None

# The master admin's id: only its tracks are routed to default_cache.
ADMIN_OWNER = 1


# ── Helpers ───────────────────────────────────────────────────────────────────


def _make_coordinator(
    tmp_path: Path,
    *,
    workers: int = 4,
    default_quality: str = "192",
    transcode_fn: TranscodeFn | None = None,
    all_uuids_fn: AllUuidsFn | None = None,
) -> EncoderCoordinator:
    source = tmp_path / "source.mp3"
    source.write_bytes(b"audio" * 100)

    stream_cache = EncodedCache(
        ctx=EncodedCacheContext(
            cache_dir=tmp_path / "stream",
            max_size_bytes=10 * 1024 * 1024,
        )
    )
    default_cache = EncodedCache(
        ctx=EncodedCacheContext(cache_dir=tmp_path / "default", max_size_bytes=0)
    )

    if transcode_fn is None:

        def transcode_fn(src: Path, dst: Path, bitrate: int, options: Opts = None) -> bool:
            dst.parent.mkdir(parents=True, exist_ok=True)
            dst.write_bytes(b"encoded" * 10)
            return True

    return EncoderCoordinator(
        admin_owner_id=ADMIN_OWNER,
        cache=stream_cache,
        source_lookup=lambda _: source,
        workers=workers,
        transcode_fn=transcode_fn,
        default_cache=default_cache,
        default_quality=default_quality,
        all_uuids_fn=all_uuids_fn,
        pool=WorkPool(hard_maximum=max(1, workers), base_budget=max(1, workers)),
    )


def _maintenance_slot(c: EncoderCoordinator) -> Slot:
    """One slot of the coordinator's pool at maintenance level, as a warm-up's
    request is granted; a context manager that releases it."""
    slot = must(c.pool).acquire(WorkLevel.MAINTENANCE, source="warmup", should_stop=lambda: False)
    assert slot is not None
    return slot


# ── default-state read/write races ────────────────────────────────────


class TestDefaultStateLocking:
    def test_concurrent_set_default_quality__warm_generation_monotonic(
        self, tmp_path: Path
    ) -> None:
        """N concurrent set_default_quality calls must all bump the generation.

        Without a lock, two ``+=`` operations can interleave and lose updates.
        Repeat the burst across multiple rounds to make the race deterministic
        — even a small race window is amplified to near-certain failure.
        """
        c = _make_coordinator(tmp_path, default_quality="192")
        c.all_uuids_fn = list  # no warm work to actually do
        start_gen = c.warm_generation

        total_distinct_calls = 0
        for round_idx in range(5):
            # Use distinct quality strings each round so every call passes the
            # "same quality" check. Each round flips between two interleaved
            # ranges to ensure all calls do real work.
            base = 96 + round_idx * 400
            qualities = [str(base + 8 * i) for i in range(40)]
            total_distinct_calls += len(qualities)
            barrier = threading.Barrier(len(qualities))

            def worker(q: str, barrier: threading.Barrier = barrier) -> None:
                barrier.wait()
                c.set_default_quality(q)

            threads = [threading.Thread(target=worker, args=(q,)) for q in qualities]
            for t in threads:
                t.start()
            for t in threads:
                t.join()

        assert must(c.pool).wait_idle(10)

        c.drain()

        # Every distinct call must have incremented the generation. Under a
        # broken lock, lost updates would make this strictly less than
        # ``total_distinct_calls`` with very high probability.
        assert c.warm_generation == start_gen + total_distinct_calls

    def test_concurrent_set_and_encode__entries_land_in_consistent_tier(
        self, tmp_path: Path
    ) -> None:
        """While ``set_default_quality`` flips the default, concurrent encodes
        must land in *one* cache. After the dust settles, for every (uuid,
        quality) entry that exists, the choice of cache tier must be
        consistent with the rule:

            entry in default_cache  → quality == final default_quality
            entry in stream cache   → quality != some default_quality at write time

        We can't assert tier from a single read mid-flight, but we *can*
        assert that no (uuid, quality) ends up duplicated in both caches —
        that would only happen if a writer snapshotted one default and a
        reader (re-check) snapshotted another.
        """
        c = _make_coordinator(tmp_path, workers=4, default_quality="192")

        N = 30
        uuids = [f"uuid-{i}" for i in range(N)]
        qualities = ["128", "192", "256", "320"]
        barrier = threading.Barrier(N + 2)

        def encoder(i: int) -> None:
            barrier.wait()
            c.encode_for_stream(
                uuids[i],
                qualities[i % len(qualities)],
                source_bitrate_kbps=500,
                owner_id=ADMIN_OWNER,
                cause=EncodeCause.STREAM,
                held=ToolLane.PLAYBACK,
            )

        def flipper(target: str) -> None:
            barrier.wait()
            c.set_default_quality(target)

        threads = [threading.Thread(target=encoder, args=(i,)) for i in range(N)]
        threads.append(threading.Thread(target=flipper, args=("256",)))
        threads.append(threading.Thread(target=flipper, args=("128",)))
        for t in threads:
            t.start()
        for t in threads:
            t.join()
        assert must(c.pool).wait_idle(10)
        c.drain()

        # No (uuid, quality) may be present in both caches.
        for uid, q in ((u, q) for u in uuids for q in qualities):
            in_default = must(c.default_cache).has(uid, q)
            in_stream = c.cache.has(uid, q)
            assert not (in_default and in_stream), f"({uid}, {q}) duplicated across both caches"

    def test_set_default_quality_atomic_with_warm_generation(self, tmp_path: Path) -> None:
        """A reader that snapshots ``(default_quality, _warm_generation)``
        under the guard lock must never observe ``new_quality`` paired with
        the pre-increment generation, or vice versa.

        We instrument the lock to release the GIL on every acquire and run
        many flipper/reader pairs; the snapshot is always internally
        consistent because both fields are written and read under the same
        guard.
        """
        c = _make_coordinator(tmp_path, default_quality="original")
        c.all_uuids_fn = list

        observations: list[tuple[str, int]] = []
        obs_lock = threading.Lock()
        stop = threading.Event()

        def reader() -> None:
            while not stop.is_set():
                snap = c._snapshot_default_state()
                with obs_lock:
                    observations.append((snap[0], snap[2]))

        readers = [threading.Thread(target=reader) for _ in range(3)]
        for r in readers:
            r.start()

        # Each flipper transitions quality from "qN" → "qN+1", incrementing gen.
        # Quality string equals "q{gen_after}" so the invariant is:
        # observed_quality == "q{observed_gen}" or initial ("original", 0).
        for i in range(1, 200):
            c.set_default_quality(f"q{i}")

        stop.set()
        for r in readers:
            r.join()
        assert must(c.pool).wait_idle(10)
        c.drain()
        quality, _, generation = c._snapshot_default_state()
        assert (quality, generation) == ("q199", 199)

        for q, gen in observations:
            if q == "original":
                # Only legal pairing for the initial state.
                assert gen == 0, f"original quality must be gen 0, saw gen={gen}"
            else:
                assert q == f"q{gen}", (
                    f"inconsistent snapshot: quality={q!r} but gen={gen} (expected q{gen})"
                )


# ── per-key locks ─────────────────────────────────────────────────────


class TestKeyLockDedup:
    """Per-key lock contract: one transcode per (uuid, quality), even under
    high concurrency. Locks are kept for the process lifetime: removing one
    after release would let a caller arriving in between create a *fresh*
    lock, and two threads run the encode/cache-write block at once.
    """

    def test_lock_entry_persists_after_encode(self, tmp_path: Path) -> None:
        """The map keeps the lock alive after the encode finishes; it is
        bounded by (track count x quality count).
        """
        c = _make_coordinator(tmp_path, default_quality="192")
        c.encode_for_stream(
            "uuid-a",
            "192",
            source_bitrate_kbps=500,
            owner_id=ADMIN_OWNER,
            cause=EncodeCause.STREAM,
            held=ToolLane.PLAYBACK,
        )
        assert ("uuid-a", "192") in c._key_locks

    def test_concurrent_first_encode__transcode_runs_exactly_once(self, tmp_path: Path) -> None:
        """Many concurrent callers for the same (uuid, quality) must trigger
        exactly one transcode. All callers must receive a usable result.
        """
        gate = threading.Event()
        transcode_calls = []
        transcode_lock = threading.Lock()

        at_lock = []

        def slow_transcode(src: Path, dst: Path, bitrate: int, options: Opts = None) -> bool:
            with transcode_lock:
                transcode_calls.append(1)
            # Hold here until every other thread has reached the per-key lock
            # (a condition, not a sleep): without the lock they would all be
            # in here too.
            assert gate.wait(timeout=5)
            dst.parent.mkdir(parents=True, exist_ok=True)
            dst.write_bytes(b"encoded" * 10)
            return True

        c = _make_coordinator(tmp_path, default_quality="192", transcode_fn=slow_transcode)
        key_lock = c._key_lock

        def counting_key_lock(*key: str) -> threading.Lock:
            with transcode_lock:
                at_lock.append(key)
                if len(at_lock) == 8:
                    gate.set()
            return key_lock(*key)

        c._key_lock = counting_key_lock

        results: list[object | None] = [None] * 8

        def worker(idx: int) -> None:
            results[idx] = c.encode_for_stream(
                "uuid-a",
                "192",
                source_bitrate_kbps=500,
                owner_id=ADMIN_OWNER,
                cause=EncodeCause.STREAM,
                held=ToolLane.PLAYBACK,
            )

        threads = [threading.Thread(target=worker, args=(i,)) for i in range(8)]
        for t in threads:
            t.start()
        for t in threads:
            t.join(timeout=10)
        assert not any(t.is_alive() for t in threads)
        assert must(c.pool).wait_idle(10)
        c.drain()

        # Exactly one transcode, despite 8 concurrent callers.
        assert sum(transcode_calls) == 1
        # Every caller received a usable result pointing at the same file.
        assert all(r is not None for r in results)
        paths = {
            # Reason: every result was just asserted not None above.
            r.path  # pyright: ignore[reportAttributeAccessIssue, reportOptionalMemberAccess]
            for r in results
        }
        assert len(paths) == 1

    def test_passthrough_path_returns_correctly(self, tmp_path: Path) -> None:
        """The passthrough early return (source bitrate ≤ requested)."""
        c = _make_coordinator(tmp_path, default_quality="192")
        r = c.encode_for_stream(
            "uuid-pass",
            "128",
            source_bitrate_kbps=64,
            owner_id=ADMIN_OWNER,
            cause=EncodeCause.STREAM,
            held=ToolLane.PLAYBACK,
        )
        assert r is not None
        assert r.transcoded is False

    def test_transcode_failure_returns_none(self, tmp_path: Path) -> None:
        def failing_transcode(src: Path, dst: Path, bitrate: int, options: Opts = None) -> bool:
            return False

        c = _make_coordinator(tmp_path, default_quality="192", transcode_fn=failing_transcode)
        assert (
            c.encode_for_stream(
                "uuid-fail",
                "192",
                source_bitrate_kbps=500,
                owner_id=ADMIN_OWNER,
                cause=EncodeCause.STREAM,
                held=ToolLane.PLAYBACK,
            )
            is None
        )

    def test_missing_source_raises_source_unavailable(self, tmp_path: Path) -> None:
        c = _make_coordinator(tmp_path, default_quality="192")
        c.source_lookup = lambda _: None
        with pytest.raises(SourceUnavailable):
            c.encode_for_stream(
                "uuid-missing",
                "192",
                source_bitrate_kbps=500,
                owner_id=ADMIN_OWNER,
                cause=EncodeCause.STREAM,
                held=ToolLane.PLAYBACK,
            )

    def test_original_quality_missing_source_raises(self, tmp_path: Path) -> None:
        c = _make_coordinator(tmp_path, default_quality="192")
        c.source_lookup = lambda _: None
        with pytest.raises(SourceUnavailable):
            c.encode_for_stream(
                "uuid-missing",
                ORIGINAL_QUALITY,
                owner_id=ADMIN_OWNER,
                cause=EncodeCause.STREAM,
                held=ToolLane.PLAYBACK,
            )

    def test_source_path_skips_source_lookup(self, tmp_path: Path) -> None:
        """When the caller supplies source_path, the redundant source_lookup DB
        query must not run (hot streaming-endpoint path)."""
        c = _make_coordinator(tmp_path, default_quality="192")
        calls = {"n": 0}

        def _lookup(_: str) -> None:
            calls["n"] += 1
            return

        c.source_lookup = _lookup
        src = tmp_path / "source.mp3"
        r = c.encode_for_stream(
            "uuid-direct",
            "128",
            source_bitrate_kbps=64,
            source_path=src,
            owner_id=ADMIN_OWNER,
            cause=EncodeCause.STREAM,
            held=ToolLane.PLAYBACK,
        )
        assert r is not None
        assert r.transcoded is False
        assert calls["n"] == 0

    def test_transcode_raises_propagates_and_releases_lock(self, tmp_path: Path) -> None:
        """A raising transcode must NOT leave the per-key lock held — the
        next caller for the same key must be able to acquire it.
        """
        attempts = {"n": 0}

        def maybe_raise(src: Path, dst: Path, bitrate: int, options: Opts = None) -> bool:
            attempts["n"] += 1
            if attempts["n"] == 1:
                raise RuntimeError("ffmpeg blew up")
            dst.parent.mkdir(parents=True, exist_ok=True)
            dst.write_bytes(b"ok" * 10)
            return True

        c = _make_coordinator(tmp_path, default_quality="192", transcode_fn=maybe_raise)
        with pytest.raises(RuntimeError):
            c.encode_for_stream(
                "uuid-boom",
                "192",
                source_bitrate_kbps=500,
                owner_id=ADMIN_OWNER,
                cause=EncodeCause.STREAM,
                held=ToolLane.PLAYBACK,
            )

        # A lock stuck held would hang the second call, so try it with a
        # timeout first.
        key_lock = c._key_lock("uuid-boom", "192")
        assert key_lock.acquire(timeout=2)
        key_lock.release()
        result = c.encode_for_stream(
            "uuid-boom",
            "192",
            source_bitrate_kbps=500,
            owner_id=ADMIN_OWNER,
            cause=EncodeCause.STREAM,
            held=ToolLane.PLAYBACK,
        )
        assert result is not None


# ── persist_and_set_default_quality ───────────────────────────────────────────


class TestPersistAndSetDefaultQuality:
    def test_persist_failure_leaves_live_state_unchanged(self, tmp_path: Path) -> None:
        c = _make_coordinator(tmp_path, default_quality="192")
        c.all_uuids_fn = list

        def persist(_q: str) -> NoReturn:
            raise RuntimeError("db down")

        with pytest.raises(RuntimeError):
            c.persist_and_set_default_quality("256", persist)

        assert c.default_quality == "192"
        assert must(c.pool).wait_idle(10)
        c.drain()

    def test_no_op_when_quality_unchanged_skips_persist(self, tmp_path: Path) -> None:
        c = _make_coordinator(tmp_path, default_quality="192")
        c.all_uuids_fn = list
        persisted: list[str] = []

        changed, warming = c.persist_and_set_default_quality("192", persisted.append)

        assert changed is False
        assert warming is False
        assert persisted == []
        assert must(c.pool).wait_idle(10)
        c.drain()

    def test_live_matches_but_stored_differs__persists_without_warming(
        self, tmp_path: Path
    ) -> None:
        """An invalid stored value (the live default came from the
        env fallback) is repaired by sending the effective quality again."""
        c = _make_coordinator(tmp_path, default_quality="192")
        c.all_uuids_fn = lambda: ["uuid-a"]
        generation = c.warm_generation
        persisted: list[str] = []

        changed, warming = c.persist_and_set_default_quality(
            "192", persisted.append, read_stored=lambda: "lossless-MQA"
        )

        assert persisted == ["192"]
        assert (changed, warming) == (False, False)
        assert c.default_quality == "192"
        assert c.warm_generation == generation  # no warm, no cache delete
        assert must(c.pool).wait_idle(10)
        c.drain()

    def test_live_and_stored_match__skips_persist(self, tmp_path: Path) -> None:
        c = _make_coordinator(tmp_path, default_quality="192")
        c.all_uuids_fn = list
        persisted: list[str] = []

        changed, warming = c.persist_and_set_default_quality(
            "192", persisted.append, read_stored=lambda: "192"
        )

        assert (changed, warming) == (False, False)
        assert persisted == []
        assert must(c.pool).wait_idle(10)
        c.drain()

    def test_concurrent_puts__persisted_matches_live(self, tmp_path: Path) -> None:
        """A second caller cannot persist and go live in the middle of the
        first one's persist and live update, so the persisted value and the
        live default agree afterwards."""
        c = _make_coordinator(tmp_path, default_quality="192")
        c.all_uuids_fn = list
        persisted_store: dict[str, str] = {}
        # Set once the second caller is blocked on the update lock, or (when
        # nothing serializes the callers) once it has finished outright.
        second_waits_or_is_done = threading.Event()
        first_in_persist = threading.Event()  # the first caller has written its value

        class _SpyLock:
            def __init__(self, real: threading.Lock) -> None:
                self._real = real

            def __enter__(self) -> None:
                if not self._real.acquire(blocking=False):
                    second_waits_or_is_done.set()
                    self._real.acquire()

            def __exit__(self, *exc: object) -> None:
                self._real.release()

        c._default_quality_update_lock = _SpyLock(c._default_quality_update_lock)

        persist_calls: list[str] = []

        def persist(q: str) -> None:
            persisted_store["q"] = q
            persist_calls.append(q)
            if q == "256":  # the first caller holds here until the second has tried
                first_in_persist.set()
                assert second_waits_or_is_done.wait(5)

        def second() -> None:
            c.persist_and_set_default_quality("320", persist)
            second_waits_or_is_done.set()

        first_result = []
        first = threading.Thread(
            target=lambda: first_result.append(c.persist_and_set_default_quality("256", persist))
        )
        first.start()
        assert first_in_persist.wait(5)  # the first caller is in its persist
        later = threading.Thread(target=second)
        later.start()
        for t in (first, later):
            t.join(timeout=10)
        assert not first.is_alive() and not later.is_alive()
        assert must(c.pool).wait_idle(10)
        c.drain()

        # The interleaving "persist A, persist B, live=B, live=A", where the
        # live state diverges from what is on disk, must be impossible.
        assert [changed for changed, _warming in first_result] == [
            True
        ]  # the first call ended normally
        assert persist_calls == ["256", "320"]
        assert (persisted_store["q"], c.default_quality) == ("320", "320")


class TestEvictionDuringEncode:
    """A conversion that replaces a track's master evicts its encodes; an
    encode already reading the OLD master must not land in the cache after
    that eviction (the default cache is never pruned, so it would be served
    forever)."""

    @pytest.mark.parametrize("quality", ["192", "320"])  # default cache, LRU cache
    def test_evicted_mid_encode__result_dropped_then_reencoded(
        self, tmp_path: Path, quality: str
    ) -> None:
        holder = {}

        def transcode_fn(src: Path, dst: Path, bitrate: int, options: Opts = None) -> bool:
            dst.parent.mkdir(parents=True, exist_ok=True)
            dst.write_bytes(b"encoded-from-" + src.read_bytes()[:5])
            if not holder.get("evicted"):
                holder["evicted"] = True
                holder["c"].cache.remove_all_for_uuid("u1")
                holder["c"]._default_cache_for_test.remove_all_for_uuid("u1")
            return True

        c = _make_coordinator(tmp_path, transcode_fn=transcode_fn)
        _, default_cache, _ = c._snapshot_default_state()
        c._default_cache_for_test = default_cache
        holder["c"] = c

        assert (
            c.encode_for_stream(
                "u1",
                quality,
                source_bitrate_kbps=1000,
                owner_id=ADMIN_OWNER,
                cause=EncodeCause.STREAM,
                held=ToolLane.PLAYBACK,
            )
            is None
        )
        assert not c.cache.has("u1", quality)
        assert not must(default_cache).has("u1", quality)
        assert list((c._scratch_dir).glob("*.m4a")) == []

        result = c.encode_for_stream(
            "u1",
            quality,
            source_bitrate_kbps=1000,
            owner_id=ADMIN_OWNER,
            cause=EncodeCause.STREAM,
            held=ToolLane.PLAYBACK,
        )
        assert result is not None and result.transcoded
        target = must(default_cache if quality == "192" else c.cache)
        assert target.has("u1", quality)
        assert must(c.pool).wait_idle(10)
        c.drain()

    def test_insert__stale_generation__dropped_and_source_deleted(self, tmp_path: Path) -> None:
        cache = EncodedCache(ctx=EncodedCacheContext(cache_dir=tmp_path / "c", max_size_bytes=0))
        gen = cache.generation("u1")
        cache.remove_all_for_uuid("u1")
        scratch = tmp_path / "scratch.m4a"
        scratch.write_bytes(b"x")

        assert cache.insert("u1", "192", scratch, expected_generation=gen) is None
        assert not scratch.exists()
        assert not cache.has("u1", "192")

        other = tmp_path / "other.m4a"
        other.write_bytes(b"y")
        assert cache.insert("u2", "192", other, expected_generation=cache.generation("u2"))
        assert cache.has("u2", "192")


class TestSubmitConversion:
    def test_submit_conversion__runs_fn_on_shared_pool(self, tmp_path: Path) -> None:
        c = _make_coordinator(tmp_path)
        c.pool = WorkPool(hard_maximum=1, base_budget=1)
        done = threading.Event()
        received = {}

        def fn(slot: Slot) -> None:
            received["slot"] = slot
            done.set()

        c.submit_conversion(fn)

        assert done.wait(timeout=5)
        assert received["slot"].source == "conversion"
        assert c.pool.wait_idle(5)

    def test_submit_conversion__submits_at_interactive_level_as_a_conversion(
        self, tmp_path: Path
    ) -> None:
        from unittest.mock import MagicMock

        c = _make_coordinator(tmp_path)
        c.pool = MagicMock()

        def convert_fn(slot: Slot) -> None:
            pass

        c.submit_conversion(convert_fn)

        c.pool.submit.assert_called_once_with(
            WorkLevel.INTERACTIVE, convert_fn, source="conversion"
        )


class TestSourceChangedDuringEncode:
    """A loose file imported while its copy was paused kept
    growing after the import. A pre-warm (or any encode) that read the source
    while it was changing must not keep that encoding: the source's size and
    modification time are compared before and after the transcode."""

    @pytest.mark.parametrize("quality", ["192", "320"])  # default cache, LRU cache
    @pytest.mark.parametrize("change", ["grows", "mtime_only"])
    def test_an_encode_of_a_source_that_changed_meanwhile_is_not_kept(
        self, tmp_path: Path, quality: str, change: str
    ) -> None:
        import os

        source = tmp_path / "source.mp3"

        def transcode_fn(src: Path, dst: Path, bitrate: int, options: Opts = None) -> bool:
            dst.parent.mkdir(parents=True, exist_ok=True)
            dst.write_bytes(b"encoded-from-partial")
            if not holder.get("changed"):
                holder["changed"] = True
                if change == "grows":
                    with open(src, "ab") as f:
                        f.write(b"the rest of the copy")
                else:
                    st = os.stat(src)
                    os.utime(src, ns=(st.st_atime_ns, st.st_mtime_ns + 1_000_000))
            return True

        holder: dict = {}
        c = _make_coordinator(tmp_path, transcode_fn=transcode_fn)
        _, default_cache, _ = c._snapshot_default_state()

        assert (
            c.encode_for_stream(
                "u1",
                quality,
                source_bitrate_kbps=1000,
                owner_id=ADMIN_OWNER,
                cause=EncodeCause.STREAM,
                held=ToolLane.PLAYBACK,
            )
            is None
        )
        assert not c.cache.has("u1", quality)
        assert not must(default_cache).has("u1", quality)
        assert list(c._scratch_dir.glob("*.m4a")) == []

        # The source is quiet now: the next encode is kept.
        result = c.encode_for_stream(
            "u1",
            quality,
            source_bitrate_kbps=1000,
            owner_id=ADMIN_OWNER,
            cause=EncodeCause.STREAM,
            held=ToolLane.PLAYBACK,
        )
        assert result is not None and result.transcoded
        target = must(default_cache if quality == "192" else c.cache)
        assert target.has("u1", quality)
        assert source.read_bytes().endswith(b"the rest of the copy") == (change == "grows")
        assert must(c.pool).wait_idle(10)
        c.drain()

    def test_a_warm_of_a_source_that_changed_meanwhile_leaves_no_cache_entry(
        self, tmp_path: Path
    ) -> None:
        def transcode_fn(src: Path, dst: Path, bitrate: int, options: Opts = None) -> bool:
            dst.parent.mkdir(parents=True, exist_ok=True)
            dst.write_bytes(b"encoded-from-partial")
            with open(src, "ab") as f:
                f.write(b"more")
            return True

        c = _make_coordinator(tmp_path, transcode_fn=transcode_fn, workers=1)
        _, default_cache, gen = c._snapshot_default_state()

        with _maintenance_slot(c) as slot:
            c._warm_one(slot, "u1", "192", gen)

        assert not must(default_cache).has("u1", "192")
        assert not c.cache.has("u1", "192")
        assert must(c.pool).wait_idle(10)
        c.drain()


class TestShutdown:
    """The stop request goes ahead of the waiting backlog. An encode
    already running finishes; nothing that was only queued starts after it."""

    def test_shutdown__no_queued_encode_starts_after_the_stop_request(self, tmp_path: Path) -> None:
        release = threading.Event()
        first_started = threading.Event()
        encoded: list[Path] = []

        def gated_transcode(src: Path, dst: Path, bitrate: int, options: Opts = None) -> bool:
            encoded.append(dst)
            first_started.set()
            assert release.wait(timeout=10)
            dst.parent.mkdir(parents=True, exist_ok=True)
            dst.write_bytes(b"encoded" * 10)
            return True

        c = _make_coordinator(
            tmp_path,
            workers=1,
            transcode_fn=gated_transcode,
            all_uuids_fn=lambda: ["w1", "w2"],
        )
        c.owner_lookup = lambda _uuid: ADMIN_OWNER
        c.pool = WorkPool(hard_maximum=1, base_budget=1)
        # Another interactive job holds the work pool's one slot.
        held = must(
            c.pool.acquire(WorkLevel.INTERACTIVE, source="tag_edit", should_stop=lambda: False)
        )
        conversions: list[int] = []

        c.enqueue_prefetch("running", "320", source_bitrate_kbps=1000)
        assert first_started.wait(timeout=10)
        # The backlog: prefetches, the warm of a default change and a conversion.
        c.enqueue_prefetch("queued-1", "320", source_bitrate_kbps=1000)
        c.enqueue_prefetch("queued-2", "256", source_bitrate_kbps=1000)
        c.set_default_quality("128")
        c.submit_conversion(lambda slot: conversions.append(7))

        c.shutdown()
        c.pool.close()  # the server's stop closes the work pool too
        c.submit_conversion(lambda slot: conversions.append(8))  # arrives after the stop
        held.release(finished=True)
        release.set()
        for t in c._executor._threads:
            t.join(timeout=10)

        assert not any(t.is_alive() for t in c._executor._threads)
        assert len(encoded) == 1  # only the encode that was already running
        assert c.pool.wait_idle(5)
        assert conversions == []


class TestPoolOrder:
    """A conversion runs on the work pool at interactive
    level, so it is granted ahead of waiting warm-up and bulk requests."""

    def test_a_conversion_is_granted_ahead_of_waiting_warm_up_and_bulk_requests(
        self, tmp_path: Path
    ) -> None:
        c = _make_coordinator(tmp_path)
        c.pool = WorkPool(hard_maximum=1, base_budget=1)
        ran: list[str] = []
        # Another interactive job holds the one slot while the others queue.
        held = must(
            c.pool.acquire(WorkLevel.INTERACTIVE, source="tag_edit", should_stop=lambda: False)
        )
        c.pool.submit(WorkLevel.MAINTENANCE, lambda slot: ran.append("warmup"), source="warmup")
        c.pool.submit(WorkLevel.BULK, lambda slot: ran.append("bulk"), source="upload_import")
        c.submit_conversion(lambda slot: ran.append("conversion"))

        held.release(finished=True)

        assert c.pool.wait_idle(5)
        assert ran[0] == "conversion"
        assert sorted(ran) == ["bulk", "conversion", "warmup"]


class TestPoolErrorLog:
    """An exception the encoder pool drops leaves one line
    with its type name (never its text, which may name a file)."""

    LOGGER = "app.services.encoder_coordinator"

    def _lines(self, caplog: pytest.LogCaptureFixture) -> list[tuple[str, str]]:
        return [(r.levelname, r.getMessage()) for r in caplog.records if r.name == self.LOGGER]

    def test_a_task_that_raises_in_the_pool_leaves_one_line_with_its_type(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        c = _make_coordinator(tmp_path, workers=1)

        def broken() -> NoReturn:
            raise RuntimeError("/srv/music/Artist/Song.flac")

        with caplog.at_level("DEBUG", logger=self.LOGGER):
            c._executor.submit(broken)
            assert must(c.pool).wait_idle(10)
            c.drain()

        assert self._lines(caplog) == [("WARNING", "encoder pool task failed: RuntimeError")]

    def test_a_failed_prefetch_leaves_one_line_with_its_type(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        c = _make_coordinator(tmp_path, workers=1)

        def owner_of(uuid_id: str) -> NoReturn:
            raise LookupError("/srv/music/Artist/Song.flac")

        c.owner_lookup = owner_of

        with caplog.at_level("DEBUG", logger=self.LOGGER):
            c.enqueue_prefetch("uuid-a", "320", source_bitrate_kbps=1000)
            assert must(c.pool).wait_idle(10)
            c.drain()

        assert self._lines(caplog) == [("WARNING", "prefetch failed: LookupError")]

    def test_a_failed_default_cache_clean_up_leaves_one_line_with_its_type(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        c = _make_coordinator(tmp_path, workers=1)
        cache_dir = must(c.default_cache).ctx.cache_dir
        cache_dir.rmdir()
        cache_dir.write_bytes(b"not a folder")  # iterdir() raises NotADirectoryError

        with caplog.at_level("DEBUG", logger=self.LOGGER):
            c.set_default_quality(ORIGINAL_QUALITY)
            assert must(c.pool).wait_idle(10)
            c.drain()

        assert self._lines(caplog) == [
            ("WARNING", "default cache clean-up failed: NotADirectoryError")
        ]


# ── The playback count ────────────────────────────────────────────────────────


class _CountingPool:
    """Stands in for the work pool: records each change of the playback count."""

    def __init__(self) -> None:
        self.events: list[str] = []
        self.playback = 0

    def playback_started(self) -> None:
        self.playback += 1
        self.events.append("started")

    def playback_ended(self) -> None:
        self.playback -= 1
        self.events.append("ended")


class TestPlaybackCount:
    def _coordinator(
        self,
        tmp_path: Path,
        # Reason: a counting stand-in replaces the coordinator's typed work pool
        pool,  # noqa: ANN001
        seen_during: list[int] | None = None,
        *,
        fail: bool = False,
    ) -> EncoderCoordinator:
        def transcode(src: Path, dst: Path, bitrate: int, options: Opts = None) -> bool:
            if seen_during is not None:
                seen_during.append(pool.playback)
            if fail:
                raise RuntimeError("ffmpeg blew up")
            dst.parent.mkdir(parents=True, exist_ok=True)
            dst.write_bytes(b"encoded" * 10)
            return True

        c = _make_coordinator(tmp_path, default_quality="192", transcode_fn=transcode)
        c.pool = pool
        return c

    def _slot_for_a_warm_up(self, tmp_path: Path) -> Slot | None:
        """A slot of a pool of its own: the counting pool above only counts."""
        return WorkPool(hard_maximum=1, base_budget=1).acquire(
            WorkLevel.MAINTENANCE, source="warmup", should_stop=lambda: False
        )

    @pytest.mark.parametrize("cause", [EncodeCause.STREAM, EncodeCause.PREFETCH])
    def test_a_stream_or_prefetch_transcode_is_counted_around_the_transcode(
        self, tmp_path: Path, cause: EncodeCause
    ) -> None:
        pool = _CountingPool()
        seen: list[int] = []
        c = self._coordinator(tmp_path, pool, seen)
        c.encode_for_stream(
            "uuid-a",
            "320",
            source_bitrate_kbps=1000,
            owner_id=ADMIN_OWNER,
            cause=cause,
            held=ToolLane.PLAYBACK,
        )
        assert seen == [1]
        assert pool.events == ["started", "ended"]
        assert pool.playback == 0

    def test_a_warm_up_transcode_is_not_counted(self, tmp_path: Path) -> None:
        pool = _CountingPool()
        seen: list[int] = []
        c = self._coordinator(tmp_path, pool, seen)
        with must(self._slot_for_a_warm_up(tmp_path)) as slot:
            result = c.encode_for_stream(
                "uuid-a",
                "320",
                source_bitrate_kbps=1000,
                owner_id=ADMIN_OWNER,
                cause=EncodeCause.WARMUP,
                held=slot,
            )
        assert result is not None and result.transcoded
        assert seen == [0]
        assert pool.events == []

    def test_a_cache_hit_a_passthrough_and_original_quality_are_not_counted(
        self, tmp_path: Path
    ) -> None:
        pool = _CountingPool()
        c = self._coordinator(tmp_path, pool)
        with must(self._slot_for_a_warm_up(tmp_path)) as slot:
            c.encode_for_stream(
                "uuid-a",
                "320",
                source_bitrate_kbps=1000,
                owner_id=ADMIN_OWNER,
                cause=EncodeCause.WARMUP,
                held=slot,
            )
        c.encode_for_stream(  # the cache answers
            "uuid-a",
            "320",
            source_bitrate_kbps=1000,
            owner_id=ADMIN_OWNER,
            cause=EncodeCause.STREAM,
            held=ToolLane.PLAYBACK,
        )
        c.encode_for_stream(  # the source is already at or below the bitrate
            "uuid-b",
            "320",
            source_bitrate_kbps=64,
            owner_id=ADMIN_OWNER,
            cause=EncodeCause.STREAM,
            held=ToolLane.PLAYBACK,
        )
        c.encode_for_stream(
            "uuid-c",
            ORIGINAL_QUALITY,
            owner_id=ADMIN_OWNER,
            cause=EncodeCause.STREAM,
            held=ToolLane.PLAYBACK,
        )
        assert pool.events == []

    def test_a_refused_linked_master_is_not_counted(self, tmp_path: Path) -> None:
        pool = _CountingPool()
        c = self._coordinator(tmp_path, pool)
        target = tmp_path / "target.mp3"
        target.write_bytes(b"audio")
        link = tmp_path / "link.mp3"
        link.symlink_to(target)
        with pytest.raises(SourceUnavailable):
            c.encode_for_stream(
                "uuid-link",
                "320",
                source_bitrate_kbps=1000,
                source_path=link,
                owner_id=ADMIN_OWNER,
                cause=EncodeCause.STREAM,
                held=ToolLane.PLAYBACK,
            )
        assert pool.events == []

    def test_a_raising_transcode_still_ends_the_count(self, tmp_path: Path) -> None:
        pool = _CountingPool()
        c = self._coordinator(tmp_path, pool, fail=True)
        with pytest.raises(RuntimeError):
            c.encode_for_stream(
                "uuid-a",
                "320",
                source_bitrate_kbps=1000,
                owner_id=ADMIN_OWNER,
                cause=EncodeCause.STREAM,
                held=ToolLane.PLAYBACK,
            )
        assert pool.events == ["started", "ended"]
        assert pool.playback == 0

    def test_with_no_pool_nothing_is_counted(self, tmp_path: Path) -> None:
        c = _make_coordinator(tmp_path, default_quality="192")
        c.pool = None
        result = c.encode_for_stream(
            "uuid-a",
            "320",
            source_bitrate_kbps=1000,
            owner_id=ADMIN_OWNER,
            cause=EncodeCause.STREAM,
            held=ToolLane.PLAYBACK,
        )
        assert result is not None and result.transcoded


# ── The slot or lane the encoder's tools run under ────────────────────────────


class _NoSlotPool:
    """A pool that fails the test when a slot is asked for: prefetch and a
    stream stay outside it and only tell it the playback count."""

    playback = 0

    def acquire(self, *args: object, **kwargs: object) -> NoReturn:
        raise AssertionError("acquire was called")

    def submit(self, *args: object, **kwargs: object) -> NoReturn:
        raise AssertionError("submit was called")

    def playback_started(self) -> None:
        pass

    def playback_ended(self) -> None:
        pass


class _CoordinatorOptions(TypedDict, total=False):
    default_quality: str
    all_uuids_fn: AllUuidsFn | None


def _recording_encoder(
    tmp_path: Path,
    *,
    probed: list[Opts],
    transcoded: list[tuple[int, Opts]],
    **kwargs: Unpack[_CoordinatorOptions],
) -> tuple[EncoderCoordinator, Callable[..., int]]:
    """A coordinator whose bitrate probe and transcode record the options they
    were given. The probe reports a source far above every bitrate."""

    def transcode(src: Path, dst: Path, bitrate: int, options: Opts = None) -> bool:
        transcoded.append((bitrate, options))
        dst.parent.mkdir(parents=True, exist_ok=True)
        dst.write_bytes(b"encoded" * 10)
        return True

    c = _make_coordinator(tmp_path, transcode_fn=transcode, **kwargs)

    def probe(path: Path, timeout: float | None = None, *, options: Opts = None) -> int:
        probed.append(options)
        return 1000

    return c, probe


class TestToolsRunUnderTheirSlotOrLane:
    def test_a_stream_passes_the_playback_lane_to_the_probe_and_the_transcode(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        probed, transcoded = [], []
        c, probe = _recording_encoder(tmp_path, probed=probed, transcoded=transcoded)
        monkeypatch.setattr("app.services.encoder_coordinator.get_audio_bitrate_kbps", probe)
        c.pool = _NoSlotPool()

        result = c.encode_for_stream(
            "uuid-a",
            "320",
            owner_id=ADMIN_OWNER,
            cause=EncodeCause.STREAM,
            held=ToolLane.PLAYBACK,
        )

        assert result is not None and result.transcoded
        assert [o.held for o in probed] == [ToolLane.PLAYBACK]
        assert [o.held for _, o in transcoded] == [ToolLane.PLAYBACK]
        assert not probed[0].low_priority and not transcoded[0][1].low_priority

    def test_a_prefetch_passes_the_playback_lane_and_never_asks_the_pool_for_a_slot(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        probed, transcoded = [], []
        c, probe = _recording_encoder(tmp_path, probed=probed, transcoded=transcoded)
        monkeypatch.setattr("app.services.encoder_coordinator.get_audio_bitrate_kbps", probe)
        c.pool = _NoSlotPool()
        c.owner_lookup = lambda _uuid: ADMIN_OWNER

        assert c.enqueue_prefetch("uuid-a", "320") is not None
        c.drain()

        assert [o.held for o in probed] == [ToolLane.PLAYBACK]
        assert [o.held for _, o in transcoded] == [ToolLane.PLAYBACK]
        assert not probed[0].low_priority and not transcoded[0][1].low_priority

    def test_a_stream_at_budget_zero_still_gets_its_audio(self, tmp_path: Path) -> None:
        transcoded = []
        c, _ = _recording_encoder(tmp_path, probed=[], transcoded=transcoded)
        c.pool = WorkPool(hard_maximum=1, base_budget=1)
        c.pool.set_budget(0)

        result = c.encode_for_stream(
            "uuid-a",
            "320",
            source_bitrate_kbps=1000,
            owner_id=ADMIN_OWNER,
            cause=EncodeCause.STREAM,
            held=ToolLane.PLAYBACK,
        )

        assert result is not None and result.transcoded
        assert len(transcoded) == 1


def _wait_for(condition: Callable[[], bool], timeout: float = 10.0) -> None:
    deadline = time.monotonic() + timeout
    while not condition():
        assert time.monotonic() < deadline, "the condition never held"
        time.sleep(0.01)


def _waiting(pool: WorkPool, source: str) -> int:
    return pool.snapshot().waiting.get((WorkLevel.MAINTENANCE, source), 0)


class TestWarmUpThroughThePool:
    def _held_pool_coordinator(
        self,
        tmp_path: Path,
        uuids: list[str],
        probed: list[Opts],
        transcoded: list[tuple[int, Opts]],
        hard_maximum: int = 1,
    ) -> tuple[EncoderCoordinator, Callable[..., int]]:
        c, probe = _recording_encoder(
            tmp_path,
            probed=probed,
            transcoded=transcoded,
            default_quality="original",
            all_uuids_fn=lambda: list(uuids),
        )
        c.pool = WorkPool(hard_maximum=hard_maximum, base_budget=1)
        return c, probe

    def test_warm_up_waits_at_maintenance_and_runs_one_slot_each_at_low_priority(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        probed, transcoded = [], []
        uuids = ["a", "b", "c"]
        c, probe = self._held_pool_coordinator(tmp_path, uuids, probed, transcoded)
        monkeypatch.setattr("app.services.encoder_coordinator.get_audio_bitrate_kbps", probe)
        held = must(
            must(c.pool).acquire(
                WorkLevel.INTERACTIVE, source="tag_edit", should_stop=lambda: False
            )
        )

        assert c.set_default_quality("192") is True

        assert _waiting(c.pool, "warmup") == 3
        assert transcoded == []
        held.release(finished=True)
        assert must(c.pool).wait_idle(10)

        assert len(transcoded) == 3
        for _, options in transcoded:
            assert isinstance(options.held, Slot)
            assert options.held.level is WorkLevel.MAINTENANCE
            assert options.held.source == "warmup" and options.held.count == 1
            assert options.low_priority
        assert [o.held for o in probed] == [o.held for _, o in transcoded]
        assert all(o.low_priority for o in probed)

    def test_a_stale_generation_does_nothing(self, tmp_path: Path) -> None:
        transcoded = []
        c, _ = _recording_encoder(
            tmp_path, probed=[], transcoded=transcoded, default_quality="original"
        )
        c.all_uuids_fn = list
        old_generation = c.warm_generation
        c.set_default_quality("192")  # moves the generation on

        with _maintenance_slot(c) as slot:
            c._warm_one(slot, "u1", "256", old_generation)

        assert transcoded == []
        assert not must(c.default_cache).has("u1", "256")

    @pytest.mark.parametrize("hard_maximum", [1, 12])
    def test_a_waiting_identity_request_is_granted_after_at_most_one_warm_up(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, hard_maximum: int
    ) -> None:
        probed, transcoded = [], []
        uuids = ["a", "b", "c", "d"]
        c, probe = self._held_pool_coordinator(
            tmp_path, uuids, probed, transcoded, hard_maximum=hard_maximum
        )
        monkeypatch.setattr("app.services.encoder_coordinator.get_audio_bitrate_kbps", probe)
        events: list[str] = []
        real_transcode = c.transcode_fn

        def noting_transcode(src: Path, dst: Path, bitrate: int, options: Opts = None) -> bool:
            events.append("warmup")
            return real_transcode(src, dst, bitrate, options=options)

        c.transcode_fn = noting_transcode
        held = must(
            must(c.pool).acquire(
                WorkLevel.INTERACTIVE, source="tag_edit", should_stop=lambda: False
            )
        )
        c.set_default_quality("192")

        def identity_request() -> None:
            slot = must(c.pool).acquire(
                WorkLevel.MAINTENANCE, source="identity", should_stop=lambda: False
            )
            if slot is None:  # the pool was closed by a failed run
                return
            events.append("identity")
            slot.release(finished=True)

        thread = threading.Thread(target=identity_request, daemon=True)
        thread.start()
        try:
            _wait_for(lambda: _waiting(c.pool, "identity") == 1 and _waiting(c.pool, "warmup") == 4)
            held.release(finished=True)
            thread.join(timeout=10)
            assert must(c.pool).wait_idle(10)
        finally:
            must(c.pool).close()  # ends a request still waiting if the run failed

        assert events.count("warmup") == 4
        assert events.index("identity") <= 1

    def test_the_default_cache_clean_up_still_runs_on_the_encoders_own_threads(
        self, tmp_path: Path
    ) -> None:
        c = _make_coordinator(tmp_path, workers=1)
        threads: list[str] = []
        real = c._delete_default_cache_files

        def noting(cache: EncodedCache) -> None:
            threads.append(threading.current_thread().name)
            real(cache)

        c._delete_default_cache_files = noting

        c.set_default_quality(ORIGINAL_QUALITY)
        c.drain()

        assert len(threads) == 1 and threads[0].startswith("encoder-")


class TestWithoutAWorkPool:
    """Conversions and library warm-up run only on the work pool; a coordinator
    built without one says so instead of doing nothing."""

    LOGGER = "app.services.encoder_coordinator"

    def _lines(self, caplog: pytest.LogCaptureFixture) -> list[tuple[str, str]]:
        return [(r.levelname, r.getMessage()) for r in caplog.records if r.name == self.LOGGER]

    def test_a_conversion_without_a_pool_raises_a_clear_error(self, tmp_path: Path) -> None:
        c = _make_coordinator(tmp_path)
        c.pool = None

        with pytest.raises(RuntimeError, match=r"^the encoder has no work pool$"):
            c.submit_conversion(lambda slot: None)

    def test_a_warm_up_without_a_pool_raises_a_clear_error(self, tmp_path: Path) -> None:
        c = _make_coordinator(tmp_path)
        c.pool = None

        with pytest.raises(RuntimeError, match=r"^the encoder has no work pool$"):
            c.warm_imported("u1", ADMIN_OWNER)

    def test_a_library_warm_up_without_a_pool_is_logged_at_error_once(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        c = _make_coordinator(tmp_path, all_uuids_fn=lambda: ["u1", "u2", "u3"])
        c.pool = None

        with caplog.at_level("DEBUG", logger=self.LOGGER):
            assert c.set_default_quality("256") is False
            c.drain()

        assert self._lines(caplog) == [("ERROR", "the encoder has no work pool")]


class TestStopKillsTheScratchTranscode:
    """A stream's, prefetch's or warm-up's ffmpeg runs in its own session and
    would outlive the server: the encoder's stop kills it, and one that starts
    after the stop is killed on arrival."""

    def test_shutdown_kills_a_running_scratch_transcode(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        killed: list[int] = []
        monkeypatch.setattr(
            "app.services.ffmpeg_runner.os.killpg", lambda pid, sig: killed.append(pid)
        )
        started = threading.Event()
        release = threading.Event()
        pids = iter([900101, 900102])

        def transcode(
            src: Path,
            dst: Path,
            bitrate: int,
            # Reason: registers a stand-in process where the registry types a Popen
            options=None,  # noqa: ANN001
        ) -> bool:
            # Stands in for run_ffmpeg: registers its process for the run.
            registry = must(options).registry
            if registry is not None:
                registry.register(must(options).job_id, SimpleNamespace(pid=next(pids)))
            try:
                started.set()
                assert release.wait(timeout=10)
            finally:
                if registry is not None:
                    registry.discard(must(options).job_id)
            return False

        c = _make_coordinator(tmp_path, workers=1, transcode_fn=transcode)
        results: list = []

        def stream(uuid_id: str) -> None:
            results.append(
                c.encode_for_stream(
                    uuid_id,
                    "320",
                    source_bitrate_kbps=1000,
                    owner_id=ADMIN_OWNER,
                    cause=EncodeCause.STREAM,
                    held=ToolLane.PLAYBACK,
                )
            )

        running = threading.Thread(target=stream, args=("running",))
        running.start()
        try:
            assert started.wait(timeout=10)

            c.shutdown()

            assert killed == [900101]
        finally:
            release.set()
            running.join(timeout=10)
        assert not running.is_alive()

        stream("late")  # starts after the stop

        assert killed == [900101, 900102]
        assert results == [None, None]


class TestWarmUpSkipsALowBitrateTrack:
    def test_startup_does_not_probe_a_track_below_the_target(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        probed, transcoded = [], []
        c, probe = _recording_encoder(
            tmp_path,
            probed=probed,
            transcoded=transcoded,
            default_quality="256",
            all_uuids_fn=lambda: ["low", "unknown"],
        )
        monkeypatch.setattr("app.services.encoder_coordinator.get_audio_bitrate_kbps", probe)
        c.stored_bitrate_lookup = {"low": 128, "unknown": None}.get

        c.startup()
        assert must(c.pool).wait_idle(10)
        c.drain()

        assert len(probed) == 1  # only the track whose stored bitrate is unknown
        assert [bitrate for bitrate, _ in transcoded] == [256]
        assert must(c.default_cache).has("unknown", "256")
        assert not must(c.default_cache).has("low", "256")


class TestWarmingWhenTheLibraryCannotBeRead:
    """A database error while listing the library is not an empty library: the
    warm is skipped and the operator's log says so, once."""

    SKIPPED = "default-quality warming skipped"

    @staticmethod
    def _locked() -> Callable[[], NoReturn]:
        import sqlite3

        def all_uuids() -> NoReturn:
            raise sqlite3.OperationalError("database is locked")

        return all_uuids

    def _skipped_lines(self, caplog: pytest.LogCaptureFixture) -> list[logging.LogRecord]:
        return [r for r in caplog.records if self.SKIPPED in r.getMessage()]

    def test_a_default_change_with_an_unreadable_library_queues_nothing(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        c = _make_coordinator(
            tmp_path, default_quality=ORIGINAL_QUALITY, all_uuids_fn=self._locked()
        )
        queued: list[str] = []
        c._submit_warm = lambda uuid_id, quality, generation: queued.append(uuid_id)

        with caplog.at_level("DEBUG"):
            warming = c.set_default_quality("192")

        assert warming is False
        assert queued == []
        lines = self._skipped_lines(caplog)
        assert [r.levelname for r in lines] == ["WARNING"]
        assert "OperationalError" in lines[0].getMessage()
        assert "locked" not in lines[0].getMessage()

    def test_start_up_with_an_unreadable_library_does_not_raise_and_logs_the_skip(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        c = _make_coordinator(tmp_path, default_quality="192", all_uuids_fn=self._locked())
        queued: list[str] = []
        c._submit_warm = lambda uuid_id, quality, generation: queued.append(uuid_id)

        with caplog.at_level("DEBUG"):
            c.startup()
            assert must(c.pool).wait_idle(10)

        assert queued == []
        lines = self._skipped_lines(caplog)
        assert [r.levelname for r in lines] == ["WARNING"]
        assert "OperationalError" in lines[0].getMessage()

    def test_a_default_change_that_queues_work_answers_true(self, tmp_path: Path) -> None:
        c = _make_coordinator(
            tmp_path, default_quality=ORIGINAL_QUALITY, all_uuids_fn=lambda: ["a"]
        )
        c._submit_warm = lambda uuid_id, quality, generation: None

        assert c.set_default_quality("192") is True

    def test_a_default_change_for_an_empty_library_queues_nothing_and_answers_false(
        self, tmp_path: Path
    ) -> None:
        c = _make_coordinator(tmp_path, default_quality=ORIGINAL_QUALITY, all_uuids_fn=list)

        assert c.set_default_quality("192") is False

    def test_the_library_list_raises_on_a_database_error(
        self, db: OwnedTestDatabase, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        import sqlite3
        from contextlib import contextmanager

        @contextmanager
        def locked(self: OwnedTestDatabase, **kwargs: object) -> Iterator[None]:
            raise sqlite3.OperationalError("database is locked")
            yield  # pragma: no cover

        monkeypatch.setattr(type(db), "_connection", locked)

        with pytest.raises(sqlite3.OperationalError):
            db.get_all_track_uuids(owner_id=db.owner_id)
