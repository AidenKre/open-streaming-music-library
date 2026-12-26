"""The identity reconcile and worker in the app's lifespan.

- The reconcile runs at startup after the conversion-job reconcile; the
  worker starts after every reconcile, with the file watcher on or off.
- Shutdown asks the worker to stop (killing its child) first, joins it
  before the conversion orchestrator shuts down, and never releases the
  instance lock while the worker thread is alive.
- A start that fails leaves no thread behind and releases the lock.

``configure_app`` keeps the worker off by default (``ENABLE_IDENTITY_WORKER``)
so other app tests never race a background writer; these tests turn it on.
"""

import sqlite3
import threading
import uuid as uuid_mod
from collections.abc import Callable
from concurrent.futures import Future
from pathlib import Path
from typing import Any, ClassVar, NoReturn

import pytest
from fastapi.testclient import TestClient

from app.database.database import Database
from app.services import identity_worker as identity_worker_mod
from app.services.ffmpeg_runner import FfmpegProcessRegistry
from app.services.identity_wakeup import IdentityWakeup
from app.services.identity_worker import AudioIdentityWorker
from tests.conftest import ConfigureApp
from tests.rows import must
from tests.track_paths import PATH_COLUMNS, PATH_MARKS, path_values
from tests.worker_app_fixtures import _lock_is_held

ON = {"ENABLE_IDENTITY_WORKER": "true"}
ON_WATCH = {**ON, "ENABLE_FILE_WATCHER": "true"}


def _add_track_without_identity(db_path: Path, file_path: Path | str, owner_id: int) -> str:
    uuid_id = str(uuid_mod.uuid4())
    conn = sqlite3.connect(db_path)
    try:
        track_id = conn.execute(
            f"INSERT INTO tracks (uuid_id, {PATH_COLUMNS}, owner_id) VALUES (?, {PATH_MARKS}, ?)",
            (uuid_id, *path_values(file_path), owner_id),
        ).lastrowid
        conn.execute(
            "INSERT INTO trackmetadata (track_id, uuid_id, codec, has_album_art) "
            "VALUES (?, ?, 'flac', 0)",
            (track_id, uuid_id),
        )
        conn.commit()
    finally:
        conn.close()
    return uuid_id


def _identity(db_path: Path, uuid_id: str) -> dict[str, Any] | None:
    conn = sqlite3.connect(db_path)
    conn.row_factory = sqlite3.Row
    try:
        row = conn.execute(
            "SELECT * FROM track_audio_identity WHERE uuid_id = ?", (uuid_id,)
        ).fetchone()
        return dict(row) if row else None
    finally:
        conn.close()


@pytest.mark.parametrize("env", [ON, ON_WATCH], ids=["watcher-off", "watcher-on"])
def test_the_worker_runs_while_the_app_runs_and_stops_with_it(
    configure_app: ConfigureApp, tmp_path: Path, env: dict[str, str]
) -> None:
    with TestClient(configure_app(env=env).app) as c:
        worker = c.app.state.identity_worker[0]
        assert worker.is_alive()
        assert worker.registry is c.app.state.identity_registry
        assert worker.wakeup is c.app.state.identity_wakeup

    assert not worker.is_alive()
    assert not _lock_is_held(tmp_path / "data")


def test_the_app_starts_one_identity_worker_per_core_on_one_shared_state(
    configure_app: ConfigureApp,
) -> None:
    from app.services.duplicate_detection import MatcherParams

    with TestClient(configure_app(env={**ON, "FP_STRONG": "0.95"}).app) as c:
        workers = c.app.state.identity_worker
        hard_maximum = c.app.state.work_pool.hard_maximum
        params = MatcherParams.from_settings(c.app.state.settings)
        shared = {id(w.shared) for w in workers}
        instances = [w.instance for w in workers]
        finishers = [w._journal_finisher is not None for w in workers]
        strong = [w._params.strong for w in workers]
        versions = {w._matcher_version for w in workers}

    assert len(workers) == hard_maximum
    assert len(shared) == 1
    assert instances == list(range(hard_maximum))
    assert finishers == [True] + [False] * (hard_maximum - 1)
    assert strong == [0.95] * hard_maximum
    assert all(w._params == params for w in workers)
    assert versions == {identity_worker_mod.default_matcher_version()}


def test_the_worker_is_off_when_disabled(configure_app: ConfigureApp) -> None:
    with TestClient(configure_app().app) as c:
        assert getattr(c.app.state, "identity_worker", None) is None


def test_startup_gives_a_track_without_an_identity_row_one(
    configure_app: ConfigureApp, tmp_path: Path
) -> None:
    with TestClient(configure_app().app) as c:
        db_path = c.app.state.database.context.database_path
        owner = c.app.state.admin_user_id
    uuid_id = _add_track_without_identity(db_path, tmp_path / "music" / "gone.flac", owner)

    with TestClient(configure_app().app):
        pass

    row = must(_identity(db_path, uuid_id))
    assert (row["exact_state"], row["priority"], row["fp_state"]) == ("pending", 0, "unavailable")


def test_the_reconcile_follows_the_conversion_reconcile_and_precedes_the_worker(
    configure_app: ConfigureApp, monkeypatch: pytest.MonkeyPatch
) -> None:
    # Journal recovery comes first, so the identity reconcile
    # sees the marks an interrupted edit or conversion leaves.
    calls: list[str] = []
    import app.services.conversion as conversion_mod
    import app.services.track_editor as track_editor_mod

    real_journal: Callable[..., None] = track_editor_mod.reconcile_journal
    real_conversion: Callable[..., None] = conversion_mod.reconcile_conversion_jobs
    real_identity: Callable[..., None] = identity_worker_mod.reconcile_audio_identity
    real_start = identity_worker_mod.AudioIdentityWorker.start

    def journal(*args: object, **kwargs: object) -> None:
        calls.append("journal reconcile")
        return real_journal(*args, **kwargs)

    def conversion(*args: object, **kwargs: object) -> None:
        calls.append("conversion reconcile")
        return real_conversion(*args, **kwargs)

    def identity(*args: object, **kwargs: object) -> None:
        calls.append("identity reconcile")
        return real_identity(*args, **kwargs)

    def start(self: AudioIdentityWorker) -> None:
        calls.append("worker start")
        return real_start(self)

    monkeypatch.setattr(track_editor_mod, "reconcile_journal", journal)
    monkeypatch.setattr(conversion_mod, "reconcile_conversion_jobs", conversion)
    monkeypatch.setattr(identity_worker_mod, "reconcile_audio_identity", identity)
    monkeypatch.setattr(identity_worker_mod.AudioIdentityWorker, "start", start)

    with TestClient(configure_app(env=ON_WATCH).app) as c:
        resumed = c.app.state.conversion_orchestrator is not None
        instances = len(c.app.state.identity_worker)

    assert resumed
    assert calls == [
        "journal reconcile",
        "conversion reconcile",
        "identity reconcile",
        *["worker start"] * instances,
    ]


class FakeWorker:
    """Stands in for the worker thread so shutdown can be observed step by step."""

    instances: ClassVar[list["FakeWorker"]] = []

    def __init__(
        self,
        database: Database,
        *,
        wakeup: IdentityWakeup,
        registry: FfmpegProcessRegistry,
        **kwargs: object,
    ) -> None:
        self.wakeup, self.registry = wakeup, registry
        self.events: list[str] = []
        self.done: Future[None] = Future()
        self.alive = False
        self.join_ends_thread = True
        FakeWorker.instances.append(self)

    def start(self) -> None:
        self.events.append("start")
        self.alive = True

    def request_stop(self) -> None:
        self.events.append("request_stop")

    def join(self, timeout: float | None = None) -> bool:
        self.events.append("join")
        if self.join_ends_thread:
            self.finish()
        return not self.alive

    def finish(self) -> None:
        self.alive = False
        if not self.done.done():
            self.done.set_result(None)

    def stop(self, timeout: float | None = None) -> bool:
        self.request_stop()
        return self.join(timeout)

    def is_alive(self) -> bool:
        return self.alive


@pytest.fixture
def fake_worker(monkeypatch: pytest.MonkeyPatch) -> type[FakeWorker]:
    FakeWorker.instances = []
    monkeypatch.setattr(identity_worker_mod, "AudioIdentityWorker", FakeWorker)
    return FakeWorker


def test_shutdown_stops_the_worker_before_the_orchestrator(
    configure_app: ConfigureApp, fake_worker: type[FakeWorker]
) -> None:
    with TestClient(configure_app(env=ON_WATCH).app) as c:
        worker = fake_worker.instances[0]
        orchestrator = c.app.state.conversion_orchestrator
        registry = c.app.state.identity_registry
        real_shutdown, real_close = orchestrator.shutdown, registry.close

        def shutdown(*args: object, **kwargs: object) -> None:
            worker.events.append("orchestrator shutdown")
            return real_shutdown(*args, **kwargs)

        def close() -> None:
            worker.events.append("registry close")
            return real_close()

        orchestrator.shutdown = shutdown
        registry.close = close

    assert worker.events[0] == "start"
    assert worker.events.index("request_stop") < worker.events.index("registry close")
    asked, stopped = worker.events.index("request_stop"), worker.events.index("join")
    assert asked < worker.events.index("orchestrator shutdown") < stopped


def test_the_instance_lock_is_kept_until_a_slow_worker_ends(
    configure_app: ConfigureApp, fake_worker: type[FakeWorker], tmp_path: Path
) -> None:
    data_dir = tmp_path / "data"
    with TestClient(configure_app(env=ON).app):
        worker = fake_worker.instances[0]
        worker.join_ends_thread = False  # the join times out: the thread is still writing

    assert worker.is_alive()
    assert _lock_is_held(data_dir)

    worker.finish()
    assert not _lock_is_held(data_dir)


def test_a_shutdown_step_that_raises_before_the_join_still_keeps_the_lock_while_the_worker_lives(
    configure_app: ConfigureApp,
    fake_worker: type[FakeWorker],
    monkeypatch: pytest.MonkeyPatch,
    tmp_path: Path,
) -> None:
    # A step that raises before the join does not release the lock under a live
    # worker. The raise skips no later step, so the join still runs; the worker
    # outlives it, and only shutdown's final "is the worker still alive" check
    # can keep the lock.
    main = configure_app(env=ON)

    def broken_stop_watchers(*args: object, **kwargs: object) -> NoReturn:
        raise RuntimeError("a watcher would not stop")

    with pytest.raises(RuntimeError, match="would not stop"), TestClient(main.app):
        worker = fake_worker.instances[0]
        worker.join_ends_thread = False
        monkeypatch.setattr(main, "stop_watchers", broken_stop_watchers)

    assert "join" in worker.events and worker.is_alive()
    assert _lock_is_held(tmp_path / "data")

    worker.finish()
    assert not _lock_is_held(tmp_path / "data")
    # Already stopped by the teardown; stopping again is harmless.
    for name in ("conversion_orchestrator", "encoder_coordinator"):
        service = getattr(main.app.state, name, None)
        if service is not None:
            service.shutdown()


def test_a_failed_worker_start_leaves_no_thread_and_frees_the_lock(
    configure_app: ConfigureApp, monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    started = []
    real_start = identity_worker_mod.AudioIdentityWorker.start

    def failing_start(self: AudioIdentityWorker) -> NoReturn:
        real_start(self)
        started.append(self)
        raise RuntimeError("could not start")

    monkeypatch.setattr(identity_worker_mod.AudioIdentityWorker, "start", failing_start)

    with pytest.raises(RuntimeError), TestClient(configure_app(env=ON).app):
        pass

    [worker] = started
    assert not worker.is_alive()  # startup's failure path stopped and joined it
    assert not _lock_is_held(tmp_path / "data")
    assert not any(
        t.name.startswith("audio-identity") and t.is_alive() for t in threading.enumerate()
    )
