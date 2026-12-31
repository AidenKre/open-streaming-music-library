"""With both hashing slots taken, register and login wait for one for up to a
second, then answer 503 ``auth_busy`` with ``retryable: true``.
"""

import threading
from collections.abc import Callable, Iterator

import pytest

from app.auth import passwords
from tests.auth_helpers import assert_auth_busy
from tests.conftest import AppClient, OpenAppClient
from tests.sqlite_helpers import table_count

PASSWORD = "a long enough password"


class _TakenSlots(threading.BoundedSemaphore):
    """The two hashing slots, both taken. No wait takes real time: it is
    recorded, ``during_wait`` runs, and it ends."""

    def __init__(self) -> None:
        super().__init__(2)
        self.waits: list[float | None] = []
        self.during_wait: Callable[[], None] = lambda: None
        assert self.acquire() and self.acquire()

    def acquire(self, blocking: bool = True, timeout: float | None = None) -> bool:
        if super().acquire(blocking=False):
            return True
        if not blocking:
            return False
        self.waits.append(timeout)
        self.during_wait()
        return super().acquire(blocking=False)


@pytest.fixture
def client(open_app_client: OpenAppClient) -> Iterator[AppClient]:
    with open_app_client() as c:
        assert (
            c.post("/auth/register", json={"username": "Sam", "password": PASSWORD}).status_code
            == 201
        )
        yield c


@pytest.fixture
def taken_slots(client: AppClient, monkeypatch: pytest.MonkeyPatch) -> _TakenSlots:
    slots = _TakenSlots()
    monkeypatch.setattr(passwords, "_slots", slots)
    return slots


def test_a_third_login_succeeds_when_a_slot_is_given_back_while_it_waits(
    client: AppClient, taken_slots: _TakenSlots
) -> None:
    sessions = table_count(client, "auth_sessions")
    taken_slots.during_wait = taken_slots.release

    response = client.post("/auth/login", json={"username": "Sam", "password": PASSWORD})

    assert response.status_code == 200, response.text
    assert table_count(client, "auth_sessions") == sessions + 1


def test_register_answers_auth_busy_after_the_wait_and_creates_nothing(
    client: AppClient, taken_slots: _TakenSlots
) -> None:
    users, sessions = table_count(client, "users"), table_count(client, "auth_sessions")

    response = client.post("/auth/register", json={"username": "Alex", "password": PASSWORD})

    assert_auth_busy(response)
    assert PASSWORD not in response.text
    assert taken_slots.waits == [1]
    assert (table_count(client, "users"), table_count(client, "auth_sessions")) == (users, sessions)


@pytest.mark.parametrize("username", ["Sam", "nobody"])
def test_login_answers_auth_busy_after_the_wait_and_creates_no_session(
    client: AppClient, taken_slots: _TakenSlots, username: str
) -> None:
    sessions = table_count(client, "auth_sessions")

    response = client.post("/auth/login", json={"username": username, "password": PASSWORD})

    assert_auth_busy(response)
    assert PASSWORD not in response.text
    assert taken_slots.waits == [1]
    assert table_count(client, "auth_sessions") == sessions
