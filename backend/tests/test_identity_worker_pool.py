"""Several identity workers on one shared state object.

Picking a track and registering it as in flight happen under the shared
object's lock, so two instances never compute one track; a finished step
frees the track; the set-aside map is shared by every instance.
"""

import logging
import threading
from collections.abc import Callable, Hashable, Iterator, Mapping
from collections.abc import Set as AbstractSet
from pathlib import Path
from typing import NoReturn, NotRequired, TypedDict, Unpack

import pytest
from fastapi.testclient import TestClient

from app.core.owner import ANY_OWNER
from app.services import audio_identity, duplicate_detection
from app.services import work_pool as work_pool_mod
from app.services.audio_identity import ExactUnavailable, FingerprintIdentity
from app.services.duplicate_detection import DuplicateMatch, MatcherParams, TrackRef
from app.services.ffmpeg_runner import FfmpegProcessRegistry, ToolOptions
from app.services.fingerprinter import FingerprintFailure
from app.services.identity_wakeup import IdentityWakeup
from app.services.identity_worker import (
    TOOL_MISSING_RETRY_S,
    AudioIdentityWorker,
    IdentityWorkerShared,
)
from app.services.matching_helper import MatchingUnavailable
from app.services.work_pool import WIDE_DECODE_SLOTS, MatcherToken, Slot, WorkLevel, WorkPool
from tests.conftest import ConfigureApp, OpenAppClient, on_own_thread
from tests.database_fixtures import make_db
from tests.duplicate_rows import stored_pairs
from tests.fingerprint_fixtures import pin_matcher_settings
from tests.identity_worker_fakes import (
    FakeClock,
    FakeCompute,
    FakeFingerprinter,
    bytes_digest,
    make_worker,
    worker_args,
)
from tests.identity_worker_fixtures import add_track, identity
from tests.owned_database import OwnedTestDatabase
from tests.pool_rig import PoolConditionSpy, spy_pool_condition
from tests.rows import must
from tests.sqlite_helpers import sqlite_error
from tests.test_identity_matching_fingerprint import printed


@pytest.fixture
def db(tmp_path: Path) -> Iterator[OwnedTestDatabase]:
    database = make_db(tmp_path, held=True)
    try:
        yield database
    finally:
        database.close()


def _file(tmp_path: Path, name: str, content: bytes = b"audio-1") -> Path:
    path = tmp_path / name
    path.write_bytes(content)
    return path


def _two_workers(
    db: OwnedTestDatabase, compute: FakeCompute, clock: Callable[[], float] | None = None
) -> tuple[IdentityWorkerShared, AudioIdentityWorker, AudioIdentityWorker]:
    shared = IdentityWorkerShared()
    clock = clock or FakeClock()
    first = make_worker(db, compute=compute, clock=clock, shared=shared, instance=0)
    second = make_worker(db, compute=compute, clock=clock, shared=shared, instance=1)
    return shared, first, second


def test_a_track_in_flight_on_one_instance_is_not_taken_by_the_other(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    uuid_id = add_track(db, _file(tmp_path, "a.flac"))
    compute = FakeCompute()
    shared, first, second = _two_workers(db, compute)
    seen = []
    compute.mid = lambda: seen.append(second.process_one())

    result = first.process_one()

    assert result.outcome == "written"
    assert [r.outcome for r in seen] == ["idle"]
    assert len(compute.calls) == 1
    assert must(identity(db, uuid_id))["exact_state"] == "current"
    assert shared.in_flight == set()


def test_done_frees_a_picked_track_for_a_later_pick(db: OwnedTestDatabase, tmp_path: Path) -> None:
    uuid_id = add_track(db, _file(tmp_path, "a.flac"))
    shared = IdentityWorkerShared()

    def choose(deferred: Mapping[str, int], in_flight: AbstractSet[str]) -> str | None:
        return db.next_identity_work(0, skip=deferred, owner_id=ANY_OWNER, in_flight=in_flight)

    assert shared.pick(choose) == uuid_id
    assert shared.in_flight == {uuid_id}
    assert shared.pick(choose) is None
    shared.done(uuid_id)
    shared.done(uuid_id)  # idempotent
    assert shared.in_flight == set()
    assert shared.pick(choose) == uuid_id


def test_a_step_that_raises_still_frees_its_track(db: OwnedTestDatabase, tmp_path: Path) -> None:
    uuid_id = add_track(db, _file(tmp_path, "a.flac"))
    compute = FakeCompute()
    compute.raises.append(RuntimeError("boom"))
    shared, first, _second = _two_workers(db, compute)

    first.process_one()

    assert shared.in_flight == set()
    assert must(identity(db, uuid_id))["attempts"] == 1


def test_a_track_set_aside_by_one_instance_is_skipped_by_the_other(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    path = _file(tmp_path, "a.flac")
    uuid_id = add_track(db, path)
    compute = FakeCompute()
    # The bytes change mid-compute: the write is refused and the track set aside.
    compute.mid = lambda: path.write_bytes(b"audio-2-longer")
    shared, first, second = _two_workers(db, compute)

    assert first.process_one().outcome == "discarded"
    assert uuid_id in shared.deferred

    assert second.process_one().outcome == "idle"
    assert len(compute.calls) == 1
    assert must(identity(db, uuid_id))["exact_state"] == "pending"


class _RecordingRegistry(FfmpegProcessRegistry):
    """A kill registry that records every job id a worker forgets."""

    def __init__(self) -> None:
        super().__init__()
        self.forgotten = []

    def forget(self, job_id: Hashable) -> None:
        self.forgotten.append(job_id)
        return super().forget(job_id)


def test_instances_sharing_one_kill_registry_never_share_a_job_id(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    add_track(db, _file(tmp_path, "a.flac"))
    add_track(db, _file(tmp_path, "b.flac", b"audio-2"))
    compute = FakeCompute()
    registry = _RecordingRegistry()
    shared = IdentityWorkerShared()
    first = make_worker(db, compute=compute, registry=registry, shared=shared, instance=0)
    second = make_worker(db, compute=compute, registry=registry, shared=shared, instance=1)

    assert first.process_one().outcome == "written"
    assert second.process_one().outcome == "written"

    assert [c["job_id"] for c in compute.calls] == [("identity", 0, 1), ("identity", 1, 1)]
    assert registry.forgotten == [("identity", 0, 1), ("identity", 1, 1)]
    assert all(c["registry"] is registry for c in compute.calls)


def _tool_logs(caplog: pytest.LogCaptureFixture, word: str) -> list[logging.LogRecord]:
    return [
        r for r in caplog.records if r.levelno == logging.WARNING and word in r.getMessage().lower()
    ]


def _missing_exact(times: int) -> FakeCompute:
    compute = FakeCompute()
    compute.results.extend([ExactUnavailable("failed", "tool_missing")] * times)
    return compute


def test_a_missing_ffmpeg_pauses_every_instance_and_warns_once(
    db: OwnedTestDatabase, tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    add_track(db, _file(tmp_path, "a.flac"))
    add_track(db, _file(tmp_path, "b.flac", b"audio-2"))
    compute = _missing_exact(times=1)
    clock = FakeClock()
    wakeup = IdentityWakeup()
    shared = IdentityWorkerShared()
    first = make_worker(db, compute=compute, clock=clock, wakeup=wakeup, shared=shared, instance=0)
    second = make_worker(db, compute=compute, clock=clock, wakeup=wakeup, shared=shared, instance=1)

    with caplog.at_level(logging.WARNING):
        assert first.process_one().outcome == "tool_missing"
        assert second.process_one().delay_s == TOOL_MISSING_RETRY_S
        wakeup.notify()  # a writer's wake-up does not end the pause
        waits = [first.run_step(), second.run_step()]
        calls_while_paused = len(compute.calls)
        clock.advance(TOOL_MISSING_RETRY_S)
        after = second.process_one()

    assert calls_while_paused == 1
    assert waits == [TOOL_MISSING_RETRY_S, TOOL_MISSING_RETRY_S]
    assert after.outcome == "written" and len(compute.calls) == 2
    assert len(_tool_logs(caplog, "ffmpeg")) == 1


def test_a_missing_fpcalc_pauses_prints_on_every_instance_and_warns_once(
    db: OwnedTestDatabase, tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    path = _file(tmp_path, "a.flac")
    add_track(
        db,
        path,
        identity={
            "exact_state": "current",
            "exact_kind": "pcm_sha256",
            "exact_digest": bytes_digest(path),
            "sample_rate_hz": 44100,
            "channels": 2,
            "bits_per_sample": 16,
            "fp_state": "pending",
            "match_state": "current",
            "generation": 2,
        },
    )
    fp = FakeFingerprinter()
    fp.results.append(FingerprintFailure("tool_missing"))
    clock = FakeClock()
    wakeup = IdentityWakeup()
    shared = IdentityWorkerShared()
    first = make_worker(db, clock=clock, wakeup=wakeup, shared=shared, instance=0, fingerprinter=fp)
    second = make_worker(
        db, clock=clock, wakeup=wakeup, shared=shared, instance=1, fingerprinter=fp
    )

    with caplog.at_level(logging.WARNING):
        assert first.process_one().outcome == "tool_missing"
        assert second.process_one().outcome == "idle"
        wakeup.notify()
        first.run_step()
        second.run_step()
        calls_while_paused = len(fp.calls)
        clock.advance(TOOL_MISSING_RETRY_S)
        after = second.process_one()

    assert calls_while_paused == 1
    assert after.outcome == "written" and len(fp.calls) == 2
    assert len(_tool_logs(caplog, "fingerprint")) == 1


def test_a_tool_that_goes_missing_again_after_a_success_warns_again(
    db: OwnedTestDatabase, tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    add_track(db, _file(tmp_path, "a.flac"))
    add_track(db, _file(tmp_path, "b.flac", b"audio-2"))
    compute = FakeCompute()
    missing = ExactUnavailable("failed", "tool_missing")
    clock = FakeClock()
    first, second = (
        make_worker(db, compute=compute, clock=clock, shared=shared, instance=i)
        for shared in [IdentityWorkerShared()]
        for i in (0, 1)
    )

    with caplog.at_level(logging.WARNING):
        compute.results.append(missing)
        assert first.process_one().outcome == "tool_missing"
        clock.advance(TOOL_MISSING_RETRY_S)
        assert second.process_one().outcome == "written"
        compute.results.append(missing)
        assert first.process_one().outcome == "tool_missing"

    assert len(_tool_logs(caplog, "ffmpeg")) == 2


class _PoolOptions(TypedDict):
    hard_maximum: int
    base_budget: int
    stop_poll_s: NotRequired[float]


class _WorkerOptions(TypedDict, total=False):
    compute: FakeCompute
    fingerprinter: FakeFingerprinter
    wakeup: IdentityWakeup
    matching_helper: "_FakeHelper"


class _RecordingPool(WorkPool):
    """A work pool that records every request and every slot it grants, and
    checks that no request is made while the identity workers' shared lock is
    held (a slot is never waited for under that lock)."""

    def __init__(self, shared: IdentityWorkerShared, **kwargs: Unpack[_PoolOptions]) -> None:
        super().__init__(**kwargs)
        self.shared = shared
        self.asked: list[tuple[WorkLevel | Callable[[], WorkLevel | None], str, int]] = []
        self.granted: list[Slot | None] = []
        self.locked_on_entry: list[bool] = []

    def acquire(
        self,
        level: WorkLevel | Callable[[], WorkLevel | None],
        *,
        source: str,
        should_stop: Callable[[], bool],
        slots: int = 1,
        timeout_s: float | None = None,
    ) -> Slot | None:
        self.locked_on_entry.append(self.shared.lock.locked())
        self.asked.append((level, source, slots))
        slot = super().acquire(
            level, source=source, should_stop=should_stop, slots=slots, timeout_s=timeout_s
        )
        self.granted.append(slot)
        return slot


def _pooled_worker(
    db: OwnedTestDatabase, **kwargs: Unpack[_WorkerOptions]
) -> tuple[_RecordingPool, AudioIdentityWorker]:
    shared = IdentityWorkerShared()
    pool = _RecordingPool(shared, hard_maximum=4, base_budget=4)
    return pool, make_worker(db, shared=shared, pool=pool, **kwargs)


@pytest.mark.parametrize("codec, slots", [("flac", WIDE_DECODE_SLOTS), ("mp3", 1)])
def test_an_exact_step_holds_a_slot_as_wide_as_its_codec_needs(
    db: OwnedTestDatabase, tmp_path: Path, codec: str, slots: int
) -> None:
    add_track(db, _file(tmp_path, f"a.{codec}"), codec=codec)
    compute = FakeCompute()
    pool, worker = _pooled_worker(db, compute=compute)
    running = []
    compute.mid = lambda: running.append(pool.running)

    assert worker.process_one().outcome == "written"

    assert pool.asked == [(WorkLevel.MAINTENANCE, "identity", slots)]
    assert running == [slots]
    slot = pool.granted[0]
    assert compute.calls[0]["held"] is slot
    assert must(slot).released and pool.running == 0
    assert pool.locked_on_entry == [False]


def test_a_fingerprint_step_holds_one_slot(db: OwnedTestDatabase, tmp_path: Path) -> None:
    path = _file(tmp_path, "a.flac")
    add_track(
        db,
        path,
        identity={
            "exact_state": "current",
            "exact_kind": "pcm_sha256",
            "exact_digest": bytes_digest(path),
            "sample_rate_hz": 44100,
            "channels": 2,
            "bits_per_sample": 16,
            "fp_state": "pending",
            "match_state": "current",
            "generation": 2,
        },
    )
    fp = FakeFingerprinter()
    pool, worker = _pooled_worker(db, fingerprinter=fp)
    running = []
    fp.mid = lambda: running.append(pool.running)

    assert worker.process_one().outcome == "written"

    assert pool.asked == [(WorkLevel.MAINTENANCE, "identity", 1)]
    assert running == [1]
    slot = pool.granted[0]
    assert fp.calls[0]["held"] is slot
    assert must(slot).released and pool.running == 0
    assert pool.locked_on_entry == [False]


def test_a_step_that_raises_releases_its_slot(db: OwnedTestDatabase, tmp_path: Path) -> None:
    uuid_id = add_track(db, _file(tmp_path, "a.flac"))
    compute = FakeCompute()
    compute.raises.append(RuntimeError("boom"))
    pool, worker = _pooled_worker(db, compute=compute)

    worker.process_one()

    assert len(pool.granted) == 1 and must(pool.granted[0]).released
    assert pool.running == 0
    assert must(identity(db, uuid_id))["attempts"] == 1


class _VersionLookup:
    """A ``tool_versions`` stand-in that records the options of every call and
    whether their slot was still held then."""

    def __init__(self) -> None:
        self.calls: list[tuple[ToolOptions, bool]] = []

    def __call__(self, options: ToolOptions) -> str:
        self.calls.append((options, options.held is not None and not options.held.released))
        return "ffmpeg 1.0"


def _versioned_worker(
    db: OwnedTestDatabase, compute: FakeCompute
) -> tuple[_RecordingPool, _VersionLookup, AudioIdentityWorker]:
    shared = IdentityWorkerShared()
    pool = _RecordingPool(shared, hard_maximum=4, base_budget=4)
    lookup = _VersionLookup()
    worker = AudioIdentityWorker(
        db,
        wakeup=IdentityWakeup(),
        registry=FfmpegProcessRegistry(),
        clock=FakeClock(),
        compute_exact=compute,
        tool_versions=lookup,
        **worker_args(shared=shared, pool=pool),
    )
    return pool, lookup, worker


def test_inside_a_step_the_version_lookup_gets_the_steps_slot(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    uuid_id = add_track(db, _file(tmp_path, "a.flac"))
    pool, lookup, worker = _versioned_worker(db, FakeCompute())

    assert worker.process_one().outcome == "written"

    assert [(options.held, held) for options, held in lookup.calls] == [(pool.granted[0], True)]
    assert must(identity(db, uuid_id))["tool_versions"] == "ffmpeg 1.0"


@pytest.mark.parametrize("cached", [None, "ffmpeg 9.9"])
def test_a_write_outside_a_slot_reads_the_cache_and_starts_no_process(
    db: OwnedTestDatabase, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, cached: str | None
) -> None:
    uuid_id = add_track(db, _file(tmp_path, "a.flac"))
    monkeypatch.setattr(audio_identity, "_tool_versions_cache", cached)
    started = []
    monkeypatch.setattr(audio_identity, "run_capture", lambda *a, **k: started.append(a))
    compute = FakeCompute()
    compute.raises.append(
        RuntimeError("boom")
    )  # the attempt is recorded after the slot is released
    pool, lookup, worker = _versioned_worker(db, compute)

    worker.process_one()

    row = must(identity(db, uuid_id))
    assert row["attempts"] == 1
    assert row["tool_versions"] == cached
    assert lookup.calls == [] and started == []
    assert must(pool.granted[0]).released


# --- the match step and the matcher token -------------------------------------------------


class _RecordingToken(MatcherToken):
    """A matcher token that records its holder, every ``try_take`` and every
    entry into ``wait_free``. Its condition is spied on: ``waited`` is set at
    the token's real wait, and ``wake_all`` wakes a waiter there."""

    def __init__(self) -> None:
        super().__init__(stop_poll_s=0.01)
        self._cond = PoolConditionSpy(self._cond)
        self.waited = self._cond.entered
        self.holder = None
        self.tried = []
        self.waiting = threading.Event()

    def take(self, should_stop: Callable[[], bool]) -> bool:
        taken = super().take(should_stop)
        if taken:
            self.holder = threading.current_thread()
        return taken

    def try_take(self) -> bool:
        taken = super().try_take()
        self.tried.append(taken)
        if taken:
            self.holder = threading.current_thread()
        return taken

    def release(self) -> None:
        self.holder = None
        super().release()

    def wait_free(self, *, should_stop: Callable[[], bool]) -> bool:
        self.waiting.set()
        return super().wait_free(should_stop=should_stop)

    def wake_all(self) -> None:
        self._cond.wake_all()


class _TokenPool(_RecordingPool):
    """A recording pool whose token records, which runs ``on_acquire`` once at
    the first request, and which records whether the asking thread holds the
    token (a slot is never waited for under the token)."""

    def __init__(self, shared: IdentityWorkerShared, **kwargs: Unpack[_PoolOptions]) -> None:
        super().__init__(shared, **kwargs)
        self.matcher_token = _RecordingToken()
        self.on_acquire: Callable[[], object] | None = None
        self.token_held_on_entry = []

    def acquire(
        self,
        level: WorkLevel | Callable[[], WorkLevel | None],
        *,
        source: str,
        should_stop: Callable[[], bool],
        slots: int = 1,
        timeout_s: float | None = None,
    ) -> Slot | None:
        self.token_held_on_entry.append(self.matcher_token.holder is threading.current_thread())
        if self.on_acquire is not None:
            hook, self.on_acquire = self.on_acquire, None
            hook()
        return super().acquire(
            level, source=source, should_stop=should_stop, slots=slots, timeout_s=timeout_s
        )


def _match_only(db: OwnedTestDatabase, tmp_path: Path, name: str = "m.flac") -> str:
    path = _file(tmp_path, name, name.encode())
    return add_track(
        db,
        path,
        identity={
            "exact_state": "current",
            "exact_kind": "pcm_sha256",
            "exact_digest": bytes_digest(path),
            "sample_rate_hz": 44100,
            "channels": 2,
            "bits_per_sample": 16,
            "fp_state": "unavailable",
            "match_state": "pending",
            "generation": 2,
        },
    )


def _token_worker(
    db: OwnedTestDatabase,
    *,
    budget: int = 4,
    hard_maximum: int = 4,
    **kwargs: Unpack[_WorkerOptions],
) -> tuple[_TokenPool, AudioIdentityWorker, list[object]]:
    shared = IdentityWorkerShared()
    pool = _TokenPool(shared, hard_maximum=hard_maximum, base_budget=budget)
    worker = make_worker(db, shared=shared, pool=pool, **kwargs)
    picks: list[object] = []
    pick: Callable[..., str | None] = db.next_identity_work

    def counted(*args: object, **kw: object) -> str | None:
        picks.append(kw.get("layers", ("exact", "fingerprint", "match")))
        return pick(*args, **kw)

    db.next_identity_work = counted
    return pool, worker, picks


def _stored(db: OwnedTestDatabase, uuid_id: str) -> threading.Event:
    """An event set once the database's real ``store_duplicate_candidates`` has
    written ``uuid_id``'s pairs."""
    stored = threading.Event()
    store: Callable[..., bool] = db.store_duplicate_candidates

    def recording(subject: str, *args: object, **kwargs: object) -> bool:
        written = store(subject, *args, **kwargs)
        if written and subject == uuid_id:
            stored.set()
        return written

    db.store_duplicate_candidates = recording
    return stored


def _stop_at_the_pool(worker: AudioIdentityWorker, spy: PoolConditionSpy, pool: _TokenPool) -> bool:
    """Stop a worker waiting at the pool's wait: the stop and one wake, with
    the pool still open and at budget zero. True once the worker has ended."""
    worker.request_stop()
    spy.wake_all()
    joined = worker.join(10)
    assert pool.snapshot().budget == 0 and not pool._closed
    return joined


def test_with_the_token_taken_a_match_step_gives_back_its_slot_and_hashes_instead(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    match_id = _match_only(db, tmp_path)
    compute = FakeCompute()
    pool, worker, picks = _token_worker(db, compute=compute)
    hashed = []
    # The hash becomes pending once the match row is picked, so the match is tried first.
    pool.on_acquire = lambda: hashed.append(add_track(db, _file(tmp_path, "h.flac")))
    assert on_own_thread(pool.matcher_token.try_take)  # the test holds the token

    result = worker.process_one()

    assert result.outcome == "written" and result.uuid_id == hashed[0]
    assert must(identity(db, hashed[0]))["exact_state"] == "current"
    assert must(identity(db, match_id))["match_state"] == "pending"
    assert pool.asked == [
        (WorkLevel.MAINTENANCE, "identity", 1),
        (WorkLevel.MAINTENANCE, "identity", WIDE_DECODE_SLOTS),
    ]
    assert all(must(slot).released for slot in pool.granted) and pool.running == 0
    assert pool.matcher_token.tried == [True, False]
    assert picks[1] == ("exact", "fingerprint")
    assert worker.shared.in_flight == set()


def test_with_only_matches_pending_the_worker_waits_for_the_token_holding_nothing(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    match_id = _match_only(db, tmp_path)
    pool, worker, picks = _token_worker(db)
    token = pool.matcher_token
    stored = _stored(db, match_id)
    assert token.try_take()
    worker.start()
    try:
        assert token.waiting.wait(10)
        assert pool.running == 0
        assert token.waited.wait(10)  # it waits in wait_free, at the token's own wait
        assert len(picks) == 2 and picks[1] == ("exact", "fingerprint")
        assert must(identity(db, match_id))["match_state"] == "pending"

        token.release()

        assert stored.wait(10)
        assert must(identity(db, match_id))["match_state"] == "current"
    finally:
        worker.request_stop()
        token.wake_all()
        assert worker.stop()
    assert pool.token_held_on_entry == [False] * len(pool.token_held_on_entry)
    assert pool.running == 0 and token.holder is None


def test_at_budget_zero_no_match_step_starts(db: OwnedTestDatabase, tmp_path: Path) -> None:
    match_id = _match_only(db, tmp_path)
    pool, worker, _picks = _token_worker(db, budget=0)
    spy = spy_pool_condition(pool)
    worker.start()
    try:
        assert spy.entered.wait(10)
        assert pool.snapshot().waiting.get((WorkLevel.MAINTENANCE, "identity"), 0) == 1
        assert pool.matcher_token.tried == []
        assert must(identity(db, match_id))["match_state"] == "pending"
        assert _stop_at_the_pool(worker, spy, pool)
    finally:
        pool.close()
        assert worker.stop()
    assert pool.matcher_token.tried == []
    assert must(identity(db, match_id))["match_state"] == "pending"


def test_a_stop_while_waiting_for_the_token_ends_the_worker(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    match_id = _match_only(db, tmp_path)
    pool, worker, _picks = _token_worker(db)
    token = pool.matcher_token
    assert token.try_take()
    worker.start()
    try:
        assert token.waiting.wait(10)
        assert token.waited.wait(10)

        worker.request_stop()
        token.wake_all()  # the test still holds the token
        assert worker.join(10)
    finally:
        worker.request_stop()
        token.wake_all()
        assert worker.stop()

    assert must(identity(db, match_id))["match_state"] == "pending"
    assert token.holder is threading.current_thread()
    assert pool.running == 0


def test_on_one_core_a_checker_and_a_match_step_both_finish(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    match_id = _match_only(db, tmp_path)
    pool, worker, _picks = _token_worker(db, budget=1, hard_maximum=1)
    token = pool.matcher_token
    spy = spy_pool_condition(pool)
    stored = _stored(db, match_id)
    token_taken = threading.Event()
    checker_done = threading.Event()
    stop = threading.Event()

    def checker() -> None:
        # As the checker does: its slot first, then the token, both held while
        # the identity request waits for a slot.
        slot = must(pool.acquire(WorkLevel.BULK, source="upload_check", should_stop=stop.is_set))
        assert token.take(stop.is_set)
        token_taken.set()
        spy.entered.wait(10)
        token.release()
        slot.release(finished=True)
        checker_done.set()

    thread = threading.Thread(target=checker, daemon=True)
    thread.start()
    try:
        assert token_taken.wait(10)
        worker.start()
        assert checker_done.wait(10)
        assert stored.wait(10)
        assert must(identity(db, match_id))["match_state"] == "current"
    finally:
        stop.set()
        worker.request_stop()
        spy.wake_all()
        token.wake_all()
        assert worker.stop()
        spy.entered.set()
        thread.join(10)
    identity_entries = pool.token_held_on_entry[1:]  # the checker's own request comes first
    assert identity_entries and not any(identity_entries)
    assert pool.running == 0


# --- On one core: one identity instance, and a wide hash under endless bulk work ---


def _never() -> bool:
    return False


class _StillDueArgs(TypedDict):
    uuid_id: str
    owner_id: int
    kind: str


def _bulk_waiters(pool: WorkPool, count: int) -> list[work_pool_mod._Request]:
    """Put ``count`` waiting bulk requests in the pool's queue without a thread
    for each; the pool grants them in its own evaluations."""
    with pool._cond:
        queue = pool._queues[WorkLevel.BULK]["upload_check"]
        added = []
        for _ in range(count):
            pool._seq += 1
            request = work_pool_mod._Request(WorkLevel.BULK, None, "upload_check", 1, pool._seq)
            queue.append(request)
            added.append(request)
    return added


def _bulk_holding(bulk: list[work_pool_mod._Request]) -> list[work_pool_mod._Request]:
    return [request for request in bulk if request.slot is not None and not request.slot.released]


def test_at_one_slot_there_is_one_identity_instance_and_its_step_hands_the_slot_on(
    configure_app: ConfigureApp,
    db: OwnedTestDatabase,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setattr(audio_identity, "_tool_versions_cache", "ffmpeg test")
    env = {"ENABLE_IDENTITY_WORKER": "true", "WORK_POOL_MAX_SLOTS": "1"}
    with TestClient(configure_app(env=env, encoders=()).app) as c:
        hard_maximum = c.app.state.work_pool.hard_maximum
        instances = len(c.app.state.identity_worker)
    assert (hard_maximum, instances) == (1, 1)

    add_track(db, _file(tmp_path, "a.mp3"), codec="mp3")
    compute = FakeCompute()
    shared = IdentityWorkerShared()
    pool = _RecordingPool(shared, hard_maximum=1, base_budget=1, stop_poll_s=0.01)
    spy = spy_pool_condition(pool)
    worker = make_worker(db, compute=compute, shared=shared, pool=pool)
    order = []
    stop = threading.Event()
    bulk = {}
    assigned = threading.Event()

    def bulk_job() -> None:
        slot = pool.acquire(WorkLevel.BULK, source="upload_check", should_stop=stop.is_set)
        bulk["slot"] = slot
        assigned.set()
        if slot is not None:
            order.append("bulk")

    thread = threading.Thread(target=bulk_job, daemon=True)
    during = {}

    def mid() -> None:
        order.append("identity")
        thread.start()
        during["waiting"] = spy.entered.wait(10) and (
            pool.snapshot().waiting.get((WorkLevel.BULK, "upload_check"), 0) == 1
        )
        during["running"] = pool.running
        during["bulk"] = bulk.get("slot")

    compute.mid = mid
    try:
        assert worker.process_one().outcome == "written"
        assert assigned.wait(10)
    finally:
        stop.set()
        spy.wake_all()
        thread.join(10)

    assert during == {"waiting": True, "running": 1, "bulk": None}
    assert pool.asked == [
        (WorkLevel.MAINTENANCE, "identity", 1),
        (WorkLevel.BULK, "upload_check", 1),
    ]
    assert order == ["identity", "bulk"]
    assert must(pool.granted[0]).released
    assert pool.running == 1 and not bulk["slot"].released
    bulk["slot"].release()


def test_on_one_core_a_wide_hash_runs_alone_through_the_ageing_turn_under_endless_bulk_work(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    uuid_id = add_track(db, _file(tmp_path, "a.flac"), codec="flac")
    compute = FakeCompute()
    shared = IdentityWorkerShared()
    clock = FakeClock(0.0)
    pool = WorkPool(hard_maximum=1, base_budget=1, clock=clock, stop_poll_s=0.01)
    spy = spy_pool_condition(pool)
    worker = make_worker(db, compute=compute, shared=shared, pool=pool)
    holder = pool.acquire(WorkLevel.BULK, source="import_folder", should_stop=_never)
    bulk = _bulk_waiters(pool, 4)
    order = []
    during = {}

    hashing, finish = threading.Event(), threading.Event()

    def mid() -> None:
        # The hash holds its slot until the test has looked at the pool.
        during["running"] = pool.running
        during["bulk"] = len(_bulk_holding(bulk)) + (0 if must(holder).released else 1)
        hashing.set()
        finish.wait(10)

    compute.mid = mid
    results = []
    thread = threading.Thread(target=lambda: results.append(worker.process_one()), daemon=True)

    def next_grant() -> str:
        """End the bulk job that holds the slot, with another bulk request
        already waiting, so bulk work never leaves a gap; the name granted next."""
        bulk.extend(_bulk_waiters(pool, 1))
        held = _bulk_holding(bulk)
        (must(held[0].slot if held else holder)).release(finished=True)
        if _bulk_holding(bulk):
            order.append("B")
            return "B"
        order.append("M")
        return "M"

    thread.start()
    try:
        assert spy.entered.wait(10)
        assert pool.snapshot().waiting.get((WorkLevel.MAINTENANCE, "identity"), 0) == 1
        for _ in range(4):
            next_grant()
        clock.advance(work_pool_mod.AGEING_S - 1)
        for _ in range(4):
            next_grant()
        assert compute.calls == []
        clock.advance(1)
        next_grant()  # the turn is due at once
        assert order == ["B"] * 8 + ["M"]
        assert hashing.wait(10)
        assert during == {"running": WIDE_DECODE_SLOTS, "bulk": 0}
        assert _bulk_holding(bulk) == [] and pool.running == WIDE_DECODE_SLOTS
        finish.set()
        thread.join(10)
        assert not thread.is_alive()
        assert [r.outcome for r in results] == ["written"]
        assert must(identity(db, uuid_id))["exact_state"] == "current"
        # The hash's release goes on with bulk work at once.
        assert len(_bulk_holding(bulk)) == 1 and pool.running == 1
    finally:
        finish.set()
        pool.close()
        thread.join(10)


def test_a_track_edited_while_its_step_waits_for_a_slot_is_not_hashed_and_the_next_one_is(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    from tests.identity_worker_fixtures import add_journal

    edited = add_track(db, _file(tmp_path, "a.flac"), identity={"attempts": 1})
    untouched = add_track(db, _file(tmp_path, "b.flac", b"audio-2"))
    compute = FakeCompute()
    shared = IdentityWorkerShared()
    pool = _RecordingPool(shared, hard_maximum=4, base_budget=0)
    spy = spy_pool_condition(pool)
    worker = make_worker(db, shared=shared, pool=pool, compute=compute)
    results = []
    step = threading.Thread(target=lambda: results.append(worker.process_one()))
    step.start()
    try:
        assert spy.entered.wait(10)
        assert pool.snapshot().waiting.get((WorkLevel.MAINTENANCE, "identity"), 0) == 1
        assert shared.in_flight == {edited}
        add_journal(db, edited)
    finally:
        pool.set_budget(4)
        step.join(10)
        if step.is_alive():
            pool.close()
            step.join(10)
    assert not step.is_alive()

    assert results[0].uuid_id == edited and results[0].outcome == "discarded"
    assert compute.calls == []
    assert must(identity(db, edited))["attempts"] == 1
    assert must(identity(db, edited))["exact_state"] == "pending"
    assert must(pool.granted[0]).released and pool.running == 0
    assert pool.snapshot().finished.get("identity", 0) == 0
    assert shared.in_flight == set()

    result = worker.process_one()

    assert result.outcome == "written" and result.uuid_id == untouched
    assert len(compute.calls) == 1
    assert must(identity(db, untouched))["exact_state"] == "current"


def _still_due_raises_once(db: OwnedTestDatabase) -> list[str]:
    """The still-due read raises a busy error once, then answers as before."""

    calls = []
    read = db.identity_work_still_due

    def still_due(**kw: Unpack[_StillDueArgs]) -> bool:
        calls.append(kw["kind"])
        if len(calls) == 1:
            raise sqlite_error("database is locked")
        return read(**kw)

    db.identity_work_still_due = still_due
    return calls


@pytest.mark.parametrize(
    "kind, codec, hard_maximum", [("exact", "mp3", 1), ("exact", "flac", 4), ("match", "flac", 1)]
)
def test_a_still_due_read_that_raises_leaves_no_slot_and_no_token_taken(
    db: OwnedTestDatabase,
    tmp_path: Path,
    kind: str,
    codec: str,
    hard_maximum: int,
) -> None:
    if kind == "match":
        uuid_id = _match_only(db, tmp_path)
    else:
        uuid_id = add_track(db, _file(tmp_path, f"a.{codec}"), codec=codec)
    attempts = must(identity(db, uuid_id))["attempts"]
    compute = FakeCompute()
    pool = WorkPool(hard_maximum=hard_maximum, base_budget=hard_maximum, stop_poll_s=0.01)
    worker = make_worker(db, compute=compute, shared=IdentityWorkerShared(), pool=pool)
    calls = _still_due_raises_once(db)

    result = worker.process_one()

    assert calls == [kind]
    assert result.outcome == "busy" and result.uuid_id == uuid_id
    assert pool.running == 0
    assert pool.snapshot().finished.get("identity", 0) == 0
    assert pool.matcher_token.try_take()
    pool.matcher_token.release()
    bulk = pool.acquire(WorkLevel.BULK, source="upload_check", should_stop=_never, timeout_s=1.0)
    assert bulk is not None
    bulk.release()
    assert must(identity(db, uuid_id))["attempts"] == attempts
    assert compute.calls == []
    assert worker.shared.in_flight == set()

    result = worker.process_one()

    assert result.uuid_id == uuid_id
    assert result.outcome == ("matched" if kind == "match" else "written")
    if kind == "match":
        assert must(identity(db, uuid_id))["match_state"] == "current"
    else:
        assert must(identity(db, uuid_id))["exact_state"] == "current"
    assert pool.running == 0
    assert pool.matcher_token.try_take()
    pool.matcher_token.release()


# --- the match step compares prints in the helper process -------------------------------------


class _MatchRequest(TypedDict):
    owner_id: int
    subject_print: FingerprintIdentity
    params: MatcherParams
    exclude: frozenset[str]
    staged: str | None
    include_waiting: bool


class _FakeHelper:
    """A helper whose requests are recorded and either answer or raise.
    ``answers``, when given, receives the recorded request and gives the answer."""

    def __init__(
        self,
        raises: Exception | None = None,
        *,
        answers: Callable[[_MatchRequest], list[DuplicateMatch]] | None = None,
    ) -> None:
        self.raises = raises
        self.answers = answers
        self.requests: list[_MatchRequest] = []

    def match(self, **request: Unpack[_MatchRequest]) -> list[DuplicateMatch]:
        self.requests.append(request)
        if self.raises is not None:
            raise self.raises
        if self.answers is not None:
            return self.answers(request)
        return []


def _print_pair(db: OwnedTestDatabase, tmp_path: Path) -> tuple[str, str]:
    music = tmp_path / "music"
    music.mkdir()
    return printed(db, music, "x"), printed(db, music, "y")


def test_a_match_step_with_a_helper_compares_the_prints_in_the_helper_not_in_the_server(
    db: OwnedTestDatabase, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    pin_matcher_settings(monkeypatch)
    x, y = _print_pair(db, tmp_path)
    pool = WorkPool(hard_maximum=1, base_budget=1)

    def answer(request: _MatchRequest) -> list[DuplicateMatch]:
        # The helper's answer for the subject: the other print, a strong match.
        [subject] = request["exclude"]
        other = y if subject == x else x
        return [DuplicateMatch(TrackRef(other), "fingerprint", "strong", 1.0)]

    helper = _FakeHelper(answers=answer)

    def refuse(*args: object, **kwargs: object) -> NoReturn:
        raise AssertionError("a print was compared in the server process")

    monkeypatch.setattr(duplicate_detection, "compare_fingerprints", refuse)
    worker = make_worker(db, pool=pool, matching_helper=helper)
    for _ in range(10):
        if worker.process_one().outcome == "idle":
            break
    else:
        raise AssertionError("the worker did not reach idle in ten steps")

    assert sorted(next(iter(r["exclude"])) for r in helper.requests) == sorted([x, y])
    assert all(r["owner_id"] == db.owner_id for r in helper.requests)
    assert all(r["subject_print"].state == "current" for r in helper.requests)
    assert [r["include_waiting"] for r in helper.requests] == [False, False]
    [row] = stored_pairs(db).values()
    assert {row["uuid_a"], row["uuid_b"]} == {x, y}
    assert (row["kind"], row["band_rank"]) == ("fingerprint", 1)
    assert must(identity(db, x))["match_state"] == must(identity(db, y))["match_state"] == "current"


def test_a_request_the_helper_cannot_serve_sets_the_row_aside_and_records_no_attempt(
    db: OwnedTestDatabase, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    pin_matcher_settings(monkeypatch)
    x, y = _print_pair(db, tmp_path)
    helper = _FakeHelper(raises=MatchingUnavailable("the matching helper is not running"))
    worker = make_worker(db, matching_helper=helper)
    before = {u: must(identity(db, u))["attempts"] for u in (x, y)}

    result = worker.process_one()

    assert result.outcome == "error" and result.uuid_id in (x, y)
    assert len(helper.requests) == 1
    assert helper.requests[0]["subject_print"].state == "current"
    assert helper.requests[0]["exclude"] == frozenset({result.uuid_id})
    assert helper.requests[0]["staged"] is None
    assert result.uuid_id in worker.shared.deferred
    assert {u: must(identity(db, u))["attempts"] for u in (x, y)} == before
    assert must(identity(db, result.uuid_id))["match_state"] == "pending"
    assert stored_pairs(db) == {}
    assert must(worker.pool).running == 0 and worker.shared.in_flight == set()
    assert must(worker.pool).matcher_token.try_take()
    must(worker.pool).matcher_token.release()


def test_a_busy_database_in_the_helper_is_a_busy_step_and_sets_no_row_aside(
    db: OwnedTestDatabase, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    pin_matcher_settings(monkeypatch)
    x, y = _print_pair(db, tmp_path)
    helper = _FakeHelper(raises=sqlite_error("database is locked"))
    worker = make_worker(db, matching_helper=helper)

    result = worker.process_one()

    assert result.outcome == "busy" and result.uuid_id in (x, y)
    assert worker.shared.deferred == {}
    assert must(identity(db, result.uuid_id))["match_state"] == "pending"
    assert stored_pairs(db) == {}
    assert must(worker.pool).running == 0 and worker.shared.in_flight == set()


# Reason: the test name alone is over the line limit
def test_a_match_that_raised_releases_its_slot_unfinished_and_one_that_returned_releases_it_finished(  # noqa: E501
    db: OwnedTestDatabase, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    pin_matcher_settings(monkeypatch)
    _print_pair(db, tmp_path)
    pool = WorkPool(hard_maximum=1, base_budget=1)
    worker = make_worker(
        db, pool=pool, matching_helper=_FakeHelper(raises=MatchingUnavailable("down"))
    )

    assert worker.process_one().outcome == "error"
    assert pool.snapshot().finished.get("identity", 0) == 0

    worker._matching_helper = _FakeHelper()
    assert worker.process_one().outcome != "error"
    assert pool.snapshot().finished.get("identity", 0) == 1


def test_ten_rows_set_aside_for_a_missing_helper_log_no_warning_and_no_uuid(
    db: OwnedTestDatabase,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
) -> None:
    from app.services.identity_worker import BACKOFF_S

    pin_matcher_settings(monkeypatch)
    music = tmp_path / "music"
    music.mkdir()
    rows = [printed(db, music, f"r{i}") for i in range(10)]
    before = {u: must(identity(db, u))["attempts"] for u in rows}
    helper = _FakeHelper(raises=MatchingUnavailable("the matching helper is not running"))
    clock = FakeClock()
    worker = make_worker(db, clock=clock, matching_helper=helper)

    with caplog.at_level(logging.DEBUG, logger="app.services.identity_worker"):
        results = [worker.process_one() for _ in range(10)]
        idle = worker.process_one()

    assert sorted(r.uuid_id for r in results) == sorted(rows)
    assert idle.outcome == "idle"
    assert len(helper.requests) == 10
    lines = [r for r in caplog.records if r.name == "app.services.identity_worker"]
    assert [r for r in lines if r.levelno >= logging.WARNING] == []
    assert not any(u in r.getMessage() for r in lines for u in rows)
    assert [r.getMessage() for r in lines] == [
        "audio identity worker: the matching helper is not available; retrying later"
    ] * 10
    assert {u: must(identity(db, u))["attempts"] for u in rows} == before
    assert all(must(identity(db, u))["match_state"] == "pending" for u in rows)
    assert stored_pairs(db) == {}

    clock.advance(BACKOFF_S[0])
    again = worker.process_one()
    assert again.uuid_id in rows
    assert len(helper.requests) == 11


def test_at_budget_zero_the_helper_is_never_asked(
    db: OwnedTestDatabase, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    pin_matcher_settings(monkeypatch)
    _print_pair(db, tmp_path)
    helper = _FakeHelper()
    pool, worker, _picks = _token_worker(db, budget=0, matching_helper=helper)
    spy = spy_pool_condition(pool)
    worker.start()
    try:
        assert spy.entered.wait(10)
        assert pool.snapshot().waiting.get((WorkLevel.MAINTENANCE, "identity"), 0) == 1
        assert _stop_at_the_pool(worker, spy, pool)
    finally:
        pool.close()
        assert worker.stop()
    assert helper.requests == [] and pool.matcher_token.tried == []


def test_every_identity_worker_the_app_builds_holds_the_matching_helper(
    open_app_client: OpenAppClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(audio_identity, "_tool_versions_cache", "ffmpeg test")
    with open_app_client(env={"ENABLE_IDENTITY_WORKER": "true"}, encoders=()) as client:
        helper = client.app.state.matching_helper
        workers = client.app.state.identity_worker
        assert helper is not None and workers
        assert all(w._matching_helper is helper for w in workers)


def test_the_pools_tick_does_not_end_the_identity_workers_idle_wait_but_a_writers_wakeup_does(
    db: OwnedTestDatabase,
) -> None:
    wakeup = IdentityWakeup()
    pool, worker = _pooled_worker(db, wakeup=wakeup)

    worker.on_tick()
    pool.tick()  # the pool's clock reaches every registered worker
    assert wakeup.wait(0) is False

    wakeup.notify()  # what a writer does after its commit
    assert wakeup.wait(0) is True
    worker.wake()
    assert wakeup.wait(0) is True


def test_the_match_step_asks_the_helper_for_library_prints_only(
    db: OwnedTestDatabase, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    # Waiting upload prints are never stored as a track's duplicate pair, so
    # the identity worker does not ask the helper to read or compare them.
    pin_matcher_settings(monkeypatch)
    _print_pair(db, tmp_path)
    helper = _FakeHelper()
    worker = make_worker(db, matching_helper=helper)

    worker.process_one()

    assert len(helper.requests) == 1
    assert helper.requests[0]["include_waiting"] is False
    assert helper.requests[0]["staged"] is None
