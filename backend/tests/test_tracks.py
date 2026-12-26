"""``PATCH /tracks/{uuid}`` with ``write_mode`` ``db_and_master``: one user may have
only a few file-writing edits at once, so another user's edit is not refused."""

import threading
from collections.abc import Iterator
from typing import NoReturn

import httpx
import pytest

from app.database import TrackNotFound
from app.library import Library
from app.routers import request_slot
from app.routers import tracks as tracks_router
from app.services.work_pool import WorkSource
from tests.auth_helpers import create_session
from tests.conftest import AppClient, OpenAppClient
from tests.owned_database import add_test_user

SOME_UUID = "00000000-0000-4000-8000-000000000001"
BUSY = {
    "detail": {
        "error": "server_busy",
        "message": "The server is busy. Nothing was changed.",
        "retryable": True,
        "retry_after_s": 5,
    }
}


class _Slot:
    def release(self) -> None:
        pass


_Rig = tuple[AppClient, int, dict[str, str], list[WorkSource | str]]


@pytest.fixture
def rig(open_app_client: OpenAppClient, monkeypatch: pytest.MonkeyPatch) -> Iterator[_Rig]:
    """A started app whose pool is a stand-in granting every request (recorded)
    and whose editor writes nothing; the admin's id and a second user's headers."""
    asked: list[WorkSource | str] = []

    def acquire_for(pool: object, source: WorkSource | str, **kwargs: object) -> _Slot:
        asked.append(source)
        return _Slot()

    monkeypatch.setattr(request_slot, "acquire_for", acquire_for)
    with open_app_client() as client:
        monkeypatch.setattr(client.app.state.track_editor, "apply_edit", lambda *a, **k: (8, True))
        db = client.app.state.database
        other = add_test_user(db, "bea")
        headers = {"Authorization": f"Bearer {create_session(db, other).token}"}
        yield client, client.app.state.admin_library.owner_id, headers, asked


def _master_edit(
    client: AppClient,
    headers: dict[str, str] | None = None,
    track: str = "00000000-0000-4000-8000-000000000001",
) -> httpx.Response:
    return client.patch(
        f"/tracks/{track}",
        json={"base_revision": 7, "write_mode": "db_and_master", "title": "New"},
        headers=headers,
    )


def test_a_users_third_edit_at_once_is_refused_at_once_and_another_users_is_not(
    rig: _Rig,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    client, admin, other_headers, asked = rig
    editor = client.app.state.track_editor
    inside = threading.Semaphore(0)
    go = threading.Event()

    def apply_edit(library: Library, **kwargs: object) -> tuple[int, bool]:
        if library.owner_id == admin:  # the admin's edits stay inside until released
            inside.release()
            assert go.wait(timeout=30)
        return 8, True

    monkeypatch.setattr(editor, "apply_edit", apply_edit)
    results = []
    # Two different tracks: edits of one track take its lock one after the other.
    held = [
        threading.Thread(
            target=lambda n=n: results.append(
                _master_edit(client, track=f"00000000-0000-4000-8000-00000000010{n}")
            )
        )
        for n in range(2)
    ]
    for t in held:
        t.start()
    try:
        assert inside.acquire(timeout=30) and inside.acquire(timeout=30)
        asked_before = len(asked)

        over = _master_edit(client)
        other = _master_edit(client, other_headers)
    finally:
        go.set()
        for t in held:
            t.join()

    assert asked_before == 2
    assert over.status_code == 503 and over.json() == BUSY
    assert over.headers["Retry-After"] == "5"
    assert len(asked) == 3  # the refused edit never asked the pool; the other user's did
    assert other.status_code == 200, other.text
    assert [r.status_code for r in results] == [200, 200]


def test_every_way_out_of_an_edit_gives_its_count_back(
    rig: _Rig,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    client, admin, _, _ = rig
    counts = client.app.state.tag_edit_counts
    for _ in range(tracks_router.TAG_EDITS_PER_USER - 1):
        assert counts.take(admin)  # one place is left
    editor = client.app.state.track_editor

    def raising(*args: object, **kwargs: object) -> NoReturn:
        raise TrackNotFound(SOME_UUID)

    real_apply = editor.apply_edit
    monkeypatch.setattr(editor, "apply_edit", raising)
    assert _master_edit(client).status_code == 404  # an edit that fails
    monkeypatch.setattr(editor, "apply_edit", real_apply)
    assert _master_edit(client).status_code == 200  # one that succeeds
    monkeypatch.setattr(request_slot, "acquire_for", lambda *a, **k: None)
    assert _master_edit(client).json() == BUSY  # the pool had no slot
    monkeypatch.setattr(request_slot, "acquire_for", lambda *a, **k: _Slot())

    assert _master_edit(client).status_code == 200  # the place is still free


def test_an_edit_that_writes_only_the_database_takes_no_count(
    rig: _Rig,
) -> None:
    client, admin, _, asked = rig
    counts = client.app.state.tag_edit_counts
    for _ in range(tracks_router.TAG_EDITS_PER_USER):
        assert counts.take(admin)

    r = client.patch(
        f"/tracks/{SOME_UUID}",
        json={"base_revision": 7, "write_mode": "db_only", "title": "New"},
    )

    assert r.status_code == 200, r.text
    assert asked == []


def test_the_count_is_read_and_written_only_while_its_lock_is_held() -> None:
    counts = tracks_router.TagEditCounts()
    seen = []

    class Recording(dict):
        # Every access to the count notes whether the lock was held at that moment.
        def get(self, *args: object) -> int | None:
            seen.append(counts._lock.locked())
            return super().get(*args)

        def __setitem__(self, key: int, value: int) -> None:
            seen.append(counts._lock.locked())
            super().__setitem__(key, value)

        def pop(self, *args: object) -> int | None:
            seen.append(counts._lock.locked())
            return super().pop(*args)

    counts._held = Recording()

    answers = [counts.take(1), counts.take(1), counts.take(1)]
    counts.give_back(1)
    counts.give_back(1)

    assert answers == [True, True, False]
    assert len(seen) == 9
    assert all(seen)
