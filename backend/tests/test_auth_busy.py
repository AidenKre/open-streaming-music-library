"""With both hashing slots taken, register and login answer 503
``auth_busy`` with ``retryable: true``.

The test holds the two slots with a gate inside argon2 (no sleeps).
"""

import threading
from collections.abc import Iterator

import httpx
import pytest
from argon2 import PasswordHasher

from app.auth import passwords
from app.auth.passwords import hash_password
from tests.conftest import AppClient, OpenAppClient
from tests.sqlite_helpers import table_count

PASSWORD = "a long enough password"


@pytest.fixture
def client(open_app_client: OpenAppClient) -> Iterator[AppClient]:
    with open_app_client() as c:
        assert (
            c.post("/auth/register", json={"username": "Sam", "password": PASSWORD}).status_code
            == 201
        )
        yield c


@pytest.fixture
def both_slots_held(client: AppClient, monkeypatch: pytest.MonkeyPatch) -> Iterator[None]:
    release = threading.Event()
    entered = threading.Semaphore(0)
    real_hash = PasswordHasher.hash

    def blocking_hash(hasher: PasswordHasher, *args: str | bytes, **kwargs: bytes | None) -> str:
        entered.release()
        assert release.wait(5), "gate never released"
        return real_hash(hasher, *args, **kwargs)

    monkeypatch.setattr(PasswordHasher, "hash", blocking_hash)
    settings = client.app.state.settings
    holders = [threading.Thread(target=hash_password, args=(settings, "x" * 8)) for _ in range(2)]
    for holder in holders:
        holder.start()
    for _ in holders:
        assert entered.acquire(timeout=5)
    monkeypatch.setattr(passwords, "SLOT_WAIT_SECONDS", 0)
    yield
    release.set()
    for holder in holders:
        holder.join(5)


def _assert_busy(response: httpx.Response) -> None:
    assert response.status_code == 503, response.text
    detail = response.json()["detail"]
    assert detail["error"] == "auth_busy"
    assert detail["retryable"] is True
    assert PASSWORD not in response.text


def test_register_answers_auth_busy_and_creates_nothing(
    client: AppClient, both_slots_held: None
) -> None:
    users, sessions = table_count(client, "users"), table_count(client, "auth_sessions")

    _assert_busy(client.post("/auth/register", json={"username": "Alex", "password": PASSWORD}))

    assert (table_count(client, "users"), table_count(client, "auth_sessions")) == (users, sessions)


def test_login_answers_auth_busy_and_creates_no_session(
    client: AppClient, both_slots_held: None
) -> None:
    sessions = table_count(client, "auth_sessions")

    _assert_busy(client.post("/auth/login", json={"username": "Sam", "password": PASSWORD}))

    assert table_count(client, "auth_sessions") == sessions


def test_login_works_again_once_a_slot_is_free(client: AppClient) -> None:
    assert (
        client.post("/auth/login", json={"username": "Sam", "password": PASSWORD}).status_code
        == 200
    )
