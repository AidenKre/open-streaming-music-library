"""Registering creates the user's import folder, or adopts a pre-staged one,
and scans it."""

import contextlib
import errno
import logging
from collections.abc import Callable, Iterator
from concurrent.futures import Future
from pathlib import Path
from types import SimpleNamespace
from typing import NoReturn

import pytest

from app.services.waiting_work import LOOK_INTERVAL_S, WaitingWork
from tests.conftest import AppClient, OpenAppClient
from tests.import_startup_fixtures import (
    WATCH,
    _drain_imports,
    _tone,
    requires_ffmpeg,
)
from tests.rows import stored_tracks
from tests.test_import_startup import _titles

pytestmark = pytest.mark.usefixtures("fast_stability_poll")

PASSWORD = "correct horse battery"


def _register(client: AppClient, username: str) -> int:
    response = client.post("/auth/register", json={"username": username, "password": PASSWORD})
    assert response.status_code == 201, response.text
    return response.json()["user"]["id"]


def _register_and_wait_for_the_scan(
    client: AppClient, username: str, monkeypatch: pytest.MonkeyPatch
) -> int:
    """Register, then wait for what the sign-up handed to the user watcher's
    executor (the later scan of the folder), so the test goes on after it."""
    executor = client.app.state.user_file_watcher.executor
    real_submit = executor.submit
    handed: list[Future[object]] = []

    def submit(fn: Callable[..., object], *args: object, **kwargs: object) -> Future[object]:
        handed.append(real_submit(fn, *args, **kwargs))
        return handed[-1]

    monkeypatch.setattr(executor, "submit", submit)
    user_id = _register(client, username)
    for future in handed:
        future.result(timeout=10)
    return user_id


def test_signup_creates_the_users_import_folder(app_client: AppClient, tmp_path: Path) -> None:
    _register(app_client, "alex")

    assert (tmp_path / "import-users" / "alex").is_dir()


@requires_ffmpeg
def test_signup_adopts_a_prestaged_folder_and_imports_it(
    open_app_client: OpenAppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    from app.library import Library

    _tone(tmp_path / "import-users" / "Sam" / "Airbag.mp3", "Airbag")
    with open_app_client(env=WATCH) as client:
        _drain_imports(client)  # the startup scan: Sam/ belongs to nobody yet
        assert stored_tracks(client.app.state.admin_library) == []

        sam_id = _register_and_wait_for_the_scan(client, "Sam", monkeypatch)
        _drain_imports(client)

        assert _titles(Library(client.app.state.database, sam_id)) == ["Airbag"]
    # Adopted, not duplicated: no second "sam" folder beside "Sam".
    assert [p.name for p in (tmp_path / "import-users").iterdir() if p.name.lower() == "sam"] == [
        "Sam"
    ]


class _InlineExecutor:
    """Runs a submitted task at once; with ``hold``, keeps it until ``run_held``."""

    def __init__(self) -> None:
        self.hold = False
        self.held: list[tuple[Callable[..., object], tuple[object, ...]]] = []

    def submit(self, fn: Callable[..., object], *args: object) -> None:
        if self.hold:
            self.held.append((fn, args))
        else:
            fn(*args)

    def run_held(self) -> None:
        held, self.held = self.held, []
        for fn, args in held:
            fn(*args)


class _RecordingWatcher:
    def __init__(self) -> None:
        self.scanned = []
        self.executor = _InlineExecutor()

    def scan_existing(self, directory: Path | None = None) -> None:
        self.scanned.append(directory)


@contextlib.contextmanager
def _full_disk_at_signup(
    client: AppClient, monkeypatch: pytest.MonkeyPatch
) -> Iterator[SimpleNamespace]:
    """Signup's folder creation raises ENOSPC while ``failing`` holds; the app's
    list of waiting work is one with a fake clock and a fake free-space reader
    (its pass called directly) and the user watcher records its scans."""
    from app.services import import_folders

    real_ensure = import_folders.ensure_user_import_folder
    probe = SimpleNamespace(
        creates=[], asked=[], failing=True, free=0, now=[1000.0], watcher=_RecordingWatcher()
    )

    def ensure(user_import_dir: Path, folder: str) -> Path:
        probe.creates.append(folder)
        if probe.failing:
            raise OSError(errno.ENOSPC, "No space left on device")
        return real_ensure(user_import_dir, folder)

    def reader(directory: Path) -> SimpleNamespace:
        probe.asked.append(Path(directory))
        return SimpleNamespace(free=probe.free)

    monkeypatch.setattr(import_folders, "ensure_user_import_folder", ensure)
    state = client.app.state
    real_waiting, real_watcher = state.waiting_work, state.user_file_watcher
    probe.waiting = WaitingWork(clock=lambda: probe.now[0], reader=reader)
    state.waiting_work, state.user_file_watcher = probe.waiting, probe.watcher

    def look() -> None:
        probe.now[0] += LOOK_INTERVAL_S
        probe.waiting.pass_due(probe.now[0])

    probe.look = look
    try:
        yield probe
    finally:
        state.waiting_work, state.user_file_watcher = real_waiting, real_watcher


def _waiting_lines(caplog: pytest.LogCaptureFixture) -> list[str]:
    return [r.getMessage() for r in caplog.records if "could not be made now" in r.getMessage()]


def test_signup_folder_full_disk_retries_setup_for_the_same_live_owner(
    app_client: AppClient,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
) -> None:
    caplog.set_level(logging.WARNING)
    user_import_dir = tmp_path / "import-users"
    with _full_disk_at_signup(app_client, monkeypatch) as probe:
        _register(app_client, "alex")  # the account exists: signup answers 201
        assert probe.creates == ["alex"]
        assert not (user_import_dir / "alex").exists()

        probe.failing = False
        probe.look()  # no room yet on the import tree: nothing is tried
        assert probe.creates == ["alex"]

        probe.free = 10**12
        probe.failing = True
        probe.look()  # room again, but the disk still refuses: it waits on, no second line
        assert probe.creates == ["alex", "alex"]

        probe.failing = False
        probe.look()
        assert probe.creates == ["alex", "alex", "alex"]
        assert (user_import_dir / "alex").is_dir()
        assert probe.watcher.scanned == [user_import_dir / "alex"]

        assert probe.waiting._entries == {}  # done: the wait has ended
        probe.look()
        assert probe.creates == ["alex", "alex", "alex"]
        assert probe.watcher.scanned == [user_import_dir / "alex"]

    # The room asked is the user import tree's, never the music library's.
    assert set(probe.asked) == {user_import_dir}
    assert _waiting_lines(caplog) == [
        "The import folder alex could not be made now (the disk is full); it is tried again later."
    ]


@pytest.mark.parametrize("ends", ["deleting", "deleted", "folder_changed"])
def test_signup_folder_wait_is_discarded_when_the_owner_is_no_longer_eligible(
    app_client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, ends: str
) -> None:
    database = app_client.app.state.database
    with _full_disk_at_signup(app_client, monkeypatch) as probe:
        sam_id = _register(app_client, "sam")
        if ends == "deleting":
            database.mark_user_deleting(sam_id, 1)
        elif ends == "deleted":
            with database._connection(commit=True) as conn:
                for table in ("auth_sessions", "user_settings"):
                    conn.execute(f"DELETE FROM {table} WHERE user_id = ?", (sam_id,))
            database.delete_user_row(sam_id)
        else:
            with database._connection(commit=True) as conn:
                conn.execute("UPDATE users SET library_folder = 'sam-2' WHERE id = ?", (sam_id,))

        probe.free = 10**12
        probe.failing = False
        probe.look()
        probe.look()

    assert probe.creates == ["sam"]
    assert not (tmp_path / "import-users" / "sam").exists()
    assert probe.watcher.scanned == []


def test_signup_folder_other_failure_does_not_wait(
    app_client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    with _full_disk_at_signup(app_client, monkeypatch) as probe:
        from app.services import import_folders

        def denied(user_import_dir: Path, folder: str) -> NoReturn:
            probe.creates.append(folder)
            raise PermissionError(errno.EACCES, "Permission denied")

        monkeypatch.setattr(import_folders, "ensure_user_import_folder", denied)
        _register(app_client, "kim")
        probe.free = 10**12
        probe.look()

    assert probe.creates == ["kim"]


def test_signup_folder_hand_back_only_submits_the_setup_to_the_watchers_executor(
    app_client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    user_import_dir = tmp_path / "import-users"
    with _full_disk_at_signup(app_client, monkeypatch) as probe:
        _register(app_client, "alex")
        probe.watcher.executor.hold = True
        probe.free = 10**12
        probe.failing = False

        probe.look()  # the list's thread: no database read, no folder, no scan
        assert probe.creates == ["alex"]
        assert not (user_import_dir / "alex").exists()
        assert probe.watcher.scanned == []
        assert len(probe.watcher.executor.held) == 1

        probe.watcher.executor.run_held()  # the executor's thread does the setup
        assert probe.creates == ["alex", "alex"]
        assert (user_import_dir / "alex").is_dir()
        assert probe.watcher.scanned == [user_import_dir / "alex"]
        assert probe.waiting._entries == {}


@pytest.mark.parametrize("existed", [False, True])
def test_signup_folder_made_for_an_owner_deleted_meanwhile_is_removed_again(
    app_client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, existed: bool
) -> None:
    from app.services import import_folders

    user_import_dir = tmp_path / "import-users"
    database = app_client.app.state.database
    with _full_disk_at_signup(app_client, monkeypatch) as probe:
        sam_id = _register(app_client, "sam")
        made_by_ensure = import_folders.ensure_user_import_folder

        def ensure_then_deleted(user_import_dir: Path, folder: str) -> Path:
            made = made_by_ensure(user_import_dir, folder)
            database.mark_user_deleting(
                sam_id, 1
            )  # the deletion starts right after the folder is made
            return made

        monkeypatch.setattr(import_folders, "ensure_user_import_folder", ensure_then_deleted)
        if existed:
            (user_import_dir / "sam").mkdir(parents=True)
        probe.free = 10**12
        probe.failing = False
        probe.look()
        probe.look()

        assert probe.creates == ["sam", "sam"]
        assert (user_import_dir / "sam").is_dir() is existed  # a folder that was there stays
        assert probe.watcher.scanned == []
        assert probe.waiting._entries == {}
