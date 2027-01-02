"""Other writers still finish while a full set of upload checkers finishes checks.

As many checkers as pool slots check files against a library of tracks with
prints, at the widest fingerprint window (every print is a candidate). The
checkers run as the server runs them: on a real work pool whose hard maximum and
budget are the number of checkers, each taking its slot and the pool's matcher
token for its fingerprint loop.

Each step is held at an event, never timed. The claims run one at a time, so
each checker takes one item; once all of them hold their slots and their items,
the first fingerprint comparison is held open while another connection takes
the write lock at once (the comparison holds no write transaction). Then every
finish is held at its door, one of them after its transaction committed, while
one history write, one transfer progress write and one ``make_durable()`` that
may not wait run beside them; then the finishes go through one at a time."""

import sqlite3
import threading
import uuid
from collections.abc import Callable
from pathlib import Path

import pytest

from app.core.auto_import import AutoImportDecision
from app.models.history import HistoryEvent
from app.services import upload_validation
from app.services.audio_identity import FingerprintIdentity
from app.services.duplicate_detection import DuplicateMatch, MatcherParams
from app.services.upload_validation import UploadValidationWorker
from app.services.work_pool import MatcherToken
from tests.database_fixtures import OwnedTestDatabase
from tests.fingerprint_fixtures import pin_matcher_settings, random_print
from tests.generated_rows import fill_user
from tests.rows import must
from tests.upload_validation_fixtures import (
    BOOT,
    FINGERPRINTER,
    CheckPool,
    FakeCompute,
    FakeProbe,
    detected,
    item_row,
    report_of,
    stage_item,
)

LIBRARY_TRACKS = 200
SLOTS = 4
WAIT_S = 120  # an upper bound only; every wait ends on an event

# The widest window the settings allow by default (7 s) and the algorithm the
# generated prints carry, so every library print is a candidate of every check.
WIDEST = MatcherParams(
    max_offset=24,
    min_overlap=120,
    min_items=120,
    min_diversity=0.15,
    strong=0.90,
    possible=0.80,
    duration_tolerance_s=7.0,
    duration_tolerance_frac=0.02,
)


@pytest.fixture
def root(uploads_root: Path) -> Path:
    return uploads_root


@pytest.fixture(autouse=True)
def _widest_window(monkeypatch: pytest.MonkeyPatch) -> None:
    pin_matcher_settings(monkeypatch, WIDEST)


class CountingToken:
    """The pool's matcher token, counting how many fingerprint loops took it."""

    def __init__(self, real: MatcherToken) -> None:
        self._real = real
        self.takes = 0

    def take(self, should_stop: Callable[[], bool]) -> bool:
        taken = self._real.take(should_stop)
        if taken:
            self.takes += 1
        return taken

    def release(self) -> None:
        self._real.release()


class Finish:
    """One ``finish_upload_validation`` call: it waits for ``go`` at its door,
    sets ``returned`` once the real call has returned (its transaction
    committed and its connection closed), then waits for ``back``."""

    def __init__(self, item_uuid: str) -> None:
        self.item_uuid = item_uuid
        self.go, self.returned, self.back = threading.Event(), threading.Event(), threading.Event()
        self.result: bool | AutoImportDecision | None = None

    def open(self) -> None:
        self.back.set()
        self.go.set()


def test_history_progress_and_durable_writes_finish_beside_a_full_set_of_checkers(
    db: OwnedTestDatabase, root: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    setup = CheckPool(db, hard_maximum=SLOTS, budget=SLOTS)
    token = CountingToken(setup.pool.matcher_token)
    setup.pool.matcher_token = token
    fill_user(db, owner_id=db.owner_id, tracks=LIBRARY_TRACKS, prints=True)
    compute = FakeCompute()
    staged = [
        stage_item(db, root, content=f"audio-{n}".encode(), progress_at=1000 + n)
        for n in range(SLOTS)
    ]
    for item in staged:
        content = item["source"].read_bytes()
        compute.prints[content] = FingerprintIdentity(
            "current", "fakeprint", "generated", 180.0, random_print(len(content) + 7)
        )
    batch, item = str(uuid.uuid4()), str(uuid.uuid4())
    part_path = str(root / str(db.owner_id) / batch / item / "part")
    receiving = stage_item(
        db,
        root,
        content=b"receiving",
        state="receiving",
        lease=BOOT,
        batch_uuid=batch,
        item_uuid=item,
        part_path=part_path,
    )
    assert item_row(db, receiving)["part_path"] == part_path

    expired: list[str] = []  # the gates a checker gave up waiting at

    def wait(event: threading.Event, gate: str) -> None:
        if not event.wait(WAIT_S):
            expired.append(gate)

    # One claim at a time; each checker then waits, holding its slot and its
    # item, until all of them have claimed.
    real_claim: Callable[..., dict | None] = db.claim_upload_validation
    claim_lock = threading.Lock()
    claimed: list = []
    all_claimed = threading.Event()

    def claim(**kwargs: object) -> dict | None:
        with claim_lock:
            row = real_claim(**kwargs)
            claimed.append(row)
            if len(claimed) == SLOTS:
                all_claimed.set()
        wait(all_claimed, "claims")
        return row

    db.claim_upload_validation = claim

    # The first fingerprint comparison is held open until the test lets it go.
    real_matches: Callable[..., list[DuplicateMatch]] = upload_validation._fingerprint_matches
    comparing, compared = threading.Event(), threading.Event()
    comparison_lock = threading.Lock()

    def matches(*args: object, **kwargs: object) -> list[DuplicateMatch]:
        with comparison_lock:
            first = not comparing.is_set()
            comparing.set()
        if first:
            wait(compared, "comparison")
        return real_matches(*args, **kwargs)

    monkeypatch.setattr(upload_validation, "_fingerprint_matches", matches)

    real_finish: Callable[..., bool | AutoImportDecision | None] = db.finish_upload_validation
    finish_lock = threading.Lock()
    finishes: list[Finish] = []
    all_entered = threading.Event()
    releasing = threading.Event()  # set at the end: every gate opens

    def finish(**kwargs: object) -> bool | AutoImportDecision | None:
        call = Finish(str(kwargs["item_uuid"]))
        with finish_lock:
            finishes.append(call)
            if len(finishes) == SLOTS:
                all_entered.set()
            if releasing.is_set():
                call.open()
        wait(call.go, "finish entry")
        try:
            call.result = real_finish(**kwargs)
            return call.result
        finally:
            call.returned.set()
            wait(call.back, "finish return")

    db.finish_upload_validation = finish

    lossy = FakeProbe(detected("mp3", mime="audio/mpeg", container="mp3"))  # one slot each
    workers = [
        setup.worker(db, root, probe=lossy, compute=compute, fingerprinter=FINGERPRINTER)
        for _ in range(SLOTS)
    ]
    setup.level.refresh()
    failures: list[BaseException] = []
    steps: list = []

    def one_step(worker: UploadValidationWorker) -> None:
        try:
            steps.append(worker.run_step())
        # Reason: a thread's failure is reported by the test thread
        except BaseException as error:  # noqa: BLE001
            failures.append(error)

    threads = [threading.Thread(target=one_step, args=(w,), daemon=True) for w in workers]
    for thread in threads:
        thread.start()
    released: list[str] = []
    try:
        assert comparing.wait(WAIT_S)
        # Every claim's write is done and every checker holds its slot: no other
        # writer may hold the lock now, and the comparison must not either.
        assert all_claimed.is_set()
        assert setup.pool.running == SLOTS
        probe = sqlite3.connect(db.context.database_path, timeout=0, isolation_level=None)
        try:
            probe.execute("BEGIN IMMEDIATE")
            probe.execute("ROLLBACK")
        finally:
            probe.close()
        compared.set()

        assert all_entered.wait(WAIT_S)
        first = finishes[0]
        first.go.set()
        assert first.returned.wait(WAIT_S)
        # One finish has committed and waits on its thread; three wait at their door.
        event = HistoryEvent(
            event_uuid=str(uuid.uuid4()),
            kind="play",
            entity_type="track",
            entity_ref="busy-writers",
            occurred_at=1_700_000_000_000,
        )
        inserted = db.insert_history_events([event], owner_id=db.owner_id)
        progressed = db.record_upload_progress(
            receiving["item_uuid"],
            owner_id=receiving["owner_id"],
            boot_id=BOOT,
            part_path=part_path,
            received_bytes=5,
            now=2000,
        )
        durable = db.make_durable(timeout=0)

        for call in finishes:
            call.open()
            assert call.returned.wait(WAIT_S)
            released.append(call.item_uuid)
    finally:
        compared.set()
        all_claimed.set()
        with finish_lock:
            releasing.set()
            for call in finishes:
                call.open()
        for thread in threads:
            thread.join(WAIT_S)
        alive = any(thread.is_alive() for thread in threads)
        setup.close()
    assert not alive

    assert expired == []
    assert failures == []
    assert steps == [None] * SLOTS
    assert [call.result for call in finishes] == [True] * SLOTS
    assert token.takes == SLOTS  # every fingerprint loop ran under the matcher token
    assert setup.pool.snapshot().finished.get("upload_check") == SLOTS
    assert setup.pool.running == 0
    items = sorted(item["item_uuid"] for item in staged)
    assert sorted(row["item_uuid"] for row in claimed) == items
    assert sorted(released) == items
    for item in staged:
        row = item_row(db, item)
        assert (row["state"], row["lease_boot_id"]) == ("review_ready", None)
        assert must(report_of(db, item))["status"] == "complete"
    assert inserted == [event.event_uuid]
    assert progressed is True
    row = item_row(db, receiving)
    assert (row["received_bytes"], row["progress_at"], row["part_path"]) == (5, 2000, part_path)
    assert durable is True
