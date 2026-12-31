"""Resume at boot: the server finishes an interrupted ``users delete`` in
``_startup_locked`` right after the master-admin bootstrap, before the
reconciles, the cover-art backfill, the encoder startup and the watchers.

``configure_app`` points the app at tmp_path/data, music, import and
import-users, the same directories ``cli_settings`` uses.
"""

import logging
import shutil
import threading
from collections.abc import Callable
from pathlib import Path
from types import ModuleType
from typing import NoReturn

import pytest
from fastapi.testclient import TestClient

from app.services import audio_identity, ingestion, user_delete
from app.services.disk_marks import MARK_FILE
from app.services.file_watcher import ImportFolderLook
from app.services.user_delete import DeletePaths, run_user_delete
from tests.cli_fixtures import sql
from tests.conftest import ConfigureApp, VirtualWait
from tests.crash import Crash
from tests.observer_stand_in import InertObserver
from tests.rows import must
from tests.user_delete_world import World, exists


@pytest.fixture(autouse=True)
def tool_versions_known(monkeypatch: pytest.MonkeyPatch) -> None:
    """No start of this module runs ffmpeg for its version: it is already known
    (every ``configure_app`` below also answers no encoder)."""
    monkeypatch.setattr(audio_identity, "_tool_versions_cache", "ffmpeg 7.1")


class DropChecks:
    """What the import's quick check was offered. It fails every file (a drop of
    one byte is no music), so nothing is imported, and says when Alex's drop has
    been offered."""

    def __init__(self) -> None:
        self.offered: list[Path] = []
        self.alex_arrived = threading.Event()

    def __call__(self, file_path: Path, timeout: float | None = None) -> bool:
        self.offered.append(file_path)
        if file_path.parent.name == "Alex":
            self.alex_arrived.set()
        return False

    @property
    def folders_and_names(self) -> list[tuple[str, str]]:
        return [(path.parent.name, path.name) for path in self.offered]


@pytest.fixture
def watching(
    monkeypatch: pytest.MonkeyPatch,
    inert_observer: type[InertObserver],
    virtual_stability: VirtualWait,
) -> DropChecks:
    """Both watchers start for real over an inert observer and a virtual stability
    wait; the startup scans are real; the periodic look waits on its
    stop alone. Returns the fresh record of the quick check."""
    monkeypatch.setattr(ImportFolderLook, "_run_loop", lambda self: self._stop.wait())
    checks = DropChecks()
    monkeypatch.setattr(ingestion, "does_music_pass_quick_check", checks)
    return checks


def _no_watcher_thread_left(main: ModuleType) -> None:
    """The lifespan's shutdown drains both watchers'
    executors, so no ingest thread outlives the app (or its instance lock)."""
    for name in ("file_watcher", "user_file_watcher"):
        watcher = getattr(main.app.state, name)
        assert [t for t in watcher.executor._threads if t.is_alive()] == [], name


def _crash_after(world: World, monkeypatch: pytest.MonkeyPatch, step: int) -> None:
    original: list[Callable[..., object]] = list(user_delete.STEPS)

    def crashing(*args: object, **kwargs: object) -> NoReturn:
        original[step - 1](*args, **kwargs)
        raise Crash()

    patched = list(original)
    patched[step - 1] = crashing
    monkeypatch.setattr(user_delete, "STEPS", patched)
    with pytest.raises(Crash):
        run_user_delete(world.db, world.sam, DeletePaths.from_settings(world.settings))
    monkeypatch.setattr(user_delete, "STEPS", original)


@pytest.mark.parametrize("step", [1, 2, 3])
def test_a_boot_finishes_a_delete_interrupted_after_any_step(
    user_delete_world: World,
    configure_app: ConfigureApp,
    monkeypatch: pytest.MonkeyPatch,
    step: int,
) -> None:
    _crash_after(user_delete_world, monkeypatch, step)
    assert must(user_delete_world.db.get_user(user_delete_world.sam))["deleting_at"] is not None

    main = configure_app(encoders=())
    with TestClient(main.app):
        pass

    assert user_delete_world.db.get_user(user_delete_world.sam) is None
    assert user_delete_world.db.get_user(user_delete_world.alex) is not None
    assert sql(
        user_delete_world.db,
        "SELECT count(*) FROM tracks WHERE owner_id = ?",
        (user_delete_world.sam,),
    ) == [(0,)]
    assert sql(
        user_delete_world.db,
        "SELECT count(*) FROM tracks WHERE owner_id = ?",
        (user_delete_world.alex,),
    ) == [(2,)]
    assert not user_delete_world.art["b"][1].exists()
    assert user_delete_world.art["a"][1].exists() and user_delete_world.art["c"][1].exists()
    assert not exists(user_delete_world.files["sam_music"])
    assert user_delete_world.files["alex_master"].exists()


def test_the_boot_resume_runs_right_after_bootstrap_and_before_the_reconciles(
    user_delete_world: World, configure_app: ConfigureApp, monkeypatch: pytest.MonkeyPatch
) -> None:
    _crash_after(user_delete_world, monkeypatch, 1)
    main = configure_app(encoders=())
    calls = []
    real_resume = main.start_user_deletes
    real_bootstrap = main.bootstrap_master_admin
    real_reconcile = main.reconcile_journal

    def bootstrap(*args: object, **kwargs: object) -> int:
        calls.append("bootstrap")
        return real_bootstrap(*args, **kwargs)

    def resume(*args: object, **kwargs: object) -> None:
        calls.append("resume")
        return real_resume(*args, **kwargs)

    def reconcile(*args: object, **kwargs: object) -> None:
        calls.append(("reconcile", user_delete_world.db.get_user(user_delete_world.sam) is None))
        return real_reconcile(*args, **kwargs)

    monkeypatch.setattr(main, "bootstrap_master_admin", bootstrap)
    monkeypatch.setattr(main, "start_user_deletes", resume)
    monkeypatch.setattr(main, "reconcile_journal", reconcile)

    with TestClient(main.app):
        pass

    assert calls == ["bootstrap", "resume", ("reconcile", True)]


def test_a_boot_with_nothing_to_resume_changes_nothing(
    user_delete_world: World, configure_app: ConfigureApp
) -> None:
    main = configure_app(encoders=())
    with TestClient(main.app):
        pass

    assert user_delete_world.db.get_user(user_delete_world.sam) is not None
    assert user_delete_world.files["sam_music"].is_dir()


def test_a_resume_refused_by_the_guards_is_logged_and_the_boot_continues(
    user_delete_world: World,
    configure_app: ConfigureApp,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
) -> None:
    _crash_after(user_delete_world, monkeypatch, 1)
    shutil.rmtree(user_delete_world.files["sam_music"])
    user_delete_world.files["sam_music"].symlink_to(
        user_delete_world.files["alex_music"], target_is_directory=True
    )
    caplog.set_level(logging.ERROR)

    main = configure_app(encoders=())
    with TestClient(main.app) as client:
        assert client.get("/app/info").status_code == 200

    assert must(user_delete_world.db.get_user(user_delete_world.sam))["deleting_at"] is not None
    assert user_delete_world.files["alex_master"].exists()
    assert "Sam" in caplog.text and "delete" in caplog.text.lower()


def test_a_refused_resume_does_not_recreate_or_scan_the_users_import_folder(
    user_delete_world: World,
    configure_app: ConfigureApp,
    monkeypatch: pytest.MonkeyPatch,
    watching: DropChecks,
) -> None:
    """A user left ``deleting`` by a refused resume gets no import
    folder recreated and none of their drops imported at startup."""
    _crash_after(user_delete_world, monkeypatch, 1)
    shutil.rmtree(user_delete_world.files["sam_music"])
    user_delete_world.files["sam_music"].symlink_to(
        user_delete_world.files["alex_music"], target_is_directory=True
    )
    sam_import = user_delete_world.settings.user_import_dir / "Sam"
    shutil.rmtree(sam_import)
    tracks_before = sql(user_delete_world.db, "SELECT count(*) FROM tracks")

    main = configure_app(encoders=(), env={"ENABLE_FILE_WATCHER": "true"})
    with TestClient(main.app):
        assert watching.alex_arrived.wait(5), "Alex's drop was never offered to the quick check"

    _no_watcher_thread_left(main)
    assert set(watching.folders_and_names) == {("Alex", "dropped.flac")}
    assert not exists(sam_import)
    assert (user_delete_world.settings.user_import_dir / "Alex").is_dir()
    assert sql(user_delete_world.db, "SELECT count(*) FROM tracks") == tracks_before


def test_a_resumed_delete_is_finished_before_the_import_folders_and_scans(
    user_delete_world: World,
    configure_app: ConfigureApp,
    monkeypatch: pytest.MonkeyPatch,
    watching: DropChecks,
) -> None:
    """The boot resume runs before startup creates import folders and scans
    them, so the deleted user's folder is neither recreated nor scanned."""
    _crash_after(user_delete_world, monkeypatch, 1)  # Sam's import folder still holds a drop
    main = configure_app(encoders=(), env={"ENABLE_FILE_WATCHER": "true"})
    folders_seen = []
    real_ensure = main.ensure_user_import_folders

    def ensure(root: Path, users: list[dict]) -> list[dict]:
        folders_seen.extend(u["library_folder"] for u in users)
        return real_ensure(root, users)

    monkeypatch.setattr(main, "ensure_user_import_folders", ensure)
    with TestClient(main.app):
        assert watching.alex_arrived.wait(5), "Alex's drop was never offered to the quick check"

    _no_watcher_thread_left(main)

    assert set(watching.folders_and_names) == {("Alex", "dropped.flac")}
    assert "Sam" not in folders_seen and "Alex" in folders_seen
    assert user_delete_world.db.get_user(user_delete_world.sam) is None
    assert not exists(user_delete_world.settings.user_import_dir / "Sam")


@pytest.mark.parametrize("name,content", [("music", None), ("import-users", "another disk")])
def test_a_boot_without_proven_marks_deletes_nobody_and_says_so_once(
    user_delete_world: World,
    configure_app: ConfigureApp,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    tmp_path: Path,
    name: str,
    content: str | None,
) -> None:
    _crash_after(user_delete_world, monkeypatch, 1)
    sql(user_delete_world.db, "UPDATE users SET deleting_at = 1 WHERE username = 'Alex'")
    mark = tmp_path / name / MARK_FILE
    if content is None:
        mark.unlink()
    else:
        mark.write_text(content)
    tracks_before = sql(user_delete_world.db, "SELECT count(*) FROM tracks")
    caplog.set_level(logging.ERROR)

    main = configure_app(encoders=())
    with TestClient(main.app) as client:
        assert client.get("/app/info").status_code == 200

    said = [
        r.getMessage() for r in caplog.records if "Account deletion is stopped" in r.getMessage()
    ]
    assert len(said) == 1, said
    assert MARK_FILE in said[0] and str(tmp_path) not in said[0]
    for uid in (user_delete_world.sam, user_delete_world.alex):
        assert must(user_delete_world.db.get_user(uid))["deleting_at"] is not None
    assert sql(user_delete_world.db, "SELECT count(*) FROM tracks") == tracks_before
    assert exists(user_delete_world.files["sam_music"])
    assert user_delete_world.files["alex_master"].exists()


def test_a_disk_gone_between_two_resumed_deletes_stops_and_says_so_once(
    user_delete_world: World,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
) -> None:
    sql(user_delete_world.db, "UPDATE users SET deleting_at = 1 WHERE username != 'admin'")
    paths = DeletePaths.from_settings(user_delete_world.settings)
    ran = []

    def lose_the_disk(*args: object) -> None:
        ran.append(args)
        (paths.music_library_dir / MARK_FILE).unlink()

    monkeypatch.setattr(user_delete, "STEPS", [lose_the_disk])
    caplog.set_level(logging.ERROR)

    user_delete.resume_user_deletes(user_delete_world.db, paths)

    assert len(ran) == 1
    assert caplog.text.count("Account deletion is stopped") == 1
