"""The disk marks: one value in a file in the music folder, a file in the user
import folder and the settings. Start-up writes it once; anything else than
three equal copies is "not proven"."""

from collections.abc import Callable
from pathlib import Path

import pytest
from fastapi.testclient import TestClient
from watchdog.events import FileCreatedEvent

from app.config import Settings
from app.database.database import Database
from app.services import disk_marks
from app.services.disk_marks import (
    MARK_FILE,
    MARK_KEY,
    create_disk_marks_if_none,
    disk_mark_problem,
)
from app.services.file_watcher import FileWatcher
from app.services.import_outcome import ImportOutcome
from tests.cli_fixtures import cli_settings, open_server_database
from tests.conftest import ConfigureApp, VirtualWait
from tests.crash import Crash


def _marks(settings: Settings) -> tuple[Path, Path]:
    return (
        settings.music_library_dir / MARK_FILE,
        settings.user_import_dir / MARK_FILE,
    )


@pytest.fixture
def marked(tmp_path: Path) -> tuple[Settings, Database]:
    settings = cli_settings(tmp_path)
    settings.music_library_dir.mkdir()
    settings.user_import_dir.mkdir()
    db = open_server_database(settings)
    create_disk_marks_if_none(db, settings.music_library_dir, settings.user_import_dir)
    return settings, db


def _problem(settings: Settings, db: Database) -> str | None:
    return disk_mark_problem(db, settings.music_library_dir, settings.user_import_dir)


def _start(configure_app: ConfigureApp) -> Database:
    main = configure_app(encoders=())
    with TestClient(main.app):
        return main.app.state.database


def test_the_first_start_writes_one_value_to_both_files_and_the_setting(
    configure_app: ConfigureApp, tmp_path: Path
) -> None:
    db = _start(configure_app)

    value = db.read_setting(MARK_KEY)
    assert value
    assert (tmp_path / "music" / MARK_FILE).read_text() == value
    assert (tmp_path / "import-users" / MARK_FILE).read_text() == value


def test_a_later_start_never_writes_the_files_again(
    configure_app: ConfigureApp, tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    value = _start(configure_app).read_setting(MARK_KEY)
    (tmp_path / "music" / MARK_FILE).unlink()
    (tmp_path / "import-users" / MARK_FILE).write_text("another disk")

    db = _start(configure_app)

    assert db.read_setting(MARK_KEY) == value
    assert not (tmp_path / "music" / MARK_FILE).exists()
    assert (tmp_path / "import-users" / MARK_FILE).read_text() == "another disk"
    assert caplog.text.count("Account deletion is stopped") == 1  # also with none waiting


def test_each_value_is_random(tmp_path: Path) -> None:
    values = set()
    for name in ("one", "two"):
        settings = cli_settings(tmp_path / name)
        settings.music_library_dir.mkdir(parents=True)
        settings.user_import_dir.mkdir()
        db = open_server_database(settings)
        create_disk_marks_if_none(db, settings.music_library_dir, settings.user_import_dir)
        values.add(db.read_setting(MARK_KEY))
    assert len(values) == 2


def test_the_setting_is_stored_after_both_files(
    marked: tuple[Settings, Database], monkeypatch: pytest.MonkeyPatch
) -> None:
    settings, db = marked
    music_mark, import_mark = _marks(settings)
    seen = []

    def stop(key: str, value: str) -> None:
        seen.append((music_mark.read_text() == value, import_mark.read_text() == value))
        raise Crash()

    old = db.read_setting(MARK_KEY)
    monkeypatch.setattr(db, "set_setting", stop)
    with pytest.raises(Crash):
        disk_marks.overwrite_disk_marks(db, settings.music_library_dir, settings.user_import_dir)

    assert seen == [(True, True)]
    assert db.read_setting(MARK_KEY) == old
    assert _problem(settings, db) is not None


def test_a_file_that_cannot_be_written_stores_nothing_and_the_next_start_writes(
    tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    settings = cli_settings(tmp_path)
    settings.music_library_dir.mkdir()
    blocker = settings.user_import_dir / MARK_FILE
    blocker.mkdir(parents=True)
    db = open_server_database(settings)

    create_disk_marks_if_none(db, settings.music_library_dir, settings.user_import_dir)

    assert db.read_setting(MARK_KEY) is None
    assert "disk marks could not be written" in caplog.text
    blocker.rmdir()
    create_disk_marks_if_none(db, settings.music_library_dir, settings.user_import_dir)
    assert _problem(settings, db) is None


def test_a_setting_that_cannot_be_read_writes_nothing(
    marked: tuple[Settings, Database], monkeypatch: pytest.MonkeyPatch
) -> None:
    settings, db = marked
    music_mark, _ = _marks(settings)
    music_mark.unlink()

    def fail(key: str) -> str | None:
        raise OSError("no disk")

    monkeypatch.setattr(db, "read_setting", fail)

    with pytest.raises(OSError, match="no disk"):
        create_disk_marks_if_none(db, settings.music_library_dir, settings.user_import_dir)
    assert not music_mark.exists()
    assert "could not be read" in str(_problem(settings, db))


def _remove(mark: Path) -> None:
    mark.unlink()


def _change(mark: Path) -> None:
    mark.write_text("0" * 32)


def _append_newline(mark: Path) -> None:
    mark.write_text(mark.read_text() + "\n")


def _make_folder(mark: Path) -> None:
    mark.unlink()
    mark.mkdir()


def _link_to_a_copy(mark: Path) -> None:
    copy = mark.parent / "copy"
    mark.rename(copy)
    mark.symlink_to(copy)


@pytest.mark.parametrize(
    "damage,reason",
    [
        (_remove, "is missing"),
        (_change, "is different"),
        (_append_newline, "is different"),
        (_make_folder, "could not be read"),
        (_link_to_a_copy, "could not be read"),
    ],
)
@pytest.mark.parametrize(
    "which,folder",
    [(0, "music folder (MUSIC_LIBRARY_DIR)"), (1, "user import folder (USER_IMPORT_DIR)")],
)
def test_anything_but_the_exact_value_in_either_folder_is_not_proven(
    marked: tuple[Settings, Database],
    which: int,
    folder: str,
    damage: Callable[[Path], None],
    reason: str,
) -> None:
    settings, db = marked
    assert _problem(settings, db) is None

    damage(_marks(settings)[which])

    problem = str(_problem(settings, db))
    assert f"in the {folder} {reason}" in problem
    assert str(settings.app_data_dir.parent) not in problem
    assert problem.count("the mark file") == 1


@pytest.mark.parametrize("stored", [None, ""])
def test_without_a_stored_value_nothing_is_proven(tmp_path: Path, stored: str | None) -> None:
    settings = cli_settings(tmp_path)
    db = open_server_database(settings)
    for mark in _marks(settings):
        mark.parent.mkdir()
        mark.write_text("")
    if stored is not None:
        db.set_setting(MARK_KEY, stored)

    assert "no disk mark is stored" in str(_problem(settings, db))


def test_the_marks_name_carries_no_product_name() -> None:
    assert MARK_FILE.startswith(".")
    for name in ("osml", "aiden", "music", "library", "stream"):
        assert name not in MARK_FILE.lower()


def test_the_import_watcher_ignores_the_mark_file(
    tmp_path: Path, virtual_stability: VirtualWait
) -> None:
    mark = tmp_path / MARK_FILE
    mark.write_text("value")
    song = tmp_path / "song.flac"
    song.write_bytes(b"x")
    offered = []

    def take(path: Path) -> ImportOutcome:
        offered.append(path)
        return ImportOutcome.IMPORTED

    watcher = FileWatcher(tmp_path, take, pool=None, threads=1, quiet_window_s=1.0, poll_s=0.2)
    watcher.on_created(FileCreatedEvent(str(mark)))
    watcher.scan_existing()
    watcher.executor.shutdown(wait=True)

    assert offered == [song]
    assert mark.read_text() == "value"
