"""Several upload checkers on the work pool: each takes a slot first and claims
an item at the slot's level; the app runs ``max(2, hard maximum)`` of them on
one shared source level and one shared ``UserTurns``.

No sleeps: a thread test waits on an event (bounded)."""

import sqlite3
import threading
from collections.abc import Callable, Iterator
from pathlib import Path
from typing import NoReturn, Protocol, TypedDict, Unpack

import pytest
from fastapi.testclient import TestClient

from app.core.auto_import import AutoImportDecision
from app.core.job_runtime import CancelTokens
from app.database.database import Database
from app.services import upload_validation
from app.services.audio_identity import AudioIdentity
from app.services.duplicate_detection import DuplicateMatch
from app.services.upload_errors import probe_timeout
from app.services.upload_validation import UploadValidationWorker, validation_token_key
from app.services.work_pool import (
    BUSY_RETRY_S,
    WIDE_DECODE_SLOTS,
    MatcherToken,
    Slot,
    SourceLevel,
    UserTurns,
    WorkLevel,
    WorkPool,
)
from tests.conftest import ConfigureApp, acquire_on_own_thread, on_own_thread
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_worker_fixtures import sql
from tests.rows import must
from tests.sqlite_helpers import sqlite_error
from tests.upload_validation_fixtures import (
    BOOT,
    DEAD_BOOT,
    FINGERPRINTER,
    CheckPool,
    FakeCompute,
    FakeProbe,
    ProbeKwargs,
    StageOptions,
    detected,
    item_row,
    make_worker,
    stage_item,
)

WAIT_S = 10  # an upper bound only; every wait ends on an event


@pytest.fixture
def root(uploads_root: Path) -> Path:
    return uploads_root


class _PoolOptions(TypedDict, total=False):
    hard_maximum: int
    budget: int | None
    boot_id: str
    query: Callable[[], WorkLevel | None] | None


class _WorkerRig(Protocol):
    _wait: Callable[[float | None], None]
    _probe: FakeProbe
    _tokens: CancelTokens
    _stop_hit_step: bool


class _MakePool(Protocol):
    def __call__(self, db: Database, **kwargs: Unpack[_PoolOptions]) -> CheckPool: ...


@pytest.fixture
def pools() -> Iterator[_MakePool]:
    made: list[CheckPool] = []

    def build(db: Database, **kwargs: Unpack[_PoolOptions]) -> CheckPool:
        setup = CheckPool(db, **kwargs)
        made.append(setup)
        return setup

    yield build
    for setup in made:
        setup.close()


def stage_bulk(db: OwnedTestDatabase, root: Path, **kwargs: Unpack[StageOptions]) -> dict:
    staged = stage_item(db, root, **kwargs)
    sql(
        db,
        "UPDATE upload_batches SET auto_import = 1 WHERE owner_id = ? AND batch_uuid = ?",
        (staged["owner_id"], staged["batch_uuid"]),
    )
    sql(
        db,
        "UPDATE upload_items SET auto_import = 1 WHERE owner_id = ? AND item_uuid = ?",
        (staged["owner_id"], staged["item_uuid"]),
    )
    return staged


class Finished:
    """Wraps ``finish_upload_validation``: sets ``all_done`` once ``count`` checks finished."""

    def __init__(self, db: OwnedTestDatabase, count: int) -> None:
        self._real: Callable[..., bool | AutoImportDecision | None] = db.finish_upload_validation
        self._count = count
        self._lock = threading.Lock()
        self.done = 0
        self.all_done = threading.Event()
        db.finish_upload_validation = self

    def __call__(self, **kwargs: object) -> bool | AutoImportDecision | None:
        try:
            return self._real(**kwargs)
        finally:
            with self._lock:
                self.done += 1
                if self.done >= self._count:
                    self.all_done.set()


class RecordingLevel(SourceLevel):
    """A source level that records the slots held at every refresh."""

    def __init__(
        self,
        source: str,
        query: Callable[[], WorkLevel | None],
        *,
        pool: WorkPool,
        wake: Callable[[], object],
    ) -> None:
        super().__init__(source, query, pool=pool, wake=wake)
        self.running_at_refresh: list[int] = []

    def refresh(self) -> None:
        self.running_at_refresh.append(self._pool.running)
        super().refresh()


def claims_of(db: OwnedTestDatabase) -> list[str | None]:
    """Records the level of every claim, then claims for real."""
    real: Callable[..., dict | None] = db.claim_upload_validation
    levels: list[str | None] = []

    def claim(*, level: str | None = None, **kwargs: object) -> dict | None:
        levels.append(level)
        return real(level=level, **kwargs)

    db.claim_upload_validation = claim
    return levels


# ── the constructor ──────────────────────────────────────────────────────


def test_a_pooled_checker_needs_the_shared_sources_and_turns(
    db: OwnedTestDatabase, root: Path, pools: _MakePool
) -> None:
    setup = pools(db)

    with pytest.raises(ValueError):
        make_worker(db, root, pool=setup.pool, turns=setup.turns)
    with pytest.raises(ValueError):
        make_worker(db, root, pool=setup.pool, sources=setup.sources)


def test_two_instances_have_distinct_job_ids(
    db: OwnedTestDatabase, root: Path, pools: _MakePool
) -> None:
    setup = pools(db)
    probe = FakeProbe()
    first, second = (setup.worker(db, root, probe=probe) for _ in range(2))
    stage_item(db, root)
    stage_item(db, root)

    assert first.job_id(1) != second.job_id(1)
    first.process_one()
    second.process_one()

    [one, two] = probe.calls
    assert one["job_id"] != two["job_id"]


# ── one step ─────────────────────────────────────────────────────────────


def test_a_stopping_worker_releases_its_slot_without_claiming(
    db: OwnedTestDatabase, root: Path, pools: _MakePool
) -> None:
    setup = pools(db)
    staged = stage_item(db, root)
    setup.level.refresh()
    levels = claims_of(db)
    worker = setup.worker(db, root)

    worker.request_stop()
    worker.run_step()

    assert levels == []
    assert setup.pool.running == 0
    row = item_row(db, staged)
    assert (row["state"], row["lease_boot_id"]) == ("validating", None)


def test_an_interactive_slot_whose_claim_finds_nothing_is_never_used_for_a_bulk_item(
    db: OwnedTestDatabase, root: Path, pools: _MakePool
) -> None:
    answers = iter([WorkLevel.INTERACTIVE])
    setup = pools(db, query=lambda: next(answers, None) or setup.database_level())
    staged = stage_bulk(db, root)
    setup.level.refresh()
    assert setup.level.current() is WorkLevel.INTERACTIVE
    levels = claims_of(db)
    worker = setup.worker(db, root)

    worker.run_step()

    assert levels == ["interactive"]
    assert setup.pool.running == 0
    row = item_row(db, staged)
    assert (row["state"], row["lease_boot_id"]) == ("validating", None)
    assert setup.level.current() is WorkLevel.BULK  # the level was read again

    worker.run_step()

    assert levels == ["interactive", "bulk"]
    assert item_row(db, staged)["state"] == "committing"


def test_a_finish_releases_the_slot_as_finished_then_refreshes_the_source(
    db: OwnedTestDatabase, root: Path, pools: _MakePool
) -> None:
    setup = pools(db)
    level = RecordingLevel(
        "upload_check",
        setup.database_level,
        pool=setup.pool,
        wake=lambda: [w.wake() for w in setup.workers],
    )
    setup.sources["upload_check"] = level
    staged = stage_item(db, root)
    level.refresh()
    worker = setup.worker(db, root)

    worker.run_step()

    assert item_row(db, staged)["state"] == "review_ready"
    assert setup.pool.snapshot().finished.get("upload_check") == 1
    assert level.running_at_refresh == [0, 0]  # the start's refresh, then the checker's own
    assert level.current() is None


# ── several threads ──────────────────────────────────────────────────────


class GatedProbe(FakeProbe):
    """Counts the probes running at once; each waits for ``parties`` probes to run together."""

    def __init__(self, parties: int) -> None:
        super().__init__()
        self._lock = threading.Lock()
        self.active = 0
        self.most = 0
        self.barrier = threading.Barrier(parties, timeout=WAIT_S)

    def __call__(self, path: Path, **kwargs: Unpack[ProbeKwargs]) -> dict:
        with self._lock:
            self.active += 1
            self.most = max(self.most, self.active)
        try:
            self.barrier.wait()
            return super().__call__(path, **kwargs)
        finally:
            with self._lock:
                self.active -= 1


def test_never_more_slots_held_than_the_budget_across_instances(
    db: OwnedTestDatabase, root: Path, pools: _MakePool
) -> None:
    setup = pools(db, hard_maximum=4, budget=2)
    staged = [stage_bulk(db, root, content=f"audio-{n}".encode()) for n in range(6)]
    finished = Finished(db, len(staged))
    probe = GatedProbe(parties=2)
    workers = [setup.worker(db, root, probe=probe, idle_poll_s=60) for _ in range(4)]
    setup.level.refresh()

    for worker in workers:
        worker.start()
    assert finished.all_done.wait(WAIT_S)

    assert probe.most == 2
    assert [item_row(db, s)["state"] for s in staged] == ["committing"] * 6


class OneCoreProbe(FakeProbe):
    """Bulk files are FLAC (a wide decode), the others lossy; counts the bulk
    checks inside their probe or decode at once."""

    def __init__(self, bulk: set[Path]) -> None:
        super().__init__(detected("flac"))
        self._bulk = bulk
        self._lossy = detected("mp3", mime="audio/mpeg", container="mp3")
        self._lock = threading.Lock()
        self.background = 0
        self.most_background = 0

    def __call__(self, path: Path, **kwargs: Unpack[ProbeKwargs]) -> dict:
        if Path(path) not in self._bulk:
            return self._lossy
        with self._lock:
            self.background += 1
            self.most_background = max(self.most_background, self.background)
        try:
            return super().__call__(path, **kwargs)
        finally:
            with self._lock:
                self.background -= 1


class OneCoreCompute(FakeCompute):
    """The bulk check is held inside its decode, after its re-weigh, until the
    interactive item has been checked; the interactive decode records the slots
    the pool held beside it."""

    def __init__(self, pool: WorkPool, bulk: set[Path], first: Path, probe: OneCoreProbe) -> None:
        super().__init__()
        self._pool, self._bulk, self._first, self._probe = pool, bulk, first, probe
        self.interactive_done = threading.Event()
        self.on_first: Callable[[], object] | None = None
        self.held_beside_interactive: list[int] = []

    def __call__(self, path: Path, codec_hint: str | None, **kwargs: object) -> AudioIdentity:
        if Path(path) not in self._bulk:
            self.held_beside_interactive.append(self._pool.running)
            return super().__call__(path, codec_hint, **kwargs)
        with self._probe._lock:
            self._probe.background += 1
            self._probe.most_background = max(self._probe.most_background, self._probe.background)
        try:
            if Path(path) == self._first:
                self.held_slots = self._pool.running
                must(self.on_first)()
                assert self.interactive_done.wait(WAIT_S)
            return super().__call__(path, codec_hint, **kwargs)
        finally:
            with self._probe._lock:
                self._probe.background -= 1


def test_at_one_core_an_interactive_item_is_checked_beside_a_lone_bulk_flac_check(
    db: OwnedTestDatabase, root: Path, pools: _MakePool
) -> None:
    setup = pools(db, hard_maximum=1)
    assert (setup.pool.hard_maximum, setup.pool.budget) == (1, 1)
    bulk = stage_bulk(db, root, content=b"bulk-flac")
    second = stage_bulk(db, root, content=b"bulk-flac-2")
    interactive_checked = Finished(db, 1)
    finished = Finished(db, 3)
    probe = OneCoreProbe({bulk["source"], second["source"]})
    compute = OneCoreCompute(setup.pool, {bulk["source"], second["source"]}, bulk["source"], probe)
    later = {}

    def stage_interactive() -> None:
        later["staged"] = stage_item(db, root, content=b"interactive")
        setup.level.refresh()
        # The interactive item is checked while the wide grant is held.
        assert interactive_checked.all_done.wait(WAIT_S)
        compute.interactive_done.set()

    compute.on_first = stage_interactive
    workers = [
        setup.worker(db, root, probe=probe, compute=compute, idle_poll_s=60) for _ in range(2)
    ]
    setup.level.refresh()

    for worker in workers:
        worker.start()
    assert finished.all_done.wait(WAIT_S)

    assert len(workers) == 2
    assert compute.held_slots == WIDE_DECODE_SLOTS  # the bulk check holds its wide grant
    assert compute.held_beside_interactive == [WIDE_DECODE_SLOTS + 1]
    assert probe.most_background == 1
    assert item_row(db, bulk)["state"] == item_row(db, second)["state"] == "committing"
    assert item_row(db, later["staged"])["state"] == "review_ready"


# ── the app ──────────────────────────────────────────────────────────────


def test_the_app_runs_its_checkers_on_one_shared_source_and_turns(
    configure_app: ConfigureApp,
) -> None:
    env = {"ENABLE_UPLOAD_VALIDATION_WORKER": "true", "WORK_POOL_MAX_SLOTS": "1"}
    with TestClient(configure_app(env=env).app) as c:
        state = c.app.state
        workers = state.upload_validation_worker
        assert len(workers) == max(2, state.work_pool.hard_maximum) == 2
        assert all(isinstance(w, UploadValidationWorker) and w.is_alive() for w in workers)
        sources = state.upload_sources
        assert isinstance(sources["upload_check"], SourceLevel)
        assert sources["upload_check"] in state.work_pool._source_levels
        assert all(w._sources is sources for w in workers)
        [_turns] = {id(w._turns) for w in workers}
        assert isinstance(workers[0]._turns, UserTurns)
        assert workers[0].job_id(1) != workers[1].job_id(1)
        assert [w.level for w in workers] == [sources["upload_check"]] * 2


# ── a busy database ──────────────────────────────────────────────────────


def recorded_waits(worker: _WorkerRig) -> list[float | None]:
    """The worker's waits, recorded instead of waited."""
    waits: list[float | None] = []
    worker._wait = waits.append
    return waits


def busy() -> sqlite3.OperationalError:
    return sqlite_error("database is locked")


def test_a_held_write_lock_during_the_finish_leaves_the_item_validating_and_it_is_checked_again(
    db: OwnedTestDatabase, root: Path, pools: _MakePool
) -> None:
    setup = pools(db)
    staged = stage_item(db, root)
    setup.level.refresh()
    worker = setup.worker(db, root)
    waits = recorded_waits(worker)
    real_finish: Callable[..., bool | AutoImportDecision | None] = db.finish_upload_validation
    real_connection = db._connection
    held = []

    def finish_under_a_held_lock(**kwargs: object) -> bool | AutoImportDecision | None:
        if held:
            return real_finish(**kwargs)
        holder = sqlite3.connect(db.context.database_path)
        holder.execute("BEGIN IMMEDIATE")
        held.append(holder)
        db._connection = lambda **kw: real_connection(**{**kw, "timeout": 0})
        try:
            return real_finish(**kwargs)
        finally:
            del db._connection
            holder.rollback()
            holder.close()

    db.finish_upload_validation = finish_under_a_held_lock

    worker.run_step()

    row = item_row(db, staged)
    assert (row["state"], row["lease_boot_id"]) == ("validating", None)
    assert (row["error_code"], row["error_message"], row["duplicate_report"]) == (None, None, None)
    assert waits == [BUSY_RETRY_S]
    assert setup.pool.running == 0

    worker.run_step()

    row = item_row(db, staged)
    assert row["state"] == "review_ready"
    assert "Try again." not in (row["error_message"] or "")


def test_a_busy_give_back_is_tried_again_until_it_lands(
    db: OwnedTestDatabase, root: Path, pools: _MakePool
) -> None:
    setup = pools(db)
    staged = stage_item(db, root)
    setup.level.refresh()
    worker = setup.worker(db, root)
    waits = recorded_waits(worker)
    real_release: Callable[..., bool] = db.release_upload_validation_lease
    releases = []

    def finish(**kwargs: object) -> NoReturn:
        raise busy()

    def release(**kwargs: object) -> bool:
        releases.append(kwargs)
        if len(releases) < 3:
            raise busy()
        return real_release(**kwargs)

    db.finish_upload_validation, db.release_upload_validation_lease = finish, release

    worker.run_step()

    assert len(releases) == 3
    assert waits == [BUSY_RETRY_S] * 3  # two retries of the give-back, then the busy wait
    row = item_row(db, staged)
    assert (row["state"], row["lease_boot_id"], row["error_code"]) == ("validating", None, None)
    assert setup.pool.running == 0


@pytest.mark.parametrize("hard_maximum", [1, 12])
def test_a_failed_check_whose_failure_write_and_release_are_busy_is_given_back_not_failed(
    db: OwnedTestDatabase, root: Path, pools: _MakePool, hard_maximum: int
) -> None:
    setup = pools(db, hard_maximum=hard_maximum)
    staged = stage_item(db, root)
    setup.level.refresh()
    probe = FakeProbe(upload_validation.ValidationFailed(probe_timeout()))
    worker = setup.worker(db, root, probe=probe)
    waits = recorded_waits(worker)
    real_fail: Callable[..., list[dict] | None] = db.fail_upload_validation
    real_release: Callable[..., bool] = db.release_upload_validation_lease
    fails, releases = [], []

    def fail(**kwargs: object) -> list[dict] | None:
        fails.append(kwargs)
        if len(fails) <= 2:
            raise busy()
        return real_fail(**kwargs)

    def release(**kwargs: object) -> bool:
        releases.append(kwargs)
        if len(releases) <= 2:
            raise busy()
        return real_release(**kwargs)

    db.fail_upload_validation, db.release_upload_validation_lease = fail, release

    worker.run_step()

    assert (len(fails), len(releases)) == (1, 3)
    assert waits == [BUSY_RETRY_S] * 3  # two retries of the give-back, then the busy wait
    row = item_row(db, staged)
    assert (row["state"], row["lease_boot_id"], row["error_code"]) == ("validating", None, None)
    assert setup.pool.running == 0

    worker.run_step()  # the second busy failure write: given back at once

    assert (len(fails), len(releases)) == (2, 4)
    row = item_row(db, staged)
    assert (row["state"], row["lease_boot_id"], row["error_code"]) == ("validating", None, None)

    probe.result = detected()
    worker.run_step()  # a later claim checks it

    assert item_row(db, staged)["state"] == "review_ready"
    assert len(fails) == 2


def release_outcome(db: OwnedTestDatabase, worker: _WorkerRig, staged: dict, outcome: str) -> None:
    """Makes the next step end with ``outcome``: one that writes no result and
    gives the lease back."""
    if outcome == "stale":
        db.finish_upload_validation = lambda **kwargs: False
    elif outcome == "cancelled":
        worker._probe.mid = lambda: worker._tokens.cancel(
            validation_token_key(staged["owner_id"], staged["item_uuid"])
        )
    elif outcome == "interrupted":

        def hit() -> None:
            worker._stop_hit_step = True

        worker._probe.mid = hit
    else:
        worker._probe.result = upload_validation.ValidationFailed(probe_timeout())

        def fail(**kwargs: object) -> NoReturn:
            raise RuntimeError("not recorded")

        db.fail_upload_validation = fail


@pytest.mark.parametrize("hard_maximum", [1, 12])
@pytest.mark.parametrize("outcome", ["stale", "cancelled", "interrupted", "error"])
def test_a_release_after_an_unwritten_outcome_is_tried_again_through_a_busy_database(
    db: OwnedTestDatabase, root: Path, pools: _MakePool, hard_maximum: int, outcome: str
) -> None:
    setup = pools(db, hard_maximum=hard_maximum)
    staged = stage_item(db, root)
    setup.level.refresh()
    worker = setup.worker(db, root, probe=FakeProbe())
    waits = recorded_waits(worker)
    real = {
        name: getattr(db, name)
        for name in (
            "finish_upload_validation",
            "fail_upload_validation",
            "release_upload_validation_lease",
        )
    }
    releases = []

    def release(**kwargs: object) -> bool:
        releases.append(kwargs)
        if len(releases) <= 2:
            raise busy()
        return real["release_upload_validation_lease"](**kwargs)

    release_outcome(db, worker, staged, outcome)
    db.release_upload_validation_lease = release

    worker.run_step()

    assert len(releases) == 3
    assert waits[:2] == [BUSY_RETRY_S] * 2  # two retries of the release
    row = item_row(db, staged)
    assert (row["state"], row["lease_boot_id"], row["error_code"]) == ("validating", None, None)
    assert setup.pool.running == 0

    for name, method in real.items():
        setattr(db, name, method)
    worker._probe.mid, worker._probe.result = None, detected()
    worker.run_step()  # a later claim checks it

    assert item_row(db, staged)["state"] == "review_ready"


def test_a_busy_claim_writes_nothing(db: OwnedTestDatabase, root: Path, pools: _MakePool) -> None:
    setup = pools(db)
    staged = stage_item(db, root)
    setup.level.refresh()
    worker = setup.worker(db, root)
    waits = recorded_waits(worker)
    before = item_row(db, staged)

    def claim(**kwargs: object) -> NoReturn:
        raise busy()

    db.claim_upload_validation = claim

    worker.run_step()

    assert item_row(db, staged) == before
    assert waits == [BUSY_RETRY_S]
    assert setup.pool.running == 0
    assert setup.pool.snapshot().finished.get("upload_check", 0) == 0


def test_a_checkers_own_refresh_after_a_step_does_not_end_its_next_wait(
    db: OwnedTestDatabase, root: Path, pools: _MakePool
) -> None:
    setup = pools(db)
    stage_item(db, root)
    setup.level.refresh()
    worker = setup.worker(db, root)
    waits = []

    def wait(
        timeout: object,
    ) -> None:  # what the real wait would see at its start; then taken out, as it does
        waits.append((timeout, worker._wake.is_set()))
        worker._wake.clear()

    worker._wait = wait

    def claim(**kwargs: object) -> NoReturn:  # an error that is not a busy database: the step ran
        raise RuntimeError("the claim broke")

    db.claim_upload_validation = claim

    worker.run_step()
    worker.run_step()

    assert waits == [(worker._idle_poll_s, False)] * 2
    assert setup.pool.running == 0


# ── a wide decode re-weighs after the probe ──────────────────────────────


class _Reweighs(TypedDict):
    weights: list[tuple[int, int]]
    running_while_waiting: list[int]


def watch_reweigh(pool: WorkPool, on_wait: Callable[[], object] | None = None) -> _Reweighs:
    """Records every re-weigh (the slots held, the slots asked) and the slots
    the pool holds the first time the re-weigh waits; ``on_wait`` runs then."""
    real = pool._reweigh
    seen: _Reweighs = {"weights": [], "running_while_waiting": []}

    def reweigh(
        slot: Slot,
        slots: int,
        should_stop: Callable[[], bool],
        between: Callable[[Callable[[], bool]], bool] | None,
        level: WorkLevel | None,
    ) -> bool:
        seen["weights"].append((slot.count, slots))

        def watched() -> bool:
            if not seen["running_while_waiting"]:
                seen["running_while_waiting"].append(pool.running)
                if on_wait is not None:
                    on_wait()
            return should_stop()

        return real(slot, slots, watched, between, level)

    pool._reweigh = reweigh
    return seen


def claimed_items(db: OwnedTestDatabase) -> list[str | None]:
    """Records the item every claim returned, then hands it on."""
    real: Callable[..., dict | None] = db.claim_upload_validation
    items: list[str | None] = []

    def claim(**kwargs: object) -> dict | None:
        found = real(**kwargs)
        items.append(None if found is None else found["item_uuid"])
        return found

    db.claim_upload_validation = claim
    return items


def test_a_flac_check_keeps_its_claim_through_the_reweigh(
    db: OwnedTestDatabase, root: Path, pools: _MakePool
) -> None:
    setup = pools(db)
    staged = stage_item(db, root)
    setup.level.refresh()
    seen = watch_reweigh(setup.pool)
    items = claimed_items(db)
    compute = FakeCompute()
    worker = setup.worker(db, root, compute=compute)
    during = []
    compute.mid = lambda: during.append(
        (worker.slot.count, item_row(db, staged)["lease_boot_id"], item_row(db, staged)["state"])
    )

    worker.run_step()

    assert seen["weights"] == [(1, WIDE_DECODE_SLOTS)]
    assert during == [(WIDE_DECODE_SLOTS, BOOT, "validating")]
    assert items == [staged["item_uuid"]]  # one claim, kept
    assert item_row(db, staged)["state"] == "review_ready"
    assert setup.pool.running == 0


def test_a_lossy_check_keeps_its_one_slot(
    db: OwnedTestDatabase, root: Path, pools: _MakePool
) -> None:
    setup = pools(db)
    staged = stage_item(db, root)
    setup.level.refresh()
    seen = watch_reweigh(setup.pool)
    worker = setup.worker(
        db, root, probe=FakeProbe(detected("mp3", mime="audio/mpeg", container="mp3"))
    )

    worker.run_step()

    assert seen["weights"] == []
    assert item_row(db, staged)["state"] == "review_ready"


def test_the_tools_of_a_check_carry_the_checkers_slot(
    db: OwnedTestDatabase, root: Path, pools: _MakePool
) -> None:
    setup = pools(db)
    stage_item(db, root)
    setup.level.refresh()
    probe, compute = FakeProbe(), FakeCompute()
    worker = setup.worker(db, root, probe=probe, compute=compute)
    held = []
    probe.mid = lambda: held.append(worker.slot)
    compute.mid = lambda: held.append(worker.slot)

    worker.run_step()

    assert len(held) == 2 and all(slot is not None for slot in held)
    assert [call["held"] for call in probe.calls] == [held[0]]
    assert [call["held"] for call in compute.calls] == [held[1]]


def test_the_reweigh_waits_with_no_slot_held(
    db: OwnedTestDatabase, root: Path, pools: _MakePool
) -> None:
    setup = pools(db, budget=2)
    other = acquire_on_own_thread(
        setup.pool, WorkLevel.BULK, source="identity", should_stop=lambda: False
    )
    staged = stage_bulk(db, root)
    setup.level.refresh()
    seen = watch_reweigh(setup.pool, on_wait=other.release)
    worker = setup.worker(db, root)

    worker.run_step()

    assert seen["weights"] == [(1, WIDE_DECODE_SLOTS)]
    assert seen["running_while_waiting"] == [1]  # the other job's slot only
    assert item_row(db, staged)["state"] == "committing"
    assert setup.pool.running == 0


def waiting_reweigh(
    db: OwnedTestDatabase, root: Path, pools: _MakePool, *, boot_id: str = BOOT
) -> tuple[CheckPool, Slot, dict, CancelTokens, FakeCompute, UploadValidationWorker]:
    """A bulk FLAC check whose re-weigh waits behind another job's slot."""
    setup = pools(db, budget=2)
    other = acquire_on_own_thread(
        setup.pool, WorkLevel.BULK, source="identity", should_stop=lambda: False
    )
    staged = stage_bulk(db, root)
    setup.level.refresh()
    tokens = CancelTokens()
    compute = FakeCompute()
    worker = setup.worker(db, root, tokens=tokens, compute=compute, boot_id=boot_id)
    return setup, other, staged, tokens, compute, worker


def test_a_cancel_during_the_reweigh_releases_the_lease_and_writes_nothing(
    db: OwnedTestDatabase, root: Path, pools: _MakePool
) -> None:
    setup, other, staged, tokens, compute, worker = waiting_reweigh(db, root, pools)
    before = item_row(db, staged)
    seen = watch_reweigh(
        setup.pool,
        on_wait=lambda: tokens.cancel(
            validation_token_key(staged["owner_id"], staged["item_uuid"])
        ),
    )

    worker.run_step()

    assert seen["running_while_waiting"] == [1]
    assert compute.calls == []
    assert item_row(db, staged) == before
    assert setup.pool.running == 1  # the other job's slot; the checker holds none
    other.release()


def test_a_stop_while_the_reweigh_waits_releases_the_lease_and_writes_nothing(
    db: OwnedTestDatabase, root: Path, pools: _MakePool
) -> None:
    setup, other, staged, _tokens, compute, worker = waiting_reweigh(db, root, pools)
    before = item_row(db, staged)
    seen = watch_reweigh(setup.pool, on_wait=worker.request_stop)

    worker.run_step()

    assert seen["running_while_waiting"] == [1]
    assert compute.calls == []
    assert item_row(db, staged) == before
    assert setup.pool.running == 1
    other.release()


def test_a_kill_between_release_and_grant_is_recovered_by_the_lease_rule(
    db: OwnedTestDatabase, root: Path, pools: _MakePool
) -> None:
    setup, other, staged, _tokens, compute, worker = waiting_reweigh(
        db, root, pools, boot_id=DEAD_BOOT
    )
    mid = []
    real_release = db.release_upload_validation_lease

    def killed() -> None:
        row = item_row(db, staged)
        mid.append((row["state"], row["lease_boot_id"]))
        db.release_upload_validation_lease = lambda **kwargs: False  # a dead process writes nothing
        worker.request_stop()

    watch_reweigh(setup.pool, on_wait=killed)
    worker.run_step()
    other.release()
    db.release_upload_validation_lease = real_release

    assert mid == [("validating", DEAD_BOOT)]
    row = item_row(db, staged)
    assert (row["state"], row["lease_boot_id"]) == ("validating", DEAD_BOOT)
    assert compute.calls == []

    # The next start: another boot's checker.
    restarted = pools(db)
    restarted.level.refresh()
    items = claimed_items(db)
    again = restarted.worker(db, root)

    again.run_step()

    assert item_row(db, staged)["state"] == "committing"
    assert again.process_one() == "idle"
    assert items == [staged["item_uuid"], None]  # claimed once, never twice


# ── the matcher token ────────────────────────────────────────────────────


class RecordingToken:
    """The pool's matcher token, recording every take and release, and the
    slot the taking worker held; ``on_take`` runs before the take waits."""

    def __init__(
        self, real: MatcherToken, events: list[str], worker_of: Callable[[], UploadValidationWorker]
    ) -> None:
        self._real, self.events, self._worker_of = real, events, worker_of
        self.held_at_take: list[int | None] = []
        self.on_take: Callable[[], object] | None = None

    def take(self, should_stop: Callable[[], bool]) -> bool:
        slot = self._worker_of().slot
        self.held_at_take.append(None if slot is None or slot.released else slot.count)
        if self.on_take is not None:
            self.on_take()
        taken = self._real.take(should_stop)
        self.events.append("take" if taken else "not taken")
        return taken

    def release(self) -> None:
        self.events.append("release")
        self._real.release()


def recorded_token(
    setup: CheckPool,
    monkeypatch: pytest.MonkeyPatch,
    worker_of: Callable[[], UploadValidationWorker],
) -> RecordingToken:
    events: list[str] = []
    real_matches: Callable[..., list[DuplicateMatch]] = upload_validation._fingerprint_matches

    def fingerprint_layer(*args: object, **kwargs: object) -> list[DuplicateMatch]:
        events.append("fingerprint")
        return real_matches(*args, **kwargs)

    monkeypatch.setattr(upload_validation, "_fingerprint_matches", fingerprint_layer)
    token = RecordingToken(setup.pool.matcher_token, events, worker_of)
    setup.pool.matcher_token = token
    return token


def test_the_fingerprint_layer_runs_under_the_matcher_token_taken_under_the_slot(
    db: OwnedTestDatabase, root: Path, pools: _MakePool, monkeypatch: pytest.MonkeyPatch
) -> None:
    setup = pools(db)
    staged = stage_item(db, root)
    setup.level.refresh()
    worker = setup.worker(db, root, fingerprinter=FINGERPRINTER)
    token = recorded_token(setup, monkeypatch, lambda: worker)

    worker.run_step()

    assert token.events == ["take", "fingerprint", "release"]
    assert token.held_at_take == [WIDE_DECODE_SLOTS]  # taken while the slot is held
    assert item_row(db, staged)["state"] == "review_ready"
    assert setup.pool.running == 0


def test_a_stop_while_waiting_for_the_token_gives_the_lease_back(
    db: OwnedTestDatabase, root: Path, pools: _MakePool, monkeypatch: pytest.MonkeyPatch
) -> None:
    setup = pools(db)
    staged = stage_item(db, root)
    setup.level.refresh()
    worker = setup.worker(db, root, fingerprinter=FINGERPRINTER)
    token = recorded_token(setup, monkeypatch, lambda: worker)
    real = token._real
    assert on_own_thread(real.try_take)  # another lookup holds the token
    token.on_take = worker.request_stop
    before = item_row(db, staged)

    worker.run_step()

    assert token.events == ["not taken"]
    assert item_row(db, staged) == before
    assert (
        db.upload_item_identity_row(owner_id=staged["owner_id"], item_uuid=staged["item_uuid"])
        is None
    )
    assert setup.pool.running == 0
    real.release()


def test_an_item_cancelled_while_its_checker_waits_for_the_token_runs_no_fingerprint_loop(
    db: OwnedTestDatabase, root: Path, pools: _MakePool, monkeypatch: pytest.MonkeyPatch
) -> None:
    setup = pools(db)
    staged = stage_item(db, root)
    setup.level.refresh()
    tokens = CancelTokens()
    worker = setup.worker(db, root, fingerprinter=FINGERPRINTER, tokens=tokens)
    token = recorded_token(setup, monkeypatch, lambda: worker)
    real = token._real
    assert on_own_thread(real.try_take)  # another lookup holds the token
    token.on_take = lambda: tokens.cancel(
        validation_token_key(staged["owner_id"], staged["item_uuid"])
    )
    # A wait that ignores the cancel ends after an upper bound, so the
    # test fails instead of hanging.
    bound = threading.Timer(WAIT_S, real.release)
    bound.start()
    before = item_row(db, staged)

    worker.run_step()
    bound.cancel()

    assert token.events == ["not taken"]  # no fingerprint loop, and no token to release
    assert item_row(db, staged) == before
    assert (
        db.upload_item_identity_row(owner_id=staged["owner_id"], item_uuid=staged["item_uuid"])
        is None
    )
    assert setup.pool.running == 0
    real.release()


@pytest.mark.parametrize("hard_maximum", [1, 12])
def test_only_a_finished_or_failed_check_counts_in_the_pool_finished_jobs(
    db: OwnedTestDatabase, root: Path, pools: _MakePool, hard_maximum: int
) -> None:
    setup = pools(db, hard_maximum=hard_maximum)
    real_finish = db.finish_upload_validation
    worker = setup.worker(db, root, probe=FakeProbe())

    def step(outcome: str) -> None:
        staged = stage_item(db, root)
        setup.level.refresh()
        db.finish_upload_validation = real_finish
        worker._probe.mid, worker._probe.result = None, detected()
        if outcome == "failed":
            worker._probe.result = upload_validation.ValidationFailed(probe_timeout())
        elif outcome != "finished":
            release_outcome(db, worker, staged, outcome)
        worker.run_step()
        if outcome not in (
            "finished",
            "failed",
        ):  # the lease was given back; take the item out of the queue
            sql(
                db,
                "DELETE FROM upload_items WHERE owner_id = ? AND item_uuid = ?",
                (staged["owner_id"], staged["item_uuid"]),
            )

    for outcome in ("finished", "failed", "stale", "cancelled", "interrupted"):
        step(outcome)

    assert setup.pool.snapshot().finished.get("upload_check") == 2
