"""Resume at boot: the server finishes an interrupted ``users delete`` in
``_startup_locked`` right after the master-admin bootstrap, before the
reconciles, the cover-art backfill, the encoder startup and the watchers.

``configure_app`` points the app at tmp_path/data, music, import and
import-users, the same directories ``cli_settings`` uses.
"""

import logging
import shutil
import threading

import pytest
from fastapi.testclient import TestClient

from app.services import audio_identity, ingestion, user_delete
from app.services.file_watcher import ImportFolderLook
from app.services.user_delete import DeletePaths, run_user_delete
from tests.cli_fixtures import sql
from tests.crash import Crash
from tests.observer_stand_in import inert_observer  # noqa: F401  (a fixture)
from tests.user_delete_world import exists, world  # noqa: F401  (world is a fixture)


@pytest.fixture(autouse=True)
def tool_versions_known(monkeypatch):
    """No start of this module runs ffmpeg for its version: it is already known
    (every ``configure_app`` below also answers no encoder)."""
    monkeypatch.setattr(audio_identity, "_tool_versions_cache", "ffmpeg 7.1")


class DropChecks:
    """What the import's quick check was offered. It fails every file (a drop of
    one byte is no music), so nothing is imported, and says when Alex's drop has
    been offered."""

    def __init__(self):
        self.offered = []
        self.alex_arrived = threading.Event()

    def __call__(self, file_path, timeout=None):
        self.offered.append(file_path)
        if file_path.parent.name == "Alex":
            self.alex_arrived.set()
        return False

    @property
    def folders_and_names(self):
        return [(path.parent.name, path.name) for path in self.offered]


@pytest.fixture
def watching(monkeypatch, inert_observer, virtual_stability):  # noqa: F811
    """Both watchers start for real over an inert observer and a virtual stability
    wait; the startup scans are real; the periodic look waits on its
    stop alone. Returns the fresh record of the quick check."""
    monkeypatch.setattr(ImportFolderLook, "_run_loop", lambda self: self._stop.wait())
    checks = DropChecks()
    monkeypatch.setattr(ingestion, "does_music_pass_quick_check", checks)
    return checks


def _no_watcher_thread_left(main):
    """The lifespan's shutdown drains both watchers'
    executors, so no ingest thread outlives the app (or its instance lock)."""
    for name in ("file_watcher", "user_file_watcher"):
        watcher = getattr(main.app.state, name)
        assert [t for t in watcher.executor._threads if t.is_alive()] == [], name


def _crash_after(world, monkeypatch, step):
    original = list(user_delete.STEPS)

    def crashing(*args, **kwargs):
        original[step - 1](*args, **kwargs)
        raise Crash()

    patched = list(original)
    patched[step - 1] = crashing
    monkeypatch.setattr(user_delete, "STEPS", patched)
    with pytest.raises(Crash):
        run_user_delete(world.db, world.sam, DeletePaths.from_settings(world.settings))
    monkeypatch.setattr(user_delete, "STEPS", original)


@pytest.mark.parametrize("step", [1, 2, 3, 4])
def test_a_boot_finishes_a_delete_interrupted_after_any_step(
    world, configure_app, monkeypatch, step
):
    _crash_after(world, monkeypatch, step)
    assert world.db.get_user(world.sam)["deleting_at"] is not None

    main = configure_app(encoders=())
    with TestClient(main.app):
        pass

    assert world.db.get_user(world.sam) is None
    assert world.db.get_user(world.alex) is not None
    assert sql(world.db, "SELECT count(*) FROM tracks WHERE owner_id = ?", (world.sam,)) == [(0,)]
    assert sql(world.db, "SELECT count(*) FROM tracks WHERE owner_id = ?", (world.alex,)) == [(2,)]
    assert not world.art["b"][1].exists()
    assert world.art["a"][1].exists() and world.art["c"][1].exists()
    assert not exists(world.files["sam_music"])
    assert world.files["alex_master"].exists()


def test_the_boot_resume_runs_right_after_bootstrap_and_before_the_reconciles(
    world, configure_app, monkeypatch
):
    _crash_after(world, monkeypatch, 1)
    main = configure_app(encoders=())
    calls = []
    real_resume = main.resume_user_deletes
    real_bootstrap = main.bootstrap_master_admin
    real_reconcile = main.reconcile_journal

    def bootstrap(*args, **kwargs):
        calls.append("bootstrap")
        return real_bootstrap(*args, **kwargs)

    def resume(*args, **kwargs):
        calls.append("resume")
        return real_resume(*args, **kwargs)

    def reconcile(*args, **kwargs):
        calls.append(("reconcile", world.db.get_user(world.sam) is None))
        return real_reconcile(*args, **kwargs)

    monkeypatch.setattr(main, "bootstrap_master_admin", bootstrap)
    monkeypatch.setattr(main, "resume_user_deletes", resume)
    monkeypatch.setattr(main, "reconcile_journal", reconcile)

    with TestClient(main.app):
        pass

    assert calls == ["bootstrap", "resume", ("reconcile", True)]


def test_a_boot_with_nothing_to_resume_changes_nothing(world, configure_app):
    main = configure_app(encoders=())
    with TestClient(main.app):
        pass

    assert world.db.get_user(world.sam) is not None
    assert world.files["sam_music"].is_dir()


def test_a_resume_refused_by_the_guards_is_logged_and_the_boot_continues(
    world, configure_app, monkeypatch, caplog
):
    _crash_after(world, monkeypatch, 1)
    shutil.rmtree(world.files["sam_music"])
    world.files["sam_music"].symlink_to(world.files["alex_music"], target_is_directory=True)
    caplog.set_level(logging.ERROR)

    main = configure_app(encoders=())
    with TestClient(main.app) as client:
        assert client.get("/app/info").status_code == 200

    assert world.db.get_user(world.sam)["deleting_at"] is not None
    assert world.files["alex_master"].exists()
    assert "Sam" in caplog.text and "delete" in caplog.text.lower()


def test_a_refused_resume_does_not_recreate_or_scan_the_users_import_folder(
    world, configure_app, monkeypatch, watching
):
    """A user left ``deleting`` by a refused resume gets no import
    folder recreated and none of their drops imported at startup."""
    _crash_after(world, monkeypatch, 1)
    shutil.rmtree(world.files["sam_music"])
    world.files["sam_music"].symlink_to(world.files["alex_music"], target_is_directory=True)
    sam_import = world.settings.user_import_dir / "Sam"
    shutil.rmtree(sam_import)
    tracks_before = sql(world.db, "SELECT count(*) FROM tracks")

    main = configure_app(encoders=(), env={"ENABLE_FILE_WATCHER": "true"})
    with TestClient(main.app):
        assert watching.alex_arrived.wait(5), "Alex's drop was never offered to the quick check"

    _no_watcher_thread_left(main)
    assert watching.folders_and_names == [("Alex", "dropped.flac")]
    assert not exists(sam_import)
    assert (world.settings.user_import_dir / "Alex").is_dir()
    assert sql(world.db, "SELECT count(*) FROM tracks") == tracks_before


def test_a_resumed_delete_is_finished_before_the_import_folders_and_scans(
    world, configure_app, monkeypatch, watching
):
    """The boot resume runs before startup creates import folders and scans
    them, so the deleted user's folder is neither recreated nor scanned."""
    _crash_after(world, monkeypatch, 1)  # Sam's import folder still holds a drop
    main = configure_app(encoders=(), env={"ENABLE_FILE_WATCHER": "true"})
    folders_seen = []
    real_ensure = main.ensure_user_import_folders

    def ensure(root, users):
        folders_seen.extend(u["library_folder"] for u in users)
        return real_ensure(root, users)

    monkeypatch.setattr(main, "ensure_user_import_folders", ensure)
    with TestClient(main.app):
        assert watching.alex_arrived.wait(5), "Alex's drop was never offered to the quick check"

    _no_watcher_thread_left(main)

    assert watching.folders_and_names == [("Alex", "dropped.flac")]
    assert "Sam" not in folders_seen and "Alex" in folders_seen
    assert world.db.get_user(world.sam) is None
    assert not exists(world.settings.user_import_dir / "Sam")
