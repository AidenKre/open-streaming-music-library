"""Import folders at startup.

- At startup the server creates a ``USER_IMPORT_DIR/<folder>/`` for every user
  (the master admin's included), then scans ``IMPORT_DIR`` and every user
  folder, so a file dropped while the server was down is imported.
- ``IMPORT_DIR`` still feeds the master admin.
- Files that fail are retried once per restart and logged.
"""

import errno
import logging

import pytest
from fastapi.testclient import TestClient

from app.services.file_watcher import FileWatcher, ImportFolderLook
from tests.import_stand_ins import mp3_import_exact, mp3_import_probes, write_import_mp3  # noqa: F401  (fixtures)
from tests.import_startup_fixtures import WATCH, _drain_imports
from tests.manual_clock import ManualClock
from tests.observer_stand_in import InertObserver, inert_observer  # noqa: F401  (a fixture)
from tests.owned_database import add_test_user


pytestmark = pytest.mark.usefixtures("virtual_stability")

# A watching start of these tests: no adaptive budget beside the watchers.
WATCHING = {**WATCH, "WORK_POOL_ADAPTIVE": "false"}


@pytest.fixture
def no_periodic_look(monkeypatch):
    """The watchers' periodic look waits on the stop alone, so no look races
    the scan, the event or the look a test starts itself."""
    monkeypatch.setattr(ImportFolderLook, "_run_loop", lambda self: self._stop.wait())


def _titles(library):
    return sorted(t.metadata.title for t in library.get_tracks())


def test_startup_creates_an_import_folder_for_every_user(configure_app, tmp_path):
    with TestClient(configure_app(encoders=()).app) as c:
        add_test_user(c.app.state.database, "sam")

    with TestClient(configure_app(encoders=()).app) as c:
        admin_folder = c.app.state.database.get_user(c.app.state.admin_user_id)["library_folder"]

    assert (tmp_path / "import-users" / admin_folder).is_dir()
    assert (tmp_path / "import-users" / "sam").is_dir()


def test_files_dropped_while_the_server_was_down_are_imported_at_startup(
    configure_app, tmp_path, inert_observer, no_periodic_look, mp3_import_probes, mp3_import_exact
):
    from app.library import Library

    with TestClient(configure_app(encoders=()).app) as c:
        sam_id = add_test_user(c.app.state.database, "sam")
        admin_folder = c.app.state.database.get_user(c.app.state.admin_user_id)["library_folder"]
    write_import_mp3(tmp_path / "import" / "Airbag.mp3", "Airbag")
    write_import_mp3(tmp_path / "import-users" / "Sam" / "Lucky.mp3", "Lucky")
    write_import_mp3(tmp_path / "import-users" / admin_folder / "Karma Police.mp3", "Karma Police")

    with TestClient(configure_app(encoders=(), env=WATCHING).app) as c:
        _drain_imports(c)
        admin = c.app.state.admin_library
        sam = Library(c.app.state.database, sam_id)

        assert _titles(admin) == ["Airbag", "Karma Police"]
        assert _titles(sam) == ["Lucky"]


def test_a_file_that_fails_is_logged_moved_to_imported_and_not_tried_at_the_next_startup(
    configure_app,
    tmp_path,
    caplog,
    inert_observer,
    no_periodic_look,
    mp3_import_probes,
    mp3_import_exact,
):
    bad = tmp_path / "import-users" / "sam" / "broken.mp3"
    with TestClient(configure_app(encoders=()).app) as c:
        sam = add_test_user(c.app.state.database, "sam")
    bad.parent.mkdir(parents=True, exist_ok=True)
    bad.write_bytes(b"not audio")

    expected = [
        f"broken.mp3 of user {sam} was not imported (fails_check) and was moved to .imported/.",
        None,
    ]
    for line in expected:
        caplog.clear()
        with caplog.at_level(logging.INFO):
            with TestClient(configure_app(encoders=(), env=WATCHING).app) as c:
                _drain_imports(c)
        # Logged at the first start only: the file by its name in the import folder
        # and the user it belongs to, never by its full path.
        messages = [r.getMessage() for r in caplog.records if "broken.mp3" in r.getMessage()]
        assert messages == ([line] if line else []), messages
        assert not any(str(tmp_path) in m or str(tmp_path.resolve()) in m for m in messages)
        assert not bad.exists()
        assert (bad.parent / ".imported" / "broken.mp3").read_bytes() == b"not audio"


def test_each_watcher_starts_before_its_startup_scan(
    configure_app, monkeypatch, inert_observer, no_periodic_look
):
    """A file created between the scan and the observer
    start would wait for the next restart. Observing first, then scanning,
    leaves no gap (``_submit_new`` dedupes a file seen by both)."""
    calls = []
    real_start, real_scan = FileWatcher.start_file_watcher, FileWatcher.scan_existing

    def start(self):
        calls.append(("start", self.import_dir.name))
        return real_start(self)

    def scan(self, directory=None):
        calls.append(("scan", self.import_dir.name))
        return real_scan(self, directory)

    monkeypatch.setattr(FileWatcher, "start_file_watcher", start)
    monkeypatch.setattr(FileWatcher, "scan_existing", scan)

    with TestClient(configure_app(encoders=(), env=WATCHING).app):
        pass

    for name in ("import", "import-users"):
        assert calls.index(("start", name)) < calls.index(("scan", name)), calls


def test_the_workspace_sweep_runs_before_any_watcher_or_scan(
    configure_app, monkeypatch, inert_observer, no_periodic_look
):
    """The sweep deletes every unpack folder, which is safe only while no import
    runs. Run after a watcher or the start-up scan, it could remove the folder
    of an archive that scan is unpacking."""
    calls = []
    main = configure_app(encoders=(), env=WATCHING)
    real_sweep = main.sweep_workspace
    real_start, real_scan = FileWatcher.start_file_watcher, FileWatcher.scan_existing

    def sweep(root):
        calls.append("sweep")
        return real_sweep(root)

    def start(self):
        calls.append("start " + self.import_dir.name)
        return real_start(self)

    def scan(self, directory=None):
        calls.append("scan " + self.import_dir.name)
        return real_scan(self, directory)

    monkeypatch.setattr(main, "sweep_workspace", sweep)
    monkeypatch.setattr(FileWatcher, "start_file_watcher", start)
    monkeypatch.setattr(FileWatcher, "scan_existing", scan)

    with TestClient(main.app):
        pass

    assert calls[0] == "sweep", calls
    assert calls.count("sweep") == 2, calls  # the workspace and the earlier versions' place
    assert {"start import", "start import-users", "scan import", "scan import-users"} <= set(
        calls
    ), calls


def test_admin_tracks_imported_by_the_startup_scan_are_prewarmed(
    configure_app,
    tmp_path,
    monkeypatch,
    inert_observer,
    no_periodic_look,
    mp3_import_probes,
    mp3_import_exact,
):
    """The startup pre-warm snapshot is
    taken before the scans, yet the admin's tracks they import are warmed at
    the admin's quality on that same start. A friend's import never is."""
    from app.library import Library
    from app.services.encoder_coordinator import EncoderCoordinator
    from tests.quality_fixtures import _store_quality

    with TestClient(configure_app(encoders=()).app) as c:
        sam_id = add_test_user(c.app.state.database, "sam")
        _store_quality(c, "192")
    write_import_mp3(tmp_path / "import" / "Airbag.mp3", "Airbag")
    write_import_mp3(tmp_path / "import-users" / "Sam" / "Lucky.mp3", "Lucky")
    warmed = []
    monkeypatch.setattr(
        EncoderCoordinator,
        "_warm_one",
        lambda self, slot, uuid_id, quality, generation: warmed.append((uuid_id, quality)),
    )

    with TestClient(configure_app(encoders=(), env=WATCHING).app) as c:
        _drain_imports(c)
        assert c.app.state.work_pool.wait_idle(10)
        c.app.state.encoder_coordinator.drain()
        admin_uuids = [t.uuid_id for t in c.app.state.admin_library.get_tracks()]
        sam_uuids = [t.uuid_id for t in Library(c.app.state.database, sam_id).get_tracks()]

    assert len(admin_uuids) == 1 and len(sam_uuids) == 1
    assert set(warmed) == {(admin_uuids[0], "192")}


def _register_and_wait_for_the_scan(c, monkeypatch):
    """Register Robin, then wait for what the sign-up handed to the user watcher's
    executor (the later scan of the new folder), so the test's own file comes after it."""
    executor = c.app.state.user_file_watcher.executor
    real_submit = executor.submit
    handed = []

    def submit(fn, *args, **kwargs):
        handed.append(real_submit(fn, *args, **kwargs))
        return handed[-1]

    monkeypatch.setattr(executor, "submit", submit)
    response = c.post(
        "/auth/register", json={"username": "Robin", "password": "a long enough password"}
    )
    for future in list(handed):
        future.result(timeout=10)
    return response


def test_a_created_event_in_a_new_users_folder_reaches_the_ingest(
    configure_app, monkeypatch, no_periodic_look
):
    """The application's own wiring: the user watcher's observer is scheduled on the
    whole user import root, so a file in the folder of a user who signed up after
    the start is handed to that user's ingest by its created event."""
    import threading
    from pathlib import Path

    from watchdog.events import FileCreatedEvent

    from app.services import file_watcher
    from app.services.import_folders import ImportDispatcher
    from app.services.import_outcome import ImportOutcome

    observers = []

    def observer():
        observers.append(InertObserver())
        return observers[-1]

    ingested = []
    arrived = threading.Event()

    class _Ingest:
        def __init__(self, user):
            self.user = user

        def ingest(self, path, *, imported_dir):
            ingested.append((self.user["id"], Path(path)))
            arrived.set()
            return ImportOutcome.IMPORTED

    monkeypatch.setattr(file_watcher, "Observer", observer)
    monkeypatch.setattr(ImportDispatcher, "pipeline_for", lambda self, user: (None, _Ingest(user)))

    with TestClient(configure_app(encoders=(), env=WATCHING).app) as c:
        users_root = c.app.state.settings.user_import_dir
        scheduled = [s for o in observers for s in o.scheduled if s[1] == str(users_root)]
        assert scheduled == [(c.app.state.user_file_watcher, str(users_root), True)]
        handler = scheduled[0][0]
        before = {p.name for p in users_root.iterdir()}

        response = _register_and_wait_for_the_scan(c, monkeypatch)
        assert response.status_code == 201, response.text
        robin = response.json()["user"]["id"]
        (folder,) = [p for p in users_root.iterdir() if p.name not in before]
        song = folder / "song.mp3"
        song.write_bytes(b"audio")
        handler.dispatch(FileCreatedEvent(str(song)))

        assert arrived.wait(10)

    assert ingested == [(robin, song)]


def test_the_regular_look_reaches_a_new_users_folder(
    configure_app, monkeypatch, inert_observer, no_periodic_look
):
    """The application's user watcher: its look walks the whole user import root, so a
    file in the folder of a user who signed up after the start, for which no event came,
    is handed to that user's ingest."""
    import os
    import threading
    from pathlib import Path

    from app.services.import_folders import ImportDispatcher
    from app.services.import_outcome import ImportOutcome

    ingested = []
    arrived = threading.Event()

    class _Ingest:
        def __init__(self, user):
            self.user = user

        def ingest(self, path, *, imported_dir):
            ingested.append((self.user["id"], Path(path)))
            arrived.set()
            return ImportOutcome.IMPORTED

    monkeypatch.setattr(ImportDispatcher, "pipeline_for", lambda self, user: (None, _Ingest(user)))

    with TestClient(configure_app(encoders=(), env=WATCHING).app) as c:
        users_root = c.app.state.settings.user_import_dir
        before = {p.name for p in users_root.iterdir()}
        response = _register_and_wait_for_the_scan(c, monkeypatch)
        assert response.status_code == 201, response.text
        robin = response.json()["user"]["id"]
        (folder,) = [p for p in users_root.iterdir() if p.name not in before]
        song = folder / "song.mp3"
        song.write_bytes(b"audio")
        lain = 1_700_000_000.0
        os.utime(song, (lain, lain))
        c.app.state.user_file_watcher._rescan_clock = ManualClock(
            now=lain + 60
        )  # it has lain there a minute

        assert c.app.state.user_file_watcher.look_again() == 1
        assert arrived.wait(10)

    assert ingested == [(robin, song)]


def test_with_the_file_watcher_off_no_look_runs(configure_app):
    import threading

    before = set(threading.enumerate())
    with TestClient(configure_app(env={"ENABLE_FILE_WATCHER": "false"}).app) as c:
        assert c.app.state.file_watcher is None and c.app.state.user_file_watcher is None
        looks = [
            t for t in threading.enumerate() if t.name == "import-folder-look" and t not in before
        ]
    assert looks == []


def test_with_the_file_watcher_off_the_size_check_still_has_its_refresh(configure_app):
    from app.services.settle_check import SettleCheck

    with TestClient(configure_app(env={"ENABLE_FILE_WATCHER": "false"}).app) as c:
        assert isinstance(c.app.state.settle_check, SettleCheck)
        assert c.app.state.size_pass._settle_check is c.app.state.settle_check


def test_a_folder_start_up_cannot_make_for_a_full_disk_waits_and_is_told_so(
    configure_app, monkeypatch, caplog, inert_observer, no_periodic_look
):
    """The start-up hand-off: a user whose folder the disk could not hold is told
    to the operator twice (the failure, then the wait), and the line of the wait
    does not call the user new."""
    from app.services import import_folders

    with TestClient(configure_app(encoders=()).app) as c:
        sam = add_test_user(c.app.state.database, "sam")

    real = import_folders.ensure_user_import_folder

    def ensure(user_import_dir, folder):
        if folder == "sam":
            raise OSError(errno.ENOSPC, "No space left on device")
        return real(user_import_dir, folder)

    monkeypatch.setattr(import_folders, "ensure_user_import_folder", ensure)

    with caplog.at_level(logging.WARNING, logger="uvicorn.error"):
        with TestClient(configure_app(encoders=(), env=WATCHING).app):
            pass
        messages = [r.getMessage() for r in caplog.records]

    assert [m for m in messages if "could not be made (" in m] == [
        f"The import folder of user {sam} could not be made (ENOSPC); files for that user"
        " are not imported until it exists."
    ]
    assert [m for m in messages if "could not be made now" in m] == [
        "The import folder sam could not be made now (the disk is full); it is tried again later."
    ]
