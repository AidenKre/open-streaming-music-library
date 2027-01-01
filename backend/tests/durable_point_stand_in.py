"""A stand-in for ``Database.make_durable``, the durable point, and what its
tests read: the journal's entry ids and the operator lines."""

import sqlite3
from collections.abc import Callable, Sequence
from typing import Any

import pytest

from app.database.database import Database
from tests.owned_database import OwnedTestDatabase
from tests.sqlite_helpers import sqlite_error

OPERATOR = "uvicorn.error"
ORDINARY_WAIT = 1  # seconds; the contract: "up to one second"
type Failure = bool | sqlite3.OperationalError
FAILURES: list[Failure] = [False, sqlite_error("database is locked")]
FAILURE_IDS = ["answers-false", "raises"]


class DurablePointStandIn:
    """Answers each call from ``answers`` (a bool is returned, an exception
    raised), the last one repeating. ``waits`` holds the ``timeout`` of each call
    and ``seen`` what ``look`` found at that moment."""

    def __init__(self, answers: Sequence[bool | BaseException], look: Callable[[], Any]) -> None:
        self._answers = list(answers)
        self._look = look
        self.waits: list[float] = []
        self.seen: list[Any] = []

    def __call__(self, *, timeout: float = ORDINARY_WAIT) -> bool:
        self.waits.append(timeout)
        self.seen.append(self._look())
        answer = self._answers[min(len(self.waits), len(self._answers)) - 1]
        if isinstance(answer, BaseException):
            raise answer
        return answer


def stand_in_durable_point(
    monkeypatch: pytest.MonkeyPatch,
    db: Database,
    answers: Sequence[bool | BaseException],
    look: Callable[[], Any] = lambda: None,
) -> DurablePointStandIn:
    point = DurablePointStandIn(answers, look)
    monkeypatch.setattr(db, "make_durable", point)
    return point


def entry_ids(db: OwnedTestDatabase) -> list[int]:
    return [entry["id"] for entry in db.list_journal_entries()]


def operator_lines(caplog: pytest.LogCaptureFixture) -> list[str]:
    return [r.getMessage() for r in caplog.records if r.name == OPERATOR]
