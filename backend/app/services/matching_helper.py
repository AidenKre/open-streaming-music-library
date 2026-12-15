"""The helper process that compares audio fingerprints.

The comparison loops hold the interpreter lock for as long as they run, which
delays a stream's first byte; in a process of their own they do not. The
server starts one helper at start-up and ends it at teardown.

A pipe and one child of its own, because a pool's shared queue lock hangs
terminate/join when a child dies holding it, and a ProcessPoolExecutor cannot
stop a running call. A request that runs past its time, or a child that dies,
is one kill and one new child. The one module that imports ``multiprocessing``.
"""

import logging
import multiprocessing
import os
import signal
import threading
import time
from collections.abc import Callable, Iterable, Mapping
from multiprocessing.context import SpawnContext
from typing import Any, Protocol

from app.core.invariant import not_none
from app.core.operator_log import operator_logger
from app.core.sqlite_busy import is_sqlite_busy
from app.services import duplicate_detection
from app.services.audio_identity import FingerprintIdentity
from app.services.duplicate_detection import DuplicateMatch, MatcherParams
from app.services.work_pool import MatcherToken

log = logging.getLogger(__name__)

MATCH_REQUEST_TIMEOUT_S = 30.0
HELPER_START_TIMEOUT_S = 30.0

# After a failed start, a time-out or a dead child, requests fail at once for
# a pause that doubles from the first to the cap; the first answer ends it.
MATCH_PAUSE_FIRST_S = 60.0
MATCH_PAUSE_MAX_S = 300.0

# How often a wait on the child looks whether the helper was closed or the
# child is no longer alive.
_DEATH_CHECK_S = 0.1

# How much lower than the server's own priority the child runs at.
_CHILD_NICENESS_STEP = 10

_NOT_STARTED_WARNING = (
    "the matching helper did not start; possible duplicates are not being matched"
)

_STOPPED_ANSWERING_WARNING = (
    "the matching helper did not answer in time; possible duplicates are not being matched "
    "until it answers again"
)
_ANSWERS_AGAIN_INFO = "the matching helper answers again; possible duplicates are being matched"


class MatchingUnavailable(Exception):
    """A request to the helper failed, timed out or the helper is not running.
    Retryable."""


def _initialize_child() -> None:
    """Runs once in the child: lowers its priority and nothing else."""
    os.nice(_CHILD_NICENESS_STEP)


def _ping_child() -> tuple[int, int]:
    """Answers from the child: its process id and its niceness."""
    return os.getpid(), os.nice(0)


# How long a rebuild or a stop waits for a killed child to be reaped. A
# SIGKILL ends a dead, blocked or stopped child alike; a child not reaped by
# then is looked at again at the next rebuild or stop.
_REAP_WAIT_S = 2.0


class _ChildFailure(Exception):
    """An outcome of the child (an answer or an exception) that does not
    cross the pipe: only its type's name crosses."""

    def __init__(self, name: str) -> None:
        super().__init__(name)
        self.name = name


_Request = tuple[Callable[..., object], tuple[object, ...], dict[str, object]]


class _ChildEnd(Protocol):
    def recv(self) -> _Request: ...

    def send(self, obj: object, /) -> None: ...


class _ServerEnd(Protocol):
    def recv(self) -> tuple[bool, object]: ...

    def send(self, obj: object, /) -> None: ...

    def close(self) -> None: ...


class _Process(Protocol):
    @property
    def pid(self) -> int | None: ...

    @property
    def exitcode(self) -> int | None: ...

    def start(self) -> None: ...

    def kill(self) -> None: ...

    def join(self, timeout: float | None = None) -> None: ...


class _Context(Protocol):
    def Pipe(self, duplex: bool = True) -> tuple[_ServerEnd, _ServerEnd]: ...

    def Process(
        self, target: Callable[..., object], args: tuple[object, ...], name: str, daemon: bool
    ) -> _Process: ...


class _ChildLost(Exception):
    """The pipe to the child broke: the child is gone."""


def _child_main(conn: _ChildEnd, initializer: Callable[[], object]) -> None:
    # The server ends this child: a kill, or the end of its pipe. A Ctrl-C at
    # the operator's terminal reaches the whole process group; it must not end
    # the child first with a traceback. SIGTERM keeps its default: the
    # interpreter's exit handler ends a child the server never closed with
    # SIGTERM and then waits for it without a bound.
    signal.signal(signal.SIGINT, signal.SIG_IGN)
    initializer()
    while True:
        try:
            request = conn.recv()
        except (EOFError, OSError):
            return
        # Reason: A request read whole that fails to unpickle is answered as a failure, never fatal
        # to the child.
        except Exception as e:  # noqa: BLE001
            outcome = (False, _ChildFailure(type(e).__name__))
        else:
            func, args, kwds = request
            try:
                outcome = (True, func(*args, **kwds))
            # Reason: Any error of the requested call is sent back to the server as its answer.
            except Exception as e:  # noqa: BLE001
                outcome = (False, e)
        try:
            conn.send(outcome)
        except OSError:
            return
        # Reason: An answer that fails to pickle writes no byte; a stand-in failure is sent.
        except Exception:  # noqa: BLE001
            # Pickled before any byte is written: nothing half-sent is left.
            try:
                conn.send((False, _ChildFailure(type(outcome[1]).__name__)))
            except OSError:
                return


class _Reply[T]:
    """The outcome of one request, set once by its exchange thread."""

    def __init__(self) -> None:
        self._done = threading.Event()
        self._outcome: tuple[str, Any] | None = None

    def _set(self, kind: str, value: object) -> None:
        self._outcome = (kind, value)
        self._done.set()

    def get(self, timeout: float) -> T:
        """The answer; the exception the call raised; ``_ChildLost`` when the
        pipe broke; ``multiprocessing.TimeoutError`` when nothing came within
        ``timeout``."""
        if not self._done.wait(timeout):
            raise multiprocessing.TimeoutError
        kind, value = not_none(self._outcome, "the outcome")
        if kind == "answer":
            return value
        if kind == "lost":
            raise _ChildLost() from value
        raise value


class _HelperChild:
    """One spawned child and the server's end of a pipe private to it.
    Nothing is shared with any other process, so a child that dies, is killed
    or is stopped holds nothing of the server's. One request at a time (the
    caller holds the matcher token); each is sent and its answer read on a
    daemon thread of its own, so a send to a stopped child or an answer cut
    off half-way never holds the caller, who waits on the reply in slices.
    A SIGKILL of the child ends that thread with an end of file or a broken
    pipe. After ``kill()`` no request is sent: its reply is lost at once."""

    def __init__(self, ctx: SpawnContext | _Context, initializer: Callable[[], object]) -> None:
        self.initializer = initializer
        here, there = ctx.Pipe(duplex=True)
        self._conn = here
        self._exchange = None
        self._lock = threading.Lock()
        self._killed = False
        self._process = ctx.Process(
            target=_child_main, args=(there, initializer), name="matching-helper", daemon=True
        )
        try:
            self._process.start()
        except BaseException:
            here.close()
            raise
        finally:
            # The child has its own copy: a dead child is an end of file here.
            there.close()
        self.pid = self._process.pid

    @property
    def exitcode(self) -> int | None:
        return self._process.exitcode

    def apply_async[T](
        self,
        func: Callable[..., T],
        args: Iterable[object] = (),
        kwds: Mapping[str, object] | None = None,
    ) -> _Reply[T]:
        reply: _Reply[T] = _Reply()
        with self._lock:
            if self._killed:
                reply._set("lost", OSError("the child was killed"))
                return reply
            thread = threading.Thread(
                target=self._exchange_one,
                args=((func, tuple(args), dict(kwds or {})), reply),
                name="matching-helper-exchange",
                daemon=True,
            )
            thread.start()
            self._exchange = thread
        return reply

    def _exchange_one(self, request: _Request, reply: _Reply[object]) -> None:
        try:
            self._conn.send(request)
        except OSError as e:  # the child is gone
            reply._set("lost", e)
            return
        # Reason: A request that does not pickle writes nothing and the child goes on.
        except Exception as e:  # noqa: BLE001
            reply._set("raised", e)
            return
        try:
            ok, value = self._conn.recv()
        except (EOFError, OSError) as e:
            reply._set("lost", e)
            return
        # Reason: An answer read whole that fails to unpickle is raised to the caller; the child
        # goes on.
        except Exception as e:  # noqa: BLE001
            reply._set("raised", e)
            return
        reply._set("answer" if ok else "raised", value)

    def kill(self) -> None:
        """SIGKILL: ends a dead, blocked or stopped child alike."""
        with self._lock:
            self._killed = True
        self._process.kill()

    def join(self, timeout: float) -> bool:
        """Waits at most ``timeout`` in all for the child, then its exchange
        thread, to end; True once the child is reaped. The server's end of the
        pipe is closed only once the child is reaped, the exchange thread (if
        any) has ended and the child was killed, so no later request can start
        a thread on a closed pipe."""
        deadline = time.monotonic() + timeout
        self._process.join(timeout)
        with self._lock:
            exchange = self._exchange
            killed = self._killed
        if exchange is not None:
            exchange.join(max(0.0, deadline - time.monotonic()))
        reaped = self._process.exitcode is not None
        if reaped and killed and (exchange is None or not exchange.is_alive()):
            self._conn.close()
        return reaped


class MatchingHelper:
    def __init__(
        self,
        *,
        database_path: str | os.PathLike,
        timeout_s: float = MATCH_REQUEST_TIMEOUT_S,
        token: MatcherToken,
    ) -> None:
        self._file = os.fspath(database_path)
        self.timeout_s = timeout_s
        self._token = token
        self._child = None
        # Children killed but not yet reaped, under the lock.
        self._unreaped = []
        self._closed = False
        # True from the first failure of a run of failures to the first answer after it,
        # so the operator reads one line per outage.
        self._failing = False
        # The pause of the current run of failures (None: no run) and its end
        # on the module's clock (None: not paused), both under the lock.
        self._pause_s = None
        self._paused_until = None
        self._lock = threading.Lock()

    def _build_child(self) -> _HelperChild:
        return _HelperChild(multiprocessing.get_context("spawn"), _initialize_child)

    def _wait_for[T](self, child: _HelperChild, result: _Reply[T], timeout_s: float) -> T:
        """The answer of ``result``, waited for in short slices: the wait ends
        with ``MatchingUnavailable`` within one slice of a ``close()``, of the
        death of the child it was sent to, or of its pipe breaking, and after
        ``timeout_s``."""
        deadline = time.monotonic() + timeout_s
        while True:
            remaining = deadline - time.monotonic()
            try:
                return result.get(timeout=max(0.0, min(remaining, _DEATH_CHECK_S)))
            except _ChildLost as e:
                raise MatchingUnavailable(
                    "the matching helper is not running"
                    if self._closed
                    else "the matching helper stopped"
                ) from e
            except multiprocessing.TimeoutError as e:
                if self._closed:
                    raise MatchingUnavailable("the matching helper is not running") from e
                if child.exitcode is not None:
                    raise MatchingUnavailable("the matching helper stopped") from e
                if remaining <= _DEATH_CHECK_S:
                    raise MatchingUnavailable("the matching helper did not answer in time") from e

    def match(
        self,
        *,
        owner_id: int,
        subject_print: FingerprintIdentity,
        params: MatcherParams,
        exclude: frozenset[str],
        staged: str | None,
        include_waiting: bool = True,
    ) -> list[DuplicateMatch]:
        """The fingerprint matches of ``subject_print`` among the owner's library
        and, with ``include_waiting``, waiting prints, compared in the child.
        The caller holds the matcher token, so the child never has a second
        request queued behind this one and the time-out counts this request's
        run alone. The child's busy database error is raised as it is; every
        other failure is ``MatchingUnavailable``."""
        # The token does not record which thread holds it: this catches a
        # caller that took no token at all, not one that relies on another
        # thread's token.
        if not self._token.held:
            raise RuntimeError("the matcher token is not held")
        child, deadline = self._ready_child()
        try:
            request = child.apply_async(
                duplicate_detection.fingerprint_matches,
                (self._file, owner_id, subject_print, params, exclude, staged),
                {"include_waiting": include_waiting},
            )
        except RuntimeError as e:  # no thread could be started
            raise MatchingUnavailable("the matching helper request failed") from e
        try:
            answer = self._wait_for(child, request, deadline - time.monotonic())
            self._note_answer()
            return answer
        except MatchingUnavailable:
            self._note_not_answering()
            if not self._closed:
                self._enter_pause()
                # The caller still holds the token, so the rebuild happens under it.
                self._rebuild(child)
            raise
        except Exception as e:
            # A busy database is the caller's retry, not a failed request.
            if is_sqlite_busy(e):
                raise
            # Raised by the child, which is still alive: no rebuild. Its type
            # only, since a database error's text may hold a path.
            log.warning(
                "matching helper request failed: %s",
                e.name if isinstance(e, _ChildFailure) else type(e).__name__,
            )
            raise MatchingUnavailable("the matching helper request failed") from e

    def _ready_child(self) -> tuple[_HelperChild, float]:
        """The child to send a request to and the request's deadline; raises
        ``MatchingUnavailable`` while paused or when no child can be started in time."""
        with self._lock:
            if self._paused_until is not None and time.monotonic() < self._paused_until:
                raise MatchingUnavailable("the matching helper is paused after a failure")
        # One deadline for the whole request: a start's ping and the request
        # share it, so a request never runs past its time-out.
        deadline = time.monotonic() + self.timeout_s
        child = self._child
        if child is None:
            # Down since start-up or since a refused rebuild: one start, under
            # the token, so a second child is never started beside the first.
            child = self._try_start(deadline - time.monotonic())
            if child is None:
                self._enter_pause()
                self._note_not_answering()
                raise MatchingUnavailable("the matching helper is not running")
            # A start that used up the request's time leaves a healthy child:
            # the request is not sent, so nothing is left running in it and
            # it is not killed.
            if deadline - time.monotonic() <= _DEATH_CHECK_S:
                self._note_not_answering()
                raise MatchingUnavailable("the matching helper did not answer in time")
        return child, deadline

    def _note_not_answering(self) -> None:
        """A request ended without an answer: the first of a run writes the one
        operator line. Nothing is written once the helper is closed."""
        with self._lock:
            if self._closed or self._failing:
                return
            self._failing = True
        operator_logger.warning(_STOPPED_ANSWERING_WARNING)

    def _note_answer(self) -> None:
        """A request was answered: the first one after a run of failures writes
        the one line that says matching is back."""
        with self._lock:
            self._pause_s = None
            self._paused_until = None
            if self._closed or not self._failing:
                return
            self._failing = False
        operator_logger.info(_ANSWERS_AGAIN_INFO)

    def _enter_pause(self) -> None:
        """A try failed: requests fail at once from now for a pause, twice the
        last one of this run, at most ``MATCH_PAUSE_MAX_S``. None after a close."""
        with self._lock:
            if self._closed:
                return
            if self._pause_s is None:
                self._pause_s = MATCH_PAUSE_FIRST_S
            else:
                self._pause_s = min(self._pause_s * 2, MATCH_PAUSE_MAX_S)
            self._paused_until = time.monotonic() + self._pause_s

    def _rebuild(self, child: _HelperChild) -> None:
        """Kills ``child`` and waits a bounded time for it to end, then builds a
        new child once: never two children comparing side by side."""
        self._abandon(child)
        with self._lock:
            if not self._closed and self._child is None:
                try:
                    self._child = self._build_child()
                # Reason: A failed rebuild leaves no child; the first request after a pause tries
                # one start.
                except Exception as e:  # noqa: BLE001
                    log.warning("matching helper rebuild failed: %s", type(e).__name__)

    def _try_start(self, timeout_s: float) -> _HelperChild | None:
        """Builds the child and waits for one ping: the child, or None (with no
        child left behind) when it cannot be built or does not answer within
        ``timeout_s``."""
        with self._lock:
            if self._closed:
                return None
            if self._child is None:
                try:
                    self._child = self._build_child()
                # Reason: A child that cannot be built for any reason means no helper for now.
                except Exception as e:  # noqa: BLE001
                    log.warning("matching helper start failed: %s", type(e).__name__)
                    return None
            child = self._child
        try:
            self._wait_for(child, child.apply_async(_ping_child), timeout_s)
        # Reason: A child that does not answer the ping for any reason is abandoned.
        except Exception:  # noqa: BLE001
            self._abandon(child)
            return None
        return child

    def start(self) -> bool:
        """Builds the child and waits for one ping. False (after the one warning)
        when it does not answer within ``HELPER_START_TIMEOUT_S``."""
        if self._closed:
            return False
        if self._try_start(HELPER_START_TIMEOUT_S) is None:
            self._enter_pause()
            # Its own warning is the only line for a helper that never started.
            with self._lock:
                self._failing = True
            operator_logger.warning(_NOT_STARTED_WARNING)
            return False
        return True

    def _abandon(self, child: _HelperChild | None) -> None:
        """Ends ``child`` when this call is the one that takes it off the
        helper: a SIGKILL, then a wait of at most ``_REAP_WAIT_S``, never
        longer, whether the child is dead, killed or stopped. A child not
        reaped by then, and any kept from before, is looked at again without
        waiting at the next abandon or close."""
        with self._lock:
            mine = child is not None and self._child is child
            if mine:
                self._child = None
            kept, self._unreaped = self._unreaped, []
        still = [old for old in kept if not self._reap(old, 0.0)]
        if mine and child is not None:
            try:
                child.kill()
            # Reason: The child may already be gone; the reap below decides what is kept.
            except Exception as e:  # noqa: BLE001
                log.warning("matching helper kill failed: %s", type(e).__name__)
            if not self._reap(child, _REAP_WAIT_S):
                log.warning(
                    "matching helper child did not end within %.0f s of its kill", _REAP_WAIT_S
                )
                still.append(child)
        if still:
            with self._lock:
                self._unreaped.extend(still)

    @staticmethod
    def _reap(child: _HelperChild, timeout_s: float) -> bool:
        try:
            return child.join(timeout_s)
        # Reason: A failed join for any reason counts as a child not yet ended.
        except Exception as e:  # noqa: BLE001
            log.warning("matching helper join failed: %s", type(e).__name__)
            return False

    def close(self) -> None:
        """Ends the child: a SIGKILL and a wait of at most ``_REAP_WAIT_S``.
        Safe to call again. The closed mark is set first, so a wait on the
        child ends within one slice."""
        with self._lock:
            self._closed = True
            child = self._child
        self._abandon(child)
