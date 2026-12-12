"""While the server runs, the deletion worker itself retries pending committed
clean-ups when it is idle and a pass is due (every
``DELETION_JANITOR_INTERVAL_S`` seconds; startup already ran one). It is a
pass of the one deletion worker thread on the shared base, so it never runs
beside the executor's own clean-up. A failing pass is logged by type name only
and the worker goes on. Clocks are fakes; nothing sleeps.
"""

import logging
from collections.abc import Iterable
from typing import NoReturn

import pytest
from fastapi.testclient import TestClient

from app.services.deletion_recovery import DeletionJanitor
from app.services.deletion_worker import DeletionWorker, RunResult
from tests.conftest import ConfigureApp
from tests.manual_clock import ManualClock


class _Executor:
    def __init__(self, answers: Iterable[RunResult] = ()) -> None:
        self.answers = list(answers)

    def run_one(self) -> RunResult:
        return self.answers.pop(0) if self.answers else RunResult.IDLE


class _Janitor:
    def __init__(self, fail: bool = False) -> None:
        self.passes = 0
        self.fail = fail

    def retry_cleanups(self) -> None:
        self.passes += 1
        if self.fail:
            raise RuntimeError("/music/.deleting/1/op/secret.flac")


def _worker(
    executor: "_Executor | _Raising", janitor: _Janitor, clock: ManualClock, interval: float = 60
) -> DeletionWorker:
    return DeletionWorker(
        executor, idle_poll_s=5, janitor=janitor, janitor_interval_s=interval, clock=clock
    )


def test_an_idle_worker_runs_a_pass_only_once_one_is_due() -> None:
    janitor, clock = _Janitor(), ManualClock()
    worker = _worker(_Executor(), janitor, clock)

    assert worker.process_one() == "idle"
    assert janitor.passes == 0  # startup ran one: the first is one interval later
    clock.advance(59)
    worker.process_one()
    assert janitor.passes == 0
    clock.advance(1)
    worker.process_one()
    assert janitor.passes == 1
    worker.process_one()
    assert janitor.passes == 1
    clock.advance(60)
    worker.process_one()
    assert janitor.passes == 2


def test_a_busy_worker_runs_targets_before_any_pass() -> None:
    janitor, clock = _Janitor(), ManualClock()
    worker = _worker(_Executor([RunResult.DONE, RunResult.DONE]), janitor, clock)
    clock.advance(600)

    assert worker.process_one() == "done"
    assert worker.process_one() == "done"
    assert janitor.passes == 0
    assert worker.process_one() == "idle"
    assert janitor.passes == 1


def test_a_failing_pass_is_logged_by_type_and_the_worker_goes_on(
    caplog: pytest.LogCaptureFixture,
) -> None:
    janitor, clock = _Janitor(fail=True), ManualClock()
    worker = _worker(_Executor(), janitor, clock)
    clock.advance(60)

    with caplog.at_level(logging.WARNING):
        assert worker.process_one() == "idle"

    assert janitor.passes == 1
    assert "RuntimeError" in caplog.text and "secret" not in caplog.text
    clock.advance(60)
    worker.process_one()
    assert janitor.passes == 2


class _Raising:
    def run_one(self) -> NoReturn:
        raise RuntimeError("database disk image is malformed")


# A step that answers "error" (its item was released, or the step itself
# failed) waits like an idle one, so a due pass still runs; a fault that never
# clears does not stop the janitor until restart.
def test_a_step_that_released_its_item_still_runs_a_due_pass() -> None:
    janitor, clock = _Janitor(), ManualClock()
    worker = _worker(_Executor([RunResult.RELEASED, RunResult.RELEASED]), janitor, clock)

    assert worker.process_one() == "error"
    assert janitor.passes == 0  # not due yet
    clock.advance(60)
    assert worker.process_one() == "error"
    assert janitor.passes == 1


def test_a_step_that_keeps_failing_still_runs_a_due_pass() -> None:
    janitor, clock = _Janitor(), ManualClock()
    worker = _worker(_Raising(), janitor, clock)
    clock.advance(60)

    assert worker.process_one() == "error"
    assert janitor.passes == 1
    assert worker.process_one() == "error"
    assert janitor.passes == 1  # once per interval


def test_a_worker_without_a_janitor_behaves_as_before() -> None:
    worker = DeletionWorker(_Executor([RunResult.DONE]), idle_poll_s=5)

    assert worker.process_one() == "done"
    assert worker.process_one() == "idle"


def test_the_app_worker_carries_a_janitor_over_its_own_executor(
    configure_app: ConfigureApp,
) -> None:
    main = configure_app(
        env={"ENABLE_DELETION_WORKER": "true", "DELETION_JANITOR_INTERVAL_S": "77"}
    )

    with TestClient(main.app):
        worker = main.app.state.deletion_worker
        assert isinstance(worker._janitor, DeletionJanitor)
        assert worker._janitor._executor is worker._executor
        assert worker._janitor_interval_s == 77
        assert main.app.state.settings.deletion_janitor_interval_s == 77
