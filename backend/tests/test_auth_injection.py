"""Hostile usernames and passwords on register and login are rejected or
stored and looked up literally, never interpolated into SQL.
"""

from collections.abc import Callable, Iterator
from pathlib import Path

import pytest

from app.auth.login_limit import LoginLimit
from tests.conftest import TEST_ADMIN_PASSWORD, AppClient, OpenAppClient
from tests.manual_clock import ManualClock
from tests.rows import must
from tests.sqlite_helpers import sql_rows

PASSWORD = "a long enough password"

HOSTILE_USERNAMES = [
    "' OR '1'='1",
    "admin' --",
    "admin'/*",
    '"; DROP TABLE users; --',
    "sam\x00",
    "sam\x00admin",
    "sam\nadmin",
    "a" * 10_000,
    "\u0455am",  # Cyrillic dze, looks like "sam"
    "\u212aate",  # Kelvin sign; str.lower() gives "kate"
    "\uff53\uff41\uff4d",  # fullwidth "sam"
    "adm\u0131n",  # dotless i
    "ADMİN",  # dotted capital I; lower() gives "admi̇n"
]


@pytest.fixture
def module_app_client(module_app_client: AppClient, monkeypatch: pytest.MonkeyPatch) -> AppClient:
    """The shared app with no sign-in attempt counted yet, as each test finds it."""
    limit = LoginLimit(ManualClock())
    monkeypatch.setattr(module_app_client.app.state, "login_limit", limit, raising=False)
    return module_app_client


def _users(client: AppClient) -> list[str]:
    return [r[0] for r in sql_rows(client, "SELECT username FROM users ORDER BY id")]


@pytest.fixture(scope="module")
def module_app_seed() -> Callable[[AppClient], None]:
    def seed(client: AppClient) -> None:
        for name in ("Sam", "kate"):
            assert (
                client.post(
                    "/auth/register", json={"username": name, "password": PASSWORD}
                ).status_code
                == 201
            )

    return seed


@pytest.fixture
def client(open_app_client: OpenAppClient) -> Iterator[AppClient]:
    with open_app_client() as c:
        for name in ("Sam", "kate"):
            assert (
                c.post("/auth/register", json={"username": name, "password": PASSWORD}).status_code
                == 201
            )
        yield c


@pytest.mark.parametrize("username", HOSTILE_USERNAMES, ids=range(len(HOSTILE_USERNAMES)))
def test_a_hostile_username_is_refused_on_register(
    module_app_client: AppClient, username: str
) -> None:
    client = module_app_client
    response = client.post("/auth/register", json={"username": username, "password": PASSWORD})

    assert response.status_code == 422
    assert response.json()["detail"]["error"] == "invalid_username"
    assert _users(client) == ["admin", "Sam", "kate"]


@pytest.mark.parametrize("username", HOSTILE_USERNAMES, ids=range(len(HOSTILE_USERNAMES)))
@pytest.mark.parametrize("password", [PASSWORD, TEST_ADMIN_PASSWORD, "' OR '1'='1"])
def test_a_hostile_username_never_logs_in(
    module_app_client: AppClient, username: str, password: str
) -> None:
    client = module_app_client
    response = client.post("/auth/login", json={"username": username, "password": password})

    assert response.status_code == 401
    assert response.json()["detail"]["error"] == "invalid_credentials"
    assert _users(client) == ["admin", "Sam", "kate"]


@pytest.mark.parametrize(
    "password",
    [
        "' OR '1'='1' --",
        '"; DROP TABLE users; --',
        "pass\x00word-with-nul",
        "pass\nword\r\nwith newlines",
        "\u2028\u2029﻿ zero-width",
    ],
)
def test_a_hostile_password_is_stored_and_checked_literally(
    client: AppClient, password: str
) -> None:
    register = client.post("/auth/register", json={"username": "alex", "password": password})
    assert register.status_code == 201, register.text

    ok = client.post("/auth/login", json={"username": "alex", "password": password})
    near = client.post("/auth/login", json={"username": "alex", "password": password[:-1]})

    assert ok.status_code == 200
    assert near.status_code == 401
    assert password not in register.text + ok.text + near.text
    assert _users(client) == ["admin", "Sam", "kate", "alex"]


@pytest.mark.parametrize("payload", ["' OR '1'='1", "admin' --", "x' OR username_key LIKE '%"])
def test_the_username_lookup_binds_its_value(tmp_path: Path, payload: str) -> None:
    """The format gate blocks every payload before SQL,
    so the API tests above cannot see the lookup itself. Call it directly:
    a hostile key matches nobody (and never every user)."""
    from tests.cli_fixtures import add_user, cli_settings, open_server_database

    db = open_server_database(cli_settings(tmp_path))
    add_user(db, "admin", master=True)
    add_user(db, "sam")

    assert db.get_user_by_username_key(payload) is None
    assert must(db.get_user_by_username_key("sam"))["username"] == "sam"
