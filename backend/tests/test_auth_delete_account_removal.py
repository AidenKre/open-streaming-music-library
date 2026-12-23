"""What ``POST /auth/delete-account`` does after the mark: it wakes the removal
worker, waits a bounded time and says whether everything is gone.

The wait is driven by the ticket the worker hands out, never by real time.
"""

from collections.abc import Callable
from concurrent.futures import Future
from typing import cast

import httpx
import pytest

from app.auth import accounts, passwords
from app.services import account_removal
from tests.auth_helpers import sha256_hex
from tests.conftest import AppClient, bearer

PASSWORD = "correct horse battery"
DELETING = {"status": "deleting", "within_seconds": 3600}


def _register(client: AppClient) -> dict:
    response = client.post("/auth/register", json={"username": "Sam", "password": PASSWORD})
    assert response.status_code == 201, response.text
    return response.json()


def _delete(client: AppClient, token: str) -> httpx.Response:
    return client.post("/auth/delete-account", json={"password": PASSWORD}, headers=bearer(token))


def _attempts(client: AppClient) -> int:
    limit = client.app.state.login_limit
    return sum(len(times) for times in limit._callers.values())


def test_a_removal_that_finishes_in_time_answers_deleted(
    app_client: AppClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    sam = _register(app_client)
    state = app_client.app.state
    folder = state.database.get_user(sam["user"]["id"])["library_folder"]
    track = state.settings.music_library_dir / folder / "waiting.flac"
    track.parent.mkdir(exist_ok=True)
    track.write_bytes(b"waiting")
    worker = state.account_removal_worker
    request = worker.request
    attempts_before = _attempts(app_client)
    waits: list[tuple[float | None, int]] = []

    def watched(user_id: int) -> Future[bool]:
        ticket = request(user_id)
        wait = ticket.result

        def result(timeout: float | None = None) -> bool:
            waits.append((timeout, _attempts(app_client)))
            return wait()  # until the pass has ended, however long that takes

        monkeypatch.setattr(ticket, "result", result)
        return ticket

    monkeypatch.setattr(worker, "request", watched)

    response = _delete(app_client, sam["token"])

    assert response.status_code == 200, response.text
    assert response.json() == {"status": "deleted", "within_seconds": 0}
    assert not (state.settings.music_library_dir / folder).exists()
    assert not (state.settings.user_import_dir / folder).exists()
    # Five seconds at most, and no attempt is counted as running while it waits.
    assert waits == [(5, attempts_before)]


def test_a_removal_that_takes_longer_answers_deleting(
    app_client: AppClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    sam = _register(app_client)

    class Unfinished(Future):
        def result(self, timeout: float | None = None) -> bool:
            raise TimeoutError

    worker = app_client.app.state.account_removal_worker
    monkeypatch.setattr(worker, "request", lambda user_id: Unfinished())

    response = _delete(app_client, sam["token"])

    assert (response.status_code, response.json()) == (200, DELETING)


def test_a_removal_that_fails_answers_deleting(
    app_client: AppClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    sam = _register(app_client)

    def refuses(*args: object, **kwargs: object) -> int:
        raise OSError("cannot remove")

    monkeypatch.setattr(account_removal, "remove_files", refuses)

    response = _delete(app_client, sam["token"])

    assert (response.status_code, response.json()) == (200, DELETING)


def test_a_sign_in_that_ended_during_the_checks_wakes_nothing(
    app_client: AppClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    sam = _register(app_client)
    database = app_client.app.state.database
    verify = accounts.verify_password
    asked: list[int] = []

    def closed_first(*args: object) -> bool:
        database.revoke_auth_session(sha256_hex(sam["token"]), 1)
        monkeypatch.setattr(accounts, "verify_password", verify)
        return True

    monkeypatch.setattr(accounts, "verify_password", closed_first)
    monkeypatch.setattr(app_client.app.state.account_removal_worker, "request", asked.append)

    assert _delete(app_client, sam["token"]).status_code == 401
    assert asked == []


def test_a_second_request_while_the_first_is_checked_is_told_the_server_is_busy(
    app_client: AppClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    sam = _register(app_client)
    state = app_client.app.state
    check = cast("Callable[..., None]", accounts.check_delete_guards)
    second: list[BaseException] = []

    def meanwhile(*args: object, **kwargs: object) -> None:
        with pytest.raises(passwords.AuthBusy) as refused:
            accounts.request_deletion(
                state.database,
                state.settings,
                state.database.get_user(sam["user"]["id"]),
                PASSWORD,
                session_hash=sha256_hex(sam["token"]),
            )
        second.append(refused.value)
        check(*args, **kwargs)

    monkeypatch.setattr(accounts, "check_delete_guards", meanwhile)

    response = _delete(app_client, sam["token"])

    assert response.status_code == 200, response.text
    assert len(second) == 1


def test_a_request_that_failed_does_not_block_the_next(
    app_client: AppClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    sam = _register(app_client)
    wrong = app_client.post(
        "/auth/delete-account", json={"password": "not it"}, headers=bearer(sam["token"])
    )

    assert wrong.status_code == 403
    assert _delete(app_client, sam["token"]).status_code == 200
