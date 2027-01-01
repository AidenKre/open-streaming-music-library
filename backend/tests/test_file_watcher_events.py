"""Which filesystem events feed an import.

- Many copy tools write a temporary name and rename it into place. A move or
  rename whose destination is inside the watched folder is handled exactly
  like a create (same stability wait, ``processed`` set, executor, dot-folder
  rule).
- A slow copy can pass the stability check while incomplete; its import
  fails. A later modify event for a path that is not in flight submits it
  again, so the import is retried when the copy continues.
"""

import errno
import functools
import logging
import os
import threading
from collections import namedtuple
from collections.abc import Callable, Iterable, Iterator
from concurrent.futures import Future
from pathlib import Path
from typing import Any, Protocol, TypedDict, Unpack
from unittest.mock import MagicMock

import pytest
from watchdog.events import (
    FileCreatedEvent,
    FileDeletedEvent,
    FileModifiedEvent,
    FileMovedEvent,
)

from app.services import file_watcher, ingestion
from app.services.file_watcher import FileWatcher, LookSignature
from app.services.import_outcome import (
    AttemptNote,
    FileSignature,
    ImportOutcome,
    attempt_note,
    file_identity,
    file_signature,
)
from app.services.waiting_work import LOOK_INTERVAL_S, RoomNeeded, WaitingWork
from tests.conftest import VirtualWait
from tests.manual_clock import ManualClock
from tests.rows import must
from tests.test_file_watcher import _FakeClock  # moves only when the code under test waits

pytestmark = pytest.mark.usefixtures("virtual_stability")


class _VirtualWaitWithReal(VirtualWait, Protocol):
    real: Callable[..., FileSignature | None]


class _Recorder:
    """``on_file`` that records each path and answers from ``results``;
    optionally blocks on ``gate`` so a test can act while a file is in flight."""

    def __init__(
        self,
        results: Iterable[ImportOutcome] = (ImportOutcome.IMPORTED,),
        gate: threading.Event | None = None,
    ) -> None:
        self.calls: list[Path] = []
        self.results = list(results)
        self.gate = gate
        self.started = threading.Event()

    def __call__(self, path: Path) -> ImportOutcome:
        self.calls.append(path)
        self.started.set()
        if self.gate is not None:
            assert self.gate.wait(5)
        return self.results.pop(0) if self.results else ImportOutcome.IMPORTED


class _DrivenExecutor:
    """An executor that runs a submitted import only when the test says so, on
    the test's own thread: nothing waits on a real future or on real time. An
    import that feeds another (a hand-back) is run in the same drain."""

    def __init__(self) -> None:
        self.pending: list[
            tuple[Future, Callable[..., object], tuple[object, ...], dict[str, object]]
        ] = []
        self.closed = False

    def submit(self, fn: Callable[..., object], *args: object, **kwargs: object) -> Future:
        if self.closed:
            raise RuntimeError("cannot schedule new futures after shutdown")
        future: Future = Future()
        self.pending.append((future, fn, args, kwargs))
        return future

    def run_pending(self) -> list[Future]:
        ran: list[Future] = []
        while self.pending:
            future, fn, args, kwargs = self.pending.pop(0)
            if not future.set_running_or_notify_cancel():
                continue
            ran.append(future)
            try:
                future.set_result(fn(*args, **kwargs))
            # Reason: the real executor keeps it on the future
            except BaseException as error:  # noqa: BLE001
                future.set_exception(error)
        return ran

    def shutdown(self, wait: bool = True, *, cancel_futures: bool = False) -> None:
        self.closed = True
        if cancel_futures:
            for future, *_ in self.pending:
                future.cancel()
            self.pending.clear()


def _settle(watcher: FileWatcher) -> None:
    """Wait for every submitted import to finish, and for every import one of them
    queued in turn (it is recorded before the one that queued it ends); an import
    that raised fails the test here. A driven executor runs them here instead."""
    if isinstance(watcher.executor, _DrivenExecutor):
        for future in watcher.executor.run_pending():
            future.result()
        return
    drained: set = set()
    while pending := watcher._futures.copy() - drained:
        for future in pending:
            future.result(timeout=10)
            drained.add(future)


def _file(path: Path, data: bytes = b"audio") -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)
    return path


class _WatcherOptions(TypedDict, total=False):
    waiting_work: WaitingWork | None
    rescan_clock: Callable[[], float] | None


@pytest.fixture
def make_watcher(tmp_path: Path) -> Iterator[Callable[..., FileWatcher]]:
    watchers = []

    def make(
        on_file: Callable[[Path], ImportOutcome | None], **kwargs: Unpack[_WatcherOptions]
    ) -> FileWatcher:
        watcher = FileWatcher(
            tmp_path / "import",
            on_file,
            pool=None,
            threads=8,
            quiet_window_s=file_watcher.STABILITY_QUIET_WINDOW_S,
            poll_s=0.2,
            **kwargs,
        )
        watcher.import_dir.mkdir(exist_ok=True)
        watchers.append(watcher)
        return watcher

    yield make
    for watcher in watchers:
        watcher.stop_file_watcher(timeout=5)


# renames into the folder ---------------------------------------------------------------------


def test_a_rename_inside_the_folder_is_imported_like_a_create(
    make_watcher: Callable[..., FileWatcher],
) -> None:
    on_file = _Recorder()
    watcher = make_watcher(on_file)
    final = _file(watcher.import_dir / "Album" / "a4.flac")

    watcher.dispatch(FileMovedEvent(str(watcher.import_dir / "Album" / ".a4.tmp"), str(final)))
    _settle(watcher)

    assert on_file.calls == [final]
    assert final not in watcher.processed


def test_a_file_moved_in_from_outside_is_imported(
    make_watcher: Callable[..., FileWatcher], tmp_path: Path
) -> None:
    on_file = _Recorder()
    watcher = make_watcher(on_file)
    final = _file(watcher.import_dir / "b.flac")

    watcher.dispatch(FileMovedEvent(str(tmp_path / "elsewhere" / "b.flac"), str(final)))
    _settle(watcher)

    assert on_file.calls == [final]


def test_a_rename_into_a_dot_folder_is_ignored(make_watcher: Callable[..., FileWatcher]) -> None:
    on_file = _Recorder()
    watcher = make_watcher(on_file)
    hidden = _file(watcher.import_dir / ".imported" / "c.zip")

    watcher.dispatch(FileMovedEvent(str(watcher.import_dir / "c.zip"), str(hidden)))
    _settle(watcher)

    assert on_file.calls == []


def test_a_move_out_of_the_folder_is_ignored(
    make_watcher: Callable[..., FileWatcher], tmp_path: Path
) -> None:
    on_file = _Recorder()
    watcher = make_watcher(on_file)
    outside = _file(tmp_path / "music" / "d.flac")

    watcher.dispatch(FileMovedEvent(str(watcher.import_dir / "d.flac"), str(outside)))
    _settle(watcher)

    assert on_file.calls == []


def test_a_rename_to_a_path_in_flight_is_not_submitted_twice(
    make_watcher: Callable[..., FileWatcher],
) -> None:
    gate = threading.Event()
    on_file = _Recorder(gate=gate)
    watcher = make_watcher(on_file)
    final = _file(watcher.import_dir / "e.flac")

    watcher.dispatch(FileCreatedEvent(str(final)))
    assert on_file.started.wait(5)
    watcher.dispatch(FileMovedEvent(str(watcher.import_dir / ".e.tmp"), str(final)))
    gate.set()
    _settle(watcher)

    assert on_file.calls == [final]


# a slow copy ---------------------------------------------------------------------


def test_a_modify_after_a_failed_import_retries_it(
    make_watcher: Callable[..., FileWatcher],
) -> None:
    on_file = _Recorder(results=(ImportOutcome.FAILS_CHECK, ImportOutcome.IMPORTED))
    watcher = make_watcher(on_file)
    slow = _file(watcher.import_dir / "slow.flac", b"part")

    watcher.dispatch(FileCreatedEvent(str(slow)))
    _settle(watcher)
    assert on_file.calls == [slow]  # the early attempt failed

    slow.write_bytes(b"part and the rest")
    watcher.dispatch(FileModifiedEvent(str(slow)))
    _settle(watcher)

    assert on_file.calls == [slow, slow]


def test_a_modify_while_the_file_is_in_flight_is_not_submitted_again(
    make_watcher: Callable[..., FileWatcher],
) -> None:
    gate = threading.Event()
    on_file = _Recorder(gate=gate)
    watcher = make_watcher(on_file)
    path = _file(watcher.import_dir / "f.flac")

    watcher.dispatch(FileCreatedEvent(str(path)))
    assert on_file.started.wait(5)
    watcher.dispatch(FileModifiedEvent(str(path)))
    gate.set()
    _settle(watcher)

    assert on_file.calls == [path]


def test_a_modify_under_a_dot_folder_is_ignored(make_watcher: Callable[..., FileWatcher]) -> None:
    on_file = _Recorder()
    watcher = make_watcher(on_file)
    hidden = _file(watcher.import_dir / ".imported" / "g.zip")

    watcher.dispatch(FileModifiedEvent(str(hidden)))
    _settle(watcher)

    assert on_file.calls == []


# an import that raises -----------------------------------------------------------


def test_an_import_that_raises_is_logged_and_its_path_forgotten(
    make_watcher: Callable[..., FileWatcher],
    caplog: pytest.LogCaptureFixture,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    calls = []

    def on_file(path: Path) -> ImportOutcome:
        calls.append(path)
        if len(calls) == 1:
            raise PermissionError("set-aside refused")
        return ImportOutcome.IMPORTED

    watcher = make_watcher(on_file)
    path = _file(watcher.import_dir / "h.zip")

    with caplog.at_level(logging.WARNING, logger="app.services.file_watcher"):
        watcher.dispatch(FileCreatedEvent(str(path)))
        _settle(watcher)

    assert path not in watcher.processed
    # Logged by its name in the watched folder and the error's kind, never by
    # its full path (the traceback, whose text may hold it, only at DEBUG).
    messages = [r.getMessage() for r in caplog.records]
    assert "import of h.zip raised PermissionError" in messages, messages
    assert not any(str(path) in m for m in messages)

    watcher.dispatch(FileCreatedEvent(str(path)))  # dropped again: handled again
    _settle(watcher)
    assert calls == [path, path]

    # An error the watcher does not catch fails the test at the line that runs the job.
    watcher.executor.shutdown()
    driven = _DrivenExecutor()
    monkeypatch.setattr(watcher, "executor", driven)
    broken_wait = MagicMock(side_effect=RuntimeError("the wait broke"))
    monkeypatch.setattr(file_watcher, "wait_until_ready", broken_wait)
    watcher.dispatch(FileCreatedEvent(str(path)))
    with pytest.raises(RuntimeError, match="the wait broke"):
        driven.run_pending()


# two threads submitting one path -----------------------------------------------------------


def test_two_threads_submitting_one_path_queue_it_once(
    # Reason: puts a spy lock where the watcher types its own lock
    make_watcher,  # noqa: ANN001
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """The observer thread and a scan thread call ``_submit_new``
    at once. The membership check and the add are one atomic step."""
    in_import = threading.Event()  # holds the queued import, so ``processed`` keeps the path
    on_file = _Recorder(gate=in_import)
    watcher = make_watcher(on_file)
    path = _file(watcher.import_dir / "i.flac")
    calls: list[int] = []
    first_in, release, contended = threading.Event(), threading.Event(), threading.Event()
    entered: list[int] = []

    class _SlowMembership(set):
        def __contains__(self, item: object) -> bool:
            found = super().__contains__(item)
            calls.append(1)
            if len(calls) == 1:
                first_in.set()
                release.wait(5)  # hold the first check open until the second had its chance
            return found

    class _SpyLock:
        def __init__(self, real: threading.Lock) -> None:
            self._real = real

        def __enter__(self) -> None:
            entered.append(1)
            if not self._real.acquire(blocking=False):
                contended.set()  # someone holds the lock: this submitter now waits
                self._real.acquire()

        def __exit__(self, *exc: object) -> None:
            self._real.release()

    watcher.processed = _SlowMembership()
    watcher._submit_lock = _SpyLock(watcher._submit_lock)
    queued: dict[str, bool] = {}

    def submit(name: str) -> None:
        queued[name] = watcher._submit_new(path)

    t1 = threading.Thread(target=submit, args=("first",))
    t1.start()
    assert first_in.wait(5)
    t2 = threading.Thread(target=submit, args=("second",))
    t2.start()
    # The second submitter finds the lock held while the first is inside its
    # membership check: a condition, not a time window. Unset if the product
    # takes no lock, or checks membership outside it.
    assert contended.wait(5)
    release.set()
    for t in (t1, t2):
        t.join(5)
    assert queued == {"first": True, "second": False}
    in_import.set()
    _settle(watcher)

    assert len(entered) == 2  # both submitters went through the lock
    assert on_file.calls == [path]


# files left behind and retried -----------------------------------------------------------


@pytest.mark.parametrize("event_type", ["created", "modified", "moved"])
@pytest.mark.parametrize("name", [".DS_Store", "cover.jpg", "notes.txt", "._a.flac.part"])
def test_events_for_names_that_are_neither_audio_nor_archives_are_ignored(
    make_watcher: Callable[..., FileWatcher], event_type: str, name: str
) -> None:
    on_file = _Recorder()
    watcher = make_watcher(on_file)
    path = _file(watcher.import_dir / "Album" / name)
    event = {
        "created": lambda: FileCreatedEvent(str(path)),
        "modified": lambda: FileModifiedEvent(str(path)),
        "moved": lambda: FileMovedEvent(str(watcher.import_dir / "x.tmp"), str(path)),
    }[event_type]()

    watcher.dispatch(event)
    _settle(watcher)

    assert on_file.calls == []


def test_a_modify_of_a_file_left_behind_unchanged_is_not_retried(
    make_watcher: Callable[..., FileWatcher],
) -> None:
    """A refused duplicate (or a non-importable audio file) stays in the
    folder. A modify event that did not change its size or mtime (Finder,
    Spotlight, the organizer's own late event) is not a new attempt."""
    on_file = _Recorder(results=(ImportOutcome.FAILS_CHECK, ImportOutcome.IMPORTED))
    watcher = make_watcher(on_file)
    dup = _file(watcher.import_dir / "dup.flac", b"same bytes")

    watcher.dispatch(FileCreatedEvent(str(dup)))
    _settle(watcher)
    watcher.dispatch(FileModifiedEvent(str(dup)))
    watcher.dispatch(FileMovedEvent(str(watcher.import_dir / ".dup.tmp"), str(dup)))
    _settle(watcher)

    assert on_file.calls == [dup]

    dup.write_bytes(b"different bytes")  # a real change is retried
    watcher.dispatch(FileModifiedEvent(str(dup)))
    _settle(watcher)

    assert on_file.calls == [dup, dup]


def test_a_scan_still_retries_a_file_left_behind(make_watcher: Callable[..., FileWatcher]) -> None:
    on_file = _Recorder(results=(ImportOutcome.FAILS_CHECK, ImportOutcome.FAILS_CHECK))
    watcher = make_watcher(on_file)
    bad = _file(watcher.import_dir / "bad.flac", b"broken")

    watcher.dispatch(FileCreatedEvent(str(bad)))
    _settle(watcher)
    watcher.scan_existing()
    _settle(watcher)

    assert on_file.calls == [bad, bad]


class _ClockedStop(threading.Event):
    """The watcher's stop flag whose poll wait moves the fake clock instead of waiting."""

    def __init__(self, clock: _FakeClock) -> None:
        super().__init__()
        self.clock = clock

    def wait(self, timeout: float | None = None) -> bool:
        if not self.is_set():
            self.clock.sleep(must(timeout))
        return self.is_set()


_AttemptResult = tuple[
    FileWatcher,
    Path,
    _Recorder,
    list[tuple[Callable[..., object], tuple[object, ...]]],
    _FakeClock,
]


def test_a_wait_that_times_out_with_a_changed_file_is_queued_again(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, virtual_stability: _VirtualWaitWithReal
) -> None:
    """A copy whose last write comes at 59 s of the 60 s wait never gets its quiet
    window inside that wait, and its write events were dropped while the path was
    in flight: the task queues the path again, and the file is imported once quiet.
    A file that is gone, a stop, or a file the wait left unchanged queues nothing."""
    original_wait = virtual_stability.real  # this proof brings its own clock and stop

    def attempt(
        *,
        last_write: int | None = None,
        then: Callable[[Path, threading.Event], Callable[[], object]] | None = None,
        unreadable: bool = False,
    ) -> _AttemptResult:
        clock = _FakeClock()
        stop = _ClockedStop(clock)
        on_file = _Recorder()
        watcher = FileWatcher(
            tmp_path / "import",
            on_file,
            stop_event=stop,
            pool=None,
            threads=1,
            quiet_window_s=2.0,
            poll_s=0.2,
        )
        watcher.import_dir.mkdir(exist_ok=True)
        path = _file(watcher.import_dir / f"copy{len(attempts)}.flac")
        attempts.append(watcher)

        def append() -> None:
            with open(path, "ab") as f:
                f.write(b"y")

        if last_write is not None:
            # A copy that writes every second up to ``last_write``, then ``then``.
            clock.events = sorted(
                [(float(t), append) for t in range(1, last_write + 1)]
                + ([(last_write + 0.5, then(path, stop))] if then else [])
            )
        queued = []

        def submit(fn: Callable[..., object], *args: object) -> Future[None]:
            queued.append((fn, args))
            done: Future[None] = Future()
            done.set_result(None)
            return done

        monkeypatch.setattr(watcher.executor, "submit", submit)
        clocked.setattr(
            file_watcher, "wait_until_stable", functools.partial(original_wait, clock=clock)
        )
        if unreadable:
            monkeypatch.setattr(file_watcher, "can_open_for_read", lambda p: False)
        watcher.processed.add(path)  # as ``_submit_new`` does before the task runs
        watcher.process_file_after_stable(path)
        return watcher, path, on_file, queued, clock

    attempts: list[FileWatcher] = []
    # Undone here, before the virtual wait it stands over is taken away.
    clocked = pytest.MonkeyPatch()
    try:
        watcher, path, on_file, queued, clock = attempt(last_write=59)

        assert clock.now >= 60  # the one wait kept its 60 s bound
        assert on_file.calls == []
        assert queued == [(watcher.process_file_after_stable, (path,))]
        assert path in watcher.processed  # one attempt per path: still in flight

        fn, args = queued.pop()
        fn(*args)  # the queued task: the copy has ended, the file is quiet now

        assert on_file.calls == [path]
        assert queued == []
        assert path not in watcher.processed

        def vanish(path: Path, stop: threading.Event) -> Callable[[], None]:
            return path.unlink

        def stopped(path: Path, stop: threading.Event) -> Callable[[], None]:
            return stop.set

        # The file is read last: the stand-in for the open stays until the test ends.
        case: dict[str, Any]
        for case in (
            {"last_write": 59, "then": vanish},
            {"last_write": 59, "then": stopped},
            {"unreadable": True},
        ):
            watcher, path, on_file, queued, _ = attempt(**case)
            assert queued == [], case
            assert on_file.calls == [], case
            assert path not in watcher.processed, case
    finally:
        for watcher in attempts:
            watcher.stop_file_watcher(timeout=5)
        clocked.undo()


# Files left behind by an environmental outcome wait on the list -------------

WAIT_LINE = (
    "An archive in an import folder of user 7 was not unpacked now (insufficient_storage); it "
    "is tried again later."
)
_Usage = namedtuple("_Usage", "total used free")


class _Disk:
    """Free bytes per directory (an exception is raised); records what was asked."""

    def __init__(self) -> None:
        self.free: dict[Path, int | BaseException] = {}
        self.asked: list[Path] = []

    def __call__(self, path: Path) -> _Usage:
        self.asked.append(path)
        value = self.free[path]
        if isinstance(value, BaseException):
            raise value
        return _Usage(10**12, 0, value)


class _Outcomes:
    """``on_file`` as the ingest answers it: one outcome per attempt (the last one
    repeats), its line kept in the attempt's note, and for a lack of room the
    question a later look asks."""

    def __init__(
        self, *outcomes: ImportOutcome, room: RoomNeeded | None = None, retry: bool = True
    ) -> None:
        self.outcomes = list(outcomes)
        self.room = room
        self.retry = retry
        self.calls: list[Path] = []

    def __call__(self, path: Path) -> ImportOutcome:
        self.calls.append(path)
        outcome = self.outcomes.pop(0) if len(self.outcomes) > 1 else self.outcomes[0]
        note = attempt_note.get()
        if outcome is not ImportOutcome.IMPORTED:
            note.lines.append(WAIT_LINE)
        note.room = self.room if outcome is ImportOutcome.NO_SPACE else None
        note.retry = self.retry
        return outcome


@pytest.fixture
def waiting_rig(
    make_watcher: Callable[..., FileWatcher],
    tmp_path: Path,
) -> Iterator["_WaitingRig"]:
    """A watcher with its own list on a fake clock and a fake disk; ``at(s)`` runs
    the list's pass ``s`` seconds after the first wait and lets what it fed end.
    Readiness is driven: a file that is there is ready at once (no quiet window,
    no polling on real time)."""
    clock, disk = ManualClock(), _Disk()

    def ready_at_once(path: Path, *args: object, **kwargs: object) -> FileSignature | None:
        return file_signature(path)

    # Its own patch object: a test's ``monkeypatch.undo()`` leaves it in place.
    with pytest.MonkeyPatch.context() as driven:
        driven.setattr(file_watcher, "wait_until_stable", ready_at_once)
        yield _waiting_rig(make_watcher, tmp_path, clock, disk)


_Make = Callable[
    [Callable[[Path], ImportOutcome | None]], tuple[FileWatcher, Callable[[float], None]]
]
_WaitingRig = tuple[_Make, _Disk, Path]


def _waiting_rig(
    # Reason: puts a driven stand-in where the watcher types its own executor
    make_watcher,  # noqa: ANN001
    tmp_path: Path,
    clock: ManualClock,
    disk: _Disk,
) -> _WaitingRig:
    waiting = WaitingWork(clock=clock, reader=disk)
    start = clock.now

    def make(
        on_file: Callable[[Path], ImportOutcome | None],
    ) -> tuple[FileWatcher, Callable[[float], None]]:
        # The look's clock fixed far above every file's mtime: every file has lain there longer
        # than the look's minimum age.
        watcher = make_watcher(on_file, waiting_work=waiting, rescan_clock=lambda: 4_000_000_000.0)
        watcher.executor.shutdown(wait=False)  # no thread was ever started
        watcher.executor = _DrivenExecutor()

        def at(seconds: float) -> None:
            clock.now = start + seconds
            waiting.pass_due(clock.now)
            _settle(watcher)

        return watcher, at

    workspace = tmp_path / "workspace"
    workspace.mkdir()
    return make, disk, workspace


def _first_attempt(watcher: FileWatcher, name: str = "album.zip") -> Path:
    path = _file(watcher.import_dir / name)
    watcher.dispatch(FileCreatedEvent(str(path)))
    _settle(watcher)
    return path


def _wait_lines(caplog: pytest.LogCaptureFixture) -> list[logging.LogRecord]:
    return [r for r in caplog.records if r.name == "uvicorn.error" and r.getMessage() == WAIT_LINE]


def test_a_file_left_behind_for_lack_of_room_is_fed_again_only_when_the_room_is_there(
    waiting_rig: _WaitingRig, caplog: pytest.LogCaptureFixture
) -> None:
    make, disk, workspace = waiting_rig
    on_file = _Outcomes(
        ImportOutcome.NO_SPACE, ImportOutcome.IMPORTED, room=RoomNeeded(workspace, 100, 10)
    )
    watcher, at = make(on_file)
    disk.free[workspace] = 109  # one byte short of the floor once the estimate is written
    with caplog.at_level(logging.INFO):
        path = _first_attempt(watcher)

        at(LOOK_INTERVAL_S - 1)
        assert on_file.calls == [path]
        assert disk.asked == []

        at(LOOK_INTERVAL_S)  # not enough room
        assert on_file.calls == [path]
        assert disk.asked == [workspace]  # the workspace it unpacks into, never the watched folder

        disk.free[workspace] = OSError(errno.EIO, "unreadable")
        at(2 * LOOK_INTERVAL_S)  # unknown
        assert on_file.calls == [path]

        disk.free[workspace] = 110
        at(3 * LOOK_INTERVAL_S)  # exactly the floor left: enough
        assert on_file.calls == [path, path]

        at(10 * LOOK_INTERVAL_S)  # imported: no longer waits
        assert on_file.calls == [path, path]
    assert watcher.import_dir not in disk.asked
    assert len(_wait_lines(caplog)) == 1


@pytest.mark.parametrize(
    "outcome",
    [ImportOutcome.DATABASE_ERROR, ImportOutcome.UNPACK_FAILED, ImportOutcome.MOVE_FAILED],
)
def test_a_file_left_behind_by_a_busy_database_a_failed_write_or_move_is_fed_at_the_interval(
    waiting_rig: _WaitingRig, outcome: ImportOutcome
) -> None:
    make, disk, _ = waiting_rig
    on_file = _Outcomes(outcome, ImportOutcome.IMPORTED)
    watcher, at = make(on_file)
    path = _first_attempt(watcher)

    at(LOOK_INTERVAL_S - 1)
    assert on_file.calls == [path]
    at(LOOK_INTERVAL_S)
    assert on_file.calls == [path, path]
    assert disk.asked == []  # a wait on time only


def test_a_file_left_behind_because_a_tool_could_not_run_is_fed_at_the_interval(
    waiting_rig: _WaitingRig,
) -> None:
    make, disk, _ = waiting_rig
    on_file = _Outcomes(ImportOutcome.TOOL_UNAVAILABLE, ImportOutcome.IMPORTED)
    watcher, at = make(on_file)
    path = _first_attempt(watcher, "song.flac")

    at(LOOK_INTERVAL_S - 1)
    assert on_file.calls == [path]
    at(LOOK_INTERVAL_S)
    assert on_file.calls == [path, path]
    assert disk.asked == []  # a wait on time only
    at(2 * LOOK_INTERVAL_S)  # imported: no longer waits
    assert on_file.calls == [path, path]


@pytest.mark.parametrize(
    ("outcome", "retry"),
    [
        (ImportOutcome.DUPLICATE, True),
        (ImportOutcome.NOT_AUDIO, True),
        (ImportOutcome.FAILS_CHECK, True),
        (ImportOutcome.REFUSED, True),
        (ImportOutcome.MOVE_FAILED, False),
    ],
    ids=[
        "duplicate",
        "not audio",
        "fails check",
        "refused archive",
        "set-aside the operator must clear",
    ],
)
def test_a_file_left_behind_for_a_reason_of_its_own_is_never_fed(
    waiting_rig: _WaitingRig, caplog: pytest.LogCaptureFixture, outcome: ImportOutcome, retry: bool
) -> None:
    make, _, _ = waiting_rig
    on_file = _Outcomes(outcome, retry=retry)
    watcher, at = make(on_file)
    with caplog.at_level(logging.INFO):
        path = _first_attempt(watcher)
        for n in (1, 2, 10):
            at(n * LOOK_INTERVAL_S)
    assert on_file.calls == [path]
    assert len(_wait_lines(caplog)) == 1  # the attempt's own line, as before


def test_a_file_gone_replaced_or_deleted_no_longer_waits(waiting_rig: _WaitingRig) -> None:
    make, _, _ = waiting_rig
    on_file = _Outcomes(ImportOutcome.DATABASE_ERROR)
    watcher, at = make(on_file)
    gone = _first_attempt(watcher, "gone.flac")
    replaced = _first_attempt(watcher, "replaced.flac")
    deleted = _first_attempt(watcher, "deleted.flac")
    gone.unlink()
    st = replaced.stat()
    replaced.write_bytes(b"other bytes")  # no event: only the old version waits
    os.utime(replaced, ns=(st.st_atime_ns, st.st_mtime_ns))
    deleted.unlink()
    watcher.dispatch(FileDeletedEvent(str(deleted)))  # its event, with the file gone

    at(LOOK_INTERVAL_S)
    gone.write_bytes(b"audio")  # a file at the name again: not fed under the old wait
    at(2 * LOOK_INTERVAL_S)

    assert on_file.calls == [gone, replaced, deleted]


def test_one_operator_line_across_three_failed_attempts_of_one_file(
    waiting_rig: _WaitingRig, caplog: pytest.LogCaptureFixture
) -> None:
    make, _, _ = waiting_rig
    on_file = _Outcomes(ImportOutcome.DATABASE_ERROR)
    watcher, at = make(on_file)
    with caplog.at_level(logging.INFO):
        path = _first_attempt(watcher)
        at(LOOK_INTERVAL_S)
        at(2 * LOOK_INTERVAL_S)

    assert on_file.calls == [path, path, path]
    assert len(_wait_lines(caplog)) == 1


@pytest.mark.parametrize(
    "outcome",
    [ImportOutcome.DATABASE_ERROR, ImportOutcome.UNPACK_FAILED, ImportOutcome.MOVE_FAILED],
)
def test_only_a_lack_of_room_asks_the_room_question_even_when_the_note_has_one(
    waiting_rig: _WaitingRig, outcome: ImportOutcome
) -> None:
    make, disk, workspace = waiting_rig
    disk.free[workspace] = 0  # no room at all: a wait that asked would never be fed

    calls: list[Path] = []

    def on_file(path: Path) -> ImportOutcome:
        calls.append(path)
        note = attempt_note.get()
        note.room = RoomNeeded(workspace, 100, 10)  # whatever the attempt noted
        return outcome if len(calls) == 1 else ImportOutcome.IMPORTED

    watcher, at = make(on_file)
    path = _first_attempt(watcher)

    at(LOOK_INTERVAL_S)

    assert calls == [path, path]
    assert disk.asked == []  # a wait on time only


def test_a_hand_back_that_cannot_open_the_file_keeps_it_waiting(
    waiting_rig: _WaitingRig, monkeypatch: pytest.MonkeyPatch
) -> None:
    make, _, _ = waiting_rig
    on_file = _Outcomes(ImportOutcome.DATABASE_ERROR, ImportOutcome.IMPORTED)
    watcher, at = make(on_file)
    path = _first_attempt(watcher)

    monkeypatch.setattr(file_watcher, "can_open_for_read", lambda p: False)
    at(LOOK_INTERVAL_S)  # handed back, but the file cannot be opened now
    assert on_file.calls == [path]
    monkeypatch.undo()

    at(2 * LOOK_INTERVAL_S)  # it kept waiting: fed again once its look is due
    assert on_file.calls == [path, path]


def test_a_hand_back_whose_file_is_gone_before_it_opens_leaves_nothing_behind(
    waiting_rig: _WaitingRig, monkeypatch: pytest.MonkeyPatch
) -> None:
    make, _, _ = waiting_rig
    on_file = _Outcomes(ImportOutcome.DATABASE_ERROR, ImportOutcome.IMPORTED)
    watcher, at = make(on_file)
    path = _first_attempt(watcher)
    data = path.read_bytes()
    assert path in watcher._left_behind

    def vanished(p: Path) -> bool:
        p.unlink()
        return False

    monkeypatch.setattr(file_watcher, "can_open_for_read", vanished)
    at(LOOK_INTERVAL_S)
    monkeypatch.undo()

    assert on_file.calls == [path]
    assert path not in watcher._left_behind
    assert path not in must(watcher._waiting_work)._entries
    path.write_bytes(data)  # a file at the name again: its event is attempted
    watcher.dispatch(FileModifiedEvent(str(path)))
    _settle(watcher)
    assert on_file.calls == [path, path]


def test_a_hand_back_whose_look_at_the_file_fails_keeps_it_waiting(
    waiting_rig: _WaitingRig, monkeypatch: pytest.MonkeyPatch
) -> None:
    make, _, _ = waiting_rig
    on_file = _Outcomes(ImportOutcome.DATABASE_ERROR, ImportOutcome.IMPORTED)
    watcher, at = make(on_file)
    path = _first_attempt(watcher)
    real_signature = file_watcher.file_signature
    failing = [True]

    def file_signature_once_none(p: Path) -> FileSignature | None:
        # One look that fails (a mount that does not answer for a moment); the file is still there.
        if failing and p == path:
            failing.clear()
            return None
        return real_signature(p)

    monkeypatch.setattr(file_watcher, "file_signature", file_signature_once_none)
    at(LOOK_INTERVAL_S)  # handed back, but its look failed
    assert not failing and os.path.lexists(path)
    assert on_file.calls == [path]
    assert path in must(watcher._waiting_work)._entries

    at(2 * LOOK_INTERVAL_S)  # it kept waiting: fed again once its look is due
    assert on_file.calls == [path, path]


UNREADABLE_LINE = (
    "A file in an import folder cannot be opened for reading by the server, so it was "
    "not imported; it is looked at again when it changes."
)


def test_a_file_the_server_cannot_open_gets_one_line_however_often_it_is_handed_back(
    waiting_rig: _WaitingRig, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    make, _, _ = waiting_rig
    on_file = _Outcomes(ImportOutcome.DATABASE_ERROR)
    watcher, at = make(on_file)
    path = _first_attempt(watcher)

    monkeypatch.setattr(file_watcher, "can_open_for_read", lambda p: False)
    with caplog.at_level(logging.INFO):
        for times in (1, 2, 3):
            at(times * LOOK_INTERVAL_S)  # handed back each time, and it cannot be opened

    assert on_file.calls == [path]
    assert path in must(watcher._waiting_work)._entries
    assert [
        r.getMessage()
        for r in caplog.records
        if r.name == "uvicorn.error" and r.getMessage() == UNREADABLE_LINE
    ] == [UNREADABLE_LINE]


def test_a_late_hand_back_of_an_old_version_leaves_the_newer_wait(waiting_rig: _WaitingRig) -> None:
    make, _, _ = waiting_rig
    on_file = _Outcomes(ImportOutcome.DATABASE_ERROR)
    watcher, _at = make(on_file)
    path = _first_attempt(watcher)
    waiting = must(watcher._waiting_work)
    old = waiting._entries[path].version
    assert isinstance(old, FileSignature)
    path.write_bytes(b"other audio bytes")  # changed, and a newer attempt registered it meanwhile
    newer = file_signature(path)
    waiting.wait(path, newer, (), lambda: None)

    watcher._feed_waiting(path, old)  # the old version's hand-back, late

    assert waiting._entries[path].version == newer


def test_a_hand_back_whose_file_is_gone_forgets_its_left_behind_record(
    waiting_rig: _WaitingRig,
) -> None:
    make, _, _ = waiting_rig
    watcher, _at = make(_Outcomes(ImportOutcome.DATABASE_ERROR))
    waiting = must(watcher._waiting_work)
    path = _file(watcher.import_dir / "album.flac")
    version = must(file_signature(path))
    watcher._left_behind[path] = must(file_identity(path))
    waiting.wait(path, version, (), lambda: None)
    path.unlink()

    watcher._feed_waiting(path, version)

    assert path not in waiting._entries
    assert path not in watcher._left_behind


def test_a_hand_back_whose_file_was_replaced_keeps_its_left_behind_record(
    waiting_rig: _WaitingRig,
) -> None:
    make, _, _ = waiting_rig
    watcher, _at = make(_Outcomes(ImportOutcome.DATABASE_ERROR))
    waiting = must(watcher._waiting_work)
    path = _file(watcher.import_dir / "album.flac")
    version = must(file_signature(path))
    left = watcher._left_behind[path] = must(file_identity(path))
    waiting.wait(path, version, (), lambda: None)
    path.write_bytes(b"other audio bytes")

    watcher._feed_waiting(path, version)

    assert path not in waiting._entries
    assert watcher._left_behind[path] == left


def test_a_delete_event_ends_a_wait_only_when_the_file_is_gone(waiting_rig: _WaitingRig) -> None:
    make, _, _ = waiting_rig
    watcher, _at = make(_Outcomes(ImportOutcome.DATABASE_ERROR))
    waiting = must(watcher._waiting_work)
    path = _file(watcher.import_dir / "album.flac")
    version = must(file_signature(path))
    watcher._left_behind[path] = must(file_identity(path))
    waiting.wait(path, version, (), lambda: None)

    watcher.on_deleted(FileDeletedEvent(str(path)))  # a late event of a file replaced since
    assert waiting._entries[path].version == version

    path.unlink()
    watcher.on_deleted(FileDeletedEvent(str(path)))
    assert path not in waiting._entries


def test_a_delete_event_of_a_gone_file_ends_its_left_behind_record_and_its_wait(
    waiting_rig: _WaitingRig,
) -> None:
    make, _, _ = waiting_rig
    watcher, _at = make(_Outcomes(ImportOutcome.DATABASE_ERROR))
    waiting = must(watcher._waiting_work)
    path = _file(watcher.import_dir / "album.flac")
    version = must(file_signature(path))
    watcher._left_behind[path] = must(file_identity(path))
    waiting.wait(path, version, (), lambda: None)
    path.unlink()

    watcher.on_deleted(FileDeletedEvent(str(path)))

    assert path not in waiting._entries
    assert path not in watcher._left_behind


def test_a_delete_event_of_a_replaced_file_keeps_its_left_behind_record_and_the_newer_wait(
    waiting_rig: _WaitingRig,
) -> None:
    make, _, _ = waiting_rig
    watcher, _at = make(_Outcomes(ImportOutcome.DATABASE_ERROR))
    waiting = must(watcher._waiting_work)
    path = _file(watcher.import_dir / "album.flac")
    left = watcher._left_behind[path] = must(file_identity(path))
    path.write_bytes(b"other audio bytes")
    newer = file_signature(path)
    waiting.wait(path, newer, (), lambda: None)

    watcher.on_deleted(FileDeletedEvent(str(path)))  # the old version's late event

    assert waiting._entries[path].version == newer
    assert watcher._left_behind[path] == left


# The promise of a later try is written only where a wait was registered -----

_DIAGNOSTIC = "Failed to add track to database after move: Artist/Album/song.flac"
_PROMISE = (
    "A file in an import folder of user 7 was not imported now (database_error);"
    " it is tried again later."
)
_SET_ASIDE_PROMISE = (
    "An archive in an import folder of user 7 could not be set aside in .imported (EACCES);"
    " moving it aside is tried again later."
)


def _operator_messages(caplog: pytest.LogCaptureFixture) -> list[str]:
    return [r.getMessage() for r in caplog.records if r.name == "uvicorn.error"]


def _note(*lines: str, promises: Iterable[str] = ()) -> AttemptNote:
    note = AttemptNote()
    for line in lines:
        note.lines.append(line)
    for line in promises:
        note.promise(line)
    return note


def test_no_promise_is_written_where_no_wait_was_registered(
    waiting_rig: _WaitingRig, caplog: pytest.LogCaptureFixture
) -> None:
    make, _, _ = waiting_rig
    watcher, _at = make(_Outcomes(ImportOutcome.DATABASE_ERROR))
    path = _file(
        watcher.import_dir / "song.flac"
    )  # the file was removed, or changed, since the attempt
    note = _note(_DIAGNOSTIC, promises=[_PROMISE])

    with caplog.at_level(logging.INFO):
        watcher._after_attempt(path, ImportOutcome.DATABASE_ERROR, note, None)

    assert _operator_messages(caplog) == [_DIAGNOSTIC]
    assert path not in must(watcher._waiting_work)._entries


def test_the_promise_is_written_once_where_the_wait_was_registered(
    waiting_rig: _WaitingRig, caplog: pytest.LogCaptureFixture
) -> None:
    make, _, _ = waiting_rig
    watcher, _at = make(_Outcomes(ImportOutcome.DATABASE_ERROR))
    path = _file(watcher.import_dir / "song.flac")
    note = _note(_DIAGNOSTIC, promises=[_PROMISE])

    with caplog.at_level(logging.INFO):
        watcher._after_attempt(path, ImportOutcome.DATABASE_ERROR, note, file_signature(path))
        watcher._after_attempt(path, ImportOutcome.DATABASE_ERROR, note, file_signature(path))

    assert _operator_messages(caplog) == [_DIAGNOSTIC, _PROMISE]
    assert path in must(watcher._waiting_work)._entries


def test_the_set_aside_promise_is_not_written_when_the_archive_is_gone(
    waiting_rig: _WaitingRig, caplog: pytest.LogCaptureFixture
) -> None:
    make, _, _ = waiting_rig
    watcher, _at = make(_Outcomes(ImportOutcome.MOVE_FAILED))
    path = (
        watcher.import_dir / "album.zip"
    )  # removed after the refusal: nothing is left to try again
    note = _note(promises=[_SET_ASIDE_PROMISE])

    with caplog.at_level(logging.INFO):
        watcher._after_attempt(path, ImportOutcome.MOVE_FAILED, note, None)

    assert _operator_messages(caplog) == []
    assert path not in must(watcher._waiting_work)._entries


def test_a_file_waiting_for_its_tool_is_logged_once_per_version(
    waiting_rig: _WaitingRig, caplog: pytest.LogCaptureFixture, monkeypatch: pytest.MonkeyPatch
) -> None:
    make, _, workspace = waiting_rig
    monkeypatch.setattr(
        ingestion,
        "does_music_pass_quick_check",
        MagicMock(side_effect=ingestion.ProbeUnavailable("ffprobe timed out")),
    )
    ingestor = ingestion.Ingestor(
        ingestion.IngestorContext(workspace_dir=workspace, organize_function=MagicMock())
    )
    calls = []

    def on_file(path: Path) -> ImportOutcome:
        calls.append(path)
        return ingestor.ingest(path, imported_dir=watcher.import_dir / ".imported")

    watcher, at = make(on_file)

    def import_failed() -> list[logging.LogRecord]:
        return [
            r
            for r in caplog.records
            if r.name == "app.services.ingestion" and r.getMessage().startswith("import failed")
        ]

    def tool_lines() -> list[logging.LogRecord]:
        return [r for r in caplog.records if r.getMessage() == ingestion.TOOL_UNAVAILABLE_LINE]

    with caplog.at_level(logging.INFO):
        path = _first_attempt(watcher, "song.flac")
        at(LOOK_INTERVAL_S)
        assert calls == [path, path]
        assert len(import_failed()) == 1
        assert (
            import_failed()[0].getMessage()
            == "import failed: song.flac of user None (tool_unavailable)"
        )
        assert len(tool_lines()) == 1

        path.write_bytes(b"other audio")  # a new version of the file: its lines once more
        watcher.dispatch(FileModifiedEvent(str(path)))
        _settle(watcher)
        assert calls == [path, path, path]
        assert len(import_failed()) == 2


# The regular look: what it does for a file in each condition ---------------
# (The observer delivers no event here; the look is called directly.)


def test_the_look_leaves_a_file_queued_or_in_flight(waiting_rig: _WaitingRig) -> None:
    make, _, _ = waiting_rig
    on_file = _Outcomes(ImportOutcome.IMPORTED)
    watcher, _at = make(on_file)
    path = _file(watcher.import_dir / "song.flac")
    watcher.dispatch(FileCreatedEvent(str(path)))  # queued, not run yet

    assert watcher.look_again() == 0
    _settle(watcher)
    assert on_file.calls == [path]


def test_the_look_leaves_an_archive_being_unpacked(
    # Reason: reads the driven stand-in executor the rig puts on the watcher
    waiting_rig,  # noqa: ANN001
) -> None:
    make, _, _ = waiting_rig
    found_during_the_unpack = []

    def unpack(path: Path) -> ImportOutcome:
        found_during_the_unpack.append(watcher.look_again())
        return ImportOutcome.FAILS_CHECK

    watcher, _at = make(unpack)
    _first_attempt(watcher, "album.zip")

    assert found_during_the_unpack == [0]
    assert watcher.executor.pending == []


def test_the_look_leaves_an_archive_being_unpacked_by_its_being_in_flight_alone(
    # Reason: reads the driven stand-in executor the rig puts on the watcher
    waiting_rig,  # noqa: ANN001
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    make, _, _ = waiting_rig
    found_during_the_unpack = []
    real_signature = file_watcher.look_signature
    moved = [0]

    def look_signature(path: Path) -> LookSignature | None:  # the change time as the test moves it
        signature = real_signature(path)
        return (
            None
            if signature is None
            else signature._replace(ctime_ns=signature.ctime_ns + moved[0])
        )

    monkeypatch.setattr(file_watcher, "look_signature", look_signature)

    def unpack(path: Path) -> ImportOutcome:
        # Its mode is set again meanwhile (only its change time moves): the look's record
        # no longer matches it.
        recorded = watcher._taken_up[path]
        moved[0] += 1
        assert file_watcher.look_signature(path) != recorded
        found_during_the_unpack.append(watcher.look_again())
        return ImportOutcome.FAILS_CHECK

    watcher, _at = make(unpack)
    _first_attempt(watcher, "album.zip")

    assert found_during_the_unpack == [0]
    assert watcher.executor.pending == []


@pytest.mark.parametrize("left_in_the_folder", [True, False])
def test_a_late_event_for_a_file_the_look_took_up(
    waiting_rig: _WaitingRig, left_in_the_folder: bool
) -> None:
    """While the look's attempt is queued the event is ignored, and after it too: the
    file is gone, or still the one that attempt left in the folder."""
    make, _, _ = waiting_rig
    calls = []

    def on_file(path: Path) -> ImportOutcome:
        calls.append(path)
        if left_in_the_folder:
            return ImportOutcome.FAILS_CHECK
        path.unlink()  # imported and moved away
        return ImportOutcome.IMPORTED

    watcher, _at = make(on_file)
    path = _file(watcher.import_dir / "song.flac")

    assert watcher.look_again() == 1
    watcher.dispatch(FileCreatedEvent(str(path)))  # late, the look's attempt still queued
    _settle(watcher)
    assert calls == [path]  # no second attempt of the same version

    watcher.dispatch(FileCreatedEvent(str(path)))  # later still
    _settle(watcher)
    assert calls == [path]


def test_the_look_leaves_a_file_in_the_waiting_list_to_the_list(waiting_rig: _WaitingRig) -> None:
    make, _, _ = waiting_rig
    on_file = _Outcomes(ImportOutcome.DATABASE_ERROR, ImportOutcome.IMPORTED)
    watcher, at = make(on_file)
    path = _first_attempt(watcher, "song.flac")

    assert watcher.look_again() == 0
    at(LOOK_INTERVAL_S - 1)
    assert on_file.calls == [path]
    at(LOOK_INTERVAL_S)  # the list hands it back at its time
    assert on_file.calls == [path, path]


def test_the_look_leaves_a_file_whose_attempt_ended_tool_unavailable(
    waiting_rig: _WaitingRig,
) -> None:
    make, _, _ = waiting_rig
    on_file = _Outcomes(ImportOutcome.TOOL_UNAVAILABLE)
    watcher, _at = make(on_file)
    path = _first_attempt(watcher, "song.flac")

    assert watcher.look_again() == 0
    _settle(watcher)
    assert on_file.calls == [path]
    assert watcher.waiting_count()[0] == 1  # it still waits for the next start or a change


@pytest.mark.parametrize("outcome", [ImportOutcome.DUPLICATE, ImportOutcome.FAILS_CHECK])
def test_the_look_leaves_a_file_refused_in_this_run_until_it_changes(
    waiting_rig: _WaitingRig, outcome: ImportOutcome
) -> None:
    make, _, _ = waiting_rig
    on_file = _Outcomes(outcome)
    watcher, _at = make(on_file)
    path = _first_attempt(watcher, "song.flac")

    assert watcher.look_again() == 0
    _settle(watcher)
    assert on_file.calls == [path]

    path.write_bytes(b"other audio")  # changed, and no event arrived for it
    assert watcher.look_again() == 1
    _settle(watcher)
    assert on_file.calls == [path, path]


def test_a_file_the_look_finds_waits_the_whole_quiet_window_as_an_event_would(
    waiting_rig: _WaitingRig,
) -> None:
    make, _, _ = waiting_rig
    on_file = _Outcomes(ImportOutcome.IMPORTED)
    watcher, _at = make(on_file)
    path = _file(watcher.import_dir / "song.flac")
    asked = []
    growing = [True]

    def settle(path: Path, *args: object, **kwargs: object) -> FileSignature | None:
        asked.append(kwargs.get("wall_clock", "the age may count"))
        if growing[0]:
            return None  # still being copied
        return file_signature(path)

    with pytest.MonkeyPatch.context() as driven:
        driven.setattr(file_watcher, "wait_until_stable", settle)
        assert watcher.look_again() == 1
        _settle(watcher)
        assert on_file.calls == []  # not taken before the settle step says it is complete

        growing[0] = False
        assert watcher.look_again() == 1
        _settle(watcher)

    assert on_file.calls == [path]
    assert asked == [None, None]  # the event's window: the file's age never shortens it
