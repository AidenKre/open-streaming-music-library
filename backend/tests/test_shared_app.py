"""``tests/shared_app.py``: what one test changes on the shared app is gone for
the next, and the admin's session still works."""

import contextlib
import json
import sqlite3
import threading
from collections.abc import Iterator

import pytest

from app.core.storage_purposes import CONVERSION
from app.services.work_monitor import WORK_STATUS_KEY
from tests import shared_app as shared_app_module
from tests.auth_helpers import create_session
from tests.conftest import bearer
from tests.owned_database import add_test_user
from tests.shared_app import SharedApp, restored_after, start_shared_app
from tests.sqlite_helpers import database_path, sql_rows

# How long the lock test holds the write lock at most: a put-back that waits on
# it without a bound ends after this and fails the test instead of the worker.
PUT_BACK_HANG_BOUND_S = 10.0


@pytest.fixture(scope="module")
def shared(tmp_path_factory: pytest.TempPathFactory) -> Iterator[SharedApp]:
    with contextlib.ExitStack() as stack:
        yield start_shared_app(stack, tmp_path_factory.mktemp("shared-app"))


def _an_override() -> None:
    return None


def test_a_row_a_header_and_an_override_made_inside_one_test_are_gone_after_it(
    shared: SharedApp,
) -> None:
    header = shared.client.headers["Authorization"]
    overrides = dict(shared.client.app.dependency_overrides)

    with restored_after(shared) as client:
        add_test_user(client.app.state.database, "zed")
        client.headers.pop("Authorization")
        client.app.dependency_overrides[_an_override] = _an_override

    assert sql_rows(shared.client, "SELECT count(*) FROM users WHERE username = 'zed'") == [(0,)]
    assert shared.client.headers["Authorization"] == header
    assert shared.client.app.dependency_overrides == overrides
    with restored_after(shared) as client:
        assert client.get("/settings/integrations/lastfm").status_code == 200


def test_the_same_user_can_be_added_in_two_tests_in_a_row(shared: SharedApp) -> None:
    for _ in range(2):
        with restored_after(shared) as client:
            add_test_user(client.app.state.database, "zed")


def test_a_session_signed_in_inside_one_test_is_gone_after_it(shared: SharedApp) -> None:
    with restored_after(shared) as client:
        uid = add_test_user(client.app.state.database, "zed")
        headers = bearer(create_session(client.app.state.database, uid).token)
        assert client.get("/settings/integrations/lastfm", headers=headers).status_code == 200

    with restored_after(shared) as client:
        assert client.get("/settings/integrations/lastfm", headers=headers).status_code == 401


def test_a_reservation_a_queued_job_and_a_cookie_made_inside_one_test_are_gone_after_it(
    shared: SharedApp,
) -> None:
    with restored_after(shared) as client:
        library = client.app.state.admin_library
        client.app.state.storage_ledger.reserve(
            owner_id=library.owner_id, purpose=CONVERSION, nbytes=1, subject_ref="left-behind"
        )
        library.insert_conversion_job("left-behind", "aac", "m4a", 192)
        client.cookies.set("left_behind", "1")
        assert sql_rows(client, "SELECT count(*) FROM storage_reservations") == [(1,)]
        assert sql_rows(client, "SELECT count(*) FROM conversion_jobs") == [(1,)]

    assert sql_rows(shared.client, "SELECT count(*) FROM storage_reservations") == [(0,)]
    assert sql_rows(shared.client, "SELECT count(*) FROM conversion_jobs") == [(0,)]
    assert shared.client.cookies.get("left_behind") is None


def test_a_lock_left_held_fails_the_put_back_with_a_clear_message(
    shared: SharedApp, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(shared_app_module, "PUT_BACK_LOCK_WAIT_S", 0.05)
    held, release = threading.Event(), threading.Event()

    def hold_the_write_lock() -> None:
        conn = sqlite3.connect(database_path(shared.client), isolation_level=None)
        try:
            conn.execute("BEGIN IMMEDIATE")
            held.set()
            release.wait(PUT_BACK_HANG_BOUND_S)
        finally:
            conn.close()

    holder = threading.Thread(target=hold_the_write_lock)
    holder.start()
    try:
        assert held.wait(PUT_BACK_HANG_BOUND_S)
        with pytest.raises(pytest.fail.Exception) as failed, restored_after(shared):
            pass
    finally:
        release.set()
        holder.join()

    assert str(failed.value) == (
        "the shared app's database is still locked by the test that just ran: it left "
        "a transaction open"
    )
    with restored_after(shared) as client:
        assert client.get("/settings/integrations/lastfm").status_code == 200


def test_the_background_writers_have_ended_and_the_work_status_is_stored(
    shared: SharedApp,
) -> None:
    state = shared.client.app.state
    assert not state.work_monitor.is_alive()
    assert not state.size_pass.is_alive()
    assert not state.journal_finisher.is_alive()
    raw = state.database.get_setting(WORK_STATUS_KEY)
    assert raw
    assert isinstance(json.loads(raw)["taken_at"], int)
