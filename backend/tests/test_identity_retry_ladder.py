"""The retry ladder of both identity layers.

A failure that counts as an attempt waits 1 min after the 1st failure, 1 h
after the 2nd and 1 day after the 3rd; only the 4th failure marks the layer
``failed``. The same ladder holds for the exact layer and the fingerprint
layer, including an unknown fingerprint duration. The expected waits are
written out here, not read from the module under test.
"""

import threading
from collections.abc import Callable
from pathlib import Path

import pytest

from app.services import audio_identity
from app.services.audio_identity import ExactUnavailable
from app.services.fingerprinter import FingerprintFailure, RawFingerprint
from app.services.identity_worker import AudioIdentityWorker, StepResult
from app.services.work_pool import WorkLevel, WorkPool
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_worker_fakes import (
    T0,
    VARIED_ITEMS,
    FakeClock,
    FakeCompute,
    FakeFingerprinter,
    bytes_digest,
    make_worker,
)
from tests.identity_worker_fixtures import add_track, identity
from tests.pool_rig import PoolConditionSpy, spy_pool_condition
from tests.rows import must
from tests.tool_call_capture import bound_to

WAITS = (60, 3600, 86400)


def _file(music: Path, name: str = "a.flac", content: bytes = b"audio bytes") -> Path:
    path = music / name
    path.write_bytes(content)
    return path


def _exact(db: OwnedTestDatabase, uuid_id: str) -> tuple[str, int, int | None, str | None]:
    row = must(identity(db, uuid_id))
    return (row["exact_state"], row["attempts"], row["next_attempt_at"], row["failure_reason"])


def _fp(db: OwnedTestDatabase, uuid_id: str) -> tuple[str, int, int | None, str | None]:
    row = must(identity(db, uuid_id))
    return (row["fp_state"], row["attempts"], row["next_attempt_at"], row["failure_reason"])


def _walk_ladder(
    worker: AudioIdentityWorker,
    clock: FakeClock,
    read: Callable[[str], tuple[str, int, int | None, str | None]],
    uuid_id: str,
    reason: str,
    final_state: str,
) -> None:
    """Drive four failures; assert each wait, no compute before it is due, and
    ``failed`` only after the last. Returns how many computes ran."""
    start = clock()
    worker.process_one()
    expected_at = start + WAITS[0]
    assert read(uuid_id) == ("pending", 1, expected_at, reason)
    for n, wait in enumerate(WAITS[1:], start=2):
        clock.now = expected_at - 1  # one second early: nothing is due
        assert worker.process_one().outcome == "idle"
        clock.now = expected_at
        worker.process_one()
        expected_at += wait
        assert read(uuid_id) == ("pending", n, expected_at, reason)
    clock.now = expected_at - 1
    assert worker.process_one().outcome == "idle"  # the 1-day wait is really waited
    clock.now = expected_at
    worker.process_one()
    assert read(uuid_id) == (final_state, 4, None, reason)


@pytest.mark.parametrize("reason", ["decode_error", "timeout", "internal_error"])
def test_the_exact_layer_waits_a_minute_an_hour_and_a_day_then_fails(
    db: OwnedTestDatabase, music: Path, reason: str
) -> None:
    uuid_id = add_track(db, _file(music))
    clock = FakeClock()
    compute = FakeCompute()
    compute.results.extend([ExactUnavailable("failed", reason)] * 10)
    worker = make_worker(db, clock=clock, compute=compute)

    _walk_ladder(worker, clock, lambda u: _exact(db, u), uuid_id, reason, "failed")

    clock.advance(10 * 86400)
    for _ in range(3):  # the settled row is matched once, then nothing is due
        worker.process_one()
    assert worker.process_one().outcome == "idle"
    assert len(compute.calls) == 4


def test_an_unchanged_missing_master_walks_the_whole_ladder(
    db: OwnedTestDatabase, music: Path
) -> None:
    uuid_id = add_track(db, music / "gone.flac")
    clock = FakeClock()
    compute = FakeCompute()
    worker = make_worker(db, clock=clock, compute=compute)

    _walk_ladder(worker, clock, lambda u: _exact(db, u), uuid_id, "master_missing", "failed")


@pytest.mark.parametrize(
    "result, reason",
    [
        (FingerprintFailure("decode_error"), "decode_error"),
        (FingerprintFailure("timeout"), "timeout"),
        (RawFingerprint(VARIED_ITEMS, None), "duration_unknown"),  # trackmetadata.duration is NULL
    ],
)
def test_the_fingerprint_layer_waits_a_minute_an_hour_and_a_day_then_fails(
    db: OwnedTestDatabase,
    music: Path,
    result: RawFingerprint | FingerprintFailure,
    reason: str,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    # The decoded duration is unknown too (the file is not real audio).
    monkeypatch.setattr(
        audio_identity,
        "measure_decoded_duration",
        bound_to(audio_identity.measure_decoded_duration)(lambda *a, **k: None),
    )
    path = _file(music)
    uuid_id = add_track(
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
    clock = FakeClock()
    fp = FakeFingerprinter()
    fp.results.extend([result] * 10)
    worker = make_worker(db, clock=clock, fingerprinter=fp)

    _walk_ladder(worker, clock, lambda u: _fp(db, u), uuid_id, reason, "failed")

    clock.advance(10 * 86400)
    assert worker.process_one().outcome == "idle"
    assert len(fp.calls) == 4
    assert must(identity(db, uuid_id))["exact_state"] == "current"


def test_the_ladder_starts_from_the_clock_not_from_a_fixed_epoch(
    db: OwnedTestDatabase, music: Path
) -> None:
    uuid_id = add_track(db, _file(music))
    clock = FakeClock(T0 + 12345)
    compute = FakeCompute()
    compute.results.extend([ExactUnavailable("failed", "timeout")] * 4)
    worker = make_worker(db, clock=clock, compute=compute)

    worker.process_one()

    assert _exact(db, uuid_id) == ("pending", 1, T0 + 12345 + 60, "timeout")


def _step_waiting_for_a_slot(
    db: OwnedTestDatabase, music: Path, results: list[ExactUnavailable]
) -> tuple[
    str,
    FakeClock,
    FakeCompute,
    WorkPool,
    PoolConditionSpy,
    AudioIdentityWorker,
    threading.Thread,
    list[StepResult],
]:
    """A worker at budget zero whose step is waiting for a slot, in a thread.
    The pool's condition is spied on, so the step is seen at the pool's real
    wait and a wake reaches it there."""
    uuid_id = add_track(db, _file(music))
    clock = FakeClock()
    compute = FakeCompute()
    compute.results.extend(results)
    pool = WorkPool(hard_maximum=3, base_budget=0)
    spy = spy_pool_condition(pool)
    worker = make_worker(db, clock=clock, compute=compute, pool=pool)
    outcome = []
    thread = threading.Thread(target=lambda: outcome.append(worker.process_one()), daemon=True)
    thread.start()
    assert spy.entered.wait(10)
    assert pool.snapshot().waiting.get((WorkLevel.MAINTENANCE, "identity"), 0) == 1
    return uuid_id, clock, compute, pool, spy, worker, thread, outcome


def _cleanup(pool: WorkPool, thread: threading.Thread) -> None:
    """After the test's own assertions: a step still waiting ends here."""
    pool.close()
    thread.join(10)


def test_a_long_wait_for_a_slot_leaves_the_attempts_and_the_next_attempt_unchanged(
    db: OwnedTestDatabase, music: Path
) -> None:
    uuid_id, clock, compute, pool, _spy, _worker, thread, outcome = _step_waiting_for_a_slot(
        db, music, []
    )
    try:
        before = must(identity(db, uuid_id))
        clock.advance(2 * 86400)

        assert compute.calls == []
        assert must(identity(db, uuid_id))["attempts"] == before["attempts"]
        assert must(identity(db, uuid_id))["next_attempt_at"] == before["next_attempt_at"]
        pool.set_budget(3)
        thread.join(10)

        assert outcome[0].outcome == "written"
        row = must(identity(db, uuid_id))
        assert (row["attempts"], row["next_attempt_at"]) == (
            before["attempts"],
            before["next_attempt_at"],
        )
    finally:
        _cleanup(pool, thread)


def test_a_stop_while_waiting_for_a_slot_writes_nothing(db: OwnedTestDatabase, music: Path) -> None:
    uuid_id, clock, compute, pool, spy, worker, thread, outcome = _step_waiting_for_a_slot(
        db, music, []
    )
    try:
        before = must(identity(db, uuid_id))
        clock.advance(2 * 86400)

        worker.request_stop()
        spy.wake_all()
        thread.join(10)

        assert not thread.is_alive()
        assert pool.snapshot().budget == 0  # the stop ended the wait, not a grant or a close
        assert outcome[0].outcome == "stopped"
        assert compute.calls == []
        assert must(identity(db, uuid_id)) == before
    finally:
        _cleanup(pool, thread)


def test_an_attempt_that_fails_after_a_long_wait_counts_its_backoff_from_the_grant(
    db: OwnedTestDatabase, music: Path
) -> None:
    uuid_id, clock, compute, pool, _spy, worker, thread, _outcome = _step_waiting_for_a_slot(
        db, music, [ExactUnavailable("failed", "timeout")]
    )
    try:
        clock.advance(WAITS[0] + 600)  # the wait outlasts the first backoff
        granted_at = clock()

        pool.set_budget(3)
        thread.join(10)

        assert _exact(db, uuid_id) == ("pending", 1, granted_at + WAITS[0], "timeout")
        assert worker.process_one().outcome == "idle"  # not due again at once
        assert len(compute.calls) == 1
    finally:
        _cleanup(pool, thread)
