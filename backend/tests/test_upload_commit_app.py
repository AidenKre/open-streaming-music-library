"""The commit worker's thread and its place in the app's lifespan: one
validation/commit worker, started after the recovery registry, given the
app's ledger, cover-art manager, boot id and its own kill registry, stopped
before the identity worker, and the instance lock kept while it lives. Worker
startup resumes and reconciles queued work.

No sleeps: a thread test waits on an event (bounded)."""

import threading
from collections.abc import Callable, Sequence
from pathlib import Path
from typing import NoReturn

import pytest
from fastapi.testclient import TestClient

from app.services import identity_worker as identity_worker_mod
from app.services.startup_recovery import StartupStep
from app.services.upload_commit import UploadCommitWorker
from tests.conftest import ConfigureApp
from tests.database_fixtures import OwnedTestDatabase
from tests.upload_commit_fixtures import CommitPool, accept, journal, make_commit_worker, ready_item

# Other test files import FakeCommit from here.
from tests.worker_app_fixtures import FakeCommit, _lock_is_held

WAIT_S = 10  # an upper bound only; every wait ends on an event
ON = {"ENABLE_UPLOAD_COMMIT_WORKER": "true"}


# ── the thread ──────────────────────────────────────────────────────────────


def test_the_thread_prepares_what_is_queued_and_stops_on_request(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit = accept(db, ready_item(db, music / ".uploads"))
    finished = threading.Event()
    real_prepare: Callable[..., dict | None] = db.prepare_upload_commit

    def prepare(**kwargs: object) -> dict | None:
        try:
            return real_prepare(**kwargs)
        finally:
            finished.set()

    db.prepare_upload_commit = prepare
    setup = CommitPool(db)
    worker = setup.worker(db, music, idle_poll_s=60)
    setup.level.refresh()

    worker.start()
    try:
        assert finished.wait(WAIT_S)
    finally:
        assert worker.stop(timeout=WAIT_S)
        setup.pool.close()

    assert not worker.is_alive() and worker.done.done()
    assert journal(db, commit)["state"] == "prepared"


def test_a_worker_never_started_joins_at_once(db: OwnedTestDatabase, music: Path) -> None:
    worker = make_commit_worker(db, music)
    assert worker.join(timeout=0)
    assert worker.done.done()


def test_a_second_start_is_an_error(db: OwnedTestDatabase, music: Path) -> None:
    setup = CommitPool(db)
    worker = setup.worker(db, music, idle_poll_s=3600)
    worker.start()
    try:
        with pytest.raises(RuntimeError):
            worker.start()
    finally:
        assert worker.stop(timeout=WAIT_S)
        setup.pool.close()


# ── the app's lifespan ──────────────────────────────────────────────────────


def test_the_worker_is_off_unless_enabled(configure_app: ConfigureApp) -> None:
    with TestClient(configure_app().app) as c:
        assert c.app.state.upload_commit_worker is None


def test_the_enabled_worker_runs_while_the_app_runs_and_stops_with_it(
    configure_app: ConfigureApp, tmp_path: Path
) -> None:
    with TestClient(configure_app(env=ON).app) as c:
        worker = c.app.state.upload_commit_worker[0]
        assert isinstance(worker, UploadCommitWorker)
        assert worker.is_alive()

    assert not worker.is_alive()
    assert not _lock_is_held(tmp_path / "data")


def test_the_worker_gets_the_apps_shared_parts_and_its_own_registry(
    configure_app: ConfigureApp, fake_commit: type[FakeCommit]
) -> None:
    with TestClient(configure_app(env=ON).app) as c:
        worker = fake_commit.instances[0]
        state = c.app.state
        assert state.upload_commit_worker == fake_commit.instances
        k = worker.kwargs
        assert k["boot_id"] == state.boot_id
        assert k["ledger"] is state.storage_ledger
        assert k["cover_art"] is state.cover_art_manager
        assert k["uploads_root"] == state.upload_receipt.uploads_root
        assert k["music_library_dir"] == state.settings.music_library_dir.resolve()
        # The ledger applies the user's own limit: the worker gets no quota of its own.
        assert "quota" not in k
        assert k["registry"] is not state.identity_registry
        assert k["registry"] is not getattr(state, "upload_validation_registry", None)


def test_the_worker_starts_after_recovery_and_stops_before_the_identity_worker(
    configure_app: ConfigureApp, fake_commit: type[FakeCommit], monkeypatch: pytest.MonkeyPatch
) -> None:
    main = configure_app(env={**ON, "ENABLE_IDENTITY_WORKER": "true"})
    real_recovery = main.run_startup_recovery
    real = {
        name: getattr(identity_worker_mod.AudioIdentityWorker, name)
        for name in ("start", "request_stop", "join")
    }

    def recovery(steps: Sequence[StartupStep]) -> None:
        fake_commit.events.append("recovery")
        return real_recovery(steps)

    def spy(name: str) -> Callable[..., object]:
        def wrapper(self: object, *args: object, **kwargs: object) -> object:
            fake_commit.events.append(f"identity {name}")
            return real[name](self, *args, **kwargs)

        return wrapper

    monkeypatch.setattr(main, "run_startup_recovery", recovery)
    for name in real:
        monkeypatch.setattr(identity_worker_mod.AudioIdentityWorker, name, spy(name))

    with TestClient(main.app):
        pass

    events = fake_commit.events
    assert events.index("recovery") < events.index("commit start")
    assert events.index("commit request_stop") < events.index("identity request_stop")
    assert events.index("commit join") < events.index("identity join")


def test_the_instance_lock_is_kept_until_a_slow_commit_worker_ends(
    configure_app: ConfigureApp, fake_commit: type[FakeCommit], tmp_path: Path
) -> None:
    with TestClient(configure_app(env=ON).app):
        worker = fake_commit.instances[0]
        worker.join_ends_thread = False

    assert worker.is_alive()
    assert _lock_is_held(tmp_path / "data")
    worker.finish()
    assert not _lock_is_held(tmp_path / "data")


def test_a_failing_startup_after_the_worker_started_stops_it_and_frees_the_lock(
    configure_app: ConfigureApp,
    fake_commit: type[FakeCommit],
    monkeypatch: pytest.MonkeyPatch,
    tmp_path: Path,
) -> None:
    def failing_start(self: identity_worker_mod.AudioIdentityWorker) -> NoReturn:
        raise RuntimeError("identity worker could not start")

    monkeypatch.setattr(identity_worker_mod.AudioIdentityWorker, "start", failing_start)

    with (
        pytest.raises(RuntimeError),
        TestClient(configure_app(env={**ON, "ENABLE_IDENTITY_WORKER": "true"}).app),
    ):
        pass

    worker = fake_commit.instances[0]
    assert "commit join" in fake_commit.events and not worker.is_alive()
    assert not _lock_is_held(tmp_path / "data")
