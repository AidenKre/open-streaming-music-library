"""The failure paths of the validation worker."""

import json
import logging
import os
import sqlite3
import threading
from collections.abc import Callable
from pathlib import Path
from typing import NoReturn

import pytest
from fastapi.testclient import TestClient
from httpx import Response

from app.core.fast_upload import FastDecision
from app.services.audio_identity import AudioIdentity, ExactUnavailable
from app.services.ffmpeg_runner import run_capture
from app.services.storage_ledger import UPLOAD_SOURCE
from app.services.upload_errors import probe_timeout, upload_unsupported_audio
from app.services.upload_receipt import reconcile_upload_receipts
from app.services.upload_validation import (
    UploadValidationWorker,
    ValidationFailed,
    ValidationInterrupted,
    probe_upload,
)
from tests.identity_worker_fixtures import sql
from tests.rows import must
from tests.tool_call_capture import tool_call
from tests.upload_test_fixtures import ApiClient, UploadApi
from tests.upload_validation_fixtures import (
    BOOT,
    CheckPool,
    FakeProbe,
    FakeRegistry,
    item_row,
    make_worker,
    source_rows,
)

WAIT_S = 10


class Env(UploadApi):
    def __init__(self, client: ApiClient) -> None:
        super().__init__(client)
        self.tokens = client.app.state.upload_cancel_tokens
        self.registry = FakeRegistry()

    def worker(self, **kwargs: object) -> UploadValidationWorker:
        kwargs.setdefault("tokens", self.tokens)
        kwargs.setdefault("registry", self.registry)
        return make_worker(self.db, self.root, **kwargs)

    def delete(self, staged: dict) -> Response:
        return self.client.delete(f"/tracks/uploads/items/{staged['item_uuid']}")


@pytest.fixture
def env(client: TestClient) -> Env:
    return Env(client)


# One database error must not end the worker.
def test_a_claim_that_raises_is_survived_and_the_item_validated_next(env: Env) -> None:
    staged = env.stage()
    worker = env.worker()
    real: Callable[..., dict | None] = env.db.claim_upload_validation
    calls = []

    def flaky(**kwargs: object) -> dict | None:
        calls.append(1)
        if len(calls) == 1:
            raise sqlite3.OperationalError("database is locked")
        return real(**kwargs)

    env.db.claim_upload_validation = flaky

    assert worker.process_one() == "busy"
    worker.process_one()
    assert item_row(env.db, staged)["state"] == "review_ready"


def test_the_thread_lives_through_a_database_error(env: Env) -> None:
    staged = env.stage()
    finished = threading.Event()
    real_claim: Callable[..., dict | None] = env.db.claim_upload_validation
    real_finish: Callable[..., bool | FastDecision | None] = env.db.finish_upload_validation
    calls = []
    check_pool = CheckPool(env.db)

    def flaky(**kwargs: object) -> dict | None:
        calls.append(1)
        if len(calls) == 1:
            check_pool.level.refresh()  # ends the busy wait at once
            raise sqlite3.OperationalError("database is locked")
        return real_claim(**kwargs)

    def finish(**kwargs: object) -> bool | FastDecision | None:
        try:
            return real_finish(**kwargs)
        finally:
            finished.set()

    env.db.claim_upload_validation, env.db.finish_upload_validation = flaky, finish
    worker = env.worker(
        idle_poll_s=0.01, pool=check_pool.pool, sources=check_pool.sources, turns=check_pool.turns
    )
    check_pool.workers.append(worker)
    check_pool.level.refresh()
    worker.start()
    try:
        assert finished.wait(WAIT_S)
        assert worker.is_alive()
    finally:
        assert worker.stop(timeout=WAIT_S)
        check_pool.close()
    assert item_row(env.db, staged)["state"] == "review_ready"


def test_a_cancel_that_kills_the_probe_leaves_no_lease(env: Env) -> None:
    staged = env.stage()
    probe = FakeProbe(ValidationInterrupted())  # what probe_upload raises on SIGKILL
    probe.mid = lambda: env.delete(staged)

    outcome = env.worker(probe=probe).process_one()

    row = item_row(env.db, staged)
    assert (outcome, row["state"], row["lease_boot_id"]) == ("cancelled", "cancelled", None)


# A kill that is neither a stop nor a cancel fails the item retryably.
def test_a_process_killed_from_outside_fails_the_item_retryably(env: Env) -> None:
    staged = env.stage()

    env.worker(probe=FakeProbe(ValidationInterrupted())).process_one()

    row = item_row(env.db, staged)
    assert (row["state"], row["error_code"], row["error_retryable"], row["lease_boot_id"]) == (
        "failed",
        "upload_validation_failed",
        1,
        None,
    )
    assert staged["source"].exists()


# A stop that lands between the probe and the identity step writes nothing.
def test_a_stop_between_the_process_steps_writes_nothing(env: Env) -> None:
    staged = env.stage()
    worker = env.worker()
    real_step: Callable[..., AudioIdentity] = worker._process_step
    steps = []

    def step(fn: Callable[..., AudioIdentity], *args: object, **kwargs: object) -> AudioIdentity:
        steps.append(fn)
        if len(steps) == 2:
            worker.request_stop()  # lands while no job is published
            return AudioIdentity(
                exact=ExactUnavailable("failed", "killed"),
                tool_versions=None,
                computed_at=1,
                fingerprint=None,
            )
        return real_step(fn, *args, **kwargs)

    worker._process_step = step

    assert worker.process_one() == "interrupted"
    row = item_row(env.db, staged)
    assert (row["state"], row["duplicate_report"], row["detected_metadata"]) == (
        "validating",
        None,
        None,
    )


def test_a_cancel_reaches_the_worker_even_while_the_receipts_token_is_registered(env: Env) -> None:
    staged = env.stage()
    key = (staged["owner_id"], staged["item_uuid"])
    env.tokens.register(key)  # the receipt's token, not yet discarded by its finish()
    probe = FakeProbe()

    def mid() -> None:
        env.tokens.discard(key)  # the receipt's finish() runs now
        env.delete(staged)

    probe.mid = mid
    env.worker(probe=probe).process_one()

    assert env.registry.killed == [probe.calls[0]["job_id"]]


# The failure write is guarded by lease and review_version too.
@pytest.mark.parametrize(
    "change",
    [
        "UPDATE upload_items SET review_version = 3 WHERE item_uuid = ?",
        "UPDATE upload_items SET lease_boot_id = 'boot-other' WHERE item_uuid = ?",
    ],
    ids=["review-version", "lease"],
)
def test_a_stale_failure_is_never_written(env: Env, change: str) -> None:
    staged = env.stage()
    probe = FakeProbe(ValidationFailed(probe_timeout()))
    probe.mid = lambda: sql(env.db, change, (staged["item_uuid"],))

    env.worker(probe=probe).process_one()

    row = item_row(env.db, staged)
    assert (row["state"], row["error_code"]) == ("validating", None)


def test_an_internal_runner_error_is_retryable_not_invalid_audio(tmp_path: Path) -> None:
    source = tmp_path / "source"
    source.write_bytes(b"x")

    def run(*args: object, **kwargs: object) -> NoReturn:
        tool_call(run_capture, *args, **kwargs)
        raise RuntimeError("selector broke")

    with pytest.raises(ValidationFailed) as caught:
        probe_upload(source, run=run)

    assert (caught.value.error.code, caught.value.error.retryable) == (
        "upload_validation_failed",
        True,
    )


# A stale step never touches the filesystem.
def test_a_stale_non_retryable_failure_keeps_the_source(env: Env) -> None:
    staged = env.stage()
    probe = FakeProbe(ValidationFailed(upload_unsupported_audio()))
    probe.mid = lambda: sql(
        env.db,
        "UPDATE upload_items SET review_version = 3 WHERE item_uuid = ?",
        (staged["item_uuid"],),
    )

    env.worker(probe=probe).process_one()

    assert staged["source"].exists()
    assert item_row(env.db, staged)["source_path"] == str(staged["source"])
    assert source_rows(env.db, staged) == [{"purpose": UPLOAD_SOURCE, "bytes": 7}]


# A retried item is claimable again even if it ever carried the cancel flag.
def test_a_retry_to_validating_clears_the_cancel_flag(env: Env) -> None:
    staged = env.stage()
    env.worker(probe=FakeProbe(ValidationFailed(probe_timeout()))).process_one()
    sql(
        env.db,
        "UPDATE upload_items SET cancel_requested = 1 WHERE item_uuid = ?",
        (staged["item_uuid"],),
    )

    response = env.client.post(
        f"/tracks/uploads/items/{staged['item_uuid']}/retry", json={"expected_review_version": 0}
    )

    assert response.json()["state"] == "validating"
    env.worker().process_one()
    assert item_row(env.db, staged)["state"] == "review_ready"


# Retry gives a source up only when it is verifiably gone.
def test_a_source_that_cannot_be_inspected_is_not_treated_as_gone(
    env: Env, monkeypatch: pytest.MonkeyPatch
) -> None:
    staged = env.stage()
    env.worker(probe=FakeProbe(ValidationFailed(probe_timeout()))).process_one()
    real_stat: Callable[..., os.stat_result] = os.stat
    real_lstat: Callable[..., os.stat_result] = os.lstat
    target = str(staged["source"])

    def denied(real: Callable[..., os.stat_result]) -> Callable[..., os.stat_result]:
        def stat(path: str | os.PathLike[str], *args: object, **kwargs: object) -> os.stat_result:
            if os.fspath(path) == target:
                raise PermissionError(13, "denied")
            return real(path, *args, **kwargs)

        return stat

    monkeypatch.setattr(os, "stat", denied(real_stat))
    monkeypatch.setattr(os, "lstat", denied(real_lstat))
    response = env.client.post(
        f"/tracks/uploads/items/{staged['item_uuid']}/retry", json={"expected_review_version": 0}
    )
    monkeypatch.undo()

    assert response.json()["state"] == "validating"
    assert source_rows(env.db, staged) == [{"purpose": UPLOAD_SOURCE, "bytes": 7}]


def test_a_restart_keeps_the_quota_of_a_cancelled_items_remaining_file(env: Env) -> None:
    staged = env.stage()
    env.worker().process_one()
    sql(
        env.db,
        "UPDATE upload_items SET state = 'cancelled' WHERE item_uuid = ?",
        (staged["item_uuid"],),
    )

    reconcile_upload_receipts(env.db, env.root, boot_id="boot-next")

    assert staged["source"].exists()
    assert source_rows(env.db, staged) == [{"purpose": UPLOAD_SOURCE, "bytes": 7}]


# A stored report in an unexpected shape reads as a failed check, never a 500.
GOOD_LAYER = {
    "subject_state": "current",
    "library_pending": 0,
    "library_failed": 0,
    "library_not_comparable": 0,
}


@pytest.mark.parametrize(
    "report",
    [
        {
            "v": 1,
            "status": "complete",
            "exact": GOOD_LAYER,
            "fingerprint": GOOD_LAYER,
            "matches": [{"ref": "library_track", "id": "x"}],
        },
        {
            "v": 1,
            "status": "complete",
            "exact": {**GOOD_LAYER, "library_pending": "a"},
            "fingerprint": GOOD_LAYER,
            "matches": [],
        },
        {
            "v": 1,
            "status": "complete",
            "exact": GOOD_LAYER,
            "fingerprint": GOOD_LAYER,
            "matches": [
                {
                    "ref": "library_track",
                    "id": {"a": 1},
                    "kind": "exact",
                    "band": "exact",
                    "score": None,
                }
            ],
        },
        {
            "v": 1,
            "status": "complete",
            "exact": GOOD_LAYER,
            "fingerprint": GOOD_LAYER,
            "matches": [
                {
                    "ref": "staged_item",
                    "id": "not-a-uuid",
                    "kind": "exact",
                    "band": "exact",
                    "score": None,
                }
            ],
        },
    ],
    ids=["match-missing-keys", "bad-count", "id-not-string", "id-not-uuid"],
)
def test_a_corrupted_report_reads_as_a_failed_check(env: Env, report: dict) -> None:
    staged = env.stage()
    env.worker().process_one()
    sql(
        env.db,
        "UPDATE upload_items SET duplicate_report = ? WHERE item_uuid = ?",
        (json.dumps(report), staged["item_uuid"]),
    )

    item = env.client.get(f"/tracks/uploads/items/{staged['item_uuid']}")
    page = env.client.get(f"/tracks/uploads/{staged['batch_uuid']}/items")

    assert (item.status_code, page.status_code) == (200, 200)
    assert item.json()["duplicate_check"]["status"] == "failed"
    assert item.json()["duplicate_check"]["no_duplicates_found"] is False


from app.services.waiting_work import LOOK_INTERVAL_S, WaitingWork  # noqa: E402

UNRECORDED_CHECK_LINE = (
    "An upload's file check could not be recorded now (the disk is full); it is tried again later."
)


def _no_room_question(path: object) -> NoReturn:
    raise AssertionError("a refused bookkeeping write asks no room question")


def _full_database_at_the_outcome(
    env: Env, monkeypatch: pytest.MonkeyPatch, full: list[bool]
) -> list[object]:
    """The check's failure write raises SQLite's full-disk error while ``full[0]``;
    ``written`` counts the writes that landed."""
    real = env.db.fail_upload_validation
    written = []

    def refusing(**kwargs: object) -> list[dict] | None:
        if full[0]:
            raise sqlite3.OperationalError("database or disk is full")
        result = real(**kwargs)
        if result is not None:
            written.append(kwargs["review_version"])
        return result

    monkeypatch.setattr(env.db, "fail_upload_validation", refusing)
    return written


def _waiting_worker(
    env: Env, probe: FakeProbe, now: list[float]
) -> tuple[WaitingWork, UploadValidationWorker, list[float]]:
    waiting = WaitingWork(clock=lambda: now[0], reader=_no_room_question)
    worker = env.worker(probe=probe, waiting_work=waiting)
    woken = []
    worker.wake = lambda: woken.append(now[0])
    return waiting, worker, woken


def test_full_database_retains_validation_failure_until_it_can_be_recorded(
    env: Env, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    staged = env.stage()
    probe = FakeProbe(ValidationFailed(probe_timeout()))
    now = [0.0]
    waiting, worker, woken = _waiting_worker(env, probe, now)
    full = [True]
    written = _full_database_at_the_outcome(env, monkeypatch, full)

    with caplog.at_level(logging.INFO, logger="uvicorn.error"):
        assert worker.process_one() == "error"

        # Nothing recorded, and the claim stays this boot's: no claim checks the file again.
        row = item_row(env.db, staged)
        assert (row["state"], row["error_code"], row["lease_boot_id"]) == ("validating", None, BOOT)
        assert worker.process_one() == "idle"

        now[0] = LOOK_INTERVAL_S - 1
        waiting.pass_due(now[0])
        assert woken == []

        now[0] = LOOK_INTERVAL_S
        waiting.pass_due(now[0])
        assert woken == [LOOK_INTERVAL_S]
        assert worker.run_step() is None  # still full: it waits again
        assert item_row(env.db, staged)["state"] == "validating"

        full[0] = False
        now[0] = 2 * LOOK_INTERVAL_S
        waiting.pass_due(now[0])
        assert worker.run_step() is None

    row = item_row(env.db, staged)
    assert (row["state"], row["error_code"], row["error_retryable"], row["lease_boot_id"]) == (
        "failed",
        "probe_timeout",
        1,
        None,
    )
    assert written == [0]  # once, against the review version the check read
    assert len(probe.calls) == 1  # the file was never checked again
    assert staged["source"].exists()
    lines = [r.getMessage() for r in caplog.records if r.name == "uvicorn.error"]
    assert lines.count(UNRECORDED_CHECK_LINE) == 1
    now[0] = 3 * LOOK_INTERVAL_S
    waiting.pass_due(now[0])
    assert woken == [LOOK_INTERVAL_S, 2 * LOOK_INTERVAL_S]  # recorded: nothing waits any more
    # The item's existing Retry takes it.
    response = env.client.post(
        f"/tracks/uploads/items/{staged['item_uuid']}/retry", json={"expected_review_version": 0}
    )
    assert response.json()["state"] == "validating"


def test_a_check_outcome_waiting_for_the_database_is_dropped_when_the_item_is_cancelled(
    env: Env, monkeypatch: pytest.MonkeyPatch
) -> None:
    staged = env.stage()
    probe = FakeProbe(ValidationFailed(probe_timeout()))
    now = [0.0]
    waiting, worker, woken = _waiting_worker(env, probe, now)
    full = [True]
    written = _full_database_at_the_outcome(env, monkeypatch, full)
    assert worker.process_one() == "error"

    env.delete(staged)
    full[0] = False
    now[0] = LOOK_INTERVAL_S
    waiting.pass_due(now[0])
    worker.run_step()

    row = item_row(env.db, staged)
    assert (row["state"], row["error_code"], row["lease_boot_id"]) == ("cancelled", None, None)
    assert written == []
    assert len(probe.calls) == 1
    now[0] = 2 * LOOK_INTERVAL_S
    waiting.pass_due(now[0])
    assert woken == [LOOK_INTERVAL_S]  # the wait ended


UNRECORDED_CHECK_BUSY_LINE = (
    "An upload's file check could not be recorded now (the database was busy); it is "
    "tried again later."
)


def _outcome_refused(
    env: Env, monkeypatch: pytest.MonkeyPatch, reason: list[str | None]
) -> list[object]:
    """The check's failure write raises SQLite's ``reason[0]`` (none: it is
    written); ``written`` counts the writes that landed."""
    real = env.db.fail_upload_validation
    written = []

    def refusing(**kwargs: object) -> list[dict] | None:
        if reason[0] is not None:
            raise sqlite3.OperationalError(reason[0])
        result = real(**kwargs)
        if result is not None:
            written.append(kwargs["review_version"])
        return result

    monkeypatch.setattr(env.db, "fail_upload_validation", refusing)
    return written


def _check_lines(caplog: pytest.LogCaptureFixture) -> list[str]:
    return [
        r.getMessage()
        for r in caplog.records
        if r.name == "uvicorn.error" and "file check could not be recorded" in r.getMessage()
    ]


def test_an_owed_check_failure_refused_for_a_new_reason_gets_one_new_line(
    env: Env, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    staged = env.stage()
    now = [0.0]
    waiting, worker, woken = _waiting_worker(env, FakeProbe(ValidationFailed(probe_timeout())), now)
    reason: list[str | None] = ["database or disk is full"]
    written = _outcome_refused(env, monkeypatch, reason)

    with caplog.at_level(logging.INFO, logger="uvicorn.error"):
        assert worker.process_one() == "error"
        for look, again in enumerate(("database is locked", "database is locked", None), start=1):
            reason[0] = again
            now[0] = look * LOOK_INTERVAL_S
            waiting.pass_due(now[0])
            assert worker.run_step() is None
            if again is not None:  # busy: it waits again, the lease kept
                assert item_row(env.db, staged)["lease_boot_id"] == BOOT

    assert woken == [LOOK_INTERVAL_S, 2 * LOOK_INTERVAL_S, 3 * LOOK_INTERVAL_S]
    assert written == [0]
    assert item_row(env.db, staged)["error_code"] == "probe_timeout"
    assert _check_lines(caplog) == [UNRECORDED_CHECK_LINE, UNRECORDED_CHECK_BUSY_LINE]


def test_a_check_failure_refused_for_another_reason_waits_for_nothing(
    env: Env, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    staged = env.stage()
    now = [0.0]
    waiting, worker, woken = _waiting_worker(env, FakeProbe(ValidationFailed(probe_timeout())), now)
    _outcome_refused(env, monkeypatch, ["disk I/O error"])

    with caplog.at_level(logging.INFO, logger="uvicorn.error"):
        assert worker.process_one() == "error"
        now[0] = LOOK_INTERVAL_S
        waiting.pass_due(now[0])

    # The lease is given back and the item is queued again.
    assert woken == []
    row = item_row(env.db, staged)
    assert (row["state"], row["error_code"], row["lease_boot_id"]) == ("validating", None, None)
    assert _check_lines(caplog) == []


def test_without_the_list_a_full_database_gives_the_check_back(
    env: Env, monkeypatch: pytest.MonkeyPatch
) -> None:
    staged = env.stage()
    worker = env.worker(probe=FakeProbe(ValidationFailed(probe_timeout())))
    _outcome_refused(env, monkeypatch, ["database or disk is full"])

    assert worker.process_one() == "error"

    row = item_row(env.db, staged)
    assert (row["state"], row["error_code"], row["lease_boot_id"]) == ("validating", None, None)


def test_an_owed_check_failure_whose_review_version_changed_writes_nothing(
    env: Env, monkeypatch: pytest.MonkeyPatch
) -> None:
    staged = env.stage()
    probe = FakeProbe(ValidationFailed(probe_timeout()))
    now = [0.0]
    waiting, worker, woken = _waiting_worker(env, probe, now)
    reason: list[str | None] = ["database or disk is full"]
    written = _outcome_refused(env, monkeypatch, reason)
    assert worker.process_one() == "error"

    sql(
        env.db,
        "UPDATE upload_items SET review_version = 3 WHERE item_uuid = ?",
        (staged["item_uuid"],),
    )
    reason[0] = None
    now[0] = LOOK_INTERVAL_S
    waiting.pass_due(now[0])
    worker.run_step()

    assert written == []
    row = item_row(env.db, staged)
    assert (row["state"], row["error_code"], row["review_version"]) == ("validating", None, 3)
    assert len(probe.calls) == 1
    now[0] = 2 * LOOK_INTERVAL_S
    waiting.pass_due(now[0])
    assert woken == [LOOK_INTERVAL_S]  # the wait ended


def test_an_owed_check_failure_found_stale_gives_its_own_claims_lease_back(
    env: Env, monkeypatch: pytest.MonkeyPatch
) -> None:
    # The person retried while the failure waited: the version moved, the
    # claim is still this one's. The late give-back puts the item back in the queue.
    staged = env.stage()
    probe = FakeProbe(ValidationFailed(probe_timeout()))
    now = [0.0]
    waiting, worker, _woken = _waiting_worker(env, probe, now)
    reason: list[str | None] = ["database or disk is full"]
    written = _outcome_refused(env, monkeypatch, reason)
    assert worker.process_one() == "error"

    sql(
        env.db,
        "UPDATE upload_items SET review_version = review_version + 1 WHERE item_uuid = ?",
        (staged["item_uuid"],),
    )
    reason[0] = None
    now[0] = LOOK_INTERVAL_S
    waiting.pass_due(now[0])
    worker.run_step()

    row = item_row(env.db, staged)
    assert (row["state"], row["error_code"], row["lease_boot_id"]) == ("validating", None, None)
    assert written == []
    assert len(probe.calls) == 1


def test_an_owed_check_failure_found_stale_after_a_newer_claim_gives_this_boots_lease_back(
    env: Env, monkeypatch: pytest.MonkeyPatch
) -> None:
    # No value of the row changes at every claim, so a late give-back cannot
    # tell a newer claim of this server from its own: it clears this boot's
    # lease and the item is checked once more. The stale failure is never written.
    staged = env.stage()
    probe = FakeProbe(ValidationFailed(probe_timeout()))
    now = [0.0]
    waiting, worker, woken = _waiting_worker(env, probe, now)
    reason: list[str | None] = ["database or disk is full"]
    written = _outcome_refused(env, monkeypatch, reason)
    assert worker.process_one() == "error"

    # The row moved on (a newer review version, back in the queue, as a retry
    # leaves it), and another checker of this server claimed it.
    sql(
        env.db,
        "UPDATE upload_items SET review_version = review_version + 1, lease_boot_id = NULL"
        " WHERE item_uuid = ?",
        (staged["item_uuid"],),
    )
    claimed = must(env.worker().claim(None))
    assert claimed["item_uuid"] == staged["item_uuid"]
    reason[0] = None
    now[0] = LOOK_INTERVAL_S
    waiting.pass_due(now[0])
    worker.run_step()

    row = item_row(env.db, staged)
    assert (row["state"], row["error_code"], row["lease_boot_id"]) == ("validating", None, None)
    assert written == []
    assert len(probe.calls) == 1
    now[0] = 2 * LOOK_INTERVAL_S
    waiting.pass_due(now[0])
    assert woken == [LOOK_INTERVAL_S]  # the wait ended


def test_an_owed_check_failure_handed_back_after_the_stop_writes_nothing(
    env: Env, monkeypatch: pytest.MonkeyPatch
) -> None:
    staged = env.stage()
    now = [0.0]
    waiting, worker, woken = _waiting_worker(env, FakeProbe(ValidationFailed(probe_timeout())), now)
    reason: list[str | None] = ["database or disk is full"]
    written = _outcome_refused(env, monkeypatch, reason)
    assert worker.process_one() == "error"
    reason[0] = None
    now[0] = LOOK_INTERVAL_S
    waiting.pass_due(now[0])
    assert woken == [LOOK_INTERVAL_S]

    worker.request_stop()
    worker.run_step()

    assert written == []
    row = item_row(env.db, staged)
    assert (row["state"], row["error_code"], row["lease_boot_id"]) == ("validating", None, BOOT)


@pytest.mark.parametrize(
    "content, code",
    [
        (None, "upload_source_missing"),
        (b"PK\x03\x04 an archive", "upload_archive_unsupported"),
    ],
    ids=["source-missing", "archive"],
)
def test_a_check_failure_found_before_the_probe_waits_for_the_full_database_too(
    env: Env, monkeypatch: pytest.MonkeyPatch, content: bytes | None, code: str
) -> None:
    staged = env.stage(content=content or b"audio-A")
    if content is None:
        staged["source"].unlink()
    probe = FakeProbe()
    now = [0.0]
    waiting, worker, _woken = _waiting_worker(env, probe, now)
    reason: list[str | None] = ["database or disk is full"]
    written = _outcome_refused(env, monkeypatch, reason)

    assert worker.process_one() == "error"
    assert item_row(env.db, staged)["lease_boot_id"] == BOOT
    reason[0] = None
    now[0] = LOOK_INTERVAL_S
    waiting.pass_due(now[0])
    worker.run_step()

    # The owed failure is the one found, written once.
    assert written == [0]
    assert item_row(env.db, staged)["error_code"] == code
    assert probe.calls == []


def test_the_checker_the_server_builds_is_given_the_list_of_waiting_work(env: Env) -> None:
    from starlette.datastructures import State

    from app import main

    state = env.client.app.state
    built = State(
        {
            "database": env.db,
            "boot_id": BOOT,
            "upload_cancel_tokens": env.tokens,
            "upload_validation_registry": env.registry,
            "fingerprinter": None,
            "work_pool": None,
            "storage_ledger": state.storage_ledger,
            "matching_helper": None,
            "waiting_work": state.waiting_work,
        }
    )

    worker = main._build_upload_checker(built, 0, sources=None, turns=None)

    assert worker.waiting_work is state.waiting_work
