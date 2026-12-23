"""Shared backend test fixtures.

``configure_app`` is the one place that points the app at temporary
directories and re-imports ``app.main`` so ``Settings`` re-reads the environment.
``open_app_client`` starts a ``TestClient`` on such an app, and ``app_client``
is the default client most API tests use. ``module_app_client`` is one app
per module for tests that only read it (seeded by the module's
``module_app_seed``).

No test flushes a file to disk: ``os.fsync`` and macOS's ``F_FULLFSYNC`` do
nothing (``_skip_fsync``, installed at import); a test's own spy over them still sees
every call.

Extension points: environment every app needs (for
example the master-admin variables) goes into ``configure_app``; anything a
started client needs before a test sends requests (for example logging in)
goes into ``open_app_client``, so every client gets it.

Test databases do not sync to disk: every ``sqlite3.connect`` made in the
test process issues ``PRAGMA synchronous=OFF`` (``_connect_without_sync``
below); a child process a test starts is not covered: it syncs as SQLite or,
when it runs the product's code, the product sets it. That only decides
whether a committed transaction survives an operating-system crash or power
loss. Atomicity, isolation, locking, WAL behaviour and what other connections
see are unchanged. The product sets ``synchronous=FULL`` itself on every
connection it opens (``app.database.core.open_connection``; the durable
point, the Last.fm purge and the table rebuild open through it too): its code
runs unchanged, and ``_open_connection_without_sync`` below switches the
connection it returns back to OFF. No product code reads the setting: with it
off, SQLite's checkpoints and commits simply issue no sync. A test about
durability settings carries ``@pytest.mark.real_sqlite_durability`` and gets
the unwrapped ``sqlite3.connect`` and the product's own setting
(``tests/test_sqlite_test_durability.py`` pins both sides).

No product code opens a database file itself while a ``Database`` holds its
connection to it (``_note_raw_database_open``, checked at every test's
teardown; ``tests/test_database_files_only_through_sqlite.py`` pins it).

No test reaches a host off this machine (``RealNetworkRefused``, checked at
every test's teardown), and the suite's first ``app.config`` import reads no
``.env`` from the launch directory;
``tests/test_conftest_env_isolation.py`` pins both.
"""

import atexit
import contextlib
import functools
import ipaddress
import logging
import os
import shutil
import sqlite3
import sys
import tempfile
import threading
import traceback
import weakref
from collections.abc import Callable, Collection, Iterable, Iterator, Mapping, Sequence
from concurrent.futures import Future, ThreadPoolExecutor
from pathlib import Path
from types import ModuleType, TracebackType
from typing import TYPE_CHECKING, NotRequired, Protocol, TypedDict, Unpack

import httpx
import pytest
from fastapi.testclient import TestClient

if TYPE_CHECKING:
    from _typeshed import FileDescriptorLike
    from fastapi import FastAPI

    from app.database.database import Database
    from app.services.file_watcher import FileWatcher
    from app.services.import_outcome import FileSignature
    from app.services.work_pool import Slot, WorkLevel, WorkPool

    class AppClient(TestClient):
        app: FastAPI

else:
    AppClient = TestClient


class AppOverrides(TypedDict, total=False):
    data_dir: str
    music_dir: str
    import_dir: str
    encoders: Iterable[str] | None
    env: Mapping[str, str] | None
    real_process_list: bool


class ConfigureApp(Protocol):
    def __call__(self, **overrides: Unpack[AppOverrides]) -> ModuleType: ...


class OpenAppClient(Protocol):
    def __call__(
        self, **overrides: Unpack[AppOverrides]
    ) -> contextlib.AbstractContextManager[AppClient]: ...


class _WaitOptions(TypedDict, total=False):
    timeout: int
    interval: float
    quiet_window: float | None
    wall_clock: Callable[[], float] | None


class VirtualWait(Protocol):
    def __call__(
        self,
        path: str | Path,
        *,
        stop: threading.Event | None = None,
        during: Callable[[float], object] | None = None,
        **kwargs: Unpack[_WaitOptions],
    ) -> "FileSignature | None": ...


class MakeScanWatcher(Protocol):
    def __call__(
        self, root: Path, *, hold: threading.Event | None = None
    ) -> tuple["FileWatcher", list[Path]]: ...


class _OpenOptions(TypedDict, total=False):
    timeout: float
    check_same_thread: bool
    isolation_level: str | None


class _AcquireOptions(TypedDict):
    source: str
    should_stop: Callable[[], bool]
    slots: NotRequired[int]


class _AcquireKwargs(_AcquireOptions, total=False):
    level: "WorkLevel | Callable[[], WorkLevel | None]"
    timeout_s: float | None


try:
    import fcntl
except ImportError:  # Windows
    fcntl = None

# Helper modules whose fixtures a test may take by name. A module with an autouse
# fixture stays out: listed here, the fixture would apply to every test.
# Their asserts are rewritten even if something imports them before pytest does.
pytest.register_assert_rewrite(
    "tests.lastfm_routes",
    "tests.lastfm_sender_rig",
    "tests.recorded_conversion_tools",
    "tests.schema_fixtures",
)
pytest_plugins = [
    "tests.cli_fixtures",
    "tests.deletion_world",
    "tests.identity_read_fixtures",
    "tests.identity_write_fixtures",
    "tests.import_stand_ins",
    "tests.import_startup_fixtures",
    "tests.jobs_api_fixtures",
    "tests.lastfm_outbox_helpers",
    "tests.lastfm_routes",
    "tests.lastfm_sender_rig",
    "tests.observer_stand_in",
    "tests.process_state",
    "tests.recorded_conversion_tools",
    "tests.replace_matrix_rig",
    "tests.schema_fixtures",
    "tests.storage_ledger_fixtures",
    "tests.upload_test_fixtures",
    "tests.upload_zip_fixtures",
    "tests.user_delete_world",
    "tests.worker_app_fixtures",
]

# Installed before any ``app`` import, so a module that captures
# ``sqlite3.connect`` at import time gets the wrapper too (no product module
# does today: every product connection goes through ``open_connection``, and
# the schema check looks ``sqlite3.connect`` up at each call). Child processes
# a test starts are not affected.
_REAL_SQLITE_CONNECT: Callable[..., sqlite3.Connection] = sqlite3.connect
# Switched off for a test marked ``real_sqlite_durability``. A flag instead of
# swapping the function, so a connect captured at import time (by a test
# module, for example) honours the opt-out too.
_SYNC_OFF = {"enabled": True}


@functools.wraps(_REAL_SQLITE_CONNECT)
def _connect_without_sync(*args: object, **kwargs: object) -> sqlite3.Connection:
    """``sqlite3.connect`` with every argument passed through unchanged and
    the very connection it returns, after ``PRAGMA synchronous=OFF``. A file
    that is not a database (or a connection already in a transaction) keeps
    its default: the product's own first statement reports any real error."""
    conn = _REAL_SQLITE_CONNECT(*args, **kwargs)
    if not _SYNC_OFF["enabled"]:
        return conn
    with contextlib.suppress(sqlite3.DatabaseError):
        conn.execute("PRAGMA synchronous=OFF")
    return conn


sqlite3.connect = _connect_without_sync


@pytest.fixture(autouse=True)
def _real_sqlite_durability_opt_out(request: pytest.FixtureRequest) -> Iterator[None]:
    """A test marked ``real_sqlite_durability`` gets SQLite's own durability:
    the wrapper stays installed (so connects captured at import time see the
    same switch) but issues no pragma for the duration of the test."""
    if request.node.get_closest_marker("real_sqlite_durability") is None:
        yield
        return
    _SYNC_OFF["enabled"] = False
    try:
        yield
    finally:
        _SYNC_OFF["enabled"] = True


# No test may reach a host off this machine through a real httpx
# transport (every app built with ``valid_env()`` holds a client on the real
# Last.fm URL; only a test's own fake keeps it away). Installed at import,
# before any ``app`` import, over the class methods, so every transport any
# code builds is covered. A refused attempt raises ``RealNetworkRefused`` (not
# an ``httpx`` error, which the client would quietly read as "try later"),
# sends nothing, and is recorded: ``_no_refused_network`` fails the test at
# teardown even when the code under test swallowed the error (the sender
# catches every exception per user). Loopback stays the test's own business.
class RealNetworkRefused(RuntimeError):
    """A test tried to reach a host off this machine through a real httpx transport."""


_REFUSED_HOSTS: list[str] = []
_REAL_HTTP_HANDLE = httpx.HTTPTransport.handle_request
_REAL_ASYNC_HTTP_HANDLE = httpx.AsyncHTTPTransport.handle_async_request


def _refuse_off_machine(request: httpx.Request) -> None:
    host = request.url.host
    if host == "localhost":
        return
    try:
        if ipaddress.ip_address(host).is_loopback:
            return
    except ValueError:
        pass
    _REFUSED_HOSTS.append(host)
    raise RealNetworkRefused(f"a test tried to reach {host} through a real network transport")


@functools.wraps(_REAL_HTTP_HANDLE)
def _guarded_handle_request(self: httpx.HTTPTransport, request: httpx.Request) -> httpx.Response:
    _refuse_off_machine(request)
    return _REAL_HTTP_HANDLE(self, request)


@functools.wraps(_REAL_ASYNC_HTTP_HANDLE)
async def _guarded_handle_async_request(
    self: httpx.AsyncHTTPTransport, request: httpx.Request
) -> httpx.Response:
    _refuse_off_machine(request)
    return await _REAL_ASYNC_HTTP_HANDLE(self, request)


httpx.HTTPTransport.handle_request = _guarded_handle_request
httpx.AsyncHTTPTransport.handle_async_request = _guarded_handle_async_request


def take_refused_hosts() -> list[str]:
    """The hosts refused since the last call, in order; the record is emptied."""
    hosts = list(_REFUSED_HOSTS)
    del _REFUSED_HOSTS[: len(hosts)]
    return hosts


def check_no_refused_network() -> None:
    """Fails the running test when any refused attempt is on record (and consumes it)."""
    hosts = take_refused_hosts()
    if hosts:
        pytest.fail(
            f"a test tried to reach {', '.join(sorted(set(hosts)))} through a "
            "real network transport",
            pytrace=False,
        )


@pytest.fixture(autouse=True)
def _no_refused_network() -> Iterator[None]:
    yield
    check_no_refused_network()


# The loggers whose levels and handlers decide what a later test's caplog sees
# (operator lines go to "uvicorn.error"). pytest's own capture handlers, which
# it attaches anew for each phase, are left out of the comparison.
_GUARDED_LOGGERS = ("", "uvicorn", "uvicorn.error", "uvicorn.access")


def _logging_state() -> dict:
    state = {}
    for name in _GUARDED_LOGGERS:
        logger = logging.getLogger(name)
        handlers = tuple(h for h in logger.handlers if not type(h).__module__.startswith("_pytest"))
        state[name or "root"] = (logger.level, handlers, logger.propagate, logger.disabled)
    state["logging.disable"] = logging.root.manager.disable
    return state


@pytest.fixture(autouse=True)
def _logging_left_as_found(monkeypatch: pytest.MonkeyPatch) -> Iterator[None]:
    """Fails a test that leaves a guarded logger with another level, handler
    list, ``propagate`` or ``disabled`` than it found (after caplog's own
    restore), and puts the state back so no later test inherits it."""
    before = _logging_state()
    yield
    # The test's monkeypatch may be set up before this fixture (an autouse
    # fixture that sorts first can request it), so its restore would come
    # after this check: undo it here, so a logger patched through it counts
    # as put back.
    monkeypatch.undo()
    after = _logging_state()
    if after == before:
        return
    changed = sorted(k for k in before if before[k] != after[k])
    for name in _GUARDED_LOGGERS:
        logger = logging.getLogger(name)
        level, handlers, propagate, disabled = before[name or "root"]
        own = [h for h in logger.handlers if type(h).__module__.startswith("_pytest")]
        logger.handlers[:] = [*handlers, *own]
        logger.propagate, logger.disabled = propagate, disabled
        logger.setLevel(level)
    logging.disable(before["logging.disable"])
    pytest.fail(f"the test left these loggers changed: {', '.join(changed)}", pytrace=False)


# ``app.config`` builds ``settings = Settings()`` at import, and
# Settings reads ``.env`` relative to the working directory: pytest launched
# from a developer's ``backend/`` would load its real ``.env`` (external
# account secrets included) into the test process. The first import happens
# here, from an empty directory of this process's own, so no launch-directory
# ``.env`` is read; ``configure_app`` re-imports it from each test's tmp_path.
_IMPORT_CWD = tempfile.mkdtemp(prefix="osml-tests-import-")
atexit.register(shutil.rmtree, _IMPORT_CWD, ignore_errors=True)
with contextlib.chdir(_IMPORT_CWD):
    # Reason: imported only so Settings is built from this folder.
    import app.config  # noqa: F401

import app.database.core as _database_core  # noqa: E402  (after the sqlite3 wrapper)
import app.services as _services  # noqa: E402  (after the sqlite3 wrapper)
from app.services import ffmpeg_runner as _ffmpeg_runner  # noqa: E402
from app.services import transcoder as _transcoder  # noqa: E402
from app.services import work_pool as _work_pool  # noqa: E402
from app.services.track_locks import TrackLocks as _TrackLocks  # noqa: E402
from tests.database_fixtures import OwnedTestDatabase, make_db  # noqa: E402
from tests.matching_helper_stand_in import MatchingHelperStandIn  # noqa: E402

# The product's one opener sets ``synchronous=FULL`` after the connect above
# switched it off. Its connection goes back to OFF for an ordinary test, on the
# same switch as the connect wrapper; the product looks the opener up in its
# module at each call (``_connection``, the held connection, the Last.fm purge
# and the table rebuild), so this wrapper is what it calls.
_REAL_OPEN_CONNECTION = _database_core.open_connection


@functools.wraps(_REAL_OPEN_CONNECTION)
def _open_connection_without_sync(
    *args: object, **kwargs: Unpack[_OpenOptions]
) -> sqlite3.Connection:
    conn = _REAL_OPEN_CONNECTION(*args, **kwargs)
    if _SYNC_OFF["enabled"]:
        conn.execute("PRAGMA synchronous=OFF")
    return conn


_database_core.open_connection = _open_connection_without_sync

# While a ``Database`` holds its idle connection (every started app does), no
# code under ``backend/app`` may open that database file, its ``-wal`` or its
# ``-shm`` itself: on a stock SQLite build, closing such a descriptor drops the
# process's locks on the file. Python's ``open`` audit event reports every open
# made from Python code (SQLite's own are made in C and raise none); the test
# then fails at its end. A test's own tools may look: the nearest project frame
# is under tests/. Seen: the file under its own name, through any spelling of
# its folder. Not seen: a link with another name, or ``os.open`` with ``dir_fd``.
_HOLDERS: dict = {}  # weak reference to a Database that has held -> its file's real path
# A held main file's base name, and that name with ``-wal`` and ``-shm``, -> the
# weak references (keys of ``_HOLDERS``) whose database holds it: an open of any
# other name is decided by one lookup.
_HELD_NAMES: dict[str, set] = {}
_RAW_DATABASE_OPENS: list[str] = []
_TESTS_DIR = os.path.dirname(os.path.abspath(__file__)) + os.sep
_APP_DIR = os.path.join(os.path.dirname(_TESTS_DIR[:-1]), "app") + os.sep
_REAL_HOLD_OPEN = _database_core.DatabaseCore.hold_open


def _held_names(main: str) -> tuple[str, ...]:
    return tuple(os.path.basename(main) + s for s in ("", "-wal", "-shm"))


def _forget_holder(ref: weakref.ref[_database_core.DatabaseCore]) -> None:
    main = _HOLDERS.pop(ref, None)
    if main is None:
        return
    for name in _held_names(main):
        refs = _HELD_NAMES.get(name)
        if refs is None:
            continue
        refs.discard(ref)
        if not refs:
            del _HELD_NAMES[name]


@functools.wraps(_REAL_HOLD_OPEN)
def _hold_open_and_remember(self: _database_core.DatabaseCore) -> None:
    _REAL_HOLD_OPEN(self)
    main = os.path.realpath(os.fsdecode(self.context.database_path))
    ref = weakref.ref(self, _forget_holder)
    _HOLDERS[ref] = main
    for name in _held_names(main):
        _HELD_NAMES.setdefault(name, set()).add(ref)


_database_core.DatabaseCore.hold_open = _hold_open_and_remember


def _note_raw_database_open(event: str, args: tuple[object, ...]) -> None:
    if event != "open" or not _HELD_NAMES:
        return
    try:
        path = args[0]
        if not isinstance(path, (str, bytes, os.PathLike)):
            return  # a descriptor number
        path = os.fsdecode(path)
        name = os.path.basename(path)
        refs = _HELD_NAMES.get(name)
        if not refs:
            return
        for holder in list(refs):
            main = _HOLDERS.get(holder)
            if main is None:
                continue
            held = getattr(holder(), "_held", None)
            if held is None or not held.alive:
                continue
            if name not in {os.path.basename(main) + s for s in ("", "-wal", "-shm")}:
                continue
            if os.path.realpath(path) != os.path.join(os.path.dirname(main), name):
                continue
            frame = sys._getframe(1)
            while frame is not None and not frame.f_code.co_filename.startswith(
                (_APP_DIR, _TESTS_DIR)
            ):
                frame = frame.f_back
            if frame is not None and frame.f_code.co_filename.startswith(_APP_DIR):
                _RAW_DATABASE_OPENS.append(os.path.join(os.path.dirname(main), name))
    # Reason: a hook that raises would fail the open it was told of
    except Exception as error:  # noqa: BLE001
        _RAW_DATABASE_OPENS.append(
            f"(nothing known: the guard itself failed with {type(error).__name__})"
        )


sys.addaudithook(_note_raw_database_open)


def check_no_raw_database_open() -> None:
    """Fails the running test when product code opened a held database's file itself
    (and empties the record)."""
    opened = sorted(set(_RAW_DATABASE_OPENS))
    del _RAW_DATABASE_OPENS[:]
    if opened:
        pytest.fail(
            f"product code opened {', '.join(opened)} itself while a connection to "
            "that database was held",
            pytrace=False,
        )


@pytest.fixture(autouse=True)
def _no_raw_open_of_a_held_database() -> Iterator[None]:
    yield
    check_no_raw_database_open()


@pytest.fixture(autouse=True)
def _tool_rule_off() -> Iterator[None]:
    """After each test the "a tool needs a slot or lane" switch is off and the
    startup lane open, so a test that dies inside a server cannot fail the next."""
    yield
    _ffmpeg_runner.require_held(False)
    _ffmpeg_runner.open_startup_lane()


@pytest.fixture(autouse=True)
def _own_unpack_slots(monkeypatch: pytest.MonkeyPatch) -> None:
    """Each test has unpack slots of its own: an uploaded ZIP left waiting by
    another test would hold import-folder archives back."""
    from app.services import upload_zip

    monkeypatch.setattr(upload_zip, "unpack_slots", upload_zip.UnpackSlots())


_TRACK_LOCK, _MATCHER_TOKEN, _SLOT = "track lock", "matcher token", "slot"


class LockOrderGuard:
    """What each thread holds that it must not wait for a pool slot with: a
    count per thread and per kind, kept by the wrappers ``_lock_order_guard``
    installs. An unpack slot and a leased item are not
    counted: waiting while holding them is allowed. Nothing is logged and no
    stack is taken until a violation."""

    def __init__(self) -> None:
        self._local = threading.local()
        self._violations: list[str] = []
        self._violations_lock = threading.Lock()
        self.counted_slots = weakref.WeakSet()  # granted by acquire, not yet given back
        self.slots_lock = threading.Lock()
        self.proxies = {}  # one per underlying lock, so lock_for(k) is lock_for(k)
        self.proxies_lock = threading.Lock()

    def _counts(self) -> dict[str, int]:
        counts = getattr(self._local, "counts", None)
        if counts is None:
            counts = self._local.counts = {_TRACK_LOCK: 0, _MATCHER_TOKEN: 0, _SLOT: 0}
        return counts

    def took(self, kind: str) -> None:
        self._counts()[kind] += 1

    def gave_back(self, kind: str) -> None:
        """A release on a thread whose count is 0 (taken on another thread) is ignored."""
        counts = self._counts()
        if counts[kind] > 0:
            counts[kind] -= 1

    def entering_acquire(self, source: object) -> None:
        counts = self._counts()
        held = [f"{kind} x{n}" for kind, n in counts.items() if n]
        if not held:
            return
        stack = "".join(traceback.format_stack(limit=12)[:-2])
        with self._violations_lock:
            self._violations.append(
                f"thread {threading.current_thread().name!r} entered WorkPool.acquire"
                f" (source {source!r}) while holding {', '.join(held)}\n{stack}"
            )

    def take_violations(self) -> list[str]:
        with self._violations_lock:
            taken, self._violations[:] = list(self._violations), []
        return taken

    def check(self) -> None:
        violations = self.take_violations()
        if violations:
            pytest.fail(
                "a thread waited for a pool slot while holding a track lock, the"
                " matcher token or another slot:\n" + "\n".join(violations),
                pytrace=False,
            )


class _CountedLock:
    """A track lock as ``lock_for`` hands it out under the guard: the same lock,
    with each acquire and release counted on the thread that makes it."""

    __slots__ = ("_guard", "_lock")

    def __init__(self, lock: threading.Lock, guard: LockOrderGuard) -> None:
        self._lock = lock
        self._guard = guard

    def acquire(self, blocking: bool = True, timeout: float = -1) -> bool:
        got = self._lock.acquire(blocking, timeout)
        if got:
            self._guard.took(_TRACK_LOCK)
        return got

    def release(self) -> None:
        self._lock.release()
        self._guard.gave_back(_TRACK_LOCK)

    def locked(self) -> bool:
        return self._lock.locked()

    __enter__ = acquire

    def __exit__(
        self,
        exc_type: type[BaseException] | None,
        exc: BaseException | None,
        tb: TracebackType | None,
    ) -> bool:
        self.release()
        return False


# The guard's wrappers are installed once, at import; each reads the running
# test's guard here and, with none (between tests), calls the real method only.
_CURRENT_GUARD: list[LockOrderGuard | None] = [None]
_REAL_ACQUIRE: Callable[..., _work_pool.Slot | None] = _work_pool.WorkPool.acquire
_REAL_SLOT_RELEASE = _work_pool.Slot.release
_REAL_RUN_JOB = _work_pool.WorkPool._run_job
_REAL_TAKE = _work_pool.MatcherToken.take
_REAL_TRY_TAKE = _work_pool.MatcherToken.try_take
_REAL_TOKEN_RELEASE = _work_pool.MatcherToken.release
_REAL_LOCK_FOR = _TrackLocks.lock_for


@functools.wraps(_REAL_ACQUIRE)
def _guarded_acquire(
    self: "WorkPool",
    *args: "WorkLevel | Callable[[], WorkLevel | None]",
    **kwargs: Unpack[_AcquireKwargs],
) -> "Slot | None":
    guard = _CURRENT_GUARD[0]
    if guard is None:
        return _REAL_ACQUIRE(self, *args, **kwargs)
    guard.entering_acquire(kwargs.get("source"))
    slot = _REAL_ACQUIRE(self, *args, **kwargs)
    if slot is not None:
        with guard.slots_lock:
            guard.counted_slots.add(slot)
        guard.took(_SLOT)
    return slot


@functools.wraps(_REAL_RUN_JOB)
def _guarded_run_job(
    self: "WorkPool",
    slot: "Slot",
    fn: Callable[..., object],
    args: tuple[object, ...],
    future: Future[object],
) -> None:
    guard = _CURRENT_GUARD[0]
    if guard is None:
        return _REAL_RUN_JOB(self, slot, fn, args, future)
    # A submitted job holds its slot on the pool's thread; the Slot.release
    # wrapper gives it back there.
    with guard.slots_lock:
        guard.counted_slots.add(slot)
    guard.took(_SLOT)
    return _REAL_RUN_JOB(self, slot, fn, args, future)


@functools.wraps(_REAL_SLOT_RELEASE)
def _guarded_slot_release(self: "Slot", *args: bool, **kwargs: bool) -> None:
    guard = _CURRENT_GUARD[0]
    if guard is None:
        return _REAL_SLOT_RELEASE(self, *args, **kwargs)
    _REAL_SLOT_RELEASE(self, *args, **kwargs)
    with guard.slots_lock:
        counted = self in guard.counted_slots
        guard.counted_slots.discard(self)
    if counted:
        guard.gave_back(_SLOT)
    return None


@functools.wraps(_REAL_TAKE)
def _guarded_take(
    self: _work_pool.MatcherToken, *args: Callable[[], bool], **kwargs: Callable[[], bool]
) -> bool:
    guard = _CURRENT_GUARD[0]
    if guard is None:
        return _REAL_TAKE(self, *args, **kwargs)
    taken = _REAL_TAKE(self, *args, **kwargs)
    if taken:
        guard.took(_MATCHER_TOKEN)
    return taken


@functools.wraps(_REAL_TRY_TAKE)
def _guarded_try_take(self: _work_pool.MatcherToken) -> bool:
    guard = _CURRENT_GUARD[0]
    if guard is None:
        return _REAL_TRY_TAKE(self)
    taken = _REAL_TRY_TAKE(self)
    if taken:
        guard.took(_MATCHER_TOKEN)
    return taken


@functools.wraps(_REAL_TOKEN_RELEASE)
def _guarded_token_release(self: _work_pool.MatcherToken) -> None:
    guard = _CURRENT_GUARD[0]
    if guard is None:
        return _REAL_TOKEN_RELEASE(self)
    _REAL_TOKEN_RELEASE(self)
    guard.gave_back(_MATCHER_TOKEN)
    return None


@functools.wraps(_REAL_LOCK_FOR)
def _guarded_lock_for(self: _TrackLocks, key: str) -> "threading.Lock | _CountedLock":
    guard = _CURRENT_GUARD[0]
    if guard is None:
        return _REAL_LOCK_FOR(self, key)
    lock = _REAL_LOCK_FOR(self, key)
    with guard.proxies_lock:
        proxy = guard.proxies.get(lock)
        if proxy is None:
            proxy = guard.proxies[lock] = _CountedLock(lock, guard)
    return proxy


_work_pool.WorkPool.acquire = _guarded_acquire
_work_pool.WorkPool._run_job = _guarded_run_job
_work_pool.Slot.release = _guarded_slot_release
_work_pool.MatcherToken.take = _guarded_take
_work_pool.MatcherToken.try_take = _guarded_try_take
_work_pool.MatcherToken.release = _guarded_token_release
_TrackLocks.lock_for = _guarded_lock_for


@pytest.fixture(autouse=True)
def _lock_order_guard() -> Iterator[LockOrderGuard]:
    """For the whole suite: fails a test whose thread enters ``WorkPool.acquire``
    while it holds a track lock, the matcher token or another slot."""
    guard = LockOrderGuard()
    _CURRENT_GUARD[0] = guard
    try:
        yield guard
    finally:
        _CURRENT_GUARD[0] = None
    guard.check()


# Reason: callers release the slot unchecked; typing Slot | None needs must() there first
def acquire_on_own_thread(  # noqa: ANN201
    # Reason: one caller passes an optional pool it has not checked for None
    pool,  # noqa: ANN001
    level: "WorkLevel | Callable[[], WorkLevel | None]",
    *,
    timeout_s: float = 5.0,
    **kwargs: Unpack[_AcquireOptions],
):
    """``pool.acquire(level, **kwargs)`` on a thread of its own; returns what it
    answered (a slot, or None) and raises what it raised.

    In the server each job asks for its slot on its own thread. A test that holds
    several slots at once takes each further one this way, so its own thread
    never enters ``acquire`` while it holds a slot (the lock-order guard). The
    slot stays held after that thread ends; the test releases it as before.
    ``timeout_s`` only bounds the wait for that thread, as a failure."""
    return on_own_thread(lambda: pool.acquire(level, **kwargs), timeout_s=timeout_s)


# Reason: callers use the answer as the slot or token they took, unchecked for None
def on_own_thread(take: Callable[[], object], *, timeout_s: float = 5.0):  # noqa: ANN201
    """``take()`` on a thread of its own; returns what it answered and raises
    what it raised.

    For a test that stands in for another job: what that job holds (a slot it
    asks for with a time limit of its own, the matcher token) is taken on
    another thread, as in the server, so the thread under test never enters
    ``WorkPool.acquire`` while the guard counts it as holding what the other
    job holds. ``timeout_s`` only bounds the wait for that thread, as a failure."""
    answer = {}

    def run() -> None:
        try:
            answer["value"] = take()
        # Reason: handed to the caller's thread, which raises it again
        except BaseException as exc:  # noqa: BLE001
            answer["error"] = exc

    thread = threading.Thread(target=run, name="pool-test-acquire", daemon=True)
    thread.start()
    thread.join(timeout_s)
    assert not thread.is_alive(), "the pool did not answer the request in time"
    if "error" in answer:
        raise answer["error"]
    return answer["value"]


TEST_ADMIN_USERNAME = "admin"
TEST_ADMIN_PASSWORD = "test-admin-password"


def log_in(
    client: httpx.Client, username: str = TEST_ADMIN_USERNAME, password: str = TEST_ADMIN_PASSWORD
) -> dict:
    """``POST /auth/login`` and return the 200 body (tokens, user, instance id)."""
    response = client.post("/auth/login", json={"username": username, "password": password})
    assert response.status_code == 200, response.text
    return response.json()


def bearer(token: str) -> dict:
    """The ``Authorization`` header for an API token."""
    return {"Authorization": f"Bearer {token}"}


# The real process listing (orphan-ffmpeg sweep) and the real encoder probe,
# captured before any test can patch them.
_REAL_LIST_PROCESSES = _ffmpeg_runner._list_processes
_REAL_PROBE = _transcoder.probe_available_encoders
# What start-up's encoder probe reports by default: every codec the product
# knows an encoder for (``transcoder._ENCODER_NAME_TO_CODEC``), with no ffmpeg run.
_DEFAULT_ENCODERS = frozenset({"aac", "alac", "flac", "mp3"})


def _no_foreign_processes() -> list:
    """The default process list app starts see: none (the sweep's documented
    best-effort result when processes cannot be listed)."""
    return []


def _default_encoders() -> frozenset:
    return _DEFAULT_ENCODERS


# A test's file flushes reach no disk: ``os.fsync`` does nothing and, where the
# platform has it, ``fcntl.fcntl(fd, F_FULLFSYNC)`` neither; every other
# ``fcntl`` operation goes to the real one. The modules and the constant stay,
# so ``durable_fs.fsync_file`` takes its macOS branch as in production. Opens,
# writes, ``flush`` and closes are untouched, and a test's own spy installed
# over these (a recorder, a fault) sees every call and still decides.
_REAL_FCNTL: Callable[..., int | bytes] | None = fcntl.fcntl if fcntl is not None else None
_FULL_FLUSH = getattr(fcntl, "F_FULLFSYNC", None)


def _skip_fsync(fd: "FileDescriptorLike") -> None:
    return None


def _fcntl_without_full_flush(
    fd: "FileDescriptorLike", cmd: int, *args: int | str | bytes
) -> int | bytes:
    if cmd == _FULL_FLUSH:
        return 0
    assert _REAL_FCNTL is not None
    return _REAL_FCNTL(fd, cmd, *args)


# Installed once, at import, as the sqlite3 wrapper is.
os.fsync = _skip_fsync
if fcntl is not None and _FULL_FLUSH is not None:
    fcntl.fcntl = _fcntl_without_full_flush


# An app under test gets an in-process stand-in for the matching helper
# (``tests/matching_helper_stand_in.py``): the same function and token check,
# no child process, so app starts stay as fast as without the helper and a
# test's recorder of process kills sees no child being ended. A test about the
# real process asks for ``real_matching_helper``. Installed over the app's
# builder after each import of ``app.main``; a flag, as for the durability
# switch above, so the fixture decides it for the whole test.
_STAND_IN_HELPER = {"enabled": True}


def _build_stand_in_helper(database: "Database", pool: "WorkPool") -> MatchingHelperStandIn:
    return MatchingHelperStandIn(
        database_path=database.context.database_path, token=pool.matcher_token
    )


@pytest.fixture
def real_matching_helper(monkeypatch: pytest.MonkeyPatch) -> None:
    """The app under test starts the real helper process."""
    monkeypatch.setitem(_STAND_IN_HELPER, "enabled", False)


def _default_process_list(patch: pytest.MonkeyPatch) -> None:
    """App starts see an empty foreign-process list. Installed when the fixture
    is set up, and only over the real function, so a patch made earlier by
    another fixture or later in the test body wins."""
    if _ffmpeg_runner._list_processes is _REAL_LIST_PROCESSES:
        patch.setattr(_ffmpeg_runner, "_list_processes", _no_foreign_processes)


def _configure_app_at(
    root: Path,
    patch: pytest.MonkeyPatch,
    *,
    data_dir: str = "data",
    music_dir: str = "music",
    import_dir: str = "import",
    encoders: Iterable[str] | None = None,
    env: Mapping[str, str] | None = None,
    real_process_list: bool = False,
) -> ModuleType:
    """Point the app at directories under ``root`` through ``patch`` (a
    ``pytest.MonkeyPatch``) and import ``app.main`` afresh (the overrides of
    ``configure_app``)."""
    if real_process_list and _ffmpeg_runner._list_processes is _no_foreign_processes:
        patch.setattr(_ffmpeg_runner, "_list_processes", _REAL_LIST_PROCESSES)
    patch.setenv("APP_DATA_DIR", str(root / data_dir))
    patch.setenv("MUSIC_LIBRARY_DIR", str(root / music_dir))
    patch.setenv("IMPORT_DIR", str(root / import_dir))
    patch.setenv("USER_IMPORT_DIR", str(root / "import-users"))
    patch.setenv("ENABLE_FILE_WATCHER", "false")
    # No background identity writer racing app tests; the
    # worker's own app tests turn it on through ``env``.
    patch.setenv("ENABLE_IDENTITY_WORKER", "false")
    # Likewise no upload validation thread; its app tests turn it on.
    patch.setenv("ENABLE_UPLOAD_VALIDATION_WORKER", "false")
    # And no upload commit thread; its app tests turn it on.
    patch.setenv("ENABLE_UPLOAD_COMMIT_WORKER", "false")
    # And no periodic upload janitor thread (the startup pass still runs).
    patch.setenv("ENABLE_UPLOAD_JANITOR", "false")
    # And no deletion worker thread; its app tests turn it on.
    patch.setenv("ENABLE_DELETION_WORKER", "false")
    # And no batch edit worker thread; its app tests turn it on.
    patch.setenv("ENABLE_BATCH_EDIT_WORKER", "false")
    # And no Last.fm sender thread; its app tests turn it on through ``env``.
    patch.setenv("ENABLE_LASTFM_SENDER", "false")
    # No fingerprinter unless a test asks for one (fpcalc may be
    # installed on the machine running the tests).
    patch.setenv("AUDIO_FINGERPRINT_BACKEND", "off")
    # Every app boots a master admin, hashed with the test-only cheap argon2
    # parameters. ``env`` may override these.
    patch.setenv("OSML_ADMIN_USERNAME", TEST_ADMIN_USERNAME)
    patch.setenv("OSML_ADMIN_PASSWORD", TEST_ADMIN_PASSWORD)
    patch.delenv("OSML_ADMIN_PASSWORD_FILE", raising=False)
    patch.setenv("OSML_INSECURE_FAST_PASSWORD_HASHING", "true")
    # No test may ever contact Last.fm: drop any Last.fm configuration
    # exported in the shell, so the only one an app test sees is what the
    # test itself passes through ``env`` (applied next, so it wins).
    for name in list(os.environ):
        if name.startswith(("LASTFM_", "OSML_INSECURE_LASTFM_")):
            patch.delenv(name)
    for name, value in (env or {}).items():
        patch.setenv(name, value)
    if encoders is None:
        # The default set, only while both names are still the real
        # function: a test's own patch wins.
        if (
            _services.probe_available_encoders is _REAL_PROBE
            and _transcoder.probe_available_encoders is _REAL_PROBE
        ):
            patch.setattr("app.services.probe_available_encoders", _default_encoders)
            patch.setattr("app.services.transcoder.probe_available_encoders", _default_encoders)
    else:
        # Patched where app.main imports it from (the app.services package
        # re-export) before the reload, so startup's one-time probe --
        # feeding both /app/info and the orchestrator's enqueue guard --
        # sees this set.
        available = frozenset(encoders)
        fake_probe = lambda: available  # noqa: E731
        patch.setattr("app.services.probe_available_encoders", fake_probe)
        patch.setattr("app.services.transcoder.probe_available_encoders", fake_probe)

    # Settings reads ``.env`` relative to the working directory,
    # and a developer checkout may hold a real one (external accounts
    # included). Every app starts from the test's own empty root, so
    # no value from a ``.env`` there can reach it; a test that wants a
    # ``.env`` writes its own under its root.
    patch.chdir(root)
    # Drop cached modules so the import executes app.main afresh and a
    # new app.config re-reads the environment (once: no reload needed).
    # Both are put back when ``patch`` is undone, so a later test's code reads the
    # settings module every other test module imported, not this app's.
    import app as app_package

    for name in ("main", "config"):
        patch.setitem(sys.modules, f"app.{name}", sys.modules.get(f"app.{name}"))
        patch.setattr(app_package, name, getattr(app_package, name, None), raising=False)
        del sys.modules[f"app.{name}"]
    import app.main

    if _STAND_IN_HELPER["enabled"]:
        patch.setattr(app.main, "_build_matching_helper", _build_stand_in_helper)
    return app.main


@contextlib.contextmanager
def _logged_in_client(main: ModuleType, env: Mapping[str, str]) -> Iterator[AppClient]:
    """A started ``TestClient`` on ``main.app`` whose default ``Authorization``
    header carries the master admin's API token (the admin of ``env``, else the
    test admin); leaving the block shuts the app down."""
    username = env.get("OSML_ADMIN_USERNAME", TEST_ADMIN_USERNAME)
    password = env.get("OSML_ADMIN_PASSWORD", TEST_ADMIN_PASSWORD)
    with AppClient(main.app) as client:
        client.headers.update(bearer(log_in(client, username, password)["token"]))
        yield client


@pytest.fixture
def configure_app(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> ConfigureApp:
    """Return ``configure_app(**overrides) -> app.main``.

    Overrides:
    - ``data_dir``, ``music_dir``, ``import_dir``: directory names under
      ``tmp_path`` (defaults ``data``, ``music``, ``import``).
    - ``encoders``: if given (an empty iterable too), startup's encoder probe
      reports exactly these. If not, it reports ``_DEFAULT_ENCODERS`` without
      running ffmpeg, unless the test already patched
      ``probe_available_encoders`` itself: its patch wins.
    - ``env``: extra environment variables to set before the import
      (applied after the master-admin defaults, so it can override them).
    - ``real_process_list``: start-up's orphan-ffmpeg sweep lists the real
      processes (``ps`` / ``/proc``) instead of the default empty list.

    Explicit default: app starts see an empty foreign-process
    list, so start-up's orphan-ffmpeg sweep (one process listing per start,
    for all internal dirs) finds nothing, unless the test patches
    ``ffmpeg_runner._list_processes`` itself (its patch wins, also when made by
    an earlier fixture) or passes ``real_process_list=True``. The real path
    stays covered by ``test_ffmpeg_runner.py::TestKillOrphanedFfmpeg`` (real
    processes), ``test_internal_dirs.py`` (start-up sweeps every internal
    dir, with one listing, before it sweeps staged files) and
    ``test_startup_real_process_sweep.py`` (a real start-up and real listing).
    The conversion reconcile lists no processes itself.
    """
    _default_process_list(monkeypatch)

    def _configure(**overrides: Unpack[AppOverrides]) -> ModuleType:
        return _configure_app_at(tmp_path, monkeypatch, **overrides)

    return _configure


@pytest.fixture
def open_app_client(configure_app: ConfigureApp) -> OpenAppClient:
    """Return ``open_app_client(**overrides)``: a context manager yielding a
    started ``TestClient`` on a freshly configured app (same overrides as
    ``configure_app``). Each call imports ``app.main`` afresh (``configure_app``
    drops the cached module; nothing is reloaded in place).

    The client is logged in as the master admin: its default
    ``Authorization`` header carries the admin's API token, so every API test
    passes through the real auth boundary."""

    @contextlib.contextmanager
    def _open(**overrides: Unpack[AppOverrides]) -> Iterator[AppClient]:
        main = configure_app(**overrides)
        with _logged_in_client(main, overrides.get("env") or {}) as client:
            yield client

    return _open


@pytest.fixture
def app_client(open_app_client: OpenAppClient) -> Iterator[AppClient]:
    """A started ``TestClient`` on a default temporary app."""
    with open_app_client() as client:
        yield client


@pytest.fixture(scope="module")
def module_app_seed() -> Callable[[AppClient], None]:
    """Run once on the module's shared app (``module_app_client``) after it is
    started and logged in: nothing by default. A module whose tests read
    application state or files defines its own ``module_app_seed`` returning
    ``seed(client)``."""
    return lambda client: None


@pytest.fixture(scope="module")
def module_app_env() -> dict[str, str]:
    """Extra environment variables for the module's shared app
    (``module_app_client``): none by default. A module whose read-only tests
    need a switch defines its own ``module_app_env`` returning the mapping."""
    return {}


def _data_version(observer: sqlite3.Connection) -> int:
    assert not observer.in_transaction
    (version,) = observer.execute("PRAGMA data_version").fetchone()
    assert not observer.in_transaction
    return version


def _stop_background_writers(client: AppClient) -> None:
    """Stop a started app's work monitor, after taking its one measurement in
    line (so the ``work_status`` setting is stored), and its size pass: nothing
    then writes or opens a connection behind a test. The app's shutdown asks
    them to stop again, which does nothing to an ended thread."""
    monitor = client.app.state.work_monitor
    assert monitor.stop()
    monitor.measure()
    assert client.app.state.size_pass.stop()


@pytest.fixture(scope="module")
def _module_app(
    tmp_path_factory: pytest.TempPathFactory,
    module_app_seed: Callable[[AppClient], None],
    module_app_env: dict[str, str],
) -> Iterator[tuple[AppClient, sqlite3.Connection]]:
    """One default app per module, on its own root: started, logged in and
    seeded once; the start-up environment and working directory are put back
    before the first test runs. Yields the client and a read-only connection
    to its database that observes commits; the client's block shuts the app
    down at the module's end, also after a failed test. The module app runs
    without its work monitor's and its size pass's threads (the monitor's one
    measurement is taken here, so nothing writes later); a test of the monitor
    or of the size pass asks for ``app_client``."""
    root = tmp_path_factory.mktemp("module-app")
    with contextlib.ExitStack() as stack:
        with pytest.MonkeyPatch.context() as patch:
            _default_process_list(patch)
            main = _configure_app_at(root, patch, env=module_app_env)
            client = stack.enter_context(_logged_in_client(main, module_app_env))
            _stop_background_writers(client)
            module_app_seed(client)
        path = client.app.state.database.context.database_path
        observer = sqlite3.connect(f"file:{path}?mode=ro", uri=True, isolation_level=None)
        stack.callback(observer.close)
        yield client, observer


@pytest.fixture
def module_app_client(
    _module_app: tuple[AppClient, sqlite3.Connection],
) -> Iterator[AppClient]:
    """The module's shared app (``_module_app``), for tests that only read it.
    Its headers, cookies and dependency overrides are put back after each test;
    a test fails when its database saw a committed write while it ran (one
    undone later too). A test that changes state asks for ``app_client``."""
    client, observer = _module_app
    headers = client.headers.copy()
    cookies = httpx.Cookies(client.cookies)
    overrides = dict(client.app.dependency_overrides)
    before = _data_version(observer)
    yield client
    client.headers = headers
    client.cookies = cookies
    client.app.dependency_overrides.clear()
    client.app.dependency_overrides.update(overrides)
    if _data_version(observer) != before:
        pytest.fail(
            "a test on the module's shared app committed a write to its database", pytrace=False
        )


@pytest.fixture
def db(tmp_path: Path) -> Iterator[OwnedTestDatabase]:
    """A fresh test database under ``tmp_path`` (``tests/database_fixtures.make_db``).
    A test module that defines its own ``db`` fixture gets that one instead."""
    database = make_db(tmp_path)
    try:
        yield database
    finally:
        database.close()


@pytest.fixture
def fast_stability_poll(monkeypatch: pytest.MonkeyPatch) -> None:
    """The import tests write their files before the scan,
    so the real 0.2 s stability poll (two polls per file) only adds wall time.
    Poll every 10 ms instead; the timeout and the logic stay as in production."""
    from app.services import file_watcher

    timeout, _interval = file_watcher.wait_until_stable.__defaults__
    monkeypatch.setattr(file_watcher.wait_until_stable, "__defaults__", (timeout, 0.01))
    # And a 30 ms quiet window instead of 2 s.
    monkeypatch.setattr(file_watcher, "STABILITY_QUIET_WINDOW_S", 0.03)


class _VirtualClock:
    """The clock of one virtual stability wait: it moves only when the wait polls."""

    def __init__(self) -> None:
        self.now = 0.0

    def __call__(self) -> float:
        return self.now


class _VirtualStop:
    """The stop object one virtual wait polls: ``is_set`` is the caller's stop (never set
    when there is none); ``wait`` moves the wait's own clock by the interval instead of
    waiting, runs ``during`` with the new time (a test that writes or deletes while the file
    is watched) and answers the flag."""

    def __init__(
        self,
        clock: _VirtualClock,
        stop: threading.Event | None,
        during: Callable[[float], object] | None,
    ) -> None:
        self._clock = clock
        self._stop = stop
        self._during = during

    def is_set(self) -> bool:
        return self._stop is not None and self._stop.is_set()

    def wait(self, interval: float) -> bool:
        self._clock.now = round(self._clock.now + interval, 6)
        if self._during is not None:
            self._during(self._clock.now)
        return self.is_set()


@pytest.fixture
def virtual_stability() -> Iterator[VirtualWait]:
    """The stability wait on virtual time: the real quiet-window logic, with a clock of its
    own for each call that moves by the poll interval at each poll, so nothing waits on
    real time. Returned for direct calls, and installed as ``file_watcher.wait_until_stable``,
    which the readiness check of every watcher calls. A direct call may pass ``during``
    (called with the virtual time after each poll) and a wall clock of its own; the
    readiness check passes its own (none for a file an event announced). ``.real`` is
    the function itself, for a test that brings its own clock."""
    from app.services import file_watcher

    real_wait = file_watcher.wait_until_stable

    def virtual_wait(
        path: str | Path,
        *,
        stop: threading.Event | None = None,
        during: Callable[[float], object] | None = None,
        **kwargs: Unpack[_WaitOptions],
    ) -> "FileSignature | None":
        interval = kwargs.get("interval")
        if interval is not None and interval <= 0:
            raise ValueError("a virtual wait moves its clock by the interval: give a positive one")
        clock = _VirtualClock()
        return real_wait(path, stop=_VirtualStop(clock, stop, during), clock=clock, **kwargs)

    virtual_wait.real = real_wait
    # Its own patch object: a test's ``monkeypatch.undo()`` leaves it in place, and it is
    # restored after the watchers the test made are stopped.
    with pytest.MonkeyPatch.context() as patched:
        patched.setattr(file_watcher, "wait_until_stable", virtual_wait)
        yield virtual_wait


@pytest.fixture
def recording_scan_watcher() -> Iterator[MakeScanWatcher]:
    """A factory of the real watcher the scan tests build for ``root``, and the list of the
    paths its callback was handed. Given ``hold``, the callback first waits on it, so a test
    can act while a file is in flight. Every executor the factory made is shut down at the
    end (a hold still closed is opened first)."""
    from app.services import file_watcher
    from app.services.file_watcher import FileWatcher
    from app.services.import_outcome import ImportOutcome

    made: list[tuple[ThreadPoolExecutor, threading.Event | None]] = []

    def make(
        root: Path, *, hold: threading.Event | None = None
    ) -> tuple["FileWatcher", list[Path]]:
        seen: list[Path] = []

        def on_file(path: Path) -> ImportOutcome | None:
            if hold is not None:
                assert hold.wait(5)
            seen.append(path)
            return ImportOutcome.IMPORTED

        watcher = FileWatcher(
            import_dir=root,
            on_file=on_file,
            pool=None,
            threads=8,
            quiet_window_s=file_watcher.STABILITY_QUIET_WINDOW_S,
            poll_s=0.2,
        )
        made.append((watcher.executor, hold))
        return watcher, seen

    yield make
    for executor, hold in made:
        if hold is not None:
            hold.set()
        executor.shutdown(wait=True)


# A test whose fault is a permission that ``chmod`` takes
# away carries ``requires_chmod_denial``. Where chmod does not deny (the tests
# run as root, or the file system ignores mode bits) such a test is skipped,
# never run to a false pass or a false failure. The check is a probe of what
# chmod does here, not a user-id test.
CHMOD_SKIP_REASON = "chmod does not deny access here (root, or mode bits not enforced)"


def pytest_configure(config: pytest.Config) -> None:
    config.addinivalue_line(
        "markers",
        "requires_chmod_denial: the test's fault is a permission chmod takes away; "
        "skipped where chmod does not deny (tests/conftest.py)",
    )


def probe_chmod_denial() -> bool:
    """Whether chmod takes access away here: a folder made read-only refuses a
    new file and a file made unreadable refuses a read. Runs the probe again on
    every call, in a fresh temporary folder."""
    with tempfile.TemporaryDirectory(prefix="osml-chmod-probe-") as tmp:
        folder = os.path.join(tmp, "folder")
        os.mkdir(folder)
        probe = os.path.join(folder, "probe")
        with open(probe, "wb") as f:
            f.write(b"x")
        os.chmod(probe, 0)
        os.chmod(folder, 0o555)
        try:
            try:
                with open(os.path.join(folder, "new"), "wb"):
                    pass
                write_refused = False
            except PermissionError:
                write_refused = True
            try:
                with open(probe, "rb"):
                    pass
                read_refused = False
            except PermissionError:
                read_refused = True
            return write_refused and read_refused
        finally:
            os.chmod(folder, 0o755)
            os.chmod(probe, 0o644)


@functools.cache
def chmod_denies() -> bool:
    """``probe_chmod_denial`` once per test process (the answer is the machine's,
    the same for every test)."""
    return probe_chmod_denial()


# Registered markers for process-backed tests. A test
# marked ``requires_ffmpeg`` needs both ``ffmpeg`` and ``ffprobe`` on PATH; one
# marked ``requires_fpcalc`` needs ``fpcalc``. The collection hook skips them
# when a tool is absent, and ``-m requires_ffmpeg`` selects them.
REQUIRED_TOOLS = {
    "requires_ffmpeg": ("ffmpeg", "ffprobe"),
    "requires_fpcalc": ("fpcalc",),
}


def tool_skip_reason(
    marker_names: Collection[str], which: Callable[[str], str | None] | None = None
) -> str | None:
    """The skip reason for a test carrying ``marker_names``, or None when
    every tool its markers require is on PATH."""
    which = which or shutil.which
    missing = [
        tool
        for marker, tools in REQUIRED_TOOLS.items()
        if marker in marker_names
        for tool in tools
        if which(tool) is None
    ]
    return f"{'/'.join(missing)} not available" if missing else None


class _NamedMarker(Protocol):
    @property
    def name(self) -> str: ...


class _MarkedItem(Protocol):
    """What the collection hook uses of an item (tests pass stand-ins)."""

    def iter_markers(self) -> Iterable[_NamedMarker]: ...

    def add_marker(self, marker: pytest.MarkDecorator) -> None: ...


def pytest_collection_modifyitems(config: object, items: Sequence[_MarkedItem]) -> None:
    for item in items:
        names = {marker.name for marker in item.iter_markers()}
        if names & {"requires_ffmpeg", "requires_fpcalc"}:
            item.add_marker(pytest.mark.integration)
        reason = tool_skip_reason(names, shutil.which)
        if reason is not None:
            item.add_marker(pytest.mark.skip(reason=reason))
        if "large_archive" in names and os.environ.get("OSML_LARGE_ARCHIVE") != "1":
            item.add_marker(
                pytest.mark.skip(reason="large archive: set OSML_LARGE_ARCHIVE=1 to run")
            )
        if "requires_chmod_denial" in names and not chmod_denies():
            item.add_marker(pytest.mark.skip(reason=CHMOD_SKIP_REASON))
