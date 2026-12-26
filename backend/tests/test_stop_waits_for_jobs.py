"""A stop of the server and the pool's jobs that are still running: they end
before the data folder is free, or the folder's lock is kept until they do."""

import threading
import time
from collections.abc import Callable
from pathlib import Path
from types import SimpleNamespace

import pytest
from fastapi.testclient import TestClient

from tests.conftest import ConfigureApp
from tests.worker_app_fixtures import _lock_is_held

ONE_SLOT = {"WORK_POOL_MAX_SLOTS": "1", "WORK_POOL_ADAPTIVE": "false"}


def _then(events: list[str], event: str, real: Callable[[], None]) -> Callable[[], None]:
    def step() -> None:
        events.append(event)
        real()

    return step


def test_a_stop_during_a_conversion_ends_it_before_the_data_folder_is_free(
    configure_app: ConfigureApp, monkeypatch: pytest.MonkeyPatch
) -> None:
    main = configure_app(env=ONE_SLOT)
    events: list[str] = []
    entered, killed, awaited = threading.Event(), threading.Event(), threading.Event()

    def conversion(slot: object) -> None:
        entered.set()
        # Ends only once its tool was killed and the stop waits for it.
        if killed.wait(10) and awaited.wait(10):
            events.append("conversion ended")

    try:
        with TestClient(main.app):
            state = main.app.state
            state.encoder_coordinator.submit_conversion(conversion)
            assert entered.wait(5)
            orchestrator, pool = state.conversion_orchestrator, state.work_pool
            real_kill, real_wait = orchestrator.shutdown, pool.unfinished_jobs

            def kill() -> None:
                real_kill()
                killed.set()

            def wait_for_jobs(timeout: float) -> object:
                awaited.set()
                return real_wait(timeout)

            monkeypatch.setattr(orchestrator, "shutdown", kill)
            monkeypatch.setattr(pool, "unfinished_jobs", wait_for_jobs)
            for target, attr, event in (
                (state.database, "close", "database closed"),
                (state.instance_lock, "release", "lock released"),
            ):
                monkeypatch.setattr(target, attr, _then(events, event, getattr(target, attr)))
    finally:
        killed.set()
        awaited.set()

    assert events == ["conversion ended", "database closed", "lock released"]


def test_a_conversion_that_does_not_end_in_time_keeps_the_data_folders_lock(
    configure_app: ConfigureApp, monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    main = configure_app(env=ONE_SLOT)
    data_dir = tmp_path / "data"
    entered, release, lock_released = threading.Event(), threading.Event(), threading.Event()

    def conversion(slot: object) -> None:
        entered.set()
        release.wait(10)

    try:
        with TestClient(main.app):
            state = main.app.state
            state.encoder_coordinator.submit_conversion(conversion)
            assert entered.wait(5)
            real_release = state.instance_lock.release

            def release_and_tell() -> None:
                real_release()
                lock_released.set()

            monkeypatch.setattr(state.instance_lock, "release", release_and_tell)
            monkeypatch.setattr(main, "IDENTITY_JOIN_TIMEOUT_S", 0)
        # The other workers end, so that only the conversion can hold the lock.
        for worker, _ in main._background_workers(main.app.state):
            assert worker.join(timeout=5)
        assert _lock_is_held(data_dir), "released while the conversion still runs"

        release.set()
        assert lock_released.wait(5), "the lock was never released"
        assert not _lock_is_held(data_dir)
    finally:
        release.set()


def test_the_jobs_get_what_the_workers_left_of_the_one_stop_deadline(
    configure_app: ConfigureApp, monkeypatch: pytest.MonkeyPatch
) -> None:
    main = configure_app(env=ONE_SLOT)
    now = [100.0]
    waited: list[float] = []

    with TestClient(main.app):
        state = main.app.state
        real_join, real_wait = state.work_pool_clock.join, state.work_pool.unfinished_jobs

        def slow_join(timeout: float | None = None) -> bool:
            now[0] += 3
            return real_join(timeout=timeout)

        def wait_for_jobs(timeout: float) -> object:
            waited.append(timeout)
            return real_wait(timeout)

        monkeypatch.setattr(state.work_pool_clock, "join", slow_join)
        monkeypatch.setattr(state.work_pool, "unfinished_jobs", wait_for_jobs)
        monkeypatch.setattr(main, "IDENTITY_JOIN_TIMEOUT_S", 10)
        monkeypatch.setattr(main, "time", SimpleNamespace(monotonic=lambda: now[0], time=time.time))

    assert waited == [7.0]


def test_a_worker_that_uses_the_whole_stop_time_leaves_a_stopped_conversion_ended(
    configure_app: ConfigureApp, monkeypatch: pytest.MonkeyPatch
) -> None:
    main = configure_app(env=ONE_SLOT)
    entered, killed = threading.Event(), threading.Event()
    left_running: list[object] = []

    def conversion(slot: object) -> None:
        entered.set()
        killed.wait(10)

    try:
        with TestClient(main.app):
            state = main.app.state
            state.encoder_coordinator.submit_conversion(conversion)
            assert entered.wait(5)
            real_kill, real_join = state.conversion_orchestrator.shutdown, main._join
            real_wait = state.work_pool.unfinished_jobs

            def slow_join(workers: object, deadline: float) -> None:
                real_wait(1)  # the time it takes to end once killed
                real_join(workers, deadline)
                monkeypatch.setattr(main, "time", SimpleNamespace(monotonic=lambda: deadline))

            monkeypatch.setattr(
                state.conversion_orchestrator, "shutdown", lambda: (real_kill(), killed.set())
            )
            monkeypatch.setattr(main, "_join", slow_join)
            monkeypatch.setattr(
                state.work_pool,
                "unfinished_jobs",
                lambda timeout: left_running.append(jobs := real_wait(timeout)) or jobs,
            )
        assert left_running == [set()]
    finally:
        killed.set()
