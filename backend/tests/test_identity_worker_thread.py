"""The identity worker's thread.

One daemon thread with its own stop flag. It waits on the writers'
``IdentityWakeup`` with a bounded idle poll, wakes on a post-commit notify,
and on stop kills its running child process and is joined. Waits use events
and gates, never wall-clock sleeps.
"""

import signal
import threading
from collections.abc import Callable, Iterator
from pathlib import Path

import pytest

from app.services import ffmpeg_runner
from app.services.audio_identity import ExactAudioHash, ExactUnavailable
from app.services.ffmpeg_runner import ToolOptions
from app.services.identity_wakeup import IdentityWakeup
from app.services.identity_worker import AudioIdentityWorker
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_worker_fakes import FakeCompute, bytes_digest, make_worker
from tests.identity_worker_fixtures import add_track, identity
from tests.rows import must

WAIT = 10  # generous upper bound for an event; a passing run never waits this long


class RecordingWakeup(IdentityWakeup):
    """Records each wait's timeout and signals when the worker is idle."""

    def __init__(self) -> None:
        super().__init__()
        self.timeouts: list[float | None] = []
        self.waiting = threading.Event()

    def wait(self, timeout: float | None = None) -> bool:
        self.timeouts.append(timeout)
        self.waiting.set()
        return super().wait(timeout)


@pytest.fixture
def stop_after() -> Iterator[Callable[[AudioIdentityWorker], None]]:
    workers: list[AudioIdentityWorker] = []
    yield workers.append
    for w in workers:
        w.stop(timeout=WAIT)


def test_the_worker_runs_on_one_daemon_thread_and_stops(
    db: OwnedTestDatabase, stop_after: Callable[[AudioIdentityWorker], None]
) -> None:
    worker = make_worker(db)
    stop_after(worker)
    worker.start()
    assert worker.is_alive()

    assert worker.stop(timeout=WAIT) is True
    assert not worker.is_alive()
    assert worker.done.done()


def test_an_idle_worker_waits_with_a_bounded_poll(
    db: OwnedTestDatabase, stop_after: Callable[[AudioIdentityWorker], None]
) -> None:
    wakeup = RecordingWakeup()
    worker = make_worker(db, wakeup=wakeup, idle_poll_s=42.0)
    stop_after(worker)
    worker.start()

    assert wakeup.waiting.wait(WAIT)
    assert wakeup.timeouts[0] == 42.0


def test_a_notify_after_a_commit_wakes_the_idle_worker(
    db: OwnedTestDatabase, music: Path, stop_after: Callable[[AudioIdentityWorker], None]
) -> None:
    wakeup = RecordingWakeup()
    computed = threading.Event()
    compute = FakeCompute()
    real_call: Callable[..., ExactAudioHash | ExactUnavailable] = compute.__call__

    def call(*args: object, **kwargs: object) -> ExactAudioHash | ExactUnavailable:
        result = real_call(*args, **kwargs)
        computed.set()
        return result

    worker = make_worker(db, wakeup=wakeup, compute=call, idle_poll_s=3600.0)
    stop_after(worker)
    worker.start()
    assert wakeup.waiting.wait(WAIT)  # idle, waiting up to an hour

    path = music / "a.flac"
    path.write_bytes(b"new track")
    uuid_id = add_track(db, path, identity={"priority": 0})  # the writer committed …
    wakeup.notify()  # … then signalled

    assert computed.wait(WAIT)
    assert worker.stop(timeout=WAIT)
    assert must(identity(db, uuid_id))["exact_digest"] == bytes_digest(path)


class FakeChild:
    """A started tool as the registry sees it: a process-group id and a return code."""

    pid = 4242
    returncode: int | None = None


def test_stop_kills_the_running_child_and_joins(
    db: OwnedTestDatabase,
    music: Path,
    stop_after: Callable[[AudioIdentityWorker], None],
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    path = music / "a.flac"
    path.write_bytes(b"slow")
    uuid_id = add_track(db, path)
    started = threading.Event()
    killed = threading.Event()
    children: list[FakeChild] = []
    events: list[tuple[object, ...]] = []

    def killpg(pid: int, sig: int) -> None:
        events.append(("signal", pid, sig))
        for child in children:
            if child.pid == pid:
                child.returncode = -sig
        killed.set()

    monkeypatch.setattr(ffmpeg_runner.os, "killpg", killpg)

    def slow_compute(
        path: Path | str, codec_hint: str | None, *, options: ToolOptions
    ) -> ExactUnavailable:
        child = FakeChild()
        children.append(child)
        # Reason: a stand-in child is registered where a real Popen is expected
        must(options.registry).register(options.job_id, child)  # pyright: ignore[reportArgumentType]
        started.set()
        try:
            events.append(("killed", killed.wait(WAIT)))
        finally:
            must(options.registry).discard(options.job_id)
            events.append(("discarded",))
        return ExactUnavailable("failed", "killed")

    worker = make_worker(db, compute=slow_compute)
    stop_after(worker)
    worker.start()
    assert started.wait(WAIT)

    assert worker.stop(timeout=WAIT) is True
    assert events == [("signal", FakeChild.pid, signal.SIGKILL), ("killed", True), ("discarded",)]
    assert children[0].returncode is not None and children[0].returncode < 0
    row = must(identity(db, uuid_id))
    assert (row["exact_state"], row["attempts"]) == ("pending", 0)  # a shutdown kill is no attempt


def test_a_join_that_times_out_reports_the_thread_alive(db: OwnedTestDatabase, music: Path) -> None:
    path = music / "a.flac"
    path.write_bytes(b"x")
    add_track(db, path)
    release = threading.Event()
    started = threading.Event()

    def stuck(
        path: Path | str, codec_hint: str | None, *, options: ToolOptions
    ) -> ExactUnavailable:  # ignores the kill
        started.set()
        release.wait(WAIT)
        return ExactUnavailable("failed", "killed")

    worker = make_worker(db, compute=stuck)
    worker.start()
    assert started.wait(WAIT)
    try:
        worker.request_stop()
        assert worker.join(timeout=0) is False
        assert worker.is_alive() and not worker.done.done()
    finally:
        release.set()
        assert worker.join(timeout=WAIT) is True
    assert worker.done.done()


def test_stop_before_start_and_a_second_stop_are_harmless(db: OwnedTestDatabase) -> None:
    worker = make_worker(db)
    assert worker.stop(timeout=1) is True
    worker2 = make_worker(db)
    worker2.start()
    assert worker2.stop(timeout=WAIT) is True
    assert worker2.stop(timeout=WAIT) is True


def test_a_stopped_worker_does_not_take_more_work(
    db: OwnedTestDatabase, music: Path, stop_after: Callable[[AudioIdentityWorker], None]
) -> None:
    path = music / "a.flac"
    path.write_bytes(b"x")
    uuid_id = add_track(db, path)
    compute = FakeCompute()
    worker = make_worker(db, compute=compute)
    worker.request_stop()
    worker.start()
    assert worker.join(timeout=WAIT) is True
    assert compute.calls == []
    assert must(identity(db, uuid_id))["exact_state"] == "pending"
