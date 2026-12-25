"""Several upload importers on the work pool: each takes a slot first and claims
a confirmed import at the slot's level; the app runs ``max(2, hard maximum)``
of them on one shared source level and one shared ``UserTurns``. No sleeps: a
thread test waits on an event or a condition (bounded).
"""

import logging
import sqlite3
import threading
import uuid
from collections.abc import Callable, Iterator
from contextlib import contextmanager
from pathlib import Path
from typing import NoReturn, TypedDict, Unpack

import pytest
from fastapi.testclient import TestClient

from app.core.storage_purposes import UPLOAD_WORK
from app.database import Database, core
from app.services.audio_identity import AudioIdentity, ExactUnavailable
from app.services.ffmpeg_runner import FfmpegProcessRegistry
from app.services.upload_commit import UploadCommitWorker, _KeptImport
from app.services.waiting_work import LOOK_INTERVAL_S, WaitingWork
from app.services.work_pool import (
    BUSY_RETRY_S,
    WIDE_DECODE_SLOTS,
    Slot,
    SourceLevel,
    UserTurns,
    WorkLevel,
    WorkPool,
)
from tests.conftest import ConfigureApp, OpenAppClient
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_worker_fixtures import sql
from tests.pool_rig import spy_pool_condition
from tests.rows import must
from tests.sqlite_helpers import sqlite_error
from tests.upload_commit_fixtures import (
    NOW,
    CommitPool,
    accept,
    journal,
    make_commit_worker,
    ready_item,
    reservations,
)
from tests.upload_publish_fixtures import make_publisher
from tests.upload_validation_fixtures import BOOT, FakeProbe, ProbeKwargs, detected, item_row

WAIT_S = 10  # an upper bound only; every wait ends on an event


class _BudgetOptions(TypedDict, total=False):
    hard_maximum: int
    budget: int | None
    boot_id: str


class _PoolOptions(_BudgetOptions, total=False):
    query: Callable[[], WorkLevel | None] | None


class _AcceptOptions(TypedDict, total=False):
    edits: dict | None
    write_tags: bool
    acks: str
    op: str | None
    track: str | None
    ext: str
    created_at: int
    lease: str | None


@pytest.fixture
def pools() -> Iterator[Callable[..., CommitPool]]:
    made: list[CommitPool] = []

    def build(db: OwnedTestDatabase, **kwargs: Unpack[_PoolOptions]) -> CommitPool:
        setup = CommitPool(db, **kwargs)
        made.append(setup)
        return setup

    yield build
    for setup in made:
        setup.close()


LOSSY = detected("mp3", mime="audio/mpeg", container="mp3")


def commit_of(
    db: OwnedTestDatabase,
    music: Path,
    *,
    bulk: bool = False,
    content: bytes = b"audio-A",
    meta: dict | None = None,
    identity: AudioIdentity | None = None,
    **accepted: Unpack[_AcceptOptions],
) -> dict:
    """An accepted commit: a user's (interactive) or a server-made (bulk) one."""
    commit = accept(
        db,
        ready_item(db, music / ".uploads", content=content, meta=meta, identity=identity),
        **accepted,
    )
    if bulk:
        sql(
            db,
            "UPDATE upload_commit_journal SET decided_by = 'server'"
            " WHERE owner_id = ? AND operation_uuid = ?",
            (commit["owner_id"], commit["op"]),
        )
    return commit


class Prepared:
    """Signals each completed prepare write and counts calls for ``all_done``."""

    def __init__(self, db: Database, count: int) -> None:
        self._db = db
        self._real: Callable[..., dict | None] = db.prepare_upload_commit
        self._count = count
        self._lock = threading.Lock()
        self._operations: dict[tuple[int, str], threading.Event] = {}
        self.done = 0
        self.all_done = threading.Event()
        db.prepare_upload_commit = self

    def event_for(self, owner_id: int, operation_uuid: str) -> threading.Event:
        with self._lock:
            return self._operations.setdefault((owner_id, operation_uuid), threading.Event())

    def restore(self) -> None:
        self._db.prepare_upload_commit = self._real

    def __call__(self, *, owner_id: int, operation_uuid: str, **kwargs: object) -> dict | None:
        try:
            row = self._real(owner_id=owner_id, operation_uuid=operation_uuid, **kwargs)
            if row is not None:
                self.event_for(owner_id, operation_uuid).set()
            return row
        finally:
            with self._lock:
                self.done += 1
                if self.done >= self._count:
                    self.all_done.set()


def claims_of(db: OwnedTestDatabase) -> list:
    """Records the level of every claim, then claims for real."""
    real: Callable[..., dict | None] = db.claim_upload_commit
    levels: list = []

    def claim(**kwargs: object) -> dict | None:
        levels.append(kwargs.get("level"))
        return real(**kwargs)

    db.claim_upload_commit = claim
    return levels


# ── the constructor ──────────────────────────────────────────────────────


def test_a_pooled_importer_needs_the_shared_sources_and_turns(
    db: OwnedTestDatabase, music: Path, pools: Callable[..., CommitPool]
) -> None:
    setup = pools(db)

    with pytest.raises(ValueError):
        make_commit_worker(db, music, pool=setup.pool, turns=setup.turns)
    with pytest.raises(ValueError):
        make_commit_worker(db, music, pool=setup.pool, sources=setup.sources)


def test_two_instances_sharing_one_kill_registry_never_share_a_job_id(
    db: OwnedTestDatabase, music: Path, pools: Callable[..., CommitPool]
) -> None:
    setup = pools(db)
    registry = FfmpegProcessRegistry()
    probe = FakeProbe()
    first, second = (setup.worker(db, music, probe=probe, registry=registry) for _ in range(2))
    commit_of(db, music, content=b"audio-1")
    commit_of(db, music, content=b"audio-2")

    assert first.job_id(1) != second.job_id(1)
    assert first.process_one() == "prepared"
    assert second.process_one() == "prepared"

    [one, two] = probe.calls
    assert one["job_id"] != two["job_id"]
    assert one["registry"] is two["registry"] is registry


# ── one step ─────────────────────────────────────────────────────────────


def test_a_stopping_importer_releases_its_slot_without_claiming(
    db: OwnedTestDatabase, music: Path, pools: Callable[..., CommitPool]
) -> None:
    setup = pools(db)
    commit = commit_of(db, music)
    setup.level.refresh()
    levels = claims_of(db)
    worker = setup.worker(db, music)

    worker.request_stop()
    worker.run_step()

    assert levels == []
    assert setup.pool.running == 0
    assert journal(db, commit)["state"] == "committing"
    assert journal(db, commit)["lease_boot_id"] is None


def test_a_stop_while_an_importer_waits_for_a_slot_ends_it_with_nothing_claimed(
    db: OwnedTestDatabase, music: Path, pools: Callable[..., CommitPool]
) -> None:
    setup = pools(db, hard_maximum=1)
    waits = spy_pool_condition(setup.pool)
    commit = commit_of(db, music, bulk=True)
    setup.level.refresh()
    levels = claims_of(db)
    held = setup.pool.acquire(WorkLevel.BULK, source="identity", should_stop=lambda: False)
    assert held is not None
    worker = setup.worker(db, music, idle_poll_s=60)

    worker.start()
    try:
        assert waits.entered.wait(WAIT_S)
        assert sum(setup.pool.snapshot().waiting.values()) == 1
        # Woken only by this notification: the stop must end the wait while
        # the other slot is still held.
        worker.request_stop()
        waits.wake_all()
        assert worker.join(WAIT_S)
    finally:
        waits.wake_all()
        held.release()

    assert levels == []
    assert journal(db, commit)["lease_boot_id"] is None
    assert setup.pool.running == 0


def test_an_interactive_slot_whose_claim_finds_nothing_is_never_used_for_a_bulk_journal(
    db: OwnedTestDatabase, music: Path, pools: Callable[..., CommitPool]
) -> None:
    answers = iter([WorkLevel.INTERACTIVE])
    setup = pools(db, query=lambda: next(answers, None) or setup.database_level())
    commit = commit_of(db, music, bulk=True)
    setup.level.refresh()
    assert setup.level.current() is WorkLevel.INTERACTIVE
    levels = claims_of(db)
    worker = setup.worker(db, music)

    worker.run_step()

    assert levels == ["interactive"]
    assert setup.pool.running == 0
    assert (journal(db, commit)["state"], journal(db, commit)["lease_boot_id"]) == (
        "committing",
        None,
    )
    assert setup.level.current() is WorkLevel.BULK  # the level was read again

    worker.run_step()

    assert levels == ["interactive", "bulk"]
    assert journal(db, commit)["state"] == "prepared"


def test_a_bare_process_one_imports_the_oldest_journal_of_any_owner_and_leaves_the_turns_alone(
    db: OwnedTestDatabase, music: Path, pools: Callable[..., CommitPool]
) -> None:
    setup = pools(db)
    sql(
        db,
        "INSERT INTO users (username, username_key, password_hash, library_folder, created_at)"
        " VALUES ('kim', 'kim', 'unused', 'kim', 0)",
    )
    [kim] = [r["id"] for r in sql(db, "SELECT id FROM users WHERE username = 'kim'")]
    setup.turns.served(kim)  # the turns would pick the first user next
    owners = [db.owner_id, kim]
    before = setup.turns.order(owners)
    assert before[0] == db.owner_id
    theirs = accept(
        db,
        ready_item(db, music / ".uploads", owner_id=kim, content=b"older", meta=LOSSY),
        created_at=NOW - 100,
    )
    mine = accept(db, ready_item(db, music / ".uploads", content=b"newer", meta=LOSSY))
    worker = setup.worker(db, music, after_prepared=make_publisher(db, music))

    assert worker.process_one() == "imported"

    assert journal(db, theirs)["state"] == "imported"
    assert journal(db, mine)["state"] == "committing"
    assert setup.turns.order(owners) == before


def test_a_finished_import_releases_the_slot_as_finished_then_refreshes_the_source(
    db: OwnedTestDatabase, music: Path, pools: Callable[..., CommitPool]
) -> None:
    setup = pools(db)
    seen: list[int] = []

    class Recording(SourceLevel):
        def refresh(self) -> None:
            seen.append(setup.pool.running)
            super().refresh()

    level = Recording(
        "upload_import",
        setup.database_level,
        pool=setup.pool,
        wake=lambda: [w.wake() for w in setup.workers],
    )
    setup.sources["upload_import"] = level
    commit = commit_of(db, music)
    level.refresh()
    setup.worker(db, music).run_step()

    assert journal(db, commit)["state"] == "prepared"
    assert setup.pool.snapshot().finished.get("upload_import") == 1
    assert seen == [0, 0]  # the start's refresh, then the importer's own
    assert level.current() is None


def test_every_tool_step_of_a_claim_holds_the_importers_slot(
    db: OwnedTestDatabase, music: Path, pools: Callable[..., CommitPool]
) -> None:
    setup = pools(db)
    commit_of(db, music)
    setup.level.refresh()
    held = []

    class SeeSlot(FakeProbe):
        def __call__(self, path: Path, **kwargs: Unpack[ProbeKwargs]) -> dict:
            held.append((kwargs["options"].held, worker.slot))
            return super().__call__(path, **kwargs)

    worker = setup.worker(db, music, probe=SeeSlot())
    worker.run_step()

    [(given, own)] = held
    assert given is own and given is not None


# ── the re-weigh for a wide codec ────────────────────────────────────────


class SeePool(FakeProbe):
    """Records the slots the pool holds while the import's probe runs."""

    def __init__(self, pool: WorkPool) -> None:
        super().__init__()
        self._pool = pool
        self.running: list[int] = []

    def __call__(self, path: Path, **kwargs: Unpack[ProbeKwargs]) -> dict:
        self.running.append(self._pool.running)
        return super().__call__(path, **kwargs)


# A staged identity without a current exact hash: the import decodes its copy.
NOT_CURRENT = AudioIdentity(
    exact=ExactUnavailable("failed", "timeout"), tool_versions="ffmpeg 8.1", computed_at=1700
)


@pytest.mark.parametrize("meta, slots", [(None, WIDE_DECODE_SLOTS), (LOSSY, 1)])
def test_a_flac_import_asks_for_three_slots_after_its_claim_and_an_mp3_import_for_one(
    db: OwnedTestDatabase,
    music: Path,
    pools: Callable[..., CommitPool],
    meta: dict | None,
    slots: int,
) -> None:
    setup = pools(db, hard_maximum=4)
    probe = SeePool(setup.pool)
    commit = commit_of(db, music, bulk=True, meta=meta, identity=NOT_CURRENT)
    setup.level.refresh()
    worker = setup.worker(db, music, probe=probe)

    worker.run_step()

    assert probe.running == [slots]
    assert journal(db, commit)["state"] == "prepared"
    assert setup.pool.running == 0


@pytest.mark.parametrize(
    "case, slots",
    [
        ("a byte copy", 1),
        ("tags written", WIDE_DECODE_SLOTS),
        ("a staged hash not current", WIDE_DECODE_SLOTS),
    ],
)
def test_a_flac_import_asks_for_three_slots_only_when_it_decodes(
    db: OwnedTestDatabase, music: Path, pools: Callable[..., CommitPool], case: str, slots: int
) -> None:
    setup = pools(db, hard_maximum=4)
    probe = SeePool(setup.pool)
    kwargs = {
        "tags written": {"write_tags": True, "edits": {"title": "T"}},
        "a staged hash not current": {"identity": NOT_CURRENT},
    }.get(case, {})
    commit = commit_of(db, music, bulk=True, **kwargs)
    setup.level.refresh()
    worker = setup.worker(db, music, probe=probe)

    worker.run_step()

    assert probe.running == [slots]
    assert journal(db, commit)["state"] == "prepared"
    assert setup.pool.running == 0


@contextmanager
def hold_one_slot_and_start(
    db: OwnedTestDatabase, music: Path, setup: CommitPool, commit: dict, arrived: threading.Event
) -> Iterator[tuple[Slot, UploadCommitWorker]]:
    """A busy pool: another source holds one of three slots, so a wide import's
    three do not fit; the import is claimed and waits for them."""
    held = setup.pool.acquire(WorkLevel.BULK, source="identity", should_stop=lambda: False)
    assert held is not None
    try:
        setup.level.refresh()
        worker = setup.worker(db, music, idle_poll_s=60)
        worker.start()
        assert arrived.wait(WAIT_S)
        assert sum(setup.pool.snapshot().waiting.values()) == 1
        assert journal(db, commit)["lease_boot_id"] == BOOT
        yield held, worker
    finally:
        setup.close()
        held.release()


def test_a_wide_import_waiting_for_its_three_slots_holds_no_slot_and_keeps_its_claim(
    db: OwnedTestDatabase, music: Path, pools: Callable[..., CommitPool]
) -> None:
    setup = pools(db, hard_maximum=4)
    assert setup.pool.budget == 3
    waits = spy_pool_condition(setup.pool)
    commit = commit_of(db, music, bulk=True, identity=NOT_CURRENT)
    prepared = Prepared(db, 1)
    try:
        with hold_one_slot_and_start(db, music, setup, commit, waits.entered) as (held, worker):
            assert setup.pool.running == 1  # only the other source's slot
            row = journal(db, commit)
            assert (row["state"], row["lease_boot_id"]) == ("committing", BOOT)
            held.release()
            assert prepared.event_for(commit["owner_id"], commit["op"]).wait(WAIT_S)
            assert journal(db, commit)["state"] == "prepared"
            assert worker.stop(timeout=WAIT_S)
    finally:
        prepared.restore()


def test_a_stop_while_a_wide_import_waits_for_its_slots_gives_the_claim_back(
    db: OwnedTestDatabase, music: Path, pools: Callable[..., CommitPool]
) -> None:
    setup = pools(db, hard_maximum=4)
    waits = spy_pool_condition(setup.pool)
    commit = commit_of(db, music, bulk=True, identity=NOT_CURRENT)
    with hold_one_slot_and_start(db, music, setup, commit, waits.entered) as (_, worker):
        # Woken only by this notification: the stop must end the wait while
        # the other slot is still held.
        worker.request_stop()
        waits.wake_all()
        assert worker.join(WAIT_S)

    row = journal(db, commit)
    assert (row["state"], row["lease_boot_id"]) == ("committing", None)
    assert setup.pool.running == 0


# ── a busy database ──────────────────────────────────────────────────────

FAILED_MESSAGE = "The import could not be prepared. Try again."


@pytest.fixture
def short_busy_wait(monkeypatch: pytest.MonkeyPatch) -> None:
    """A locked database answers at once instead of after five seconds."""
    real = core.open_connection
    monkeypatch.setattr(
        core, "open_connection", lambda path, **kwargs: real(path, **{**kwargs, "timeout": 0})
    )


class HeldLock:
    """Wraps a database method: its first call runs while a second connection
    holds the write lock (``BEGIN IMMEDIATE``). A read takes no lock beside a
    writer, so for a read the busy answer SQLite gives a writer is raised."""

    def __init__(self, db: OwnedTestDatabase, name: str, *, reads: bool = False) -> None:
        self._db = db
        self._real = getattr(db, name)
        self._reads = reads
        self.calls = 0
        setattr(db, name, self)

    def __call__(self, **kwargs: object) -> object:
        self.calls += 1
        if self.calls > 1:
            return self._real(**kwargs)
        other = sqlite3.connect(self._db.context.database_path, isolation_level=None, timeout=0)
        try:
            other.execute("BEGIN IMMEDIATE")
            if self._reads:
                raise sqlite_error("database is locked")
            return self._real(**kwargs)
        finally:
            other.execute("ROLLBACK")
            other.close()


def failures_of(db: OwnedTestDatabase) -> list[str]:
    """Records every failure the commit or the publish writes, then writes it."""
    written: list[str] = []
    for name in ("fail_upload_commit", "fail_upload_publish"):
        real = getattr(db, name)

        def record(
            real: Callable[..., object] = real, name: str = name, **kwargs: object
        ) -> object:
            written.append(name)
            return real(**kwargs)

        setattr(db, name, record)
    return written


def waits_of(worker: UploadCommitWorker) -> list[float | None]:
    """The worker's waits, recorded instead of waited."""
    waited: list[float | None] = []

    def record(timeout: float | None) -> None:
        waited.append(timeout)

    worker._wait = record
    return waited


@pytest.mark.parametrize(
    "point, journal_state",
    [
        ("prepare_upload_commit", "committing"),
        ("upload_commit_preflight", "prepared"),
        ("mark_upload_commit_moved", "prepared"),
        ("publish_upload_commit", "moved"),
    ],
)
def test_a_busy_database_in_the_prepare_or_the_publish_gives_the_claim_back_and_imports_later(
    db: OwnedTestDatabase,
    music: Path,
    pools: Callable[..., CommitPool],
    short_busy_wait: None,
    point: str,
    journal_state: str,
) -> None:
    setup = pools(db)
    commit = commit_of(db, music, meta=LOSSY)
    setup.level.refresh()
    held = HeldLock(db, point, reads=point == "upload_commit_preflight")
    written = failures_of(db)
    now = [float(NOW + 5)]
    worker = setup.worker(db, music, clock=lambda: now[0], after_prepared=make_publisher(db, music))
    waited = waits_of(worker)

    worker.run_step()

    assert held.calls == 1
    assert waited == [BUSY_RETRY_S]
    assert setup.pool.running == 0
    row = journal(db, commit)
    assert (row["state"], row["lease_boot_id"]) == (journal_state, None)
    item = item_row(db, commit)
    assert (item["state"], item["error_code"], item["error_message"]) == ("committing", None, None)
    assert written == []
    if journal_state != "committing":  # the prepared journal keeps its work copy's storage
        assert UPLOAD_WORK in [r["purpose"] for r in reservations(db, commit["owner_id"])]
    if point == "mark_upload_commit_moved":  # placed, not yet journaled: both names stay
        assert Path(row["final_path"]).exists() and commit["work"].exists()
    if point == "publish_upload_commit":
        assert Path(row["final_path"]).exists()
    if (
        journal_state != "committing"
    ):  # kept by this instance: never continued before its retry time
        now[0] += BUSY_RETRY_S - 1
        assert worker.process_one() == "idle"
        assert held.calls == 1
        now[0] += 1

    assert worker.process_one() == "imported"

    item = item_row(db, commit)
    assert (item["state"], item["error_message"]) == ("imported", None)
    assert written == []
    assert held.calls == 2
    assert worker.process_one() == "idle"


def with_unrecorded(pools: Callable[..., CommitPool], db: OwnedTestDatabase) -> CommitPool:
    """The app's import source: the highest of the database's level and the
    levels the importers hold."""
    return held_level(pools, db)


def unrecorded_import(
    db: OwnedTestDatabase, music: Path, setup: CommitPool, worker: UploadCommitWorker
) -> dict:
    """A prepared import whose outcome this instance could not record: kept in its map."""
    commit = commit_of(db, music, meta=LOSSY)
    setup.level.refresh()
    real: Callable[..., list[str] | None] = db.upload_commit_preflight
    answered: list[dict[str, object]] = []

    def preflight(
        **kwargs: object,
    ) -> list[str] | None:  # its first answer is unknown: the publisher records nothing
        answered.append(kwargs)
        return None if len(answered) == 1 else real(**kwargs)

    db.upload_commit_preflight = preflight
    waits_of(worker)
    worker.run_step()
    assert worker.held_work_level()
    assert journal(db, commit)["state"] == "prepared"
    return commit


def retries_of(worker: UploadCommitWorker) -> list[tuple[WorkLevel, int] | None]:
    """The slot each retry of unrecorded outcomes ran under, then the retry."""
    real: Callable[..., str] = worker._retry_unrecorded
    slots: list[tuple[WorkLevel, int] | None] = []

    def retry(**kwargs: object) -> str:
        slots.append((worker.slot.level, worker.slot.count) if worker.slot is not None else None)
        return real(**kwargs)

    worker._retry_unrecorded = retry
    return slots


def test_an_unrecorded_outcome_is_retried_under_an_interactive_slot(
    db: OwnedTestDatabase, music: Path, pools: Callable[..., CommitPool]
) -> None:
    setup = with_unrecorded(pools, db)
    now = [float(NOW + 5)]
    worker = setup.worker(db, music, clock=lambda: now[0], after_prepared=make_publisher(db, music))
    commit = unrecorded_import(db, music, setup, worker)
    slots = retries_of(worker)
    levels = claims_of(db)
    now[0] += worker._idle_poll_s  # its first try is due after one interval
    setup.level.refresh()
    assert setup.level.current() is WorkLevel.INTERACTIVE  # the import this instance keeps

    worker.run_step()

    assert levels == []  # continued before any claim
    assert slots == [(WorkLevel.INTERACTIVE, 1)]
    assert item_row(db, commit)["state"] == "imported"
    assert not worker.held_work_level()
    assert setup.pool.running == 0
    assert setup.level.current() is None


def test_an_unrecorded_outcome_waits_between_its_tries_and_is_never_given_up(
    db: OwnedTestDatabase, music: Path, pools: Callable[..., CommitPool]
) -> None:
    setup = with_unrecorded(pools, db)
    commit = commit_of(db, music, meta=LOSSY)
    setup.level.refresh()  # before the importer exists: it is not woken by this one

    def publisher(
        prepared: dict,
    ) -> NoReturn:  # an error that is not a busy database: nothing is recorded
        raise RuntimeError("the publish broke")

    now = [float(NOW + 5)]
    worker = setup.worker(db, music, clock=lambda: now[0], after_prepared=publisher)
    waits: list[tuple[float | None, bool]] = []

    def wait(
        timeout: float | None,
    ) -> None:  # what the real wait would see at its start; then taken out, as it does
        waits.append((timeout, worker._wake.is_set()))
        worker._wake.clear()

    worker._wait = wait
    worker.run_step()
    assert worker.held_work_level() == "interactive"
    assert journal(db, commit)["state"] == "prepared"
    assert waits == [(worker._idle_poll_s, False)]  # a step that ends in error waits

    for tries in range(1, 7):
        now[0] += worker._idle_poll_s
        worker.run_step()
        assert waits == [(worker._idle_poll_s, False)] * (tries + 1)
        assert worker.held_work_level() == "interactive"  # kept: never given up

    assert worker.held_work_level() == "interactive"
    assert journal(db, commit)["state"] == "prepared"
    assert item_row(db, commit)["state"] == "committing"
    assert setup.pool.running == 0


def test_a_second_importers_empty_steps_do_not_add_tries_of_an_unrecorded_outcome(
    db: OwnedTestDatabase, music: Path, pools: Callable[..., CommitPool]
) -> None:
    setup = with_unrecorded(pools, db)
    commit = commit_of(db, music, meta=LOSSY)
    setup.level.refresh()
    now = [float(NOW + 5)]
    handed: list = []

    def publisher(
        prepared: dict,
    ) -> NoReturn:  # an error that is not a busy database: nothing is recorded
        handed.append(prepared["operation_uuid"])
        raise RuntimeError("the publish broke")

    first = setup.worker(db, music, clock=lambda: now[0], after_prepared=publisher)
    second = setup.worker(db, music, clock=lambda: now[0], after_prepared=publisher)
    waits_of(first)
    waits_of(second)
    first.run_step()
    assert handed == [commit["op"]]
    assert first.held_work_level() == "interactive"
    now[0] += first._idle_poll_s  # the first try is due after one interval

    for _ in range(4):  # the clock unmoved: the other importer's empty steps wake this one
        second.run_step()
        first.run_step()

    assert len(handed) == 2  # one try
    assert first.held_work_level() == "interactive"
    assert journal(db, commit)["state"] == "prepared"

    for tries in (2, 3):
        now[0] += first._idle_poll_s
        second.run_step()
        first.run_step()
        second.run_step()
        first.run_step()
        assert len(handed) == 1 + tries
        assert first.held_work_level() == "interactive"

    now[0] += first._idle_poll_s
    first.run_step()

    assert len(handed) == 5
    assert first.held_work_level() == "interactive"  # never given up
    assert item_row(db, commit)["state"] == "committing"
    assert setup.pool.running == 0


def test_the_first_try_of_an_unrecorded_outcome_waits_its_interval_like_the_others(
    db: OwnedTestDatabase, music: Path, pools: Callable[..., CommitPool]
) -> None:
    setup = with_unrecorded(pools, db)
    commit = commit_of(db, music, meta=LOSSY)
    setup.level.refresh()
    now = [float(NOW + 5)]
    handed: list = []

    def publisher(
        prepared: dict,
    ) -> NoReturn:  # an error that is not a busy database: nothing is recorded
        handed.append(prepared["operation_uuid"])
        raise RuntimeError("the publish broke")

    first = setup.worker(db, music, clock=lambda: now[0], after_prepared=publisher)
    second = setup.worker(db, music, clock=lambda: now[0], after_prepared=publisher)
    waits_of(first)
    waits_of(second)
    first.run_step()
    assert handed == [commit["op"]]
    assert first.held_work_level() == "interactive"

    for _ in range(4):  # the clock unmoved since the outcome went unrecorded
        second.run_step()
        first.run_step()

    assert handed == [commit["op"]]  # no try yet
    assert first.held_work_level() == "interactive"
    assert journal(db, commit)["state"] == "prepared"

    for tries in (1, 2, 3):
        now[0] += first._idle_poll_s
        for _ in range(3):
            second.run_step()
            first.run_step()
        assert len(handed) == 1 + tries  # one try per interval
        assert first.held_work_level() == "interactive"

    now[0] += first._idle_poll_s
    first.run_step()

    assert len(handed) == 5
    assert first.held_work_level() == "interactive"  # never given up
    assert item_row(db, commit)["state"] == "committing"
    assert setup.pool.running == 0


def test_with_nothing_unrecorded_and_nothing_claimable_no_slot_is_taken(
    db: OwnedTestDatabase, music: Path, pools: Callable[..., CommitPool]
) -> None:
    setup = with_unrecorded(pools, db)
    worker = setup.worker(db, music)
    slots = retries_of(worker)
    levels = claims_of(db)
    setup.level.refresh()
    asked = []
    real_acquire: Callable[..., Slot | None] = setup.pool.acquire

    def acquire(level: WorkLevel | Callable[[], WorkLevel | None], **kwargs: object) -> Slot | None:
        asked.append(level() if callable(level) else level)
        return real_acquire(level, **kwargs)

    setup.pool.acquire = acquire
    waits_of(worker)

    worker.run_step()

    assert setup.level.current() is None
    assert asked == [None] and levels == [] and slots == []


def test_an_interactive_slot_never_continues_a_server_made_import(
    db: OwnedTestDatabase, music: Path, pools: Callable[..., CommitPool]
) -> None:
    answers = iter([WorkLevel.INTERACTIVE])
    setup = pools(db, query=lambda: next(answers, None) or setup.database_level())
    worker = setup.worker(db, music, after_prepared=make_publisher(db, music))
    worker._resume_at[(db.owner_id, "an operation")] = _KeptImport(WorkLevel.BULK, 0.0)
    setup.level.refresh()
    assert setup.level.current() is WorkLevel.INTERACTIVE
    slots = retries_of(worker)
    levels = claims_of(db)
    waits_of(worker)

    worker.run_step()

    assert levels == ["interactive"]
    assert slots == []
    assert worker.held_work_level() == "bulk"


def test_each_importer_retries_only_its_own_unrecorded_outcomes(
    db: OwnedTestDatabase, music: Path, pools: Callable[..., CommitPool]
) -> None:
    setup = with_unrecorded(pools, db)
    now = [float(NOW + 5)]
    first = setup.worker(db, music, clock=lambda: now[0], after_prepared=make_publisher(db, music))
    second = setup.worker(db, music, after_prepared=make_publisher(db, music))
    commit = unrecorded_import(db, music, setup, first)
    now[0] += first._idle_poll_s  # its first try is due after one interval
    assert not second.held_work_level()
    handed: list[dict] = []
    second._hand_over = handed.append
    waits_of(second)
    setup.level.refresh()

    second.run_step()

    assert handed == []
    assert journal(db, commit)["state"] == "prepared" and first.held_work_level()

    first.run_step()

    assert item_row(db, commit)["state"] == "imported"


def test_the_import_source_answers_the_level_of_a_kept_server_made_import(
    configure_app: ConfigureApp,
) -> None:
    env = {"ENABLE_UPLOAD_COMMIT_WORKER": "true", "WORK_POOL_MAX_SLOTS": "1"}
    with TestClient(configure_app(env=env).app) as c:
        state = c.app.state
        workers = state.upload_commit_worker
        for worker in workers:  # nothing retries what the level is asked about
            assert worker.stop(timeout=WAIT_S)
        level = state.upload_sources["upload_import"]
        level.refresh()
        assert level.current() is None

        workers[1]._resume_at[(state.admin_user_id, "an operation")] = _KeptImport(
            WorkLevel.BULK, 0.0
        )
        level.refresh()
        assert level.current() is WorkLevel.BULK

        workers[1]._resume_at.clear()
        level.refresh()
        assert level.current() is None


def held_level(
    pools: Callable[..., CommitPool], db: OwnedTestDatabase, **kwargs: Unpack[_BudgetOptions]
) -> CommitPool:
    """The app's import source: the highest of the database's level and the
    levels the importers hold."""

    def query() -> WorkLevel | None:
        levels = [setup.database_level()] + [w.held_work_level() for w in setup.workers]
        return next(
            (level for level in (WorkLevel.INTERACTIVE, WorkLevel.BULK) if level in levels), None
        )

    setup = pools(db, query=query, **kwargs)
    return setup


def server_queue(db: OwnedTestDatabase, music: Path, count: int) -> list[dict]:
    return [
        commit_of(db, music, bulk=True, content=f"queued-{n}".encode(), meta=LOSSY)
        for n in range(count)
    ]


def still_waiting(db: OwnedTestDatabase, commits: list[dict]) -> int:
    return sum(journal(db, c)["state"] == "committing" for c in commits)


def continuations_of(worker: UploadCommitWorker) -> list:
    """Records the continued operation and its slot before continuing it."""
    real: Callable[..., str] = worker._retry_unrecorded
    slots: list = []

    def retry(**kwargs: object) -> str:
        if (operation := kwargs.get("only")) is not None:
            slot = worker.slot
            slots.append((operation, (slot.level, slot.count) if slot is not None else None))
        return real(**kwargs)

    worker._retry_unrecorded = retry
    return slots


def failed_messages(db: OwnedTestDatabase) -> list[dict]:
    return [
        r
        for r in sql(db, "SELECT error_message FROM upload_items")
        if r["error_message"] == FAILED_MESSAGE
    ]


@pytest.mark.parametrize("hard_maximum", [1, 12])
@pytest.mark.parametrize("point", ["publish_upload_commit", "mark_upload_commit_moved"])
# Reason: the test name alone is over the line limit
def test_a_confirmed_import_that_met_a_busy_publish_is_imported_after_the_retry_time_ahead_of_a_long_queue(  # noqa: E501
    db: OwnedTestDatabase,
    music: Path,
    pools: Callable[..., CommitPool],
    short_busy_wait: None,
    point: str,
    hard_maximum: int,
) -> None:
    setup = held_level(pools, db, hard_maximum=hard_maximum)
    queued = server_queue(db, music, 12)
    mine = commit_of(db, music, content=b"confirmed", meta=LOSSY)
    now = [float(NOW + 5)]
    held = HeldLock(db, point)
    written = failures_of(db)
    worker = setup.worker(db, music, clock=lambda: now[0], after_prepared=make_publisher(db, music))
    waited = waits_of(worker)
    continuations = continuations_of(worker)
    setup.level.refresh()
    assert setup.level.current() is WorkLevel.INTERACTIVE

    worker.run_step()

    assert held.calls == 1
    assert item_row(db, mine)["state"] == "committing"
    setup.level.refresh()
    assert setup.level.current() is WorkLevel.INTERACTIVE  # the import this instance holds

    now[0] += BUSY_RETRY_S - 1
    for _ in range(3):
        worker.run_step()

    assert held.calls == 1  # not retried before the retry time
    assert item_row(db, mine)["state"] == "committing"
    assert len(waited) == 4  # each step that found nothing waited: no spin
    assert continuations == []

    now[0] += 1
    worker.run_step()

    item = item_row(db, mine)
    assert (item["state"], item["error_message"]) == ("imported", None)
    assert still_waiting(db, queued) == 12
    assert continuations == [((mine["owner_id"], mine["op"]), (WorkLevel.INTERACTIVE, 1))]
    assert written == [] and failed_messages(db) == []
    assert not worker.held_work_level()


def test_a_server_made_import_given_back_by_a_busy_publish_is_continued_under_a_bulk_slot(
    db: OwnedTestDatabase, music: Path, pools: Callable[..., CommitPool], short_busy_wait: None
) -> None:
    setup = held_level(pools, db)
    theirs = commit_of(db, music, bulk=True, content=b"server-made", meta=LOSSY)
    now = [float(NOW + 5)]
    held = HeldLock(db, "publish_upload_commit")
    worker = setup.worker(db, music, clock=lambda: now[0], after_prepared=make_publisher(db, music))
    waits_of(worker)
    setup.level.refresh()

    worker.run_step()

    assert held.calls == 1 and journal(db, theirs)["state"] == "moved"
    users = [commit_of(db, music, content=f"confirmed-{n}".encode(), meta=LOSSY) for n in range(2)]
    queued = server_queue(db, music, 2)
    slots = continuations_of(worker)
    now[0] += BUSY_RETRY_S
    setup.level.refresh()
    assert setup.level.current() is WorkLevel.INTERACTIVE

    for _ in range(10):
        if item_row(db, theirs)["state"] == "imported":
            break
        worker.run_step()

    assert item_row(db, theirs)["state"] == "imported"
    assert slots == [((theirs["owner_id"], theirs["op"]), (WorkLevel.BULK, 1))]
    assert [item_row(db, c)["state"] for c in users] == ["imported"] * 2
    assert still_waiting(db, queued) == 2  # continued before anything new was claimed
    assert failed_messages(db) == []


def test_a_persons_unrecorded_import_is_retried_at_interactive_level_ahead_of_server_made_imports(
    db: OwnedTestDatabase, music: Path, pools: Callable[..., CommitPool]
) -> None:
    setup = held_level(pools, db)
    queued = server_queue(db, music, 12)
    mine = commit_of(db, music, content=b"confirmed", meta=LOSSY)
    publish = make_publisher(db, music)
    handed: list = []

    def publisher(prepared: dict) -> str:  # mine's first hand-over cannot record its outcome
        first = prepared["operation_uuid"] == mine["op"] and mine["op"] not in handed
        handed.append(prepared["operation_uuid"])
        return "error" if first else publish(prepared)

    now = [float(NOW + 5)]
    worker = setup.worker(db, music, clock=lambda: now[0], after_prepared=publisher)
    waits_of(worker)
    setup.level.refresh()

    worker.run_step()  # mine is claimed at interactive level; its hand-over says 'error'

    assert handed == [mine["op"]] and item_row(db, mine)["state"] == "committing"
    continuations = continuations_of(worker)
    now[0] += worker._idle_poll_s
    setup.level.refresh()
    assert setup.level.current() is WorkLevel.INTERACTIVE

    worker.run_step()

    assert item_row(db, mine)["state"] == "imported"
    assert continuations == [((mine["owner_id"], mine["op"]), (WorkLevel.INTERACTIVE, 1))]
    assert still_waiting(db, queued) == 12
    assert not worker.held_work_level()


def _no_room_question(path: object) -> NoReturn:
    raise AssertionError("an unfinished import asks no room question")


def test_a_handed_back_import_raises_the_import_source_to_its_level(
    db: OwnedTestDatabase, music: Path, pools: Callable[..., CommitPool]
) -> None:
    setup = held_level(pools, db)
    mine = commit_of(db, music, content=b"confirmed", meta=LOSSY)
    publish = make_publisher(db, music)
    handed: list = []

    def publisher(prepared: dict) -> str:  # its first hand-over cannot record its outcome
        handed.append(prepared["operation_uuid"])
        return "error" if len(handed) == 1 else publish(prepared)

    waiting = WaitingWork(clock=lambda: 0.0, reader=_no_room_question)
    now = [float(NOW + 5)]
    worker = setup.worker(
        db, music, clock=lambda: now[0], after_prepared=publisher, waiting_work=waiting
    )
    waits_of(worker)
    setup.level.refresh()

    worker.run_step()

    assert handed == [mine["op"]] and item_row(db, mine)["state"] == "committing"
    setup.level.refresh()
    assert setup.level.current() is None  # nothing due while it waits on the list
    continuations = continuations_of(worker)

    waiting.pass_due(LOOK_INTERVAL_S)

    assert setup.level.current() is WorkLevel.INTERACTIVE
    worker.run_step()
    assert item_row(db, mine)["state"] == "imported"
    assert continuations == [((mine["owner_id"], mine["op"]), (WorkLevel.INTERACTIVE, 1))]


def failing_lookups(db: OwnedTestDatabase) -> list[tuple[object, ...]]:
    """The kept import's lookup raises an error that is not a busy database;
    each call is counted."""
    calls: list = []

    def lookup(*args: object, **kwargs: object) -> NoReturn:
        calls.append(args)
        raise sqlite3.OperationalError("disk I/O error")

    db.list_upload_commit_journals_to_resume = lookup
    return calls


def test_a_kept_import_whose_lookup_fails_waits_before_its_next_try(
    db: OwnedTestDatabase, music: Path
) -> None:
    mine = commit_of(db, music, meta=LOSSY)
    now = [float(NOW + 5)]
    worker = make_commit_worker(
        db, music, clock=lambda: now[0], after_prepared=lambda prepared: "error"
    )
    key = (mine["owner_id"], mine["op"])
    assert worker.process_one() == "error"  # its outcome could not be recorded: kept
    now[0] += worker._idle_poll_s  # its try is due
    lookups = failing_lookups(db)

    first = worker.process_one()
    assert len(lookups) == 1
    assert must(worker._resume_at[key].resume_at) > now[0]  # not due again before an interval
    second = worker.process_one()

    assert len(lookups) == 1  # no second lookup with the clock unmoved
    assert (first, second) == ("error", "idle")  # after the error the base waits
    assert worker.held_work_level() == "interactive"  # kept: never given up
    assert item_row(db, mine)["state"] == "committing"


def test_a_kept_import_whose_lookup_fails_waits_on_the_list_again_untold(
    db: OwnedTestDatabase, music: Path, caplog: pytest.LogCaptureFixture
) -> None:
    mine = commit_of(db, music, meta=LOSSY)
    waiting = WaitingWork(clock=lambda: 0.0, reader=_no_room_question)
    worker = make_commit_worker(
        db,
        music,
        clock=lambda: float(NOW + 5),
        after_prepared=lambda prepared: "error",
        waiting_work=waiting,
    )
    key = (mine["owner_id"], mine["op"])
    line = (
        f"An upload's import of user {mine['owner_id']} could not be finished now;"
        " it is tried again later."
    )

    with caplog.at_level(logging.INFO, logger="uvicorn.error"):
        assert worker.process_one() == "error"
        waiting.pass_due(LOOK_INTERVAL_S)  # the list hands it back
        assert worker.held_work_level() == "interactive"
        lookups = failing_lookups(db)

        first = worker.process_one()
        assert len(lookups) == 1
        assert worker._resume_at[key] == _KeptImport(
            WorkLevel.INTERACTIVE, None
        )  # no time of its own
        assert worker.held_work_level() is None
        second = worker.process_one()

        assert len(lookups) == 1
        assert (first, second) == ("error", "idle")

    lines = [r.getMessage() for r in caplog.records if r.name == "uvicorn.error"]
    assert lines.count(line) == 1  # told once
    assert item_row(db, mine)["state"] == "committing"


class LastingLock:
    """A second connection holds the write lock (``BEGIN IMMEDIATE``) until
    ``free()``. While it holds it, the named reads answer as a busy database
    (a read takes no lock beside a writer, so SQLite's busy answer is raised)."""

    def __init__(self, db: OwnedTestDatabase, *, reads: tuple[str, ...] = ()) -> None:
        self._other = sqlite3.connect(db.context.database_path, isolation_level=None, timeout=0)
        self._other.execute("BEGIN IMMEDIATE")
        self.held = True
        for name in reads:
            current = getattr(db, name)

            def read(
                *args: object, real: Callable[..., object] = current, **kwargs: object
            ) -> object:
                if self.held:
                    raise sqlite_error("database is locked")
                return real(*args, **kwargs)

            setattr(db, name, read)

    def free(self) -> None:
        if self.held:
            self.held = False
            self._other.execute("ROLLBACK")
            self._other.close()


def grants_of(pool: WorkPool) -> list[tuple[WorkLevel, int]]:
    """The level and size of every slot the pool grants, then the slot."""
    real: Callable[..., Slot | None] = pool.acquire
    granted: list[tuple[WorkLevel, int]] = []

    def acquire(level: WorkLevel | Callable[[], WorkLevel | None], **kwargs: object) -> Slot | None:
        slot = real(level, **kwargs)
        if slot is not None:
            granted.append((slot.level, slot.count))
        return slot

    pool.acquire = acquire
    return granted


def generic_retries_of(worker: UploadCommitWorker) -> list[tuple[WorkLevel, int] | None]:
    """The slot each retry of unrecorded outcomes (not a continued import) ran
    under, then the retry."""
    real: Callable[..., str] = worker._retry_unrecorded
    slots: list[tuple[WorkLevel, int] | None] = []

    def retry(**kwargs: object) -> str:
        if kwargs.get("only") is None:
            slots.append(
                (worker.slot.level, worker.slot.count) if worker.slot is not None else None
            )
        return real(**kwargs)

    worker._retry_unrecorded = retry
    return slots


@pytest.mark.parametrize("hard_maximum", [1, 12])
@pytest.mark.parametrize("busy", ["lookup", "write"])
def test_a_kept_import_under_a_lasting_lock_is_tried_once_per_retry_time(
    db: OwnedTestDatabase,
    music: Path,
    pools: Callable[..., CommitPool],
    short_busy_wait: None,
    busy: str,
    hard_maximum: int,
) -> None:
    setup = held_level(pools, db, hard_maximum=hard_maximum)
    mine = commit_of(db, music, content=b"confirmed", meta=LOSSY)
    now = [float(NOW + 5)]
    HeldLock(db, "publish_upload_commit")
    written = failures_of(db)
    worker = setup.worker(db, music, clock=lambda: now[0], after_prepared=make_publisher(db, music))
    waited = waits_of(worker)
    setup.level.refresh()
    worker.run_step()
    assert journal(db, mine)["state"] == "moved" and worker.held_work_level() == "interactive"
    slots = continuations_of(worker)
    granted = grants_of(setup.pool)
    continuation = ((mine["owner_id"], mine["op"]), (WorkLevel.INTERACTIVE, 1))

    lock = LastingLock(
        db, reads=("list_upload_commit_journals_to_resume",) if busy == "lookup" else ()
    )
    try:
        for window in range(1, 4):
            now[0] += BUSY_RETRY_S
            for _ in range(3):
                worker.run_step()
            assert slots == [continuation] * window  # one try per retry time
            assert len(granted) == 3 * window  # one grant per step, none spent back to back
            assert waited[-3:] == [BUSY_RETRY_S] * 3
            assert item_row(db, mine)["state"] == "committing"
    finally:
        lock.free()

    now[0] += BUSY_RETRY_S
    worker.run_step()

    assert len(slots) == 4
    item = item_row(db, mine)
    assert (item["state"], item["error_message"]) == ("imported", None)
    assert written == [] and failed_messages(db) == []
    assert worker.held_work_level() is None


@pytest.mark.parametrize("hard_maximum", [1, 12])
def test_before_its_retry_time_no_other_path_continues_a_kept_import(
    db: OwnedTestDatabase,
    music: Path,
    pools: Callable[..., CommitPool],
    short_busy_wait: None,
    hard_maximum: int,
) -> None:
    setup = held_level(pools, db, hard_maximum=hard_maximum)
    theirs = commit_of(db, music, bulk=True, content=b"server-made", meta=LOSSY)
    now = [float(NOW + 5)]
    held = HeldLock(db, "publish_upload_commit")
    worker = setup.worker(db, music, clock=lambda: now[0], after_prepared=make_publisher(db, music))
    waits_of(worker)
    setup.level.refresh()
    worker.run_step()
    assert held.calls == 1 and journal(db, theirs)["state"] == "moved"
    generic = generic_retries_of(worker)
    now[0] += BUSY_RETRY_S - 1
    setup.level.refresh()
    assert setup.level.current() is WorkLevel.BULK

    worker.run_step()  # a bulk slot whose claim finds nothing
    assert held.calls == 1
    assert worker.process_one() == "idle"

    assert held.calls == 1
    assert generic == []
    assert journal(db, theirs)["state"] == "moved" and item_row(db, theirs)["state"] == "committing"

    now[0] += 1
    assert worker.process_one() == "imported"
    assert held.calls == 2


def test_the_import_source_answers_the_level_of_an_import_an_importer_holds(
    configure_app: ConfigureApp,
) -> None:
    env = {"ENABLE_UPLOAD_COMMIT_WORKER": "true", "WORK_POOL_MAX_SLOTS": "1"}
    with TestClient(configure_app(env=env).app) as c:
        state = c.app.state
        workers = state.upload_commit_worker
        for worker in workers:  # nothing continues what the level is asked about
            assert worker.stop(timeout=WAIT_S)
        level = state.upload_sources["upload_import"]
        key = (state.admin_user_id, "an operation")
        workers[1]._resume_at[key] = _KeptImport(WorkLevel.INTERACTIVE, 0.0)
        level.refresh()
        assert level.current() is WorkLevel.INTERACTIVE

        workers[1]._resume_at[key] = _KeptImport(WorkLevel.BULK, 0.0)
        level.refresh()
        assert level.current() is WorkLevel.BULK


@pytest.mark.parametrize("point", ["prepare_upload_commit", "mark_upload_commit_moved"])
def test_an_error_that_is_not_busy_still_fails_the_import(
    db: OwnedTestDatabase, music: Path, pools: Callable[..., CommitPool], point: str
) -> None:
    setup = pools(db)
    commit = commit_of(db, music, meta=LOSSY)
    setup.level.refresh()

    def broken(**kwargs: object) -> NoReturn:
        raise sqlite3.OperationalError("disk I/O error")

    setattr(db, point, broken)
    worker = setup.worker(db, music, after_prepared=make_publisher(db, music))
    waited = waits_of(worker)

    worker.run_step()

    assert BUSY_RETRY_S not in waited
    assert journal(db, commit)["state"] == "failed"
    item = item_row(db, commit)
    assert (item["state"], item["error_message"]) == ("review_ready", FAILED_MESSAGE)


def attempts_of(db: OwnedTestDatabase, *names: str) -> dict[str, int]:
    """Counts every call of the named database methods, then makes the call."""
    counted = dict.fromkeys(names, 0)
    for name in names:
        current = getattr(db, name)

        def count(
            *args: object, real: Callable[..., object] = current, name: str = name, **kwargs: object
        ) -> object:
            counted[name] += 1
            return real(*args, **kwargs)

        setattr(db, name, count)
    return counted


# Reason: the test name alone is over the line limit
def test_a_failed_prepare_with_a_busy_failure_write_and_a_busy_release_frees_the_lease_after_the_retry_time(  # noqa: E501
    db: OwnedTestDatabase, music: Path, pools: Callable[..., CommitPool], short_busy_wait: None
) -> None:
    setup = pools(db)
    commit = commit_of(db, music, meta=LOSSY)
    setup.level.refresh()
    locks: list[LastingLock] = []

    def broken(
        **kwargs: object,
    ) -> NoReturn:  # the prepare fails; its failure write and the release then meet a lock
        if not locks:
            locks.append(LastingLock(db))
        raise sqlite3.OperationalError("disk I/O error")

    db.prepare_upload_commit = broken
    counted = attempts_of(db, "fail_upload_commit", "release_upload_commit_lease")
    written = failures_of(db)
    now = [float(NOW + 5)]
    worker = setup.worker(db, music, clock=lambda: now[0], after_prepared=make_publisher(db, music))
    waited: list[float | None] = []

    def wait(seconds: float | None) -> None:
        waited.append(seconds)
        if seconds == BUSY_RETRY_S and len(waited) == 2:  # the lock goes, the retry time passes
            locks[0].free()
            now[0] += BUSY_RETRY_S

    worker._wait = wait

    try:
        worker.run_step()
    finally:
        for lock in locks:
            lock.free()

    # The failure's own try, the base's give-back once the slot is released, one
    # more a retry time later, then the one after the lock went: a bounded count.
    assert counted["release_upload_commit_lease"] == 4
    assert waited == [BUSY_RETRY_S] * 3
    assert written == ["fail_upload_commit"]  # tried under the lock, not written
    assert (journal(db, commit)["state"], journal(db, commit)["lease_boot_id"]) == (
        "committing",
        None,
    )
    assert item_row(db, commit)["lease_boot_id"] is None  # no restart needed
    assert setup.pool.running == 0

    worker.run_step()

    assert journal(db, commit)["state"] == "failed"
    item = item_row(db, commit)
    assert (item["state"], item["error_message"]) == ("review_ready", FAILED_MESSAGE)
    assert counted["fail_upload_commit"] == 2 and len(failed_messages(db)) == 1
    assert worker.process_one() == "idle"


# ── several threads ──────────────────────────────────────────────────────


class GatedProbe(FakeProbe):
    """Counts the probes running at once; the first ``parties`` of them wait for each other."""

    def __init__(self, parties: int) -> None:
        super().__init__()
        self._lock = threading.Lock()
        self.active = 0
        self.most = 0
        self.opened = False
        self.barrier = threading.Barrier(
            parties, timeout=WAIT_S, action=lambda: setattr(self, "opened", True)
        )

    def __call__(self, path: Path, **kwargs: Unpack[ProbeKwargs]) -> dict:
        with self._lock:
            self.active += 1
            self.most = max(self.most, self.active)
        try:
            if not self.opened:
                self.barrier.wait()
            return super().__call__(path, **kwargs)
        finally:
            with self._lock:
                self.active -= 1


@pytest.mark.parametrize("hard_maximum", [1, 12])
def test_never_more_slots_held_than_the_budget_across_instances(
    db: OwnedTestDatabase, music: Path, pools: Callable[..., CommitPool], hard_maximum: int
) -> None:
    setup = pools(db, hard_maximum=hard_maximum)
    budget = setup.pool.budget
    count = budget + 3
    commits = [
        commit_of(db, music, bulk=True, content=f"audio-{n}".encode(), meta=LOSSY)
        for n in range(count)
    ]
    prepared = Prepared(db, count)
    probe = GatedProbe(parties=budget)
    workers = [
        setup.worker(db, music, probe=probe, idle_poll_s=60) for _ in range(max(2, hard_maximum))
    ]
    setup.level.refresh()

    for worker in workers:
        worker.start()
    assert prepared.all_done.wait(WAIT_S)

    assert probe.most == budget
    assert [journal(db, c)["state"] for c in commits] == ["prepared"] * count


class OneCoreProbe(FakeProbe):
    """The bulk imports are held inside their probe; counts them inside at once;
    the interactive import records the slots the pool held beside it."""

    def __init__(self, pool: WorkPool, bulk_folders: set[Path], first: Path) -> None:
        super().__init__()
        self._pool, self._bulk, self._first = pool, bulk_folders, first
        self._lock = threading.Lock()
        self.background = 0
        self.most_background = 0
        self.bulk_entered = threading.Event()
        self.release_bulk = threading.Event()
        self.held_beside_interactive: list[int] = []

    def __call__(self, path: Path, **kwargs: Unpack[ProbeKwargs]) -> dict:
        if Path(path).parent not in self._bulk:
            self.held_beside_interactive.append(self._pool.running)
            return super().__call__(path, **kwargs)
        with self._lock:
            self.background += 1
            self.most_background = max(self.most_background, self.background)
        try:
            if Path(path).parent == self._first:
                self.bulk_entered.set()
                self.release_bulk.wait()
            return super().__call__(path, **kwargs)
        finally:
            with self._lock:
                self.background -= 1


def test_at_one_core_a_confirmed_import_runs_beside_a_lone_bulk_job(
    db: OwnedTestDatabase, music: Path, pools: Callable[..., CommitPool]
) -> None:
    setup = pools(db, hard_maximum=1)
    assert (setup.pool.hard_maximum, setup.pool.budget) == (1, 1)
    bulk = commit_of(db, music, bulk=True, content=b"bulk-1", meta=LOSSY)
    second = commit_of(db, music, bulk=True, content=b"bulk-2", meta=LOSSY)
    prepared = Prepared(db, 3)
    probe = OneCoreProbe(
        setup.pool, {bulk["source"].parent, second["source"].parent}, bulk["source"].parent
    )
    try:
        workers = [setup.worker(db, music, probe=probe, idle_poll_s=60) for _ in range(2)]
        setup.level.refresh()
        for worker in workers:
            worker.start()
        assert probe.bulk_entered.wait(WAIT_S)
        later = commit_of(db, music, content=b"interactive", meta=LOSSY)
        setup.level.refresh()
        assert prepared.event_for(later["owner_id"], later["op"]).wait(WAIT_S)
        assert journal(db, later)["state"] == "prepared"
        probe.release_bulk.set()
        assert prepared.all_done.wait(WAIT_S)

        assert probe.held_beside_interactive == [2]  # the bulk slot and the user's
        assert probe.most_background == 1
        assert journal(db, bulk)["state"] == journal(db, second)["state"] == "prepared"
    finally:
        probe.release_bulk.set()
        setup.close()
        prepared.restore()


# ── the app ──────────────────────────────────────────────────────────────


def test_the_app_runs_its_importers_on_one_shared_source_and_turns(
    configure_app: ConfigureApp,
) -> None:
    env = {"ENABLE_UPLOAD_COMMIT_WORKER": "true", "WORK_POOL_MAX_SLOTS": "1"}
    with TestClient(configure_app(env=env).app) as c:
        state = c.app.state
        workers = state.upload_commit_worker
        assert len(workers) == max(2, state.work_pool.hard_maximum) == 2
        assert all(isinstance(w, UploadCommitWorker) and w.is_alive() for w in workers)
        sources = state.upload_sources
        level = sources["upload_import"]
        assert isinstance(level, SourceLevel) and level in state.work_pool._source_levels
        assert all(w._sources is sources for w in workers)
        assert len({id(w._turns) for w in workers}) == 1 and isinstance(
            workers[0]._turns, UserTurns
        )
        assert workers[0].job_id(1) != workers[1].job_id(1)
        assert [w.level for w in workers] == [level] * 2
        assert len({id(w._unusable_named) for w in workers}) == 1
        # A conversion failure no write could record waits in the app's own list.
        assert state.conversion_orchestrator.waiting_work is state.waiting_work

        for worker in workers:  # nothing claims what the level is asked about
            assert worker.stop(timeout=WAIT_S)
        database = state.database
        mine = accept(
            database,
            ready_item(database, state.upload_receipt.uploads_root, owner_id=state.admin_user_id),
        )
        level.refresh()
        assert level.current() is WorkLevel.INTERACTIVE
        sql(
            database,
            "UPDATE upload_commit_journal SET decided_by = 'server'"
            " WHERE owner_id = ? AND operation_uuid = ?",
            (mine["owner_id"], mine["op"]),
        )
        level.refresh()
        assert level.current() is WorkLevel.BULK


def test_a_commit_routes_refresh_wakes_an_importer(open_app_client: OpenAppClient) -> None:
    env = {"ENABLE_UPLOAD_COMMIT_WORKER": "true", "WORK_POOL_MAX_SLOTS": "1"}
    with open_app_client(env=env) as c:
        state = c.app.state
        database = state.database
        # Nothing but the commit route may raise the import level: the pool's own
        # clock and the app's importers are stopped, and the one importer below
        # sits on an idle source with a long idle interval.
        assert state.work_pool_clock.stop(timeout=WAIT_S)
        for worker in state.upload_commit_worker:
            assert worker.stop(timeout=WAIT_S)
        importer = make_commit_worker(
            database,
            state.settings.music_library_dir.resolve(),
            boot_id=state.boot_id,
            ledger=state.storage_ledger,
            pool=state.work_pool,
            sources=state.upload_sources,
            turns=UserTurns(),
            instance=0,
            idle_poll_s=60,
        )
        state.upload_commit_worker = [importer]
        level = state.upload_sources["upload_import"]
        level.refresh()
        assert level.current() is None
        prepared = Prepared(database, 1)
        importer.start()

        staged = ready_item(
            database, state.upload_receipt.uploads_root, owner_id=state.admin_user_id
        )
        response = c.post(
            f"/tracks/uploads/items/{staged['item_uuid']}/commit",
            json={
                "operation_uuid": str(uuid.uuid4()),
                "base_review_version": 0,
                "edits": {},
                "write_tags": False,
                "acknowledged_duplicates": {"library_tracks": [], "staged_items": []},
            },
        )
        assert response.status_code == 202, response.text

        assert prepared.all_done.wait(WAIT_S)
        states = {row["state"] for row in sql(database, "SELECT state FROM upload_commit_journal")}
        assert states == {"prepared"}
