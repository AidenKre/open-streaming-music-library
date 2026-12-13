"""Start-up creates every live user's import folder; one folder that cannot be
made must not keep the server down."""

import errno
import logging
from collections.abc import Callable
from pathlib import Path
from typing import TypedDict
from unittest.mock import MagicMock

import pytest

from app.database.database import Database
from app.library_folders import FolderChoice
from app.services.import_folders import ImportDispatcher, ensure_user_import_folders
from app.services.waiting_work import WaitingWork


def _users() -> list[dict]:
    return [
        {"id": 1, "library_folder": "sam", "deleting_at": None},
        {"id": 2, "library_folder": "ann", "deleting_at": None},
    ]


def test_a_stray_file_at_a_users_folder_name_does_not_stop_the_others(
    tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    (tmp_path / "sam").write_text("not a folder")

    with caplog.at_level(logging.WARNING):
        waiting = ensure_user_import_folders(tmp_path, _users())

    assert (tmp_path / "ann").is_dir()
    assert waiting == []
    lines = [r.getMessage() for r in caplog.records if "could not be made" in r.getMessage()]
    assert len(lines) == 1
    assert "user 1" in lines[0] and "EEXIST" in lines[0]
    assert "files for that user are not imported until it exists" in lines[0]


def test_a_full_disk_names_the_user_for_a_wait(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    real_mkdir: Callable[..., None] = Path.mkdir

    def mkdir(self: Path, *args: int, **kwargs: int) -> None:
        if self.name == "sam":
            raise OSError(errno.ENOSPC, "No space left on device")
        return real_mkdir(self, *args, **kwargs)

    monkeypatch.setattr(Path, "mkdir", mkdir)

    with caplog.at_level(logging.WARNING):
        waiting = ensure_user_import_folders(tmp_path, _users())

    assert [user["id"] for user in waiting] == [1]
    assert (tmp_path / "ann").is_dir()
    lines = [r.getMessage() for r in caplog.records if "could not be made" in r.getMessage()]
    assert len(lines) == 1 and "user 1" in lines[0] and "ENOSPC" in lines[0]


class _HoldingExecutor:
    """Keeps what is submitted until the test runs it."""

    def __init__(self, refuse: bool = False) -> None:
        self.refuse = refuse
        self.held = []

    def submit(self, fn: Callable[..., object], *args: object) -> None:
        if self.refuse:
            raise RuntimeError("cannot schedule new futures after shutdown")
        self.held.append((fn, args))

    def run_held(self) -> None:
        held, self.held = self.held, []
        for fn, args in held:
            fn(*args)


class _Watcher:
    def __init__(self, executor: _HoldingExecutor, fail: Exception | None = None) -> None:
        self.executor = executor
        self.fail = fail
        self.scanned = []

    def scan_existing(self, directory: Path | None = None) -> None:
        self.scanned.append(directory)
        if self.fail is not None:
            raise self.fail


def _choice(folder: str) -> FolderChoice:
    from app.library_folders import FolderChoice

    return FolderChoice(folder=folder, adopted_import_dir=None)


class _SignupArgs(TypedDict):
    owner_id: int
    database: Database
    waiting_work: WaitingWork
    floor: int


def _signup_args() -> _SignupArgs:
    return {"owner_id": 1, "database": MagicMock(), "waiting_work": MagicMock(), "floor": 0}


def test_signup_makes_the_folder_at_once_and_scans_it_later(tmp_path: Path) -> None:
    from app.services.import_folders import prepare_signup_import_folder

    watcher = _Watcher(_HoldingExecutor())

    prepare_signup_import_folder(tmp_path, _choice("sam"), watcher, **_signup_args())

    assert (tmp_path / "sam").is_dir()
    assert watcher.scanned == []
    watcher.executor.run_held()
    assert watcher.scanned == [tmp_path / "sam"]


def test_a_failing_later_scan_is_logged_and_does_not_raise(
    tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    from app.services.import_folders import prepare_signup_import_folder

    watcher = _Watcher(_HoldingExecutor(), fail=OSError(errno.EIO, "I/O error"))
    prepare_signup_import_folder(tmp_path, _choice("sam"), watcher, **_signup_args())

    with caplog.at_level(logging.ERROR):
        watcher.executor.run_held()

    assert any("could not prepare import folder for sam" in r.getMessage() for r in caplog.records)


def test_any_failure_in_the_later_scan_is_logged_and_does_not_raise(
    tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    """The later scan runs where nobody reads its result: an error that is not
    an OSError must still leave a line, not vanish."""
    from app.services.import_folders import prepare_signup_import_folder

    watcher = _Watcher(_HoldingExecutor(), fail=RuntimeError("bug"))
    prepare_signup_import_folder(tmp_path, _choice("sam"), watcher, **_signup_args())

    with caplog.at_level(logging.ERROR):
        watcher.executor.run_held()

    lines = [
        r.getMessage()
        for r in caplog.records
        if r.getMessage() == "could not prepare import folder for sam"
    ]
    assert len(lines) == 1


def test_a_stopped_executor_skips_the_scan(tmp_path: Path) -> None:
    from app.services.import_folders import prepare_signup_import_folder

    watcher = _Watcher(_HoldingExecutor(refuse=True))

    prepare_signup_import_folder(tmp_path, _choice("sam"), watcher, **_signup_args())

    assert (tmp_path / "sam").is_dir()
    assert watcher.scanned == []


def _dispatcher(tmp_path: Path, users: list[dict]) -> ImportDispatcher:
    from app.services.import_folders import ImportDispatcher

    class _Users:
        def list_user_folders(self) -> list[dict]:
            return users

    database = _Users()
    return ImportDispatcher(
        user_import_dir=tmp_path,
        database=database,
        make_pipeline=lambda user: pytest.fail("no pipeline"),
    )


def _operator_lines(caplog: pytest.LogCaptureFixture, text: str) -> list[str]:
    return [
        r.getMessage()
        for r in caplog.records
        if r.name == "uvicorn.error" and r.levelno == logging.WARNING and text in r.getMessage()
    ]


def test_files_in_a_folder_no_user_owns_are_warned_about_once(
    tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    dispatcher = _dispatcher(tmp_path, [])

    with caplog.at_level(logging.WARNING):
        assert dispatcher.dispatch(tmp_path / "nobody" / "a.flac") is None
        assert dispatcher.dispatch(tmp_path / "nobody" / "b.flac") is None
        assert dispatcher.dispatch(tmp_path / "other" / "c.flac") is None

    assert _operator_lines(caplog, "nobody") == [
        "The folder nobody in the folder of the users' import folders belongs to no user, so"
        " its files are not imported; `python -m app.cli users list` shows each user's folder."
    ]
    assert len(_operator_lines(caplog, "other")) == 1


def test_files_directly_in_the_root_are_warned_about_once(
    tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    dispatcher = _dispatcher(tmp_path, [])

    with caplog.at_level(logging.WARNING):
        dispatcher.dispatch(tmp_path / "a.flac")
        dispatcher.dispatch(tmp_path / "b.flac")

    assert _operator_lines(caplog, "directly") == [
        "Files placed directly in the folder of the users' import folders are not imported:"
        " each user's files go in that user's own folder inside it."
    ]


def test_files_of_a_user_being_deleted_are_warned_about_once(
    tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    users = [{"id": 7, "library_folder": "sam", "deleting_at": 5}]
    dispatcher = _dispatcher(tmp_path, users)

    with caplog.at_level(logging.WARNING):
        dispatcher.dispatch(tmp_path / "sam" / "a.flac")
        dispatcher.dispatch(tmp_path / "sam" / "b.flac")

    assert _operator_lines(caplog, "user 7") == [
        "Files in the import folder of user 7 are not imported: that user is being deleted."
    ]


def test_the_set_of_folders_named_stays_bounded(
    tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    from app.services import import_folders

    dispatcher = _dispatcher(tmp_path, [])

    with caplog.at_level(logging.WARNING):
        for number in range(import_folders.WARNED_FOLDERS_MAX + 5):
            dispatcher.dispatch(tmp_path / f"f{number}" / "a.flac")

    assert len(dispatcher._warned) == import_folders.WARNED_FOLDERS_MAX
