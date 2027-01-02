"""The matching helper's child and the pipe private to it.

No process is started: a fake context stands for
``multiprocessing.get_context("spawn")``. Its pipe is an in-memory pair of
linked ends that pickle what they send, as between two processes; its process
records what it was given and never runs its target. The test plays the child
on the child's own copy of its end."""

import logging
import multiprocessing
import pickle
import signal
import sqlite3
import threading
import time
import types
from collections import deque
from collections.abc import Callable, Iterable
from pathlib import Path
from typing import Any, NoReturn

import pytest

from app.services import matching_helper
from app.services.matching_helper import (
    _REAP_WAIT_S,
    MatchingHelper,
    _child_main,
    _ChildFailure,
    _ChildLost,
    _HelperChild,
    _Reply,
    _Request,
)
from app.services.work_pool import MatcherToken
from tests.fake_matching_pool import GATE_WAIT_S
from tests.fingerprint_fixtures import EXPLICIT
from tests.rows import must
from tests.sqlite_helpers import sqlite_error


def _double(x: int) -> int:
    return 2 * x


def _echo(*args: object, **kwds: object) -> tuple[tuple[object, ...], dict[str, object]]:
    return args, kwds


def _raise_operational() -> NoReturn:
    raise sqlite3.OperationalError("disk I/O error at /x")


def _return_unpicklable() -> Callable[[], int]:
    return lambda: 0


class _Pipe:
    """The shared state of one in-memory duplex pipe: one queue per direction."""

    def __init__(self) -> None:
        self.cond = threading.Condition()
        self.queues: tuple[deque[bytes], deque[bytes]] = (
            deque(),
            deque(),
        )  # queues[side]: bytes waiting for that side
        self.broken = False

    def break_(self) -> None:
        with self.cond:
            self.broken = True
            self.cond.notify_all()


class _End:
    """One end of an in-memory duplex pipe, linked to its peer."""

    def __init__(self, pipe: _Pipe, side: int) -> None:
        self._pipe = pipe
        self._side = side
        self.closed = False

    def copy(self) -> "_End":
        """The same end as another process holds it: closing one copy leaves
        the other open."""
        return _End(self._pipe, self._side)

    def pending(self) -> int:
        with self._pipe.cond:
            return len(self._pipe.queues[self._side])

    def send(self, obj: object) -> None:
        if self.closed:
            raise OSError("handle is closed")
        data = pickle.dumps(obj)  # a pickling failure raises before anything is queued
        with self._pipe.cond:
            if self._pipe.broken:
                raise BrokenPipeError("the peer is gone")
            self._pipe.queues[1 - self._side].append(data)
            self._pipe.cond.notify_all()

    # Reason: unpickled data has no type narrower than Any.
    def recv(self) -> Any:  # noqa: ANN401
        if self.closed:
            raise OSError("handle is closed")
        queue = self._pipe.queues[self._side]
        with self._pipe.cond:
            if not self._pipe.cond.wait_for(
                lambda: queue or self._pipe.broken, timeout=GATE_WAIT_S
            ):
                raise AssertionError("nothing came through the pipe")
            if not queue:
                raise EOFError
            data = queue.popleft()
        return pickle.loads(data)

    def close(self) -> None:
        self.closed = True


class _FakeProcess:
    def __init__(
        self,
        ctx: "_FakeContext",
        target: Callable[..., object],
        args: tuple[object, ...],
        name: str,
        daemon: bool,
    ) -> None:
        assert isinstance(args[0], _End)
        self._end = args[0]
        self._ctx = ctx
        self.target = target
        self.args = args
        self.name = name
        self.daemon = daemon
        self.started = False
        self.killed = False
        self.exitcode: int | None = None
        self.join_timeouts: list[float | None] = []
        self.child_end: _End | None = None

    def start(self) -> None:
        if self._ctx.refuse_start:
            raise RuntimeError("the child could not be started")
        self.started = True
        # The child holds its own copy of its end of the pipe.
        self.child_end = self._end.copy()

    @property
    def pid(self) -> int:
        return 4242

    def kill(self) -> None:
        self.killed = True
        if self._ctx.reaped_after_kill:
            self.exitcode = -9
        self._end._pipe.break_()

    def join(self, timeout: float | None = None) -> None:
        self.join_timeouts.append(timeout)


class _FakeContext:
    def __init__(self, *, refuse_start: bool = False, reaped_after_kill: bool = True) -> None:
        self.refuse_start = refuse_start
        self.reaped_after_kill = reaped_after_kill
        self.pipes: list[tuple[_End, _End]] = []
        self.processes: list[_FakeProcess] = []

    def Pipe(self, duplex: bool = True) -> tuple[_End, _End]:
        assert duplex is True
        pipe = _Pipe()
        pair = (_End(pipe, 0), _End(pipe, 1))
        self.pipes.append(pair)
        return pair

    def Process(
        self,
        target: Callable[..., object],
        args: tuple[object, ...],
        name: str,
        daemon: bool,
    ) -> _FakeProcess:
        process = _FakeProcess(self, target, args, name, daemon)
        self.processes.append(process)
        return process


class _ScriptedConnection:
    """The child's end, as ``_child_main`` sees it: ``recv`` returns the listed
    requests, then raises ``EOFError``; ``send`` pickles and records."""

    def __init__(
        self,
        requests: Iterable[_Request],
        events: list[object],
        *,
        send_raises: BaseException | None = None,
    ) -> None:
        self._requests = list(requests)
        self._events = events
        self._send_raises = send_raises
        self.sent: list[tuple[bool, object]] = []
        self.recv_calls = 0

    def recv(self) -> _Request:
        self.recv_calls += 1
        self._events.append("recv")
        if not self._requests:
            raise EOFError
        return self._requests.pop(0)

    def send(self, obj: object) -> None:
        if self._send_raises is not None:
            raise self._send_raises
        self.sent.append(pickle.loads(pickle.dumps(obj)))


def _initializer_recording(events: list[object]) -> Callable[[], None]:
    return lambda: events.append("init")


# --- the child's loop ---------------------------------------------------------


@pytest.fixture
def no_real_signal(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(
        matching_helper,
        "signal",
        types.SimpleNamespace(
            signal=lambda signum, handler: None,
            SIGINT=signal.SIGINT,
            SIGTERM=signal.SIGTERM,
            SIG_IGN=signal.SIG_IGN,
            SIG_DFL=signal.SIG_DFL,
        ),
        raising=False,
    )


@pytest.mark.usefixtures("no_real_signal")
def test_the_child_answers_each_request_in_turn_and_ends_when_the_servers_end_is_gone() -> None:
    events = []
    conn = _ScriptedConnection([(_double, (2,), {}), (_double, (5,), {})], events)

    _child_main(conn, _initializer_recording(events))

    assert conn.sent == [(True, 4), (True, 10)]
    assert events == ["init", "recv", "recv", "recv"]


@pytest.mark.usefixtures("no_real_signal")
def test_an_exception_raised_by_the_call_crosses_as_itself_and_the_child_goes_on() -> None:
    events = []
    conn = _ScriptedConnection([(_raise_operational, (), {}), (_double, (3,), {})], events)

    _child_main(conn, _initializer_recording(events))

    assert len(conn.sent) == 2
    ok, error = conn.sent[0]
    assert ok is False
    assert type(error) is sqlite3.OperationalError
    assert error.args == ("disk I/O error at /x",)
    assert conn.sent[1] == (True, 6)


@pytest.mark.usefixtures("no_real_signal")
def test_an_answer_that_does_not_pickle_crosses_as_its_type_name() -> None:
    events = []
    conn = _ScriptedConnection([(_return_unpicklable, (), {})], events)

    _child_main(conn, _initializer_recording(events))

    assert len(conn.sent) == 1
    ok, failure = conn.sent[0]
    assert ok is False
    assert isinstance(failure, _ChildFailure)
    assert failure.name == "function"


@pytest.mark.usefixtures("no_real_signal")
def test_a_child_whose_server_end_is_broken_ends_without_raising() -> None:
    events = []
    conn = _ScriptedConnection(
        [(_double, (1,), {}), (_double, (2,), {})], events, send_raises=BrokenPipeError()
    )

    _child_main(conn, _initializer_recording(events))

    assert conn.recv_calls == 1


# --- the server's side of one child -------------------------------------------


def _start_child(
    **ctx_options: bool,
) -> tuple[_FakeContext, _HelperChild, Callable[[], None], _End, _End, _FakeProcess]:
    ctx = _FakeContext(**ctx_options)
    initializer = _initializer_recording([])
    child = _HelperChild(ctx, initializer)
    here, there = ctx.pipes[0]
    return ctx, child, initializer, here, there, ctx.processes[0]


def test_a_request_is_answered_through_the_childs_own_pipe() -> None:
    _ctx, child, initializer, here, there, process = _start_child()

    assert process.target is _child_main
    assert process.args[0] is there
    assert process.args[1] is initializer
    assert process.daemon is True
    assert process.started
    assert there.closed
    assert not here.closed
    assert child.pid == 4242

    reply = child.apply_async(_echo, (1,), {"k": 2})
    assert must(process.child_end).recv() == (_echo, (1,), {"k": 2})
    must(process.child_end).send((True, [1]))

    assert reply.get(GATE_WAIT_S) == [1]


def test_a_child_killed_during_a_request_ends_its_exchange_and_the_reply_is_lost() -> None:
    _ctx, child, _initializer, _here, _there, process = _start_child()

    reply = child.apply_async(_double, (1,))
    assert must(process.child_end).recv() == (_double, (1,), {})
    child.kill()

    with pytest.raises(_ChildLost):
        reply.get(GATE_WAIT_S)
    must(child._exchange).join(GATE_WAIT_S)
    assert not must(child._exchange).is_alive()


# Reason: the def line of this 94-character test name cannot fit in 100 columns.
def test_a_child_that_never_answers_times_out_and_its_kill_ends_the_exchange_within_the_join_bound() -> (  # noqa: E501
    None
):
    _ctx, child, _initializer, here, _there, process = _start_child()

    reply = child.apply_async(_double, (1,))
    with pytest.raises(multiprocessing.TimeoutError):
        reply.get(0)
    child.kill()

    assert child.join(_REAP_WAIT_S) is True
    assert process.join_timeouts == [_REAP_WAIT_S]
    assert not must(child._exchange).is_alive()
    assert here.closed


def test_a_request_that_does_not_pickle_is_the_calls_failure_and_the_child_goes_on() -> None:
    _ctx, child, _initializer, _here, _there, process = _start_child()
    unpicklable = lambda: 0  # noqa: E731
    with pytest.raises(Exception) as premise:
        pickle.dumps((_double, (unpicklable,), {}))
    pickling_error = type(premise.value)

    reply = child.apply_async(_double, (unpicklable,))
    with pytest.raises(Exception) as info:
        reply.get(GATE_WAIT_S)
    assert not isinstance(info.value, _ChildLost)
    assert type(info.value) is pickling_error
    assert must(process.child_end).pending() == 0

    reply = child.apply_async(_double, (4,))
    assert must(process.child_end).recv() == (_double, (4,), {})
    must(process.child_end).send((True, 8))
    assert reply.get(GATE_WAIT_S) == 8


def test_the_child_raising_is_the_calls_failure() -> None:
    _ctx, child, _initializer, _here, _there, process = _start_child()

    reply = child.apply_async(_double, (1,))
    must(process.child_end).recv()
    must(process.child_end).send((False, ValueError("x")))

    with pytest.raises(ValueError) as info:
        reply.get(GATE_WAIT_S)
    assert info.value.args == ("x",)


def test_a_join_that_does_not_reap_within_its_bound_returns_false_and_keeps_the_end_open() -> None:
    _ctx, child, _initializer, here, _there, _process = _start_child(reaped_after_kill=False)

    child.kill()

    assert child.join(0.0) is False
    assert not here.closed


def test_a_request_after_the_kill_is_lost_at_once_and_starts_no_thread() -> None:
    _ctx, child, _initializer, _here, _there, process = _start_child()

    child.kill()
    reply = child.apply_async(_double, (1,))

    with pytest.raises(_ChildLost):
        reply.get(0)
    assert child._exchange is None
    assert must(process.child_end).pending() == 0


class _Unstartable(threading.Thread):
    def start(self) -> NoReturn:
        raise RuntimeError("can't start new thread")


def test_a_thread_that_cannot_start_leaves_no_exchange_to_join(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    _ctx, child, _initializer, here, _there, _process = _start_child()
    monkeypatch.setattr(
        matching_helper,
        "threading",
        types.SimpleNamespace(Thread=_Unstartable, Event=threading.Event, Lock=threading.Lock),
    )

    with pytest.raises(RuntimeError, match="can't start new thread"):
        child.apply_async(_double, (1,))
    monkeypatch.undo()

    assert child._exchange is None
    child.kill()
    assert child.join(_REAP_WAIT_S) is True
    assert here.closed


def test_the_servers_end_is_closed_only_after_the_kill() -> None:
    _ctx, child, _initializer, here, _there, process = _start_child()
    reply = child.apply_async(_double, (1,))
    must(process.child_end).recv()
    must(process.child_end).send((True, 2))
    assert reply.get(GATE_WAIT_S) == 2
    must(child._exchange).join(GATE_WAIT_S)
    assert not must(child._exchange).is_alive()
    process.exitcode = 0

    assert child.join(0.0) is True
    assert not here.closed

    child.kill()
    assert child.join(0.0) is True
    assert here.closed


def test_the_child_ignores_the_interrupt_signal(monkeypatch: pytest.MonkeyPatch) -> None:
    events = []
    monkeypatch.setattr(
        matching_helper,
        "signal",
        types.SimpleNamespace(
            signal=lambda signum, handler: events.append(("signal", signum, handler)),
            SIGINT=signal.SIGINT,
            SIGTERM=signal.SIGTERM,
            SIG_IGN=signal.SIG_IGN,
            SIG_DFL=signal.SIG_DFL,
        ),
        raising=False,
    )
    conn = _ScriptedConnection([], events)

    _child_main(conn, _initializer_recording(events))

    assert events == [("signal", signal.SIGINT, signal.SIG_IGN), "init", "recv"]
    assert not [event for event in events if event[:2] == ("signal", signal.SIGTERM)]


def test_a_failed_start_closes_both_ends() -> None:
    ctx = _FakeContext(refuse_start=True)

    with pytest.raises(RuntimeError):
        _HelperChild(ctx, _initializer_recording([]))

    here, there = ctx.pipes[0]
    assert here.closed
    assert there.closed


def test_match_raises_a_busy_database_as_it_is_and_any_other_child_error_as_unavailable(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    errors = [
        sqlite_error("database is locked"),
        sqlite3.OperationalError("disk I/O error"),
    ]

    class _Answers:
        def apply_async(self, *_: object) -> _Reply[object]:
            reply: _Reply[object] = _Reply()
            reply._set("raised", errors.pop(0))
            return reply

    token = MatcherToken()
    helper = MatchingHelper(database_path=tmp_path / "x.db", token=token)
    monkeypatch.setattr(helper, "_ready_child", lambda: (_Answers(), time.monotonic() + 10))
    request = {
        "owner_id": 1,
        "subject_print": None,
        "params": EXPLICIT,
        "exclude": frozenset(),
        "staged": None,
    }

    assert token.try_take()
    try:
        with caplog.at_level(logging.WARNING):
            with pytest.raises(sqlite3.OperationalError, match="database is locked"):
                helper.match(**request)
            assert caplog.records == []
            with pytest.raises(matching_helper.MatchingUnavailable):
                helper.match(**request)
    finally:
        token.release()
