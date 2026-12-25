"""The order of every stop step at shutdown.

A normal shutdown stops things in one fixed order, and that order is what keeps
a killed process reading as a stop (not a failure), keeps the encoder pool from
starting queued work while the server waits, and keeps the instance lock while
anything that may still write is alive:

1. the encoder pool is asked to stop (an error from it is raised only at the end);
2. the import stop flag is set;
3. every listed worker is asked to stop, and a kill registry is closed once
   every instance that shares it was asked to stop (settle check, import
   folder look, sender, deletion, janitor, commit, validation, identity);
4. the work pool is closed, so a worker waiting for a slot ends;
5. the identity registry (shared with imports) is closed;
6. the watchers are stopped and their running imports drained;
7. every listed worker is joined, in list order (the settle check first: a
   refresh that still writes keeps the instance lock);
8. the conversion orchestrator is shut down;
9. the Last.fm client is closed, or, while the sender still runs, when it ends;
10. the database's held connection is closed (after
    everything that was asked to stop, so that its close is the last one and
    checkpoints; a worker that outlived its join only makes a later close the last);
11. the history hook is removed;
12. the instance lock is released, or kept until the last worker or import ends.

Every worker is a recording fake; everything else is the real object with a
recording wrapper installed after start-up. Nothing contacts Last.fm: the
sender is a fake and the client is never used.
"""

import logging
import sqlite3
import subprocess
import threading
import time
from collections.abc import Callable, Iterable, Sequence
from concurrent.futures import Future
from pathlib import Path
from types import ModuleType, SimpleNamespace
from typing import NoReturn, cast

import pytest
from fastapi.testclient import TestClient
from starlette.datastructures import State

from app.services import audio_identity
from app.services import batch_edit_worker as batch_edit_worker_mod
from app.services import deletion_worker as deletion_worker_mod
from app.services import file_watcher as file_watcher_mod
from app.services import identity_worker as identity_worker_mod
from app.services import journal_finisher as journal_finisher_mod
from app.services import lastfm_sender as lastfm_sender_mod
from app.services import settle_check as settle_check_mod
from app.services import size_pass as size_pass_mod
from app.services import upload_commit as upload_commit_mod
from app.services import upload_janitor as upload_janitor_mod
from app.services import upload_validation as upload_validation_mod
from app.services.ffmpeg_runner import ToolOptions
from app.services.file_watcher import FileWatcher
from app.services.import_outcome import file_signature
from app.services.settle_check import Refresh
from app.services.waiting_work import LOOK_INTERVAL_S, WaitingWork
from app.services.worker_thread import PoolClock
from tests.conftest import ConfigureApp
from tests.database_fixtures import OwnedTestDatabase
from tests.lastfm_routes import clean_env
from tests.lastfm_secrets import valid_env
from tests.manual_clock import ManualClock
from tests.observer_stand_in import InertObserver
from tests.rows import must
from tests.sqlite_helpers import sqlite_error
from tests.worker_app_fixtures import _lock_is_held

ALL_ON = valid_env(
    ENABLE_FILE_WATCHER="true",
    ENABLE_UPLOAD_VALIDATION_WORKER="true",
    ENABLE_UPLOAD_COMMIT_WORKER="true",
    ENABLE_UPLOAD_JANITOR="true",
    ENABLE_DELETION_WORKER="true",
    ENABLE_BATCH_EDIT_WORKER="true",
    ENABLE_IDENTITY_WORKER="true",
    ENABLE_LASTFM_SENDER="true",
    ENCODED_CACHE_PREFETCH_WORKERS="1",
    WORK_POOL_MAX_SLOTS="1",  # the upload checkers then number exactly two
)

# Worker names in the order of the one worker list (= stop order).
WORKERS = (
    "import folder look",
    "sender",
    "deletion",
    "batch edit",
    "library edit",
    "journal finisher",
    "janitor",
    "commit",
    "commit 2",
    "validation",
    "validation 2",
    "identity",
    "size pass",
)

NORMAL_SHUTDOWN = [
    "encoder pool stop",
    "import stop flag",
    "settle check request_stop",
    "import folder look request_stop",
    "sender request_stop",
    "deletion request_stop",
    "batch edit request_stop",
    "library edit request_stop",
    "journal finisher request_stop",
    "janitor request_stop",
    "commit request_stop",
    "commit 2 request_stop",
    "commit registry close",
    "validation request_stop",
    "validation 2 request_stop",
    "validation registry close",
    "identity request_stop",
    "size pass request_stop",
    "work pool close",
    "identity registry close",
    "watchers stop",
    "settle check join",
    "import folder look join",
    "sender join",
    "deletion join",
    "batch edit join",
    "library edit join",
    "journal finisher join",
    "janitor join",
    "commit join",
    "commit 2 join",
    "validation join",
    "validation 2 join",
    "identity join",
    "size pass join",
    "conversion stop",
    "lastfm client close",
    "database connection close",
    "history hook removed",
    "instance lock release",
]


class Recorder:
    def __init__(self) -> None:
        self.calls: list[str] = []
        self.workers: dict[str, RecordingWorker] = {}


def _worker_class(recorder: Recorder, name: str) -> "type[RecordingWorker]":
    class Worker(RecordingWorker):
        pass

    Worker.recorder, Worker.name = recorder, name
    return Worker


class RecordingWorker:
    """A listed background worker: records its stop request and join. Its join
    ends the thread unless ``join_ends_thread`` is False (it then runs until
    ``finish()``)."""

    recorder: Recorder
    name: str

    def __init__(self, *args: object, **kwargs: object) -> None:
        self.args = args
        self.done: Future[None] = Future()
        self.alive = False
        self.join_ends_thread = True
        if self.name in self.recorder.workers:  # a second instance of one kind
            self.name = f"{self.name} 2"
        self.recorder.workers[self.name] = self

    def start(self) -> None:
        self.alive = True

    def request_stop(self) -> None:
        self.recorder.calls.append(f"{self.name} request_stop")

    def join(self, timeout: object | None = None) -> bool:
        self.recorder.calls.append(f"{self.name} join")
        if self.join_ends_thread:
            self.finish()
        return not self.alive

    def finish(self) -> None:
        self.alive = False
        if not self.done.done():
            self.done.set_result(None)

    def is_alive(self) -> bool:
        return self.alive


@pytest.fixture(autouse=True)
def no_tool_at_start(monkeypatch: pytest.MonkeyPatch) -> None:
    """No app start of this module runs ffmpeg: the encoder probe answers no
    encoder at both names start-up reads it from, and the tool versions are
    already known."""
    monkeypatch.setattr("app.services.probe_available_encoders", frozenset)
    monkeypatch.setattr("app.services.transcoder.probe_available_encoders", frozenset)
    monkeypatch.setattr(audio_identity, "_tool_versions_cache", "ffmpeg 7.1")


@pytest.fixture
def recorder(monkeypatch: pytest.MonkeyPatch, inert_observer: type[InertObserver]) -> Recorder:
    """Every listed worker is a recording fake (patched before the app module
    is loaded, so its by-name imports see the fakes), and the watchers' observer
    is inert."""
    clean_env(monkeypatch)
    rec = Recorder()
    for module, attr, name in (
        (file_watcher_mod, "ImportFolderLook", "import folder look"),
        (lastfm_sender_mod, "ScrobbleSender", "sender"),
        (deletion_worker_mod, "DeletionWorker", "deletion"),
        (batch_edit_worker_mod, "BatchEditWorker", "batch edit"),
        (batch_edit_worker_mod, "LibraryEditWorker", "library edit"),
        (journal_finisher_mod, "JournalFinisher", "journal finisher"),
        (upload_janitor_mod, "UploadJanitorThread", "janitor"),
        (upload_commit_mod, "UploadCommitWorker", "commit"),
        (upload_validation_mod, "UploadValidationWorker", "validation"),
        (identity_worker_mod, "AudioIdentityWorker", "identity"),
        (size_pass_mod, "SizePass", "size pass"),
    ):
        monkeypatch.setattr(module, attr, _worker_class(rec, name))
    return rec


def _spy(calls: list[str], label: str, real: Callable[..., object]) -> Callable[..., object]:
    def wrapper(*args: object, **kwargs: object) -> object:
        calls.append(label)
        return real(*args, **kwargs)

    return wrapper


def install_stop_spies(
    main: ModuleType, state: State, recorder: Recorder, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Wrap every non-worker stop step of a started app with a recorder."""
    calls = recorder.calls
    flag = state.import_stop
    real_set = flag.set

    def first_set() -> None:
        # The watchers share this flag and set it again when they stop: only
        # the moment it is first set is part of the order.
        if not flag.is_set():
            calls.append("import stop flag")
        real_set()

    monkeypatch.setattr(flag, "set", first_set)
    for target, attr, label in (
        (state.encoder_coordinator, "shutdown", "encoder pool stop"),
        (state.settle_check, "request_stop", "settle check request_stop"),
        (state.work_pool, "close", "work pool close"),
        (state.upload_commit_registry, "close", "commit registry close"),
        (state.upload_validation_registry, "close", "validation registry close"),
        (state.identity_registry, "close", "identity registry close"),
        (state.settle_check, "join", "settle check join"),
        (state.conversion_orchestrator, "shutdown", "conversion stop"),
        (state.lastfm_accounts.client, "close", "lastfm client close"),
        (state.database, "close", "database connection close"),
        (state.instance_lock, "release", "instance lock release"),
        (main, "stop_watchers", "watchers stop"),
        (main, "uninstall_scrobble_outbox", "history hook removed"),
    ):
        monkeypatch.setattr(target, attr, _spy(calls, label, getattr(target, attr)))


def test_every_worker_of_the_list_is_built_and_started(
    configure_app: ConfigureApp, recorder: Recorder
) -> None:
    """The fixture's premise: all listed workers run, so the order below
    covers every one of them."""
    with TestClient(configure_app(env=ALL_ON).app):
        assert sorted(recorder.workers) == sorted(WORKERS)
        assert all(w.alive for w in recorder.workers.values())


def test_one_import_folder_look_is_listed_after_the_settle_check_and_looks_at_both_folders(
    configure_app: ConfigureApp, recorder: Recorder
) -> None:
    main = configure_app(env=ALL_ON)
    names = [name for name, _ in main._BACKGROUND_WORKERS]
    assert names[names.index("settle_check") + 1] == "import_folder_look"
    assert ("import_folder_look", None) in main._BACKGROUND_WORKERS
    with TestClient(main.app):
        state = main.app.state
        look = state.import_folder_look
        assert look is recorder.workers["import folder look"] and look.alive
        assert look.args == ([state.file_watcher, state.user_file_watcher],)
    assert not look.alive


def test_the_work_pool_is_built_after_recovery_and_before_the_encoder_pool(
    configure_app: ConfigureApp, recorder: Recorder, monkeypatch: pytest.MonkeyPatch
) -> None:
    main = configure_app()
    for name, label in (
        ("run_startup_recovery", "startup recovery"),
        ("WorkPool", "work pool built"),
        ("EncoderCoordinator", "encoder pool built"),
    ):
        monkeypatch.setattr(main, name, _spy(recorder.calls, label, getattr(main, name)))

    real_clock = main.PoolClock

    class RecordingClock(real_clock):
        def start(self) -> None:
            recorder.calls.append("work pool clock started")
            return super().start()

    monkeypatch.setattr(main, "PoolClock", RecordingClock)

    with TestClient(main.app):
        assert main.app.state.work_pool is not None

    steps = ("startup recovery", "work pool built", "work pool clock started", "encoder pool built")
    built = [c for c in recorder.calls if c in steps]
    assert built == list(steps)


def test_the_pool_clock_is_listed_and_runs_for_the_pool_after_start_up(
    configure_app: ConfigureApp, recorder: Recorder
) -> None:
    main = configure_app()
    assert ("work_pool_clock", None) in main._BACKGROUND_WORKERS
    with TestClient(main.app):
        clock = main.app.state.work_pool_clock
        assert isinstance(clock, PoolClock)
        assert clock._pool is main.app.state.work_pool
        assert clock.is_alive()
    assert not clock.is_alive()


def test_the_pool_clock_passes_the_waiting_list_and_the_teardown_closes_it_before_the_workers(
    configure_app: ConfigureApp, recorder: Recorder, monkeypatch: pytest.MonkeyPatch
) -> None:
    main = configure_app(env=ALL_ON)
    fed, passes = [], []
    with TestClient(main.app):
        state = main.app.state
        waiting = state.waiting_work
        assert isinstance(waiting, WaitingWork)
        real_pass = waiting.pass_due
        passed = threading.Event()
        monkeypatch.setattr(
            waiting, "pass_due", lambda now: passes.append(now) or passed.set() or real_pass(now)
        )
        state.work_pool.tick()  # what the pool's clock calls every tick
        assert passed.wait(5)  # the list's own thread, signalled by the tick
        assert passes
        install_stop_spies(main, state, recorder, monkeypatch)
        monkeypatch.setattr(
            waiting, "close", _spy(recorder.calls, "waiting list close", waiting.close)
        )
        waiting.wait("left behind", 1, "A file waits.", lambda: fed.append(1))

    calls = recorder.calls
    assert calls.index("waiting list close") < calls.index("sender request_stop")
    assert calls.index("waiting list close") < calls.index("settle check join")
    real_pass(time.monotonic() + 10 * LOOK_INTERVAL_S)
    assert fed == []  # a closed list feeds nothing


def test_the_waiting_list_is_closed_before_the_pool_clock_and_its_thread_ends(
    configure_app: ConfigureApp, recorder: Recorder, monkeypatch: pytest.MonkeyPatch
) -> None:
    main = configure_app(env=ALL_ON)
    with TestClient(main.app):
        state = main.app.state
        waiting = state.waiting_work
        assert waiting.is_alive()  # started with the list
        monkeypatch.setattr(
            waiting, "close", _spy(recorder.calls, "waiting list close", waiting.close)
        )
        clock = state.work_pool_clock
        monkeypatch.setattr(
            clock,
            "request_stop",
            _spy(recorder.calls, "pool clock request_stop", clock.request_stop),
        )

    calls = recorder.calls
    assert calls.index("waiting list close") < calls.index("pool clock request_stop")
    assert not waiting.is_alive()


def test_a_failed_startup_closes_the_waiting_list_before_the_workers(
    configure_app: ConfigureApp, recorder: Recorder, monkeypatch: pytest.MonkeyPatch
) -> None:
    main = configure_app(env=ALL_ON)

    def spy(state: State) -> None:
        install_stop_spies(main, state, recorder, monkeypatch)
        monkeypatch.setattr(
            state.waiting_work,
            "close",
            _spy(recorder.calls, "waiting list close", state.waiting_work.close),
        )

    fail_after_startup(main, monkeypatch, spy)
    with pytest.raises(StartupFailed), TestClient(main.app):
        pass

    assert recorder.calls.index("waiting list close") < recorder.calls.index("sender request_stop")


def test_start_up_sweep_names_the_encoder_scratch_folder(
    configure_app: ConfigureApp, recorder: Recorder, monkeypatch: pytest.MonkeyPatch
) -> None:
    """A scratch transcode left running by a stop or a crash writes under the
    encoder's scratch folder, not an internal dir: the one sweep names it too."""
    main = configure_app(env=ALL_ON)
    swept: list[tuple[Path, ...]] = []
    monkeypatch.setattr(main, "kill_orphaned_ffmpeg", lambda *dirs: swept.append(dirs) or [])

    with TestClient(main.app):
        scratch = main.app.state.encoder_coordinator._scratch_dir

    assert len(swept) == 1
    assert scratch in swept[0]


def _prefetch_threads(
    configure_app: ConfigureApp,
    monkeypatch: pytest.MonkeyPatch,
    hard_maximum_injected: int,
    *,
    setting: int | None = None,
) -> int:
    env = {}
    if setting is not None:
        env["ENCODED_CACHE_PREFETCH_WORKERS"] = str(setting)
    main = configure_app(env=env)
    monkeypatch.setattr(main, "hard_maximum", lambda setting, **kwargs: hard_maximum_injected)
    with TestClient(main.app):
        assert main.app.state.work_pool.hard_maximum == hard_maximum_injected
        return len(main.app.state.encoder_coordinator._executor._threads)


@pytest.mark.parametrize(("injected", "expected"), [(1, 1), (2, 2), (4, 4), (8, 4)])
def test_the_prefetch_threads_default_to_four_or_the_hard_maximum(
    configure_app: ConfigureApp,
    recorder: Recorder,
    monkeypatch: pytest.MonkeyPatch,
    injected: int,
    expected: int,
) -> None:
    assert _prefetch_threads(configure_app, monkeypatch, injected) == expected


def test_a_set_number_of_prefetch_threads_is_used_as_given(
    configure_app: ConfigureApp, recorder: Recorder, monkeypatch: pytest.MonkeyPatch
) -> None:
    assert _prefetch_threads(configure_app, monkeypatch, 1, setting=6) == 6


def test_a_work_pool_setting_above_the_maximum_warns_once_per_start(
    configure_app: ConfigureApp, recorder: Recorder, caplog: pytest.LogCaptureFixture
) -> None:
    main = configure_app(env={"WORK_POOL_MAX_SLOTS": "1", "WORK_POOL_SLOTS": "8"})
    with caplog.at_level(logging.WARNING), TestClient(main.app) as client:
        budget = client.app.state.work_pool.budget
    warned = [r.getMessage() for r in caplog.records if "WORK_POOL_SLOTS" in r.getMessage()]
    assert warned == ["WORK_POOL_SLOTS=8 is above the work pool's maximum of 1 slots; using 1"]
    assert budget == 1


def test_a_normal_shutdown_stops_everything_in_the_fixed_order(
    configure_app: ConfigureApp, recorder: Recorder, monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    main = configure_app(env=ALL_ON)

    with TestClient(main.app):
        install_stop_spies(main, main.app.state, recorder, monkeypatch)

    assert recorder.calls == NORMAL_SHUTDOWN
    assert not _lock_is_held(tmp_path / "data")


def test_a_sender_outliving_its_join_defers_the_client_close_and_the_lock(
    configure_app: ConfigureApp, recorder: Recorder, monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    """The same order; the Last.fm client closes when the sender ends, and only
    then is the instance lock released."""
    main = configure_app(env=ALL_ON)

    with TestClient(main.app):
        install_stop_spies(main, main.app.state, recorder, monkeypatch)
        recorder.workers["sender"].join_ends_thread = False  # a request still in flight

    deferred = ["lastfm client close", "instance lock release"]
    assert recorder.calls == [c for c in NORMAL_SHUTDOWN if c not in deferred]
    assert _lock_is_held(tmp_path / "data")

    recorder.workers["sender"].finish()

    assert recorder.calls[-2:] == deferred
    assert not _lock_is_held(tmp_path / "data")


# ── a failed start-up ───────────────────────────────────────────────────────


class StartupFailed(RuntimeError):
    pass


def fail_after_startup(
    main: ModuleType, monkeypatch: pytest.MonkeyPatch, then: Callable[[State], object] | None = None
) -> None:
    """Start-up builds and starts everything, then a later step fails (no such
    step exists today). ``then(state)`` runs after the real start-up, before
    the failure."""
    real = main._startup_locked

    def startup_then_fail() -> NoReturn:
        real()
        if then is not None:
            then(main.app.state)
        raise StartupFailed("a later start-up step failed")

    monkeypatch.setattr(main, "_startup_locked", startup_then_fail)


def test_a_failed_startup_closes_the_lastfm_client_only_when_the_sender_ends(
    configure_app: ConfigureApp, recorder: Recorder, monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    """The failed start-up uses shutdown's rule; a request still in flight
    keeps the client open until the sender ends."""
    main = configure_app(env=ALL_ON)
    seen = {}

    def sender_outlives_its_join(state: State) -> None:
        recorder.workers["sender"].join_ends_thread = False
        seen["client"] = state.lastfm_accounts.client._client

    fail_after_startup(main, monkeypatch, sender_outlives_its_join)

    with pytest.raises(StartupFailed), TestClient(main.app):
        pass

    assert "sender request_stop" in recorder.calls
    assert not seen["client"].is_closed, "closed under a sender that still runs"
    assert _lock_is_held(tmp_path / "data")

    recorder.workers["sender"].finish()

    assert seen["client"].is_closed
    assert not _lock_is_held(tmp_path / "data")


class _Client:
    def __init__(self) -> None:
        self.closed = 0

    def close(self) -> None:
        self.closed += 1


def test_a_deferred_client_close_closes_the_client_of_the_state_it_was_given(
    configure_app: ConfigureApp, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The close deferred until the sender ends closes the client of the
    teardown's own ``state``, as it was when the close was deferred, never
    whatever ``app.state`` (or the state) holds by then."""
    main = configure_app()
    sender = RecordingWorker.__new__(_worker_class(Recorder(), "sender"))
    RecordingWorker.__init__(sender)
    sender.start()
    own, global_client, later = _Client(), _Client(), _Client()
    state = SimpleNamespace(lastfm_sender=sender, lastfm_accounts=SimpleNamespace(client=own))
    monkeypatch.setattr(
        main.app.state, "lastfm_accounts", SimpleNamespace(client=global_client), raising=False
    )

    main._close_lastfm_client_when_sender_ends(state)
    assert own.closed == 0, "closed under a sender that still runs"
    state.lastfm_accounts = SimpleNamespace(client=later)  # a later start's client
    sender.finish()

    assert (own.closed, global_client.closed, later.closed) == (1, 0, 0)


def test_a_failed_startup_stops_everything_a_shutdown_stops_in_the_same_order(
    configure_app: ConfigureApp, recorder: Recorder, monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    """The failed start-up runs shutdown's teardown. The history hook is
    installed only once start-up succeeded, so there is none to remove."""
    main = configure_app(env=ALL_ON)
    fail_after_startup(
        main, monkeypatch, lambda state: install_stop_spies(main, state, recorder, monkeypatch)
    )

    with pytest.raises(StartupFailed), TestClient(main.app):
        pass

    assert recorder.calls == [c for c in NORMAL_SHUTDOWN if c != "history hook removed"]
    assert not _lock_is_held(tmp_path / "data")


def test_a_failed_startup_leaves_nothing_running_and_keeps_the_lock_while_an_import_runs(
    configure_app: ConfigureApp, recorder: Recorder, monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    """After a failed start-up the watchers, the settle check and the encoder
    pool have ended, the identity and conversion registries are closed (a hash
    or conversion starting later is killed on arrival), and the instance lock
    is kept until an import that outlived the watchers' bound ends."""
    main = configure_app(env=ALL_ON)
    data_dir = tmp_path / "data"
    import_done = Future()
    real_stop_watchers = main.stop_watchers

    def an_import_outlives_the_bound(watchers: Sequence[FileWatcher], timeout: float) -> set:
        return set(real_stop_watchers(watchers, timeout)) | {import_done}

    monkeypatch.setattr(main, "stop_watchers", an_import_outlives_the_bound)
    built = {}

    def remember(state: State) -> None:
        built.update(
            stop=state.import_stop,
            watchers=[state.file_watcher, state.user_file_watcher],
            settle=state.settle_check,
            pool=list(state.encoder_coordinator._executor._threads),
            coordinator=state.encoder_coordinator,
            identity=state.identity_registry,
            conversions=state.conversion_orchestrator._registry,
        )

    fail_after_startup(main, monkeypatch, remember)

    with pytest.raises(StartupFailed), TestClient(main.app):
        pass

    try:
        for thread in built["pool"]:
            thread.join(2)  # the pool's stop does not wait; its thread ends right after
        stopped = {
            "import stop flag set": built["stop"].is_set(),
            "both watchers stopped": all(w.observer is None for w in built["watchers"]),
            "settle check ended": not built["settle"].is_running(),
            "encoder pool ended": not any(t.is_alive() for t in built["pool"]),
            "identity registry closed": built["identity"].closed,
            "conversion registry closed": built["conversions"].closed,
            "lock kept while the import runs": _lock_is_held(data_dir),
        }
        assert stopped == dict.fromkeys(stopped, True)

        import_done.set_result(None)
        assert not _lock_is_held(data_dir)
    finally:
        # Nothing of this test outlives it, whatever the start-up path left.
        if not import_done.done():
            import_done.set_result(None)
        built["stop"].set()
        real_stop_watchers(built["watchers"], 1)
        built["coordinator"].shutdown()


# ── the join deadline ───────────────────────────────────────────────────────


def test_shutdown_waits_for_all_workers_against_one_deadline(
    configure_app: ConfigureApp, recorder: Recorder, monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    """Every worker is still asked to join, but all of them share one deadline
    of ``IDENTITY_JOIN_TIMEOUT_S`` (10 s), not 10 s each. A worker still
    running at the deadline is left running: shutdown goes on, and the
    instance lock is kept until it ends."""
    main = configure_app(env=ALL_ON)
    clock = ManualClock(now=1000.0)
    timeouts = []

    def never_ends_in_time(worker: RecordingWorker) -> Callable[..., bool]:
        def join(timeout: float | None = None) -> bool:
            recorder.calls.append(f"{worker.name} join")
            timeouts.append(timeout)
            clock.advance(must(timeout))  # it uses its whole bound and still runs
            return False

        return join

    with TestClient(main.app):
        for worker in recorder.workers.values():
            monkeypatch.setattr(worker, "join", never_ends_in_time(worker))
        # The shutdown reads its clock as ``main.time.monotonic``.
        monkeypatch.setattr(
            main, "time", SimpleNamespace(monotonic=clock.monotonic, time=time.time)
        )

    assert [c for c in recorder.calls if c.endswith(" join")] == [
        f"{name} join" for name in WORKERS
    ]
    # The first worker gets the whole deadline and uses it; every later one
    # gets what is left of it: nothing. Shutdown waits exactly the deadline.
    assert timeouts == [main.IDENTITY_JOIN_TIMEOUT_S] + [0.0] * (len(WORKERS) - 1)
    assert clock.now - 1000.0 == main.IDENTITY_JOIN_TIMEOUT_S

    data_dir = tmp_path / "data"
    for name in WORKERS:
        assert _lock_is_held(data_dir), f"released while {name} still runs"
        recorder.workers[name].finish()
    # The real listed workers after the import folder look got nothing of the deadline
    # either; asked to stop, they end on their own.
    for worker, _ in main._background_workers(main.app.state):
        if worker not in recorder.workers.values():
            assert worker.join(5)
    assert not _lock_is_held(data_dir)


def test_the_operator_log_says_the_lock_is_kept_for_running_tasks_and_when_it_is_released(
    configure_app: ConfigureApp, caplog: pytest.LogCaptureFixture
) -> None:
    """A start refused because the lock is still held must be explained in the
    operator's log (uvicorn.error), in its normal format, and the release must
    be told there too."""
    main = configure_app(env=ALL_ON)
    still_running, also_running = Future(), Future()
    released = []
    lock = SimpleNamespace(release=lambda: released.append(True))

    with caplog.at_level(logging.INFO, logger="uvicorn.error"):
        main._release_lock_when_done(lock, {still_running, also_running})
        kept = [r.getMessage() for r in caplog.records if r.name == "uvicorn.error"]
        assert kept == [
            "The data folder's lock is kept until 2 tasks that are still running end; "
            "a new start is refused until then."
        ]
        assert released == []

        still_running.set_result(None)
        assert released == []
        also_running.set_result(None)

    told = [r.getMessage() for r in caplog.records if r.name == "uvicorn.error"]
    assert told[-1] == "The data folder's lock is released."
    assert released == [True]


def test_the_operator_log_says_one_task_ends_when_one_task_is_still_running(
    configure_app: ConfigureApp, caplog: pytest.LogCaptureFixture
) -> None:
    """With one task left the line is singular: "1 task ... ends"."""
    main = configure_app(env=ALL_ON)
    still_running = Future()
    lock = SimpleNamespace(release=lambda: None)

    with caplog.at_level(logging.INFO, logger="uvicorn.error"):
        main._release_lock_when_done(lock, {still_running})
        kept = [r.getMessage() for r in caplog.records if r.name == "uvicorn.error"]
        still_running.set_result(None)

    assert kept == [
        "The data folder's lock is kept until 1 task that is still running ends; "
        "a new start is refused until then."
    ]


def test_the_instance_lock_is_kept_while_a_settle_refresh_still_runs(
    configure_app: ConfigureApp, recorder: Recorder, monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    """The settle check is a listed worker: a refresh that is still writing
    keeps the instance lock, which is released only after the refresh ended."""
    main = configure_app(env=ALL_ON)
    data_dir = tmp_path / "data"
    started, release = threading.Event(), threading.Event()
    step_gate, lock_released = threading.Event(), threading.Event()
    path = tmp_path / "settling.flac"
    path.write_bytes(b"partial")

    def gated_wait(self: settle_check_mod.SettleCheck, timeout: float | None) -> None:
        # The check's wait between steps ends only when the test opens the gate.
        step_gate.wait()
        step_gate.clear()

    monkeypatch.setattr(settle_check_mod.SettleCheck, "_wait", gated_wait)

    def held_refresh(uuid_id: str, owner_id: int, file_path: Path) -> Refresh:
        started.set()
        release.wait(10)
        return settle_check_mod.Refresh.DONE

    clock = ManualClock(now=1000.0)
    check = None
    try:
        with TestClient(main.app):
            state = main.app.state
            check = state.settle_check
            assert check.is_running()
            real_release = state.instance_lock.release

            def release_and_tell() -> None:
                real_release()
                lock_released.set()

            monkeypatch.setattr(state.instance_lock, "release", release_and_tell)
            check._refresh = held_refresh
            check.clock = clock
            check.schedule("u1", 1, path, file_signature(path))
            path.write_bytes(b"partial and more")
            clock.advance(10_000)
            step_gate.set()
            assert started.wait(5), "the refresh never started"
            monkeypatch.setattr(main, "IDENTITY_JOIN_TIMEOUT_S", 0)
        # The server has stopped; the refresh still runs. Every other listed
        # worker is joined to its end first (the zero deadline left some still
        # finishing), so the lock is held for the refresh alone.
        for worker, _ in main._background_workers(state):
            if worker is not check:
                assert worker.join(timeout=5)
        assert _lock_is_held(data_dir)
        assert check.is_running()

        release.set()
        assert check.done.result(timeout=5) is None
        assert lock_released.wait(5), "the lock was never released"
        assert not _lock_is_held(data_dir)
    finally:
        release.set()
        step_gate.set()
        if check is not None:
            check.join(5)


def test_the_teardown_no_longer_joins_the_settle_check_on_its_own(
    configure_app: ConfigureApp, recorder: Recorder, monkeypatch: pytest.MonkeyPatch
) -> None:
    main = configure_app(env=ALL_ON)
    joins = []
    with TestClient(main.app):
        check = main.app.state.settle_check
        real_join = check.join

        def recording_join(timeout: float | None = None) -> bool:
            joins.append(timeout)
            return real_join(timeout)

        monkeypatch.setattr(check, "join", recording_join)

    assert len(joins) == 1  # the listed worker's join
    assert joins[0] != 2


# ── a raising stop step skips no later step ────────────────────────────────


class StepFailed(RuntimeError):
    pass


# Every non-worker stop step that can raise (a worker's stop request and join
# are already caught one by one), as (target, attribute) of a started app.
RAISING_STEPS = {
    "encoder pool stop": lambda main, state: (state.encoder_coordinator, "shutdown"),
    "identity registry close": lambda main, state: (state.identity_registry, "close"),
    "watchers stop": lambda main, state: (main, "stop_watchers"),
    "conversion stop": lambda main, state: (state.conversion_orchestrator, "shutdown"),
    "lastfm client close": lambda main, state: (state.lastfm_accounts.client, "close"),
    "database connection close": lambda main, state: (state.database, "close"),
}


def make_step_raise(
    main: ModuleType, state: State, monkeypatch: pytest.MonkeyPatch, label: str, error: StepFailed
) -> None:
    """The step does its work (its recording spy and the real call run), then raises."""
    target, attr = RAISING_STEPS[label](main, state)
    done = getattr(target, attr)

    def raising(*args: object, **kwargs: object) -> NoReturn:
        done(*args, **kwargs)
        raise error

    monkeypatch.setattr(target, attr, raising)


@pytest.mark.parametrize("failing", list(RAISING_STEPS))
def test_a_raising_shutdown_step_skips_no_later_step(
    configure_app: ConfigureApp,
    recorder: Recorder,
    monkeypatch: pytest.MonkeyPatch,
    tmp_path: Path,
    caplog: pytest.LogCaptureFixture,
    failing: str,
) -> None:
    """Every later step still runs, in the same order, and the step's error is
    raised once everything was stopped."""
    main = configure_app(env=ALL_ON)
    error = StepFailed(failing)
    client = TestClient(main.app)
    client.__enter__()
    install_stop_spies(main, main.app.state, recorder, monkeypatch)
    make_step_raise(main, main.app.state, monkeypatch, failing, error)

    with pytest.raises(StepFailed) as raised:
        client.__exit__(None, None, None)

    assert raised.value is error
    assert recorder.calls == NORMAL_SHUTDOWN
    assert not _lock_is_held(tmp_path / "data")


def test_when_several_shutdown_steps_raise_the_first_error_is_raised_and_the_later_logged(
    configure_app: ConfigureApp,
    recorder: Recorder,
    monkeypatch: pytest.MonkeyPatch,
    tmp_path: Path,
    caplog: pytest.LogCaptureFixture,
) -> None:
    main = configure_app(env=ALL_ON)
    first, later = StepFailed("encoder pool"), StepFailed("conversions")
    client = TestClient(main.app)
    client.__enter__()
    state = main.app.state
    install_stop_spies(main, state, recorder, monkeypatch)
    make_step_raise(main, state, monkeypatch, "encoder pool stop", first)
    make_step_raise(main, state, monkeypatch, "conversion stop", later)

    with pytest.raises(StepFailed) as raised:
        client.__exit__(None, None, None)

    assert raised.value is first
    assert recorder.calls == NORMAL_SHUTDOWN
    assert any(
        "StepFailed" in r.getMessage() for r in caplog.records if r.levelno == logging.WARNING
    )
    assert not _lock_is_held(tmp_path / "data")


@pytest.mark.parametrize("failing", list(RAISING_STEPS))
def test_a_raising_step_of_a_failed_startup_skips_no_later_step(
    configure_app: ConfigureApp,
    recorder: Recorder,
    monkeypatch: pytest.MonkeyPatch,
    tmp_path: Path,
    failing: str,
) -> None:
    """The failed start-up's teardown likewise runs every later step (the
    Last.fm client is closed); the start-up error stays the one raised."""
    main = configure_app(env=ALL_ON)

    def spies_and_a_raising_step(state: State) -> None:
        install_stop_spies(main, state, recorder, monkeypatch)
        make_step_raise(main, state, monkeypatch, failing, StepFailed(failing))

    fail_after_startup(main, monkeypatch, spies_and_a_raising_step)

    with pytest.raises(StartupFailed), TestClient(main.app):
        pass

    assert recorder.calls == [c for c in NORMAL_SHUTDOWN if c != "history hook removed"]
    assert not _lock_is_held(tmp_path / "data")


# ── a watcher that cannot start ─────────────────────────────────────────────


def test_a_watcher_that_cannot_start_fails_the_startup_and_the_teardown_completes(
    configure_app: ConfigureApp,
    recorder: Recorder,
    inert_observer: type[InertObserver],
    monkeypatch: pytest.MonkeyPatch,
    tmp_path: Path,
    caplog: pytest.LogCaptureFixture,
) -> None:
    """The second watcher's observer cannot start (say, the system's watch
    limit). Start-up fails with that error; the teardown completes without an
    error of its own (it does not try to stop an observer that never ran): the
    first watcher, the settle check and the encoder pool have ended, the
    conversion orchestrator is stopped, and the lock is released."""
    from app.services import file_watcher as file_watcher_mod

    started = []

    class SecondCannotStart(inert_observer):
        def start(self) -> None:
            started.append(self)
            if len(started) == 2:
                raise OSError("watch limit reached")
            return super().start()

    monkeypatch.setattr(file_watcher_mod, "Observer", SecondCannotStart)
    main = configure_app(env=ALL_ON)

    with (
        caplog.at_level(logging.WARNING),
        pytest.raises(OSError, match="watch limit"),
        TestClient(main.app),
    ):
        pass

    state = main.app.state
    for thread in state.encoder_coordinator._executor._threads:
        thread.join(2)  # the pool's stop does not wait; its thread ends right after
    teardown_errors = [
        r.getMessage()
        for r in caplog.records
        if "failed" in r.getMessage() and r.levelno == logging.WARNING and r.name == "app.main"
    ]
    assert teardown_errors == []
    stopped = {
        "first watcher's observer ended": not started[0].is_alive(),
        "import stop flag set": state.import_stop.is_set(),
        "settle check ended": not state.settle_check.is_running(),
        "encoder pool ended": not any(
            t.is_alive() for t in state.encoder_coordinator._executor._threads
        ),
        "conversion registry closed": state.conversion_orchestrator._registry.closed,
        "identity registry closed": state.identity_registry.closed,
    }
    assert stopped == dict.fromkeys(stopped, True)
    assert not _lock_is_held(tmp_path / "data")


class Interrupted(BaseException):
    """Not an Exception: the stop-step guard does not catch it."""


def test_a_teardown_cut_short_before_the_joins_keeps_the_lock_while_a_worker_lives(
    configure_app: ConfigureApp, recorder: Recorder, monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    """Only the teardown's final check can keep the lock
    when the joins are never reached; it sits where nothing can skip it."""
    main = configure_app(env=ALL_ON)

    def interrupted(watchers: object, timeout: object) -> NoReturn:
        raise Interrupted()

    client = TestClient(main.app)
    client.__enter__()
    try:
        recorder.workers["identity"].join_ends_thread = False
        monkeypatch.setattr(main, "stop_watchers", interrupted)

        with pytest.raises(Interrupted):
            client.__exit__(None, None, None)

        assert not any(c.endswith(" join") for c in recorder.calls)
        assert _lock_is_held(tmp_path / "data")
    finally:
        for worker in recorder.workers.values():
            worker.finish()
        # The steps the interruption skipped, so no thread outlives the test.
        main.app.state.import_stop.set()
        main.app.state.encoder_coordinator.shutdown()
        main.app.state.conversion_orchestrator.shutdown()
        main.app.state.work_monitor.stop()
        # The interrupted teardown never joined the real workers; the lock
        # goes when the last of them ends, so wait for each before looking.
        for worker, _ in main._background_workers(main.app.state):
            worker.join(timeout=5)
    assert not _lock_is_held(tmp_path / "data")


def _two_identity_workers(
    main: ModuleType, recorder: Recorder
) -> tuple[RecordingWorker, RecordingWorker]:
    """The identity name holds a list of two recording workers (the first is the
    one the app built, wrapped into a list; the second is a sibling)."""
    first = recorder.workers["identity"]
    second = _worker_class(recorder, "identity 2")()
    second.start()
    main.app.state.identity_worker = [first, second]
    return first, second


def test_a_name_holding_a_list_is_flattened_and_a_single_object_still_works() -> None:
    import app.main as main

    single, one, two = object(), object(), object()
    state = State({"lastfm_sender": single, "identity_worker": [one, two], "deletion_worker": None})
    registry = object()
    state.upload_commit_registry = registry
    state.upload_commit_worker = [one]
    found = main._background_workers(state)
    assert [w for w, _ in found] == [single, one, one, two]
    assert found[1][1] is registry and found[2][1] is None


def test_every_worker_of_a_list_is_asked_to_stop_before_any_is_joined(
    configure_app: ConfigureApp, recorder: Recorder
) -> None:
    main = configure_app(env=ALL_ON)
    with TestClient(main.app):
        _two_identity_workers(main, recorder)

    calls = recorder.calls
    stops = [
        i for i, c in enumerate(calls) if c in ("identity request_stop", "identity 2 request_stop")
    ]
    joins = [i for i, c in enumerate(calls) if c in ("identity join", "identity 2 join")]
    assert len(stops) == 2 and len(joins) == 2
    assert max(stops) < min(joins)


def test_the_workers_of_a_list_are_joined_against_the_one_deadline(
    configure_app: ConfigureApp, recorder: Recorder, monkeypatch: pytest.MonkeyPatch
) -> None:
    main = configure_app(env=ALL_ON)
    clock = ManualClock(now=1000.0)
    timeouts = []

    def never_ends_in_time(worker: RecordingWorker) -> Callable[..., bool]:
        def join(timeout: float | None = None) -> bool:
            timeouts.append((worker.name, timeout))
            clock.advance(must(timeout))
            return False

        return join

    with TestClient(main.app):
        for worker in _two_identity_workers(main, recorder):
            monkeypatch.setattr(worker, "join", never_ends_in_time(worker))
        monkeypatch.setattr(
            main, "time", SimpleNamespace(monotonic=clock.monotonic, time=time.time)
        )

    assert timeouts == [("identity", main.IDENTITY_JOIN_TIMEOUT_S), ("identity 2", 0.0)]
    for worker in recorder.workers.values():
        worker.finish()


def test_the_instance_lock_is_kept_while_one_worker_of_a_list_is_alive(
    configure_app: ConfigureApp, recorder: Recorder, tmp_path: Path
) -> None:
    main = configure_app(env=ALL_ON)
    with TestClient(main.app):
        first, second = _two_identity_workers(main, recorder)
        second.join_ends_thread = False

    assert not first.is_alive() and second.is_alive()
    assert _lock_is_held(tmp_path / "data")
    second.finish()
    assert not _lock_is_held(tmp_path / "data")


def test_a_failing_start_of_the_second_instance_still_lets_the_teardown_stop_the_first(
    recorder: Recorder,
) -> None:
    import app.main as main

    state = State({"identity_worker": None})

    def build(instance: int) -> RecordingWorker:
        worker = _worker_class(recorder, f"instance {instance}")()
        if instance == 1:

            def start() -> NoReturn:
                raise RuntimeError("cannot start")

            worker.start = start
        return worker

    with pytest.raises(RuntimeError):
        main._start_workers(state, "identity_worker", build, 2)

    first, second = state.identity_worker
    assert first.alive and not second.alive
    main._request_stop(main._background_workers(state))
    assert recorder.calls == ["instance 0 request_stop", "instance 1 request_stop"]


def test_after_an_observer_used_up_the_deadline_the_ingest_drain_waits_what_is_left(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Stopping the watchers takes one deadline: an observer whose join takes the
    whole time-out leaves nothing for the drain of a running ingest, so the call
    takes one time-out, not two. Nothing waits for real: the clock is a fake."""
    from app.services import file_watcher

    clock = ManualClock(now=1000.0)
    monkeypatch.setattr(
        file_watcher, "time", SimpleNamespace(monotonic=clock.monotonic, sleep=time.sleep)
    )
    timeout = 30.0

    class UsesTheWholeDeadline:
        def stop(self) -> None:
            pass

        def join(self, timeout: float | None = None) -> None:
            clock.advance(must(timeout))

        def is_alive(self) -> bool:
            return True

    running_ingest = Future()  # never finishes: the ingest is still running
    drain_waits = []

    def fake_wait(
        pending: Iterable[Future], timeout: float | None = None
    ) -> tuple[set[Future], set[Future]]:
        drain_waits.append(timeout)
        return set(), set(pending)

    monkeypatch.setattr(file_watcher, "wait", fake_wait)
    watcher = file_watcher.FileWatcher(
        tmp_path,
        lambda path: None,
        pool=None,
        threads=8,
        quiet_window_s=file_watcher.STABILITY_QUIET_WINDOW_S,
        poll_s=0.2,
    )
    watcher.observer = UsesTheWholeDeadline()
    watcher._futures.add(running_ingest)
    started = clock.now
    try:
        still_running = file_watcher.stop_watchers([watcher], timeout=timeout)
    finally:
        watcher.executor.shutdown(wait=False, cancel_futures=True)

    assert still_running == {running_ingest}
    assert drain_waits == [pytest.approx(0.0)]
    assert clock.now - started == pytest.approx(timeout)


def test_a_checker_inside_a_tool_call_at_shutdown_gives_its_item_back(
    db: OwnedTestDatabase, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Two checkers share one kill registry. Checker 1 is inside a tool call
    when shutdown starts: its tool is killed only after it was asked to stop,
    so the kill reads as a stop and its item is given back, not failed."""
    import app.main as main
    from app.services.ffmpeg_runner import FfmpegProcessRegistry
    from app.services.upload_validation import ValidationInterrupted
    from tests.upload_validation_fixtures import item_row, make_worker, stage_item

    in_call, checked = threading.Event(), threading.Event()

    class Tool:
        def __init__(self) -> None:
            self.killed = threading.Event()

    class Registry(FfmpegProcessRegistry):
        @staticmethod
        def _kill_locked(proc: subprocess.Popen) -> bool:
            # The kill lands; the checker reads it before shutdown goes on.
            cast(Tool, proc).killed.set()
            checked.wait(10)
            return True

    def probe(path: object, *, options: ToolOptions) -> NoReturn:
        tool = Tool()
        must(options.registry).register(options.job_id, tool)
        in_call.set()
        tool.killed.wait(10)
        raise ValidationInterrupted("killed")

    failed = []
    real_fail: Callable[..., list[dict] | None] = db.fail_upload_validation

    def fail_upload_validation(**kwargs: object) -> list[dict] | None:
        failed.append(kwargs["item_uuid"])
        return real_fail(**kwargs)

    monkeypatch.setattr(db, "fail_upload_validation", fail_upload_validation)
    registry = Registry()
    uploads = tmp_path / "uploads"
    staged = stage_item(db, uploads)
    checkers = [
        make_worker(db, uploads, registry=registry, instance=0),
        make_worker(db, uploads, registry=registry, instance=1, probe=probe),
    ]
    outcome = []

    def check() -> None:
        try:
            outcome.append(checkers[1].process_one())
        finally:
            checked.set()

    thread = threading.Thread(target=check, daemon=True)
    thread.start()
    assert in_call.wait(10)
    state = State({"upload_validation_worker": checkers, "upload_validation_registry": registry})
    main._request_stop(main._background_workers(state))
    thread.join(10)

    row = item_row(db, staged)
    assert outcome == ["interrupted"]
    assert (row["state"], row["lease_boot_id"]) == ("validating", None)
    assert failed == []


def _a_running_job_seen_at_the_database_close(
    main: ModuleType, state: State, monkeypatch: pytest.MonkeyPatch, seen: dict[str, object]
) -> None:
    """A conversion still ``running`` when the stop steps reach the database (its
    thread had not written its outcome yet); records the row as the close finds it."""
    library = state.admin_library
    job_id = library.insert_conversion_job("track-left-running", "aac", "m4a", 192)
    assert library.mark_conversion_job_running(job_id)
    database = state.database
    real_close = database.close

    def close() -> None:
        seen["status"] = library.get_conversion_job(job_id)["status"]
        real_close()

    monkeypatch.setattr(database, "close", close)


def test_a_conversion_still_running_at_a_stop_is_queued_before_the_database_closes(
    configure_app: ConfigureApp, recorder: Recorder, monkeypatch: pytest.MonkeyPatch
) -> None:
    main = configure_app(env=ALL_ON)
    seen = {}

    with TestClient(main.app):
        _a_running_job_seen_at_the_database_close(main, main.app.state, monkeypatch, seen)

    assert seen == {"status": "queued"}


def test_a_conversion_still_running_at_a_failed_start_is_queued_before_the_database_closes(
    configure_app: ConfigureApp, recorder: Recorder, monkeypatch: pytest.MonkeyPatch
) -> None:
    main = configure_app(env=ALL_ON)
    seen = {}
    fail_after_startup(
        main,
        monkeypatch,
        lambda state: _a_running_job_seen_at_the_database_close(main, state, monkeypatch, seen),
    )

    with pytest.raises(StartupFailed), TestClient(main.app):
        pass

    assert seen == {"status": "queued"}


def test_one_failing_requeue_at_the_stop_does_not_leave_the_next_job_running(
    configure_app: ConfigureApp,
    recorder: Recorder,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
) -> None:
    """Two conversions still ``running`` at the stop; putting the first back fails:
    the second is still ``queued`` before the database closes, and the first
    error is still raised by the stop."""
    main = configure_app(env=ALL_ON)
    client = TestClient(main.app)
    client.__enter__()
    state = main.app.state
    library = state.admin_library
    first = library.insert_conversion_job("track-one", "aac", "m4a", 192)
    second = library.insert_conversion_job("track-two", "aac", "m4a", 192)
    assert library.mark_conversion_job_running(first)
    assert library.mark_conversion_job_running(second)
    database = state.database
    real_requeue, real_close = database.requeue_conversion_job, database.close
    error = sqlite_error("database is locked")
    seen = {}

    def requeue(job_id: int, *, owner_id: int) -> bool:
        if job_id == first:
            raise error
        return real_requeue(job_id, owner_id=owner_id)

    def close() -> None:
        seen.update({j: library.get_conversion_job(j)["status"] for j in (first, second)})
        real_close()

    monkeypatch.setattr(database, "requeue_conversion_job", requeue)
    monkeypatch.setattr(database, "close", close)

    with pytest.raises(sqlite3.OperationalError) as raised:
        client.__exit__(None, None, None)

    assert raised.value is error
    assert seen == {first: "running", second: "queued"}


def test_the_instance_lock_is_kept_while_a_cover_art_pass_on_the_pool_still_runs(
    configure_app: ConfigureApp, recorder: Recorder, monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    """Art owed by a backfill is run again on the pool; a stop that comes while
    that pass is inside a track's extraction keeps the instance lock until the
    pass has ended, and the extraction runs under the identity kill registry,
    which the teardown closes."""
    from app.models.track import Track
    from app.models.track_meta_data import TrackMetaData
    from app.services import cover_art_manager as cover_art_mod
    from app.services import metadata

    main = configure_app(env={"WORK_POOL_MAX_SLOTS": "1", "WORK_POOL_ADAPTIVE": "false"})
    data_dir = tmp_path / "data"
    entered, release, lock_released = threading.Event(), threading.Event(), threading.Event()
    registries = []

    def blocking_extract(path: Path, input_format: str | None = None) -> None:
        registries.append(metadata._tool_options.get().registry)
        entered.set()
        release.wait(10)
        return

    monkeypatch.setattr(cover_art_mod, "extract_cover_art_bytes", blocking_extract)
    try:
        with TestClient(main.app):
            state = main.app.state
            track = Track(
                file_path=tmp_path / "owed.mp3",
                metadata=TrackMetaData(
                    title="Owed", artist="Artist", codec="mp3", duration=1.0, has_album_art=True
                ),
            )
            track.file_path.write_bytes(b"audio")
            assert state.database.add_track(track, owner_id=state.admin_user_id)
            manager = state.cover_art_manager
            manager._settle(cover_art_mod._Owed(uuids={track.uuid_id}))
            real_release = state.instance_lock.release

            def release_and_tell() -> None:
                real_release()
                lock_released.set()

            monkeypatch.setattr(state.instance_lock, "release", release_and_tell)
            state.waiting_work.pass_due(time.monotonic() + 10 * LOOK_INTERVAL_S)
            assert entered.wait(5), "the pass never reached the extraction"
            monkeypatch.setattr(main, "IDENTITY_JOIN_TIMEOUT_S", 0)
        live_pass = must(getattr(state, "cover_art_pass", None))
        for worker, _ in main._background_workers(state):
            if worker is not live_pass:
                assert worker.join(timeout=5)
        assert _lock_is_held(data_dir), "released while the cover art pass still runs"
        assert live_pass.is_alive()
        assert registries == [state.identity_registry]

        release.set()
        assert live_pass.join(timeout=5)
        assert lock_released.wait(5), "the lock was never released"
        assert not _lock_is_held(data_dir)
    finally:
        release.set()
