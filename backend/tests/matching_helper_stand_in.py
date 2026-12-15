"""An in-process stand-in for the matching helper, for app tests that are not
about the helper process.

It has the helper's surface (``started``, ``start``, ``ping``, ``match``,
``close``), checks the matcher token the same way, and runs the very function
the child runs (``duplicate_detection.fingerprint_matches``, looked up at each
call, so a test's patch of it applies) in the calling thread. It starts no
process. ``tests/conftest.py`` installs it as the app's builder of the helper;
a test that needs the real child asks for ``real_matching_helper``.
``tests/test_matching_helper.py`` proves that both answer alike."""

import logging
import os
import threading

from app.core.sqlite_busy import is_sqlite_busy
from app.services import duplicate_detection
from app.services.audio_identity import FingerprintIdentity
from app.services.duplicate_detection import DuplicateMatch, MatcherParams
from app.services.matching_helper import MatchingUnavailable
from app.services.work_pool import MatcherToken

# The helper's own logger, so a test reading its warnings sees the same lines.
log = logging.getLogger("app.services.matching_helper")


class MatchingHelperStandIn:
    def __init__(
        self, *, database_path: str | os.PathLike[str], token: MatcherToken, **_ignored: object
    ) -> None:
        self._file = os.fspath(database_path)
        self._token = token
        self._started = False
        self._closed = False
        # The function's one connection is a module global of this process:
        # one request at a time uses it, and each request closes it in the
        # thread that opened it.
        self._lock = threading.Lock()

    @property
    def started(self) -> bool:
        return self._started

    def start(self) -> bool:
        if self._closed:
            return False
        self._started = True
        return True

    def ping(self) -> tuple[int, int]:
        if not self._started:
            raise MatchingUnavailable("the matching helper is not running")
        return os.getpid(), os.nice(0)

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
        if not self._token.held:
            raise RuntimeError("the matcher token is not held")
        if self._closed:
            raise MatchingUnavailable("the matching helper is not running")
        self._started = True
        with self._lock:
            try:
                return duplicate_detection.fingerprint_matches(
                    self._file,
                    owner_id,
                    subject_print,
                    params,
                    exclude,
                    staged,
                    include_waiting=include_waiting,
                )
            except Exception as e:
                if is_sqlite_busy(e):
                    raise
                log.warning("matching helper request failed: %s", type(e).__name__)
                raise MatchingUnavailable("the matching helper request failed") from e
            finally:
                duplicate_detection._close_helper_connection()

    def close(self) -> None:
        self._closed = True
        self._started = False
