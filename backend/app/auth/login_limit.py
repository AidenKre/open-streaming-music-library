"""How often one caller may try a password. Held in memory only: a restart
forgets every attempt.

A caller is a network address, never a username, so nobody can lock another
person out of a name, and known and unknown names count alike.
"""

import ipaddress
import math
import threading
import time
from collections import OrderedDict, deque
from collections.abc import Callable, Iterator, Sequence
from contextlib import contextmanager

from fastapi import Request

# A person who mistypes several times stays far below this; a script does not.
MAX_ATTEMPTS = 20
WINDOW_SECONDS = 300
# Beyond this many callers, the one unheard from longest is forgotten.
MAX_CALLERS = 10_000
# An IPv6 address with a zone fits; the web server passes a header's text on unchecked.
MAX_CALLER_LENGTH = 64


class TooManyAttempts(Exception):
    def __init__(self, retry_after_s: int) -> None:
        super().__init__("too many sign-in attempts")
        self.retry_after_s = retry_after_s


class LoginLimit:
    def __init__(self, clock: Callable[[], float]) -> None:
        self._clock = clock
        self._lock = threading.Lock()
        # Ordered by when each caller last asked, the longest ago first.
        self._callers: OrderedDict[str, deque[float]] = OrderedDict()

    @contextmanager
    def attempt(self, caller: str, *, counts: Callable[[Exception | None], bool]) -> Iterator[None]:
        """Raise :class:`TooManyAttempts` if ``caller`` is over the limit, else
        count the attempt while the block runs, so that requests sent at once
        cannot all pass. ``counts`` is then given what the block raised (None on
        success) and says whether the attempt stays counted."""
        asked_at = self._take(caller)
        failure = None
        try:
            yield
        except Exception as exc:
            failure = exc
            raise
        finally:
            if not counts(failure):
                self._give_back(caller, asked_at)

    def __len__(self) -> int:
        with self._lock:
            return len(self._callers)

    def _take(self, caller: str) -> float:
        with self._lock:
            now = self._clock()
            expired = now - WINDOW_SECONDS
            self._forget_quiet_callers(expired)
            attempts = self._callers.setdefault(caller, deque())
            self._callers.move_to_end(caller)
            while attempts and attempts[0] <= expired:
                attempts.popleft()
            if len(attempts) >= MAX_ATTEMPTS:
                raise TooManyAttempts(math.ceil(attempts[0] - expired))
            attempts.append(now)
            if len(self._callers) > MAX_CALLERS:
                self._callers.popitem(last=False)
            return now

    def _forget_quiet_callers(self, expired: float) -> None:
        while self._callers:
            caller, attempts = next(iter(self._callers.items()))
            if attempts and attempts[-1] > expired:
                return
            del self._callers[caller]

    def _give_back(self, caller: str, asked_at: float) -> None:
        with self._lock:
            attempts = self._callers.get(caller)
            if attempts is None or asked_at not in attempts:
                return
            attempts.remove(asked_at)
            if not attempts:
                del self._callers[caller]


def _is_this_computer(address: str) -> bool:
    try:
        ip = ipaddress.ip_address(address)
    except ValueError:
        return False
    mapped = getattr(ip, "ipv4_mapped", None)
    return (mapped or ip).is_loopback


def caller_address(connection: str | None, forwarded_for: Sequence[str]) -> str:
    """The key an attempt is counted against: an address, cut to a bounded length."""
    return _address(connection, forwarded_for)[:MAX_CALLER_LENGTH]


def _address(connection: str | None, forwarded_for: Sequence[str]) -> str:
    """``X-Forwarded-For`` is believed
    only from a connection made by this computer (a proxy), and only its last
    entry, which that proxy wrote; whatever precedes it came from the client."""
    if connection is None:
        return "unknown"
    if not _is_this_computer(connection):
        return connection
    last = ",".join(forwarded_for).rsplit(",", 1)[-1].strip()
    try:
        return str(ipaddress.ip_address(last))
    except ValueError:
        return connection


_creation_lock = threading.Lock()


def _limit_of(request: Request) -> LoginLimit:
    state = request.app.state
    with _creation_lock:
        if not hasattr(state, "login_limit"):
            state.login_limit = LoginLimit(time.monotonic)
        return state.login_limit


@contextmanager
def limited(request: Request, *, counts: Callable[[Exception | None], bool]) -> Iterator[None]:
    """:meth:`LoginLimit.attempt` for the caller of ``request``."""
    connection = request.client.host if request.client else None
    caller = caller_address(connection, request.headers.getlist("x-forwarded-for"))
    with _limit_of(request).attempt(caller, counts=counts):
        yield
