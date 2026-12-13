"""A scripted stand-in for the child process of the matching helper.

``MatchingHelper._build_child`` runs as in the server: it asks
``_HelperChild(multiprocessing.get_context("spawn"), _initialize_child)``.
``FakeMatchingPoolFactory.install`` replaces the helper module's names
``multiprocessing``, ``_HelperChild``, ``time`` and ``os``, so that the call
builds a ``FakeHelperChild`` of one ``FakeChild``, the helper's waits read
a ``ManualClock``, and what the child would run (the initializer, the ping, the
finder) runs in the calling thread as that child: ``os.nice`` and ``os.getpid``
answer for the child, from a fixed starting niceness.

Nothing of the helper's own logic is here. A call crosses the boundary as it
would between two processes (the callable, its arguments, its answer and its
exception each go through ``pickle``), and each wait on it says what the test
scripted: an answer, an answer once the clock reaches a time, no answer (the
wait runs out its time on the clock), or a gate that holds the wait until the
test lets it go. A child ends only when the test kills it or the helper
kills it, and is reaped only by a ``join``, which must have a bound. A wait on
a call to an ended child raises ``_ChildLost`` at once, as the real child's
pipe does.
"""

import multiprocessing
import os
import pickle
import signal
import threading
import types
from collections.abc import Callable, Iterable, Mapping
from dataclasses import dataclass, field
from types import SimpleNamespace
from typing import Any

import pytest

from tests.manual_clock import ManualClock

# How long a gate waits for the test to let it go: a bound for a broken test,
# not a signal any test waits on.
GATE_WAIT_S = 10.0

# The niceness every fake child starts from.
STARTING_NICENESS = 0

_FIRST_PID = 70000

_running = threading.local()


class UnboundedJoin(BaseException):
    """A join without a bound: a ``BaseException``, so that no ``except
    Exception`` of the helper can swallow it."""


class NoAnswer:
    """The call is never answered: each wait on it runs out its time."""


@dataclass
class AnswerAt:
    """The call is answered once the clock has reached ``at``; a wait that ends
    before then moves the clock to its end and times out."""

    at: float


@dataclass
class Gate:
    """The first wait on the call sets ``entered`` and holds until ``release``
    is set; the call then goes on as ``then`` says."""

    then: Any = field(default_factory=NoAnswer)
    entered: threading.Event = field(default_factory=threading.Event)
    release: threading.Event = field(default_factory=threading.Event)


@dataclass
class FakeChild:
    pid: int
    niceness: int = STARTING_NICENESS
    nice_steps: list = field(default_factory=list)
    exitcode: int | None = None
    outstanding: int = 0
    kills: list = field(default_factory=list)
    joins: list = field(default_factory=list)
    # A child the operating system never reports as ended after its kill (a
    # stopped child, say): every join on it runs out its bound.
    never_reaped: bool = False
    reaped: bool = False
    # A child whose death the pipe does not show (its end held open by another
    # process): a wait on its call times out per slice, as on a living child.
    silent_death: bool = False

    def kill(self) -> None:
        """Ends the child as a SIGKILL would; the helper does not notice."""
        if self.exitcode is None:
            self.exitcode = -signal.SIGKILL


@dataclass
class FakeCall:
    """One request sent to a child: what crossed the boundary, how many calls
    the child still had outstanding at the send, and each wait's time-out."""

    child: FakeChild
    func: Any
    args: tuple
    kwds: dict
    sent_at: float
    outstanding_at_send: int
    budgets: list = field(default_factory=list)
    failure: BaseException | None = None

    @property
    def waited(self) -> float:
        return sum(self.budgets)


class _ChildOs:
    """The helper module's ``os``: answers ``nice`` and ``getpid`` for the fake
    child whose call runs in this thread, everything else as ``os``."""

    def __getattr__(self, name: str) -> object:
        return getattr(os, name)

    def nice(self, increment: int) -> int:
        child = getattr(_running, "child", None)
        if child is None:
            return os.nice(increment)
        if increment:
            child.nice_steps.append(increment)
        child.niceness += increment
        return child.niceness

    def getpid(self) -> int:
        child = getattr(_running, "child", None)
        return os.getpid() if child is None else child.pid


def _in_child(
    child: FakeChild,
    func: Callable[..., object],
    args: Iterable[object],
    kwds: Mapping[str, object],
) -> object:
    _running.child = child
    try:
        return func(*args, **kwds)
    finally:
        _running.child = None


class FakeAsyncResult:
    # Reason: the typed factory exposes optional fields this fake reads without checks
    def __init__(self, factory, call: FakeCall, outcome: object) -> None:  # noqa: ANN001
        self._factory = factory
        self._call = call
        self._outcome = NoAnswer() if call.child.exitcode is not None else outcome
        self._answer = None

    def get(self, timeout: float | None = None) -> object:
        call, clock = self._call, self._factory.clock
        call.budgets.append(timeout)
        if self._answer is not None:
            return self._delivered()
        outcome = self._outcome
        if isinstance(outcome, Gate):
            outcome.entered.set()
            if not outcome.release.wait(GATE_WAIT_S):
                raise AssertionError("the test never let the gate go")
            outcome = self._outcome = outcome.then
        if call.child.exitcode is not None and not call.child.silent_death:
            raise self._factory.module._ChildLost()
        if call.child.exitcode is not None or isinstance(outcome, NoAnswer):
            clock.advance(timeout)
            raise multiprocessing.TimeoutError
        if isinstance(outcome, AnswerAt):
            if clock.now + timeout < outcome.at:
                clock.advance(timeout)
                raise multiprocessing.TimeoutError
            clock.advance(max(0.0, outcome.at - clock.now))
        self._answer = self._run()
        call.child.outstanding -= 1
        return self._delivered()

    def _run(self) -> tuple[bool, Any]:
        call = self._call
        if call.failure is not None:
            return (False, call.failure)
        try:
            value = _in_child(call.child, call.func, call.args, call.kwds)
        # Reason: like the real pool, any failure becomes the answer
        except Exception as e:  # noqa: BLE001
            return (False, pickle.loads(pickle.dumps(e)))
        return (True, pickle.loads(pickle.dumps(value)))

    def _delivered(self) -> object:
        ok, value = self._answer
        if ok:
            return value
        raise value


class FakeHelperChild:
    """Stands for ``_HelperChild``: one child and the pipe to it."""

    def __init__(
        self,
        factory: "FakeMatchingPoolFactory",
        *,
        initializer: Callable[[], object] | None,
        child: FakeChild,
    ) -> None:
        self._factory = factory
        self.initializer = initializer
        self.child = child
        self.pid = child.pid
        self.calls: list[FakeCall] = []
        if initializer is not None:
            # A spawned child receives its initializer pickled.
            _in_child(child, pickle.loads(pickle.dumps(initializer)), (), {})

    @property
    def exitcode(self) -> int | None:
        return self.child.exitcode

    @property
    def killed(self) -> bool:
        return bool(self.child.kills)

    def apply_async(
        self,
        func: Callable[..., object],
        args: Iterable[object] = (),
        kwds: Mapping[str, object] | None = None,
    ) -> FakeAsyncResult:
        factory, child = self._factory, self.child
        call = FakeCall(
            child, func, tuple(args), dict(kwds or {}), factory.clock.now, child.outstanding
        )
        # The exchange thread pickles the call; a failure there is the
        # call's answer, as in the helper.
        try:
            call.func, call.args, call.kwds = pickle.loads(
                pickle.dumps((func, call.args, call.kwds))
            )
        # Reason: as in the helper, an unpicklable request becomes the answer, raised from get
        except Exception as e:  # noqa: BLE001
            call.failure = e
        child.outstanding += 1
        self.calls.append(call)
        factory.calls.append(call)
        outcome = factory.respond(call) if factory.respond is not None else None
        return FakeAsyncResult(factory, call, outcome)

    def kill(self) -> None:
        self.child.kills.append(self._factory.clock.now)
        if self.child.exitcode is None:
            self.child.exitcode = -signal.SIGKILL
        self._factory.log.append(("kill", self.child.pid))

    def join(self, timeout: float | None) -> bool:
        if timeout is None:
            raise UnboundedJoin("a join without a bound")
        self.child.joins.append((self._factory.clock.now, timeout))
        self._factory.log.append(("join", self.child.pid))
        if self.child.never_reaped:
            self._factory.clock.advance(timeout)
            return False
        self.child.reaped = True
        return True


class FakeMatchingPoolFactory:
    """Stands for ``multiprocessing`` in the helper module: one per test.

    - ``respond(call)``: what a sent call does (``None``: answered at once).
    - ``refuse``: an exception each build raises instead of building.
    - ``before_build()``: runs at each build, before the refusal or the child.
    - ``build_cost_s``: clock time each build takes (the child's start).
    """

    def __init__(self, clock: ManualClock | None = None, *, build_cost_s: float = 0.0) -> None:
        self.clock = clock if clock is not None else ManualClock()
        self.build_cost_s = build_cost_s
        self.respond: Callable[[FakeCall], Any] | None = None
        self.refuse: BaseException | None = None
        self.before_build: Callable[[], None] | None = None
        self.contexts: list[str] = []
        self.attempts: list[int] = []
        self.pools: list[FakeHelperChild] = []
        self.calls: list[FakeCall] = []
        self.log: list[tuple[str, int]] = []
        self.gates: list[Gate] = []
        self.TimeoutError = multiprocessing.TimeoutError
        self.module = None

    def install(
        self, monkeypatch: pytest.MonkeyPatch, module: types.ModuleType
    ) -> "FakeMatchingPoolFactory":
        self.module = module
        monkeypatch.setattr(module, "multiprocessing", self)
        monkeypatch.setattr(module, "_HelperChild", self._child)
        monkeypatch.setattr(module, "time", types.SimpleNamespace(monotonic=self.clock.monotonic))
        monkeypatch.setattr(module, "os", _ChildOs())
        return self

    def gate(self, then: object = None) -> Gate:
        """A gate the fixture's teardown lets go, so no wait outlives its test."""
        gate = Gate() if then is None else Gate(then=then)
        self.gates.append(gate)
        return gate

    def release_gates(self) -> None:
        for gate in self.gates:
            gate.release.set()

    def get_context(self, method: str) -> SimpleNamespace:
        self.contexts.append(method)
        return types.SimpleNamespace()

    def _child(
        self, ctx: SimpleNamespace, initializer: Callable[[], object] | None
    ) -> FakeHelperChild:
        self.attempts.append(len(self.unreaped()))
        if self.before_build is not None:
            self.before_build()
        if self.refuse is not None:
            raise self.refuse
        self.clock.advance(self.build_cost_s)
        child = FakeChild(pid=_FIRST_PID + len(self.pools))
        built = FakeHelperChild(self, initializer=initializer, child=child)
        self.pools.append(built)
        self.log.append(("build", child.pid))
        return built

    def children(self) -> list[FakeChild]:
        return [pool.child for pool in self.pools]

    def running(self) -> list[FakeChild]:
        """The children that have not ended."""
        return [child for child in self.children() if child.exitcode is None]

    def unreaped(self) -> list[FakeChild]:
        """The children no ``join`` has reaped, ended or not."""
        return [child for child in self.children() if not child.reaped]

    def calls_of(self, func: Callable[..., object]) -> list[FakeCall]:
        return [call for call in self.calls if call.func is func]
