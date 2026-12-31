"""``POST /auth/delete-account``: a signed-in person closes their own account.

The master admin is refused, then the password is checked, then the disk marks
and the folder guards; only then is the account marked. The mark ends every
sign-in and clears the password hash. What happens after the
mark, the removal and the answer's ``deleted``, is in
``test_auth_delete_account_removal.py``.
"""

import logging
import sqlite3
from collections.abc import Callable
from concurrent.futures import Future
from pathlib import Path

import httpx
import pytest

from app.auth import accounts, passwords
from app.config import Settings
from app.database.database import Database
from app.library import Library
from app.services.disk_marks import MARK_FILE
from app.services.user_delete import DeletePaths, resume_user_deletes
from tests.auth_helpers import flac_track, sha256_hex
from tests.cli_fixtures import run_cli
from tests.conftest import (
    TEST_ADMIN_USERNAME,
    AppClient,
    OpenAppClient,
    bearer,
    log_in,
)
from tests.sqlite_helpers import sql_rows

PASSWORD = "correct horse battery"
REFUSAL = "Your account could not be deleted. Ask the person who runs this server."


def _register(client: AppClient, username: str) -> dict:
    response = client.post("/auth/register", json={"username": username, "password": PASSWORD})
    assert response.status_code == 201, response.text
    return response.json()


def _delete(client: AppClient, token: str, password: str = PASSWORD) -> httpx.Response:
    return client.post("/auth/delete-account", json={"password": password}, headers=bearer(token))


def _error(response: httpx.Response) -> tuple[int, str]:
    return response.status_code, response.json()["detail"]["error"]


def _accounts(client: AppClient) -> tuple[list[tuple], list[tuple]]:
    users = sql_rows(client, "SELECT * FROM users ORDER BY id")
    sessions = sql_rows(client, "SELECT * FROM auth_sessions ORDER BY token_hash")
    return users, sessions


def _folder(client: AppClient, user_id: int) -> str:
    return client.app.state.database.get_user(user_id)["library_folder"]


# ── refusals ────────────────────────────────────────────────────────────────


def test_a_wrong_password_answers_403_and_changes_nothing(app_client: AppClient) -> None:
    sam = _register(app_client, "Sam")
    before = _accounts(app_client)

    response = _delete(app_client, sam["token"], "not the password")

    assert _error(response) == (403, "wrong_password")
    assert _accounts(app_client) == before
    assert app_client.get("/auth/me", headers=bearer(sam["token"])).status_code == 200


def test_the_master_admin_is_refused_before_the_password_is_checked(
    app_client: AppClient, caplog: pytest.LogCaptureFixture
) -> None:
    admin = log_in(app_client)
    before = _accounts(app_client)

    response = _delete(app_client, admin["token"], "not the password")

    assert _error(response) == (409, "account_deletion_refused")
    assert response.json()["detail"]["message"] == REFUSAL
    assert _accounts(app_client) == before
    assert f"user {TEST_ADMIN_USERNAME} was not deleted: the master admin" in caplog.text


def _missing_mark(client: AppClient, user_id: int, tmp_path: Path) -> str:
    (client.app.state.settings.music_library_dir / MARK_FILE).unlink()
    return "is missing"


def _different_mark(client: AppClient, user_id: int, tmp_path: Path) -> str:
    (client.app.state.settings.user_import_dir / MARK_FILE).write_text("another disk")
    return "is different"


def _linked_folder(client: AppClient, user_id: int, tmp_path: Path) -> str:
    elsewhere = tmp_path / "elsewhere"
    elsewhere.mkdir()
    folder = client.app.state.settings.user_import_dir / _folder(client, user_id)
    folder.rmdir()
    folder.symlink_to(elsewhere, target_is_directory=True)
    return "is a symlink"


def _overlapping_folder(client: AppClient, user_id: int, tmp_path: Path) -> str:
    other = _register(client, "Alex")["user"]["id"]
    sql_rows(
        client,
        "UPDATE users SET library_folder = ? WHERE id = ?",
        (f"{_folder(client, user_id)}/inside", other),
    )
    return "refusing to delete it"


@pytest.mark.parametrize(
    "break_it", [_missing_mark, _different_mark, _linked_folder, _overlapping_folder]
)
def test_an_unsafe_disk_or_folder_refuses_and_the_reason_is_only_logged(
    app_client: AppClient,
    tmp_path: Path,
    caplog: pytest.LogCaptureFixture,
    break_it: Callable[[AppClient, int, Path], str],
) -> None:
    sam = _register(app_client, "Sam")
    reason = break_it(app_client, sam["user"]["id"], tmp_path)
    before = _accounts(app_client)
    caplog.set_level(logging.ERROR)

    response = _delete(app_client, sam["token"])

    assert response.status_code == 409
    assert response.json()["detail"] == {
        "error": "account_deletion_refused",
        "message": REFUSAL,
        "retryable": False,
    }
    assert reason in caplog.text
    assert _accounts(app_client) == before


def test_a_folder_that_cannot_be_examined_refuses(
    app_client: AppClient, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    sam = _register(app_client, "Sam")
    before = _accounts(app_client)

    def unreadable(*args: object, **kwargs: object) -> None:
        raise PermissionError("the folder cannot be read")

    monkeypatch.setattr(accounts, "check_delete_guards", unreadable)

    response = _delete(app_client, sam["token"])

    assert _error(response) == (409, "account_deletion_refused")
    assert "the folder cannot be read" not in response.text
    assert "the folder cannot be read" in caplog.text
    assert "Traceback" in caplog.text
    assert _accounts(app_client) == before


def test_every_hashing_slot_taken_answers_auth_busy_and_marks_nothing(
    app_client: AppClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    sam = _register(app_client, "Sam")
    before = _accounts(app_client)

    def busy(*args: object) -> bool:
        raise passwords.AuthBusy("password hashing is busy")

    monkeypatch.setattr(accounts, "verify_password", busy)

    assert _error(_delete(app_client, sam["token"])) == (503, "auth_busy")
    assert _accounts(app_client) == before


def test_no_session_answers_the_usual_401(app_client: AppClient) -> None:
    app_client.headers.pop("Authorization")

    response = app_client.post("/auth/delete-account", json={"password": PASSWORD})

    assert _error(response) == (401, "auth_required")
    assert response.headers["WWW-Authenticate"] == "Bearer"  # refused before the route


@pytest.fixture
def removal_not_finished(app_client: AppClient, monkeypatch: pytest.MonkeyPatch) -> None:
    """The removal never gets to the account: the answer is as if it takes too long."""

    class Unfinished(Future):
        def result(self, timeout: float | None = None) -> bool:
            raise TimeoutError

    worker = app_client.app.state.account_removal_worker
    monkeypatch.setattr(worker, "request", lambda user_id: Unfinished())


# ── the mark ────────────────────────────────────────────────────────────────


@pytest.mark.usefixtures("removal_not_finished")
def test_it_answers_deleting_within_an_hour_and_ends_every_sign_in(
    app_client: AppClient,
) -> None:
    sam = _register(app_client, "Sam")
    second = log_in(app_client, "Sam", PASSWORD)

    response = _delete(app_client, sam["token"])

    assert response.status_code == 200
    assert response.json() == {"status": "deleting", "within_seconds": 3600}
    for token in (sam["token"], second["token"]):
        refused = app_client.get("/auth/me", headers=bearer(token))
        assert _error(refused) == (401, "invalid_token")
    assert (
        sql_rows(app_client, "SELECT * FROM auth_sessions WHERE user_id = ?", (sam["user"]["id"],))
        == []
    )


def test_the_row_has_no_password_hash_and_keeps_the_name_taken(app_client: AppClient) -> None:
    sam = _register(app_client, "Sam")
    user_id = sam["user"]["id"]

    _delete(app_client, sam["token"])

    [(username, key, password_hash, deleting_at)] = sql_rows(
        app_client,
        "SELECT username, username_key, password_hash, deleting_at FROM users WHERE id = ?",
        (user_id,),
    )
    assert (username, key, password_hash) == ("Sam", "sam", "")
    assert deleting_at is not None
    credentials = {"username": "Sam", "password": PASSWORD}
    refused = app_client.post("/auth/login", json=credentials)
    assert _error(refused) == (401, "invalid_credentials")
    taken = app_client.post("/auth/register", json=credentials)
    assert _error(taken) == (409, "username_taken")


def test_the_mark_is_one_transaction(app_client: AppClient) -> None:
    sam = _register(app_client, "Sam")
    before = _accounts(app_client)
    sql_rows(
        app_client,
        "CREATE TRIGGER stop_mark BEFORE DELETE ON auth_sessions "
        "BEGIN SELECT RAISE(ABORT, 'stopped'); END",
    )

    with pytest.raises(sqlite3.IntegrityError):
        app_client.app.state.database.close_account(
            sam["user"]["id"], 1, session_hash=sha256_hex(sam["token"])
        )

    assert _accounts(app_client) == before


def test_a_login_that_verified_just_before_the_mark_is_refused(
    app_client: AppClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    sam = _register(app_client, "Sam")
    database = app_client.app.state.database
    start = database.start_login_session

    def closed_first(**session: object) -> bool:
        database.close_account(sam["user"]["id"], 1, session_hash=sha256_hex(sam["token"]))
        return start(**session)

    monkeypatch.setattr(database, "start_login_session", closed_first)

    response = app_client.post("/auth/login", json={"username": "Sam", "password": PASSWORD})

    assert _error(response) == (401, "invalid_credentials")


def test_a_password_reset_during_the_checks_leaves_the_account(
    app_client: AppClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    sam = _register(app_client, "Sam")
    database = app_client.app.state.database
    check = accounts.check_delete_guards

    def reset_first(db: Database, user: dict, paths: DeletePaths) -> None:
        database.set_password_hash_and_revoke_sessions(sam["user"]["id"], "new hash", 1)
        check(db, user, paths)

    monkeypatch.setattr(accounts, "check_delete_guards", reset_first)

    response = _delete(app_client, sam["token"])

    assert _error(response) == (401, "invalid_token")
    assert sql_rows(
        app_client,
        "SELECT username, password_hash, deleting_at FROM users WHERE id = ?",
        (sam["user"]["id"],),
    ) == [("Sam", "new hash", None)]


def test_an_account_closed_during_the_password_check_answers_401(
    app_client: AppClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    sam = _register(app_client, "Sam")
    database = app_client.app.state.database
    verify = accounts.verify_password

    def closed_first(settings: Settings, stored_hash: str, password: str) -> bool:
        database.close_account(sam["user"]["id"], 1, session_hash=sha256_hex(sam["token"]))
        return verify(settings, stored_hash, password)

    monkeypatch.setattr(accounts, "verify_password", closed_first)

    assert _error(_delete(app_client, sam["token"])) == (401, "invalid_token")


def test_an_account_closed_before_its_row_is_read_answers_401(
    app_client: AppClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    sam = _register(app_client, "Sam")
    database = app_client.app.state.database
    get_user = database.get_user

    def closed_first(user_id: int) -> dict | None:
        database.close_account(user_id, 1, session_hash=sha256_hex(sam["token"]))
        return get_user(user_id)

    monkeypatch.setattr(database, "get_user", closed_first)

    assert _error(_delete(app_client, sam["token"])) == (401, "invalid_token")


# ── afterwards ──────────────────────────────────────────────────────────────


def test_users_list_shows_it_as_deleting_and_users_delete_finishes_it(
    open_app_client: OpenAppClient, tmp_path: Path
) -> None:
    with open_app_client() as client:
        sam = _register(client, "Sam")
        _delete(client, sam["token"])
        settings = client.app.state.settings

    # The server is stopped now, as ``users delete`` needs.
    listed = run_cli(settings, tmp_path, "users", "list").out
    deleted = run_cli(settings, tmp_path, "users", "delete", "Sam", confirm=lambda _: "Sam")

    header, *rows = [line.split("\t") for line in listed.splitlines()]
    [row] = [dict(zip(header, r, strict=True)) for r in rows if r[1] == "Sam"]
    assert row["id"] == str(sam["user"]["id"])
    assert row["deleting"] != "-"
    assert deleted.code == 0, deleted.err
    assert "\tSam\t" not in run_cli(settings, tmp_path, "users", "list").out


@pytest.mark.usefixtures("removal_not_finished")
def test_the_next_start_removes_the_marked_accounts_files_and_rows(
    app_client: AppClient,
) -> None:
    database = app_client.app.state.database
    settings = app_client.app.state.settings
    sam = _register(app_client, "Sam")
    user_id = sam["user"]["id"]
    folder = _folder(app_client, user_id)
    track = flac_track(settings.music_library_dir / folder / "Lucky.flac", "Lucky")
    assert Library(database, user_id).add_track(track)
    imports = settings.user_import_dir / folder
    (imports / "waiting.flac").write_bytes(b"waiting")
    _delete(app_client, sam["token"])

    resume_user_deletes(database, DeletePaths.from_settings(settings))

    assert database.get_user(user_id) is None
    assert not (settings.music_library_dir / folder).exists()
    assert not imports.exists()
    again = _register(app_client, "Sam")
    assert again["user"]["id"] != user_id
    assert _folder(app_client, again["user"]["id"]) == folder
    assert (settings.user_import_dir / _folder(app_client, again["user"]["id"])).is_dir()
    assert app_client.get("/auth/me", headers=bearer(again["token"])).status_code == 200
