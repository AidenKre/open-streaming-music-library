"""Validation of each audio item ends with the duplicate check, run in the same
bounded validation worker after the probe; `validating` becomes `review_ready`
only after the duplicate check has completed; claims go by boot id. One worker
step takes the next item, probes it, computes its identity, and in one
transaction stores the identity, the detected metadata and the report and moves
it to review_ready."""

import errno
import json
import os
import threading
from collections.abc import Callable, Iterator
from pathlib import Path
from typing import Literal, Required, TypedDict, Unpack

import pytest

from app.core.job_runtime import CancelTokens
from app.services import import_archive, upload_errors, upload_validation, upload_zip
from app.services.duplicate_detection import DuplicateMatch, LayerCoverage
from app.services.ffmpeg_runner import ToolOptions
from app.services.import_archive import ArchiveStopped
from app.services.storage_ledger import UPLOAD_SOURCE
from app.services.upload_validation import (
    CheckOutcome,
    ValidationFailed,
    ValidationInterrupted,
    staged_identity_columns,
    validation_token_key,
)
from app.services.work_pool import Between, Slot, Stop, WorkLevel, WorkPool
from tests.conftest import acquire_on_own_thread
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_worker_fixtures import sql
from tests.manual_clock import ManualClock
from tests.owned_database import add_test_user
from tests.pool_rig import SourcePoolRig
from tests.rows import must
from tests.upload_validation_fixtures import (
    BOOT,
    DEAD_BOOT,
    FINGERPRINTER,
    FakeCompute,
    FakeProbe,
    detected,
    identity_row,
    item_row,
    make_worker,
    report_of,
    source_rows,
    stage_item,
)

EMPTY_COVERAGE = {"library_pending": 0, "library_failed": 0, "library_not_comparable": 0}


@pytest.fixture
def root(uploads_root: Path) -> Path:
    return uploads_root


def test_an_item_waiting_for_validation_has_no_report_and_no_detected_metadata(
    db: OwnedTestDatabase, root: Path
) -> None:
    staged = stage_item(db, root)

    row = item_row(db, staged)
    assert (row["state"], row["duplicate_report"], row["detected_metadata"]) == (
        "validating",
        None,
        None,
    )
    assert identity_row(db, staged) is None


def test_one_step_validates_the_next_item_into_review_ready(
    db: OwnedTestDatabase, root: Path
) -> None:
    staged = stage_item(db, root, content=b"audio-A")
    compute = FakeCompute()
    worker = make_worker(db, root, compute=compute)

    worker.process_one()

    row = item_row(db, staged)
    assert row["state"] == "review_ready"
    assert row["kind"] == "audio"
    assert row["lease_boot_id"] is None
    assert row["review_version"] == 0
    assert (row["error_code"], row["error_message"], row["error_retryable"]) == (None, None, None)
    assert json.loads(row["detected_metadata"]) == detected()
    # The stored identity is exactly the identity columns of what was computed.
    expected = staged_identity_columns(compute(staged["source"], "flac"))
    stored = must(identity_row(db, staged))
    assert {k: stored[k] for k in expected} == expected
    assert report_of(db, staged) == {
        "v": 1,
        "status": "complete",
        "exact": {"subject_state": "current", **EMPTY_COVERAGE},
        "fingerprint": {"subject_state": "unavailable", **EMPTY_COVERAGE},
        "matches": [],
    }


def test_validation_leaves_the_source_and_its_quota_row_in_place(
    db: OwnedTestDatabase, root: Path
) -> None:
    staged = stage_item(db, root, content=b"audio-A")

    make_worker(db, root).process_one()

    assert staged["source"].read_bytes() == b"audio-A"
    assert item_row(db, staged)["source_path"] == str(staged["source"])
    assert source_rows(db, staged) == [{"purpose": UPLOAD_SOURCE, "bytes": 7}]


def test_a_probe_stopped_by_a_signal_keeps_the_source_for_a_retry(
    db: OwnedTestDatabase, root: Path
) -> None:
    import signal

    from app.services.ffmpeg_runner import CaptureResult

    staged = stage_item(db, root, content=b"audio-A")

    def probe(path: Path, **kwargs: Unpack[_ProbeLimits]) -> dict:
        return upload_validation.probe_upload(
            path, run=lambda cmd, **kw: CaptureResult(-signal.SIGTERM, b"", ""), **kwargs
        )

    make_worker(db, root, probe=probe).process_one()

    row = item_row(db, staged)
    assert (row["state"], row["error_code"], row["error_retryable"]) == (
        "failed",
        "upload_validation_failed",
        1,
    )
    assert staged["source"].read_bytes() == b"audio-A"


def _assert_kept_for_a_retry(db: OwnedTestDatabase, staged: dict) -> None:
    row = item_row(db, staged)
    assert (row["state"], row["error_code"], row["error_retryable"]) == (
        "failed",
        "upload_validation_failed",
        1,
    )
    assert row["source_path"] == str(staged["source"])
    assert source_rows(db, staged) == [{"purpose": UPLOAD_SOURCE, "bytes": 7}]


def test_a_file_from_an_archive_checked_while_the_uploads_folder_is_away_keeps_its_source(
    db: OwnedTestDatabase, root: Path
) -> None:
    archive = stage_item(db, root, state="review_ready")
    sql(
        db,
        "UPDATE upload_items SET state = 'expanded', kind = 'zip' WHERE item_uuid = ?",
        (archive["item_uuid"],),
    )
    child = stage_item(db, root, content=b"audio-A", batch_uuid=archive["batch_uuid"])
    sql(
        db,
        "UPDATE upload_items SET parent_item_uuid = ?, member_order_key = 'a.flac' "
        "WHERE item_uuid = ?",
        (archive["item_uuid"], child["item_uuid"]),
    )
    root.rename(root.with_name("away"))
    probe = FakeProbe()

    make_worker(db, root, probe=probe).process_one()

    assert probe.calls == []
    _assert_kept_for_a_retry(db, child)


def test_a_probe_that_loses_the_uploads_folder_does_not_judge_the_file(
    db: OwnedTestDatabase, root: Path
) -> None:
    staged = stage_item(db, root, content=b"audio-A")
    probe = FakeProbe(ValidationFailed(upload_errors.upload_invalid_audio()))
    probe.mid = lambda: root.rename(root.with_name("away"))

    make_worker(db, root, probe=probe).process_one()

    _assert_kept_for_a_retry(db, staged)


def test_an_uploads_folder_that_cannot_be_looked_at_counts_as_away(
    db: OwnedTestDatabase, root: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    staged = stage_item(db, root, content=b"audio-A")
    probe = FakeProbe(ValidationFailed(upload_errors.upload_invalid_audio()))
    real_stat = os.stat

    def stale(path: str | os.PathLike[str], *, follow_symlinks: bool = True) -> os.stat_result:
        if os.fspath(path) == str(root):
            raise OSError(errno.ESTALE, "stale file handle")
        return real_stat(path, follow_symlinks=follow_symlinks)

    probe.mid = lambda: monkeypatch.setattr(os, "stat", stale)

    make_worker(db, root, probe=probe).process_one()

    _assert_kept_for_a_retry(db, staged)


def test_a_long_check_never_moves_the_time_of_its_batch_back(
    db: OwnedTestDatabase, root: Path
) -> None:
    long = stage_item(db, root, content=b"long", progress_at=1)
    short = stage_item(db, root, content=b"short", progress_at=2, batch_uuid=long["batch_uuid"])
    clock = ManualClock(1000)
    probe = FakeProbe()

    def finish_the_other_file() -> None:
        clock.advance(40)
        make_worker(db, root, clock=clock).process_one()
        clock.advance(20)

    probe.mid = finish_the_other_file

    make_worker(db, root, probe=probe, clock=clock).process_one()

    assert item_row(db, short)["updated_at"] == 1040
    assert item_row(db, long)["updated_at"] == 1060
    [batch] = sql(
        db, "SELECT updated_at FROM upload_batches WHERE batch_uuid = ?", (long["batch_uuid"],)
    )
    assert batch["updated_at"] == 1060


def test_the_identity_is_computed_from_the_staged_source_with_the_probed_codec_and_duration(
    db: OwnedTestDatabase, root: Path
) -> None:
    staged = stage_item(db, root)
    compute = FakeCompute()
    worker = make_worker(
        db,
        root,
        compute=compute,
        fingerprinter=FINGERPRINTER,
        probe=FakeProbe(
            detected(
                "alac", duration_s=31.25, mime="audio/mp4", container="mov,mp4,m4a,3gp,3g2,mj2"
            )
        ),
    )

    worker.process_one()

    [call] = compute.calls
    assert call["path"] == staged["source"]
    assert call["codec_hint"] == "alac"
    assert call["fingerprinter"] is FINGERPRINTER
    assert call["known_duration_s"] == 31.25
    assert call["low_priority"] is True


def test_an_unknown_probed_duration_is_passed_as_unknown_never_zero(
    db: OwnedTestDatabase, root: Path
) -> None:
    stage_item(db, root)
    compute = FakeCompute()

    make_worker(db, root, compute=compute, probe=FakeProbe(detected(duration_s=None))).process_one()

    assert compute.calls[0]["known_duration_s"] is None


def test_the_probe_reads_the_staged_source(db: OwnedTestDatabase, root: Path) -> None:
    staged = stage_item(db, root)
    probe = FakeProbe()

    make_worker(db, root, probe=probe).process_one()

    [call] = probe.calls
    assert call["path"] == staged["source"]


def test_with_nothing_to_validate_a_step_is_idle_and_changes_nothing(
    db: OwnedTestDatabase, root: Path
) -> None:
    staged = stage_item(db, root, state="review_ready")
    before = item_row(db, staged)
    probe = FakeProbe()

    outcome = make_worker(db, root, probe=probe).process_one()

    assert outcome == "idle"
    assert probe.calls == []
    assert item_row(db, staged) == before


def test_an_item_held_by_this_process_is_not_taken_again(db: OwnedTestDatabase, root: Path) -> None:
    stage_item(db, root, lease=BOOT)
    probe = FakeProbe()

    assert make_worker(db, root, probe=probe).process_one() == "idle"
    assert probe.calls == []


def test_an_item_left_by_a_dead_process_is_taken(db: OwnedTestDatabase, root: Path) -> None:
    staged = stage_item(db, root, lease=DEAD_BOOT)

    make_worker(db, root).process_one()

    assert item_row(db, staged)["state"] == "review_ready"


def test_items_are_validated_in_the_order_their_bytes_arrived(
    db: OwnedTestDatabase, root: Path
) -> None:
    later = stage_item(db, root, content=b"later", progress_at=2000)
    first = stage_item(db, root, content=b"first", progress_at=1000)
    probe = FakeProbe()
    worker = make_worker(db, root, probe=probe)

    worker.process_one()
    assert (item_row(db, first)["state"], item_row(db, later)["state"]) == (
        "review_ready",
        "validating",
    )
    worker.process_one()
    assert [c["path"] for c in probe.calls] == [first["source"], later["source"]]


def test_the_claim_stamps_this_process_while_the_item_is_worked_on(
    db: OwnedTestDatabase, root: Path
) -> None:
    staged = stage_item(db, root)
    seen = []
    probe = FakeProbe()
    probe.mid = lambda: seen.append(
        sql(
            db,
            "SELECT state, lease_boot_id FROM upload_items WHERE item_uuid = ?",
            (staged["item_uuid"],),
        )
    )

    make_worker(db, root, probe=probe).process_one()

    assert seen == [[{"state": "validating", "lease_boot_id": BOOT}]]


def test_an_item_of_another_owner_is_validated_as_that_owners(
    db: OwnedTestDatabase, root: Path
) -> None:
    sam = add_test_user(db, "sam")
    staged = stage_item(db, root, owner_id=sam)

    make_worker(db, root).process_one()

    assert item_row(db, staged)["state"] == "review_ready"
    assert must(identity_row(db, staged))["owner_id"] == sam


def test_a_checker_uses_the_matcher_parameters_of_the_settings_it_was_handed(
    db: OwnedTestDatabase, root: Path
) -> None:
    from app import config
    from app.services.duplicate_detection import MatcherParams

    handed = config.settings.model_copy(
        update={"fp_max_offset": 7, "fp_strong": 0.95, "fp_possible": 0.6}
    )
    assert MatcherParams.from_settings(handed) != MatcherParams.from_settings(config.settings)

    worker = make_worker(db, root, settings=handed)

    assert worker._params == MatcherParams.from_settings(handed)


def test_a_step_reports_its_result_as_a_check_outcome(db: OwnedTestDatabase, root: Path) -> None:
    stage_item(db, root, content=b"audio-A")

    outcome = make_worker(db, root).process_one()

    assert isinstance(outcome, CheckOutcome)
    assert outcome is CheckOutcome.REVIEW_READY
    assert [(m.name, m.value) for m in CheckOutcome] == [
        ("IDLE", "idle"),
        ("BUSY", "busy"),
        ("STALE", "stale"),
        ("FAILED", "failed"),
        ("ERROR", "error"),
        ("CANCELLED", "cancelled"),
        ("INTERRUPTED", "interrupted"),
        ("REVIEW_READY", "review_ready"),
        ("EXPANDED", "expanded"),
        ("DUPLICATE", "duplicate"),
        ("COMMITTING", "committing"),
    ]


# ── an uploaded ZIP waits for an unpack slot holding no pool slot ────────

WAIT_S = 10  # an upper bound only; every wait ends on an event
ZIP_BYTES = b"PK\x03\x04 an uploaded archive"
LOSSY = detected("mp3", mime="audio/mpeg", container="mp3")


class _ProbeLimits(TypedDict, total=False):
    timeout_s: float
    options: Required[ToolOptions]


class CountedSlots:
    """Stands in for the semaphore of ``upload_zip.unpack_slots``: counts what is held and the
    most held at once; ``on_wait`` runs once, the first time a blocking
    acquire finds no slot free."""

    def __init__(self, count: int) -> None:
        self._free = count
        self._cond = threading.Condition()
        self.held = 0
        self.most = 0
        self.on_wait: Callable[[], object] | None = None

    def _take(self) -> bool:
        if self._free == 0:
            return False
        self._free -= 1
        self.held += 1
        self.most = max(self.most, self.held)
        return True

    def acquire(self, blocking: bool = True, timeout: float | None = None) -> bool:
        with self._cond:
            if self._take():
                return True
        if not blocking:
            return False
        hook, self.on_wait = self.on_wait, None
        if hook is not None:
            hook()
        with self._cond:
            self._cond.wait_for(lambda: self._free > 0, timeout)
            return self._take()

    def release(self) -> None:
        with self._cond:
            self._free += 1
            self.held -= 1
            self._cond.notify_all()


class ZipPool(SourcePoolRig):
    """A real work pool on an injected clock (``now``), with the checkers'
    shared source level and turns, as the app makes them; the level's wake
    does nothing and workers are numbered from one."""

    def __init__(self, db: OwnedTestDatabase, *, hard_maximum: int, budget: int) -> None:
        self.now = 1000.0
        super().__init__(
            db,
            source="upload_check",
            queue_level=lambda **kw: upload_validation.upload_check_level(db, **kw),
            make_worker=make_worker,
            hard_maximum=hard_maximum,
            budget=budget,
            clock=lambda: self.now,
            wake=False,
            first_instance=1,
        )


class Expansion:
    """The checker's ``zip_handler``: records what is held while it runs,
    waits for ``hold`` when given, then returns or raises ``result``."""

    def __init__(
        self,
        pool: WorkPool,
        slots: "CountedSlots | NoFreeUnpackSlot",
        result: CheckOutcome | BaseException = CheckOutcome.EXPANDED,
        hold: threading.Event | None = None,
        during: Callable[[], object] | None = None,
    ) -> None:
        self._pool, self._slots = pool, slots
        self.result, self.hold, self.during = result, hold, during
        self.seen: list[tuple[str, int, int, int]] = []
        self.order: list[str] | None = None

    def __call__(self, claimed: dict, *, token: object, stopping: object) -> CheckOutcome:
        running = self._pool.snapshot().running
        self.seen.append(
            (
                claimed["item_uuid"],
                running[WorkLevel.INTERACTIVE],
                running[WorkLevel.BULK],
                self._slots.held,
            )
        )
        if self.order is not None:
            self.order.append("zip")
        if self.during is not None:
            self.during()
        if self.hold is not None:
            assert self.hold.wait(WAIT_S)
        if isinstance(self.result, BaseException):
            raise self.result
        return self.result


def watch_zip_reweigh(
    pool: WorkPool,
    *,
    after_between: Callable[[bool], object] | None = None,
    on_queued: Callable[[], object] | None = None,
) -> dict[str, list[tuple[WorkLevel, int, WorkLevel | None, bool]]]:
    """Records every re-weigh (the level held, the slots and level asked);
    ``after_between`` runs once ``between`` answered, ``on_queued`` once the
    new request waits in the pool (its second stop check after ``between``)."""
    real: Callable[..., bool] = pool._reweigh
    seen: dict[str, list[tuple[WorkLevel, int, WorkLevel | None, bool]]] = {"asked": []}

    def reweigh(
        slot: Slot, slots: int, should_stop: Stop, between: Between, level: WorkLevel | None
    ) -> bool:
        seen["asked"].append((slot.level, slots, level, between is not None))
        checks = []

        def watched_between(stop: Stop) -> bool:
            took = must(between)(stop)
            checks.append("between")
            if after_between is not None:
                after_between(took)
            return took

        def watched_stop() -> bool:
            if checks:
                checks.append("stop")
                if len(checks) == 3 and on_queued is not None:
                    on_queued()
            return should_stop()

        return real(slot, slots, watched_stop, watched_between if between else None, level)

    pool._reweigh = reweigh
    return seen


@pytest.fixture
def slots(monkeypatch: pytest.MonkeyPatch) -> CountedSlots:
    counted = CountedSlots(2)
    monkeypatch.setattr(upload_zip, "unpack_slots", upload_zip.UnpackSlots(counted))
    monkeypatch.setattr(import_archive, "_SLOT_POLL_S", 0.01)
    return counted


@pytest.fixture
def zip_pools() -> Iterator[Callable[..., ZipPool]]:
    made: list[ZipPool] = []

    def build(db: OwnedTestDatabase, *, hard_maximum: int = 2, budget: int = 2) -> ZipPool:
        setup = ZipPool(db, hard_maximum=hard_maximum, budget=budget)
        made.append(setup)
        return setup

    yield build
    for setup in made:
        setup.close()


def run_in_thread(fn: Callable[[], object]) -> threading.Thread:
    thread = threading.Thread(target=fn, daemon=True)
    thread.start()
    return thread


@pytest.mark.parametrize("hard_maximum", [2, 1], ids=["two cores", "one core"])
def test_a_zip_waiting_for_an_unpack_slot_holds_no_pool_slot_and_another_checker_goes_on(
    db: OwnedTestDatabase,
    root: Path,
    slots: CountedSlots,
    zip_pools: Callable[..., ZipPool],
    hard_maximum: int,
) -> None:
    setup = zip_pools(db, hard_maximum=hard_maximum, budget=hard_maximum)
    archive = stage_item(db, root, content=ZIP_BYTES, filename="album.zip")
    audio = stage_item(db, root, content=b"audio-B", filename="b.mp3")
    setup.level.refresh()
    for _ in range(2):  # two archives hold both unpack slots
        assert slots.acquire(blocking=False)
    expand = Expansion(setup.pool, slots)
    first = setup.worker(db, root, zip_handler=expand)
    slots.on_wait = first.request_stop  # a checker that waits for an unpack slot is stopped
    second = setup.worker(db, root, probe=FakeProbe(LOSSY))

    first.run_step()  # no unpack slot free: the claim is given back, nothing waits
    assert setup.pool.running == 0
    assert (item_row(db, archive)["state"], item_row(db, archive)["lease_boot_id"]) == (
        "validating",
        None,
    )
    other_check = run_in_thread(second.run_step)  # the other checker checks another item meanwhile
    other_check.join(WAIT_S)

    assert not other_check.is_alive()
    assert item_row(db, audio)["state"] == "review_ready"
    assert expand.seen == []
    upload_zip.unpack_slots.release()
    first.run_step()
    assert expand.seen == [(archive["item_uuid"], 0, 1, 2)]
    slots.release()
    assert (slots.held, setup.pool.running) == (0, 0)


def test_a_zip_claimed_at_interactive_level_is_unpacked_at_the_head_of_the_bulk_level(
    db: OwnedTestDatabase, root: Path, slots: CountedSlots, zip_pools: Callable[..., ZipPool]
) -> None:
    setup = zip_pools(db, budget=1)
    stage_item(db, root, content=ZIP_BYTES, filename="album.zip")
    setup.level.refresh()
    earlier_queued, zip_queued = threading.Event(), threading.Event()
    seen = watch_zip_reweigh(setup.pool, on_queued=zip_queued.set)
    order: list = []
    expand = Expansion(setup.pool, slots)
    expand.order = order
    worker = setup.worker(db, root, zip_handler=expand)

    other = must(setup.pool.acquire(WorkLevel.BULK, source="identity", should_stop=lambda: False))

    def earlier_bulk_request() -> None:
        def stop() -> bool:
            earlier_queued.set()
            return False

        granted = must(setup.pool.acquire(WorkLevel.BULK, source="import_folder", should_stop=stop))
        order.append("earlier")
        granted.release()

    earlier_thread = run_in_thread(earlier_bulk_request)
    assert earlier_queued.wait(WAIT_S)
    zip_thread = run_in_thread(worker.run_step)  # an interactive slot runs at budget zero
    assert zip_queued.wait(WAIT_S)
    other.release()
    zip_thread.join(WAIT_S)
    earlier_thread.join(WAIT_S)

    assert seen["asked"] == [(WorkLevel.INTERACTIVE, 1, WorkLevel.BULK, True)]
    assert order == ["zip", "earlier"]
    assert [(interactive, bulk) for _, interactive, bulk, _ in expand.seen] == [(0, 1)]
    assert (slots.held, setup.pool.running) == (0, 0)


def test_a_cancel_while_the_zip_waits_for_an_unpack_slot_gives_the_lease_back_and_writes_nothing(
    db: OwnedTestDatabase, root: Path, slots: CountedSlots, zip_pools: Callable[..., ZipPool]
) -> None:
    setup = zip_pools(db)
    archive = stage_item(db, root, content=ZIP_BYTES, filename="album.zip")
    setup.level.refresh()
    before = item_row(db, archive)
    for _ in range(2):
        assert slots.acquire(blocking=False)
    tokens = CancelTokens()
    slots.on_wait = lambda: tokens.cancel(
        validation_token_key(archive["owner_id"], archive["item_uuid"])
    )
    expand = Expansion(setup.pool, slots)
    worker = setup.worker(db, root, zip_handler=expand, tokens=tokens)

    worker.run_step()

    assert expand.seen == []
    assert item_row(db, archive) == before
    assert (slots.held, setup.pool.running) == (2, 0)  # the two archives' slots only
    slots.release()
    slots.release()


def test_a_stop_while_waiting_for_the_pool_slot_releases_the_unpack_slot_taken(
    db: OwnedTestDatabase, root: Path, slots: CountedSlots, zip_pools: Callable[..., ZipPool]
) -> None:
    setup = zip_pools(db, budget=1)
    archive = stage_item(db, root, content=ZIP_BYTES, filename="album.zip")
    setup.level.refresh()
    before = item_row(db, archive)
    expand = Expansion(setup.pool, slots)
    worker = setup.worker(db, root, zip_handler=expand)
    others, held_after_between = [], []

    def take_the_pool_slot(took: bool) -> None:
        held_after_between.append((took, slots.held))
        others.append(
            acquire_on_own_thread(
                setup.pool, WorkLevel.BULK, source="identity", should_stop=lambda: False
            )
        )

    watch_zip_reweigh(setup.pool, after_between=take_the_pool_slot, on_queued=worker.request_stop)

    worker.run_step()

    assert held_after_between == [(True, 1)]
    assert expand.seen == []
    assert item_row(db, archive) == before
    assert (slots.held, setup.pool.running) == (0, 1)  # the other job's pool slot only
    others[0].release()


def test_at_most_two_archives_of_either_kind_are_listed_at_once(
    db: OwnedTestDatabase, root: Path, slots: CountedSlots, zip_pools: Callable[..., ZipPool]
) -> None:
    setup = zip_pools(db)
    stage_item(db, root, content=ZIP_BYTES, filename="album.zip")
    setup.level.refresh()
    third = []

    def a_third_archive() -> None:
        try:
            with import_archive.unpack_slot(lambda: True):
                third.append("listed")
        except ArchiveStopped:
            third.append("waited")

    expand = Expansion(setup.pool, slots, during=a_third_archive)
    worker = setup.worker(db, root, zip_handler=expand)

    with import_archive.unpack_slot(lambda: False):  # an import-folder archive
        worker.run_step()

    assert [held for *_, held in expand.seen] == [2]
    assert third == ["waited"]
    assert (slots.most, slots.held) == (2, 0)


@pytest.fixture
def fake_time(slots: CountedSlots, monkeypatch: pytest.MonkeyPatch) -> list[float]:
    now = [1000.0]
    monkeypatch.setattr(
        upload_zip, "unpack_slots", upload_zip.UnpackSlots(slots, clock=lambda: now[0])
    )
    return now


class FolderArchiveWaiting:
    """An import-folder archive waiting for an unpack slot on its own thread,
    while both slots are held and an uploaded ZIP found none free. ``waiting``
    is set at its first stop check; ``moved`` once it has checked twice after
    ``released`` was set, or once it entered. ``done`` stops its wait; the
    ``folder_archive`` fixture sets it when the test ends, however it ends."""

    def __init__(self, slots: CountedSlots) -> None:
        self.slots = slots
        self.entered, self.leave, self.done = (
            threading.Event(),
            threading.Event(),
            threading.Event(),
        )
        self.waiting, self.released, self.moved = (
            threading.Event(),
            threading.Event(),
            threading.Event(),
        )
        self.after_release = 0
        self.thread = None
        assert slots.acquire(blocking=False) and slots.acquire(blocking=False)
        assert not upload_zip.unpack_slots.take(1, "zip")

    def start(self) -> None:
        self.thread = run_in_thread(self._run)
        assert self.waiting.wait(WAIT_S)

    def _should_stop(self) -> bool:
        self.waiting.set()
        if self.released.is_set():
            self.after_release += 1
            if self.after_release >= 2:
                self.moved.set()
        return self.done.is_set()

    def _run(self) -> None:
        try:
            with import_archive.unpack_slot(self._should_stop):
                self.entered.set()
                self.moved.set()
                self.leave.wait(WAIT_S)
        except ArchiveStopped:
            pass

    def end(self) -> None:
        """Ends the thread with its test, so that it neither polls on nor
        releases a slot during a later test."""
        self.done.set()
        self.leave.set()
        if self.thread is not None:
            self.thread.join(WAIT_S)

    def release_one(self) -> None:
        upload_zip.unpack_slots.release()
        self.released.set()
        assert self.moved.wait(WAIT_S)

    def finish(self) -> None:
        self.leave.set()
        must(self.thread).join(WAIT_S)
        assert not must(self.thread).is_alive()
        upload_zip.unpack_slots.release()  # the last slot the test holds


@pytest.fixture
def folder_archive(slots: CountedSlots, fake_time: list[float]) -> Iterator[FolderArchiveWaiting]:
    folder = FolderArchiveWaiting(slots)
    try:
        folder.start()
        yield folder
    finally:
        folder.end()


def test_a_freed_unpack_slot_goes_to_the_uploaded_zip_that_waited_before_an_import_folder_archive(
    slots: CountedSlots, fake_time: list[float], folder_archive: FolderArchiveWaiting
) -> None:
    folder = folder_archive

    folder.release_one()

    assert not folder.entered.is_set()
    assert slots.held == 1
    assert upload_zip.unpack_slots.take(1, "zip")
    assert slots.held == 2
    upload_zip.unpack_slots.release()  # the ZIP's unpack ends
    assert folder.entered.wait(WAIT_S)
    folder.finish()
    assert (slots.held, slots.most) == (0, 2)


def test_a_zip_that_never_comes_back_holds_the_import_folder_back_only_until_its_time_has_passed(
    slots: CountedSlots, fake_time: list[float], folder_archive: FolderArchiveWaiting
) -> None:
    folder = folder_archive

    folder.release_one()

    assert not folder.entered.is_set()
    fake_time[0] += upload_zip.ZIP_FIRST_S
    assert folder.entered.wait(WAIT_S)
    folder.finish()
    assert (slots.held, slots.most) == (0, 2)


def test_a_stop_ends_an_import_folder_archives_wait_while_a_zip_goes_first(
    slots: CountedSlots, fake_time: list[float]
) -> None:
    assert slots.acquire(blocking=False) and slots.acquire(blocking=False)
    assert not upload_zip.unpack_slots.take(1, "zip")
    upload_zip.unpack_slots.release()

    with pytest.raises(ArchiveStopped), import_archive.unpack_slot(lambda: True):
        pytest.fail("took the ZIP's slot")

    assert slots.held == 1
    upload_zip.unpack_slots.release()


def test_a_zip_entry_whose_time_has_passed_leaves_at_a_release_with_no_import_folder_archive_asking(
    slots: CountedSlots, fake_time: list[float]
) -> None:
    assert slots.acquire(blocking=False) and slots.acquire(blocking=False)
    assert not upload_zip.unpack_slots.take(1, "zip")
    upload_zip.unpack_slots.release()  # the ZIP's time starts; it never comes back
    fake_time[0] += upload_zip.ZIP_FIRST_S
    assert slots.acquire(blocking=False)
    assert not upload_zip.unpack_slots.take(1, "later")  # a fresh wait, no time yet

    upload_zip.unpack_slots.release()

    unpack = upload_zip.unpack_slots
    with unpack._lock:
        left = dict(unpack._zips_first)
    assert left == {(1, "later"): fake_time[0] + upload_zip.ZIP_FIRST_S}
    upload_zip.unpack_slots.release()


@pytest.mark.parametrize(
    "result",
    [
        CheckOutcome.EXPANDED,
        ValidationFailed(upload_errors.upload_archive_encrypted()),
        ValidationFailed(upload_errors.upload_disk_full()),
        "stop",
    ],
    ids=["success", "refusal", "staging failure", "stop"],
)
def test_the_unpack_slot_is_released_on_every_path_of_the_step(
    db: OwnedTestDatabase,
    root: Path,
    slots: CountedSlots,
    zip_pools: Callable[..., ZipPool],
    result: CheckOutcome | ValidationFailed | Literal["stop"],
) -> None:
    setup = zip_pools(db)
    stage_item(db, root, content=ZIP_BYTES, filename="album.zip")
    setup.level.refresh()
    expand = Expansion(
        setup.pool, slots, result=ValidationInterrupted() if result == "stop" else result
    )
    worker = setup.worker(db, root, zip_handler=expand)
    if result == "stop":
        expand.during = worker.request_stop

    worker.run_step()

    assert [held for *_, held in expand.seen] == [1]
    assert (slots.held, setup.pool.running) == (0, 0)


class NoFreeUnpackSlot:
    """Stands in for the semaphore of ``upload_zip.unpack_slots`` with no free
    place; ``release`` frees one."""

    def __init__(self) -> None:
        self.free = 0
        self.held = 0

    def acquire(self, blocking: bool = True, timeout: float | None = None) -> bool:
        if self.free:
            self.free -= 1
            return True
        return False

    def release(self) -> None:
        self.free += 1


@pytest.fixture
def no_free_unpack_slot(monkeypatch: pytest.MonkeyPatch) -> NoFreeUnpackSlot:
    slots = NoFreeUnpackSlot()
    monkeypatch.setattr(upload_zip, "unpack_slots", upload_zip.UnpackSlots(slots))
    return slots


def test_a_zip_waiting_for_an_unpack_slot_does_not_hold_back_another_users_bulk_audio(
    db: OwnedTestDatabase,
    root: Path,
    no_free_unpack_slot: NoFreeUnpackSlot,
    zip_pools: Callable[..., ZipPool],
) -> None:
    setup = zip_pools(db)
    owner_b = add_test_user(db, "owner-b")
    stage_item(db, root, content=ZIP_BYTES, filename="album.zip", progress_at=1000)
    audio = stage_item(
        db, root, owner_id=owner_b, content=b"audio-B", filename="b.mp3", progress_at=2000
    )
    _make_fast(db, audio)
    setup.level.refresh()
    worker = setup.worker(
        db, root, zip_handler=Expansion(setup.pool, no_free_unpack_slot), probe=FakeProbe(LOSSY)
    )

    worker.run_step()  # the ZIP finds no unpack slot free and is given back
    assert setup.level.current() == WorkLevel.BULK

    worker.run_step()
    assert item_row(db, audio)["state"] != "validating"


def test_an_unpack_ending_while_the_zip_holds_its_lease_leaves_the_zip_claimable(
    db: OwnedTestDatabase,
    root: Path,
    no_free_unpack_slot: NoFreeUnpackSlot,
    zip_pools: Callable[..., ZipPool],
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    setup = zip_pools(db)
    stage_item(db, root, content=ZIP_BYTES, filename="album.zip")
    setup.level.refresh()
    real_release: Callable[..., bool] = db.release_upload_validation_lease
    ended: list[bool] = []

    def another_unpack_ends_first(**kwargs: object) -> bool:
        if not ended:
            ended.append(True)
            upload_zip.unpack_slots.release()
        return real_release(**kwargs)

    monkeypatch.setattr(db, "release_upload_validation_lease", another_unpack_ends_first)
    worker = setup.worker(db, root, zip_handler=Expansion(setup.pool, no_free_unpack_slot))

    worker.run_step()

    assert ended == [True]
    assert setup.level.current() == WorkLevel.INTERACTIVE


class CountingHelper:
    """A ``MatchingHelper`` stand-in that counts the requests it is sent."""

    def __init__(self) -> None:
        self.calls = 0

    def match(self, **kwargs: object) -> list[DuplicateMatch]:
        self.calls += 1
        return []


def _make_fast(db: OwnedTestDatabase, staged: dict) -> None:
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


def _counted_coverage(monkeypatch: pytest.MonkeyPatch) -> list[int]:
    from app.services import upload_validation

    real: Callable[..., tuple[LayerCoverage, LayerCoverage]] = upload_validation.coverage
    calls: list[int] = []

    def counting(*args: object, **kwargs: object) -> tuple[LayerCoverage, LayerCoverage]:
        calls.append(1)
        return real(*args, **kwargs)

    monkeypatch.setattr(upload_validation, "coverage", counting)
    return calls


def test_a_reviewed_item_runs_the_print_the_helper_request_and_the_coverage(
    db: OwnedTestDatabase, root: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    staged = stage_item(db, root)
    compute, helper, coverage_calls = (
        FakeCompute(),
        CountingHelper(),
        _counted_coverage(monkeypatch),
    )
    worker = make_worker(
        db, root, compute=compute, fingerprinter=FINGERPRINTER, matching_helper=helper
    )

    worker.process_one()

    assert compute.calls[0]["fingerprinter"] is FINGERPRINTER
    assert helper.calls == 1
    assert len(coverage_calls) == 1
    assert must(report_of(db, staged))["fingerprint"]["library_pending"] == 0


def test_a_fast_item_is_checked_on_its_exact_layer_only(
    db: OwnedTestDatabase, root: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    staged = stage_item(db, root)
    _make_fast(db, staged)
    compute, helper, coverage_calls = (
        FakeCompute(),
        CountingHelper(),
        _counted_coverage(monkeypatch),
    )
    worker = make_worker(
        db, root, compute=compute, fingerprinter=FINGERPRINTER, matching_helper=helper
    )

    worker.process_one()

    assert [call["fingerprinter"] for call in compute.calls] == [None]
    assert helper.calls == 0
    assert coverage_calls == []


def test_with_the_identity_worker_off_a_fast_item_computes_the_print_and_the_coverage(
    db: OwnedTestDatabase, root: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    staged = stage_item(db, root)
    _make_fast(db, staged)
    compute, helper, coverage_calls = (
        FakeCompute(),
        CountingHelper(),
        _counted_coverage(monkeypatch),
    )
    worker = make_worker(
        db,
        root,
        compute=compute,
        fingerprinter=FINGERPRINTER,
        matching_helper=helper,
        identity_worker_enabled=False,
    )

    worker.process_one()

    assert compute.calls[0]["fingerprinter"] is FINGERPRINTER
    assert helper.calls == 1
    assert len(coverage_calls) == 1
    report = must(report_of(db, staged))
    assert report["fingerprint"]["subject_state"] != "not_run"
    assert report["exact"]["library_pending"] == 0
    assert report["fingerprint"]["library_pending"] == 0


def test_a_fast_items_stored_report_holds_unknown_counts_and_a_fingerprint_layer_that_did_not_run(
    db: OwnedTestDatabase, root: Path
) -> None:
    staged = stage_item(db, root)
    _make_fast(db, staged)
    worker = make_worker(db, root, fingerprinter=FINGERPRINTER)

    worker.process_one()

    unknown = {"library_pending": None, "library_failed": None, "library_not_comparable": None}
    report = must(report_of(db, staged))
    assert report["exact"] == {"subject_state": "current", **unknown}
    assert report["fingerprint"] == {"subject_state": "not_run", **unknown}
    assert report["matches"] == []
