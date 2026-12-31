"""The sign-in attempt limit and the time a sign-in body has to arrive.

The limit's clock and the event loop's are both moved by hand.
"""

import asyncio
import hashlib
import json
import uuid
from collections.abc import Callable, Iterator
from typing import TYPE_CHECKING, cast

import httpx
import pytest
from argon2 import PasswordHasher
from fastapi import Request
from fastapi.testclient import TestClient
from starlette.types import ASGIApp, Message
from uvicorn.middleware.proxy_headers import ProxyHeadersMiddleware

from app.auth import accounts, login_limit, passwords
from app.auth.login_limit import LoginLimit, TooManyAttempts
from app.routers import auth as auth_router
from app.services.user_delete import DeleteRefused
from tests.conftest import AppClient, OpenAppClient, bearer
from tests.manual_clock import ManualClock
from tests.sqlite_helpers import table_count

if TYPE_CHECKING:
    from uvicorn._types import ASGI3Application

PASSWORD = "a long enough password"
WRONG = "not the password"
MESSAGE = "Too many attempts. Try again in a few minutes."


def _always(failure: Exception | None) -> bool:
    return True


def _ask(limit: LoginLimit, caller: str = "10.0.0.1") -> None:
    with limit.attempt(caller, counts=_always):
        pass


def _fill(limit: LoginLimit, caller: str = "10.0.0.1") -> None:
    for _ in range(login_limit.MAX_ATTEMPTS):
        _ask(limit, caller)


# ── the store ───────────────────────────────────────────────────────────────


def test_over_the_limit_the_wait_runs_until_the_oldest_attempt_expires() -> None:
    clock = ManualClock()
    limit = LoginLimit(clock)
    _ask(limit)
    clock.advance(100)
    for _ in range(login_limit.MAX_ATTEMPTS - 1):
        _ask(limit)

    with pytest.raises(TooManyAttempts) as refused:
        _ask(limit)
    assert refused.value.retry_after_s == login_limit.WINDOW_SECONDS - 100

    clock.advance(refused.value.retry_after_s)
    _ask(limit)
    with pytest.raises(TooManyAttempts):
        _ask(limit)


def test_refused_requests_do_not_lengthen_the_wait() -> None:
    clock = ManualClock()
    limit = LoginLimit(clock)
    _fill(limit)
    for _ in range(100):
        clock.advance(1)
        with pytest.raises(TooManyAttempts):
            _ask(limit)

    clock.advance(login_limit.WINDOW_SECONDS - 100)

    _fill(limit)


def test_an_attempt_that_does_not_count_is_given_back() -> None:
    limit = LoginLimit(ManualClock())
    for _ in range(login_limit.MAX_ATTEMPTS * 2):
        with pytest.raises(ValueError), limit.attempt("10.0.0.1", counts=lambda failure: False):
            raise ValueError("busy")

    assert len(limit) == 0


def test_attempts_still_running_count_against_the_limit() -> None:
    limit = LoginLimit(ManualClock())
    running = [limit.attempt("10.0.0.1", counts=_always) for _ in range(login_limit.MAX_ATTEMPTS)]
    for attempt in running:
        attempt.__enter__()

    with pytest.raises(TooManyAttempts):
        _ask(limit)


def test_an_attempt_is_checked_and_counted_under_the_lock() -> None:
    """Requests run in worker threads: without the lock several could pass the
    check before any of them is counted."""
    locked: list[bool] = []

    def clock() -> float:
        locked.append(limit._lock.locked())
        return 1000.0

    limit = LoginLimit(clock)
    _ask(limit)

    assert locked == [True]


def test_callers_beyond_the_bound_forget_the_one_heard_from_longest_ago(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setattr(login_limit, "MAX_CALLERS", 3)
    limit = LoginLimit(ManualClock())
    _fill(limit, "first")
    _fill(limit, "second")
    _ask(limit, "third")
    with pytest.raises(TooManyAttempts):
        _ask(limit, "first")

    _ask(limit, "fourth")

    assert len(limit) == 3
    with pytest.raises(TooManyAttempts):
        _ask(limit, "first")
    _ask(limit, "second")


def test_expired_callers_are_not_kept() -> None:
    clock = ManualClock()
    limit = LoginLimit(clock)
    for number in range(50):
        _ask(limit, f"caller {number}")
    clock.advance(login_limit.WINDOW_SECONDS)

    _ask(limit, "a later caller")

    assert len(limit) == 1


# ── the routes ──────────────────────────────────────────────────────────────


@pytest.fixture
def clock() -> ManualClock:
    return ManualClock()


@pytest.fixture
def client(open_app_client: OpenAppClient, clock: ManualClock) -> Iterator[AppClient]:
    with open_app_client() as c:
        _register(c, "Sam")
        c.app.state.login_limit = LoginLimit(clock)
        yield c


@pytest.fixture
def hashes(monkeypatch: pytest.MonkeyPatch) -> list[str]:
    """Every real argon2 hash and verify."""
    calls: list[str] = []
    for name in ("hash", "verify"):
        real = getattr(PasswordHasher, name)

        def counted(
            hasher: PasswordHasher,
            *args: str,
            _name: str = name,
            _real: Callable[..., object] = real,
        ) -> object:
            calls.append(_name)
            return _real(hasher, *args)

        monkeypatch.setattr(PasswordHasher, name, counted)
    return calls


def _login(
    client: TestClient, password: str = WRONG, username: str = "Sam", **headers: str
) -> httpx.Response:
    body = {"username": username, "password": password}
    return client.post("/auth/login", json=body, headers=headers)


def _register(client: TestClient, username: str, password: str = PASSWORD) -> httpx.Response:
    return client.post("/auth/register", json={"username": username, "password": password})


def _delete(client: TestClient, token: str, password: str = WRONG) -> httpx.Response:
    return client.post("/auth/delete-account", json={"password": password}, headers=bearer(token))


def _from(client: AppClient, address: str) -> TestClient:
    return TestClient(client.app, client=(address, 50000))


def _behind_uvicorn(client: AppClient, address: str) -> TestClient:
    """The app as uvicorn runs it, for a connection from ``address``."""
    app = ProxyHeadersMiddleware(cast("ASGI3Application", client.app))
    return TestClient(cast("ASGIApp", app), client=(address, 50000))


def _exhaust(client: TestClient, username: str = "Sam") -> None:
    for _ in range(login_limit.MAX_ATTEMPTS):
        assert _login(client, username=username).status_code == 401


def _token(client: AppClient) -> str:
    """Sam's token, leaving no attempt counted."""
    token = _login(client, PASSWORD).json()["token"]
    client.app.state.login_limit = LoginLimit(ManualClock())
    return token


def _assert_refused(response: httpx.Response, wait: int = login_limit.WINDOW_SECONDS) -> None:
    assert response.status_code == 429, response.text
    assert response.headers["Retry-After"] == str(wait)
    assert response.json()["detail"] == {
        "error": "too_many_attempts",
        "message": MESSAGE,
        "retryable": True,
        "retry_after_s": wait,
    }


def test_the_refusal_carries_the_wait_and_the_sentence(
    client: AppClient, clock: ManualClock
) -> None:
    _exhaust(client)
    clock.advance(60.5)

    _assert_refused(_login(client, PASSWORD), login_limit.WINDOW_SECONDS - 60)


@pytest.mark.parametrize("route", ["login", "register", "delete-account"])
def test_a_refusal_comes_before_any_password_hash(
    client: AppClient, hashes: list[str], route: str
) -> None:
    token = _token(client)
    _exhaust(client)
    users = table_count(client, "users")
    hashes.clear()

    if route == "login":
        response = _login(client, PASSWORD)
    elif route == "register":
        response = _register(client, "Alex")
    else:
        response = _delete(client, token, PASSWORD)

    _assert_refused(response)
    assert hashes == []
    assert table_count(client, "users") == users


def test_sign_ups_count(client: AppClient) -> None:
    for number in range(login_limit.MAX_ATTEMPTS):
        assert _register(client, f"person{number}").status_code == 201

    _assert_refused(_register(client, "onemore"))


def test_a_person_who_mistypes_a_few_times_still_signs_in(client: AppClient) -> None:
    for _ in range(10):
        assert _login(client).status_code == 401

    assert _login(client, PASSWORD).status_code == 200


def test_successful_sign_ins_count(client: AppClient) -> None:
    for _ in range(login_limit.MAX_ATTEMPTS):
        assert _login(client, PASSWORD).status_code == 200

    _assert_refused(_login(client, PASSWORD))


def test_another_caller_signs_in_to_the_same_name(client: AppClient) -> None:
    first, second = _from(client, "192.168.1.20"), _from(client, "192.168.1.21")
    _exhaust(first)

    _assert_refused(_login(first, PASSWORD))
    assert _login(second, PASSWORD).status_code == 200


def test_unknown_usernames_count_like_known_ones(client: AppClient) -> None:
    known, unknown = _from(client, "192.168.1.20"), _from(client, "192.168.1.21")

    answers = []
    for caller, username in ((known, "Sam"), (unknown, "nobody")):
        responses = [_login(caller, username=username) for _ in range(21)]
        answers.append([(r.status_code, r.json()) for r in responses])

    assert answers[0] == answers[1]
    assert [status for status, _ in answers[0]] == [401] * 20 + [429]


def test_a_forwarded_address_separates_callers_only_behind_a_local_proxy(
    client: AppClient,
) -> None:
    proxy = _behind_uvicorn(client, "127.0.0.1")
    direct = _behind_uvicorn(client, "192.168.1.20")
    for _ in range(login_limit.MAX_ATTEMPTS):
        _login(proxy, **{"X-Forwarded-For": "203.0.113.7"})
        _login(direct, **{"X-Forwarded-For": "203.0.113.8"})

    _assert_refused(_login(proxy, PASSWORD, **{"X-Forwarded-For": "203.0.113.7"}))
    assert _login(proxy, PASSWORD, **{"X-Forwarded-For": "203.0.113.9"}).status_code == 200
    _assert_refused(_login(direct, PASSWORD, **{"X-Forwarded-For": "203.0.113.9"}))


@pytest.mark.parametrize(
    ("connection", "forwarded", "caller"),
    [
        ("127.0.0.1", ["203.0.113.7"], "203.0.113.7"),
        ("127.0.0.1", ["198.51.100.1, 203.0.113.7"], "203.0.113.7"),
        ("127.0.0.1", ["198.51.100.1", "203.0.113.7"], "203.0.113.7"),
        ("192.168.1.20", ["203.0.113.7"], "192.168.1.20"),
        ("::1", ["203.0.113.7"], "::1"),  # only 127.0.0.1 is believed
        ("127.0.0.1", [], "127.0.0.1"),
        ("127.0.0.1", ["x" * 16_000], "x" * login_limit.MAX_CALLER_LENGTH),
    ],
)
def test_the_caller_is_the_address_uvicorn_settled_on(
    client: AppClient, connection: str, forwarded: list[str], caller: str
) -> None:
    headers = [("X-Forwarded-For", value) for value in forwarded]

    _behind_uvicorn(client, connection).post(
        "/auth/login", json={"username": "Sam", "password": WRONG}, headers=headers
    )

    assert list(client.app.state.login_limit._callers) == [caller]


def test_a_connection_without_an_address_is_counted_as_unknown(client: AppClient) -> None:
    request = Request({"type": "http", "app": client.app, "client": None, "headers": []})

    with login_limit.limited(request, counts=_always):
        pass

    assert list(client.app.state.login_limit._callers) == ["unknown"]


def test_a_busy_answer_is_not_an_attempt(
    client: AppClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    def busy(*args: object) -> bool:
        raise passwords.AuthBusy("password hashing is busy")

    with monkeypatch.context() as patch:
        patch.setattr(accounts, "verify_password", busy)
        for _ in range(login_limit.MAX_ATTEMPTS + 1):
            assert _login(client, PASSWORD).status_code == 503

    assert _login(client, PASSWORD).status_code == 200


# ── the delete-account route ────────────────────────────────────────────────


def test_a_wrong_password_on_delete_account_counts_and_is_never_401_when_refused(
    client: AppClient,
) -> None:
    token = _token(client)
    for _ in range(login_limit.MAX_ATTEMPTS):
        assert _delete(client, token).status_code == 403

    _assert_refused(_delete(client, token, PASSWORD))
    _assert_refused(_login(client, PASSWORD))


@pytest.mark.parametrize(
    ("failure", "status"),
    [
        (passwords.AuthBusy("busy"), 503),
        (accounts.SignInEnded("ended"), 401),
    ],
)
def test_a_busy_or_ended_answer_on_delete_account_does_not_count(
    client: AppClient, monkeypatch: pytest.MonkeyPatch, failure: Exception, status: int
) -> None:
    token = _token(client)
    limit = client.app.state.login_limit

    def fail(*args: object, **kwargs: object) -> None:
        raise failure

    monkeypatch.setattr(accounts, "request_deletion", fail)

    for _ in range(login_limit.MAX_ATTEMPTS + 1):
        assert _delete(client, token).status_code == status
    assert len(limit) == 0


def test_a_successful_deletion_is_not_counted(client: AppClient) -> None:
    token = _token(client)

    assert _delete(client, token, PASSWORD).status_code == 200
    assert len(client.app.state.login_limit) == 0


@pytest.fixture
def refusing_guard(monkeypatch: pytest.MonkeyPatch) -> None:
    def refuse(*args: object, **kwargs: object) -> None:
        raise DeleteRefused("the disk is not proven")

    monkeypatch.setattr(accounts, "check_delete_guards", refuse)


def test_a_refused_deletion_counts_and_the_next_one_reaches_no_hash(
    client: AppClient, refusing_guard: None, hashes: list[str]
) -> None:
    token = _token(client)
    for _ in range(login_limit.MAX_ATTEMPTS):
        assert _delete(client, token, PASSWORD).status_code == 409
    hashes.clear()

    _assert_refused(_delete(client, token, PASSWORD))
    assert hashes == []


def test_one_callers_refused_deletions_leave_another_caller_its_attempts(
    client: AppClient, refusing_guard: None
) -> None:
    token = _token(client)
    first, second = _from(client, "192.168.1.20"), _from(client, "192.168.1.21")
    for _ in range(login_limit.MAX_ATTEMPTS):
        _delete(first, token, PASSWORD)

    _assert_refused(_delete(first, token, PASSWORD))
    assert _delete(second, token, PASSWORD).status_code == 409


def test_a_caller_over_the_limit_on_delete_account_takes_no_hashing_slot(
    client: AppClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    token = _token(client)
    _exhaust(client)
    taken: list[bool] = []
    real = passwords._slots.acquire

    def acquire(blocking: bool = True, timeout: float | None = None) -> bool:
        taken.append(True)
        return real(blocking, timeout)

    monkeypatch.setattr(passwords._slots, "acquire", acquire)

    _assert_refused(_delete(client, token))
    assert taken == []


# ── a body that stops arriving ──────────────────────────────────────────────


def _stalled_request(
    client: AppClient,
    path: str,
    raw: bytes,
    stalled_for: float,
    *,
    token: str | None = None,
    method: str = "POST",
) -> tuple[int, dict[str, str], dict]:
    """Send half of ``raw`` to the app, then nothing while the event loop's clock
    jumps ``stalled_for`` seconds ahead, then the other half."""
    clock = ManualClock()
    sent: list[Message] = []
    halves = [raw[:5], raw[5:]]

    async def receive() -> Message:
        if len(halves) == 1:
            clock.advance(stalled_for)
            for _ in range(3):  # lets a deadline that has now passed fire
                await asyncio.sleep(0)
        if not halves:
            await asyncio.Event().wait()
        body = halves.pop(0)
        return {"type": "http.request", "body": body, "more_body": bool(halves)}

    async def send(message: Message) -> None:
        sent.append(message)

    headers = [(b"content-length", str(len(raw)).encode())]
    if token:
        headers.append((b"authorization", f"Bearer {token}".encode()))
    scope = {
        "type": "http",
        "asgi": {"version": "3.0"},
        "http_version": "1.1",
        "method": method,
        "scheme": "http",
        "path": path,
        "raw_path": path.encode(),
        "query_string": b"",
        "root_path": "",
        "headers": headers,
        "client": ("192.168.1.20", 1),
        "server": ("testserver", 80),
    }
    loop = asyncio.new_event_loop()
    try:
        with pytest.MonkeyPatch.context() as patch:
            patch.setattr(loop, "time", clock)
            loop.run_until_complete(client.app(scope, receive, send))
    finally:
        loop.close()
    start = next(m for m in sent if m["type"] == "http.response.start")
    answer_headers = {k.decode(): v.decode() for k, v in start["headers"]}
    body = b"".join(m.get("body", b"") for m in sent if m["type"] == "http.response.body")
    return start["status"], answer_headers, json.loads(body)


def _sign_in_body(path: str) -> bytes:
    body = {"username": "Sam", "password": PASSWORD}
    if path == "/auth/delete-account":
        del body["username"]
    return json.dumps(body).encode()


@pytest.mark.parametrize("path", ["/auth/login", "/auth/register", "/auth/delete-account"])
def test_a_sign_in_body_that_stops_arriving_is_dropped(
    client: AppClient, hashes: list[str], path: str
) -> None:
    token = _token(client)
    hashes.clear()

    status, headers, body = _stalled_request(
        client, path, _sign_in_body(path), auth_router.SIGN_IN_BODY_SECONDS + 1, token=token
    )

    assert status == 408
    assert headers["connection"] == "close"
    assert body["detail"] == {
        "error": "request_timeout",
        "message": "The request took too long to arrive.",
        "retryable": True,
    }
    assert hashes == []


def test_a_sign_in_body_that_arrives_within_the_limit_is_read(client: AppClient) -> None:
    path = "/auth/login"
    stalled_for = auth_router.SIGN_IN_BODY_SECONDS - 1

    status, _, _ = _stalled_request(client, path, _sign_in_body(path), stalled_for)

    assert status == 200


def test_an_upload_that_stops_for_longer_is_not_dropped(client: AppClient) -> None:
    content = b"hello, upload world"
    item_uuid = str(uuid.uuid4())
    item = {
        "item_uuid": item_uuid,
        "filename": "song.flac",
        "byte_length": len(content),
        "sha256": hashlib.sha256(content).hexdigest(),
    }
    allocation = json.dumps({"batch_uuid": str(uuid.uuid4()), "items": [item]}).encode()
    token = client.headers["Authorization"].removeprefix("Bearer ")

    status, _, _ = _stalled_request(client, "/tracks/uploads", allocation, 3600, token=token)
    assert status == 201
    status, _, body = _stalled_request(
        client,
        f"/tracks/uploads/items/{item_uuid}/content",
        content,
        auth_router.SIGN_IN_BODY_SECONDS + 1,
        token=token,
        method="PUT",
    )

    assert (status, body["received_bytes"]) == (200, len(content))


def test_the_time_limit_is_between_10_and_15_seconds() -> None:
    assert 10 <= auth_router.SIGN_IN_BODY_SECONDS <= 15
