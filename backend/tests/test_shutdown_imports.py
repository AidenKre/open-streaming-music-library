"""Shutdown with imports in flight.

One stop flag is shared by both watchers and every ingestor. At shutdown both
watchers stop accepting work before either is drained, and they are drained
together against one deadline. A running archive ingest stops at the next
member (the archive stays; every file it put in the library has its row). If
ingests outlive the bound, the instance lock is kept until they end, logged
once, instead of being released under them.
"""

import logging
import threading
import time
import zipfile
from collections.abc import Iterable
from concurrent.futures import Future
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import MagicMock, patch

import pytest
from fastapi.testclient import TestClient

from app.core.instance_lock import InstanceLockHeld, acquire_instance_lock
from app.services import file_watcher
from app.services.cover_art_manager import CoverArtContext, CoverArtManager
from app.services.file_watcher import FileWatcher, stop_watchers
from app.services.import_outcome import ImportOutcome
from app.services.pipeline import make_pipeline
from tests.conftest import ConfigureApp
from tests.database_fixtures import OwnedTestDatabase
from tests.import_stand_ins import ImportProbes, plain_unpacker, write_import_mp3
from tests.import_startup_fixtures import WATCH
from tests.manual_clock import ManualClock
from tests.observer_stand_in import InertObserver
from tests.owned_database import add_test_user
from tests.rows import must, stored_tracks


def test_both_watchers_stop_accepting_work_before_either_is_drained(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    clock = ManualClock(now=1000.0)
    monkeypatch.setattr(
        file_watcher, "time", SimpleNamespace(monotonic=clock.monotonic, sleep=time.sleep)
    )
    stop = threading.Event()
    admin = FileWatcher(
        tmp_path / "import",
        MagicMock(),
        stop_event=stop,
        pool=None,
        threads=8,
        quiet_window_s=file_watcher.STABILITY_QUIET_WINDOW_S,
        poll_s=0.2,
    )
    users = FileWatcher(
        tmp_path / "import-users",
        MagicMock(),
        stop_event=stop,
        pool=None,
        threads=8,
        quiet_window_s=file_watcher.STABILITY_QUIET_WINDOW_S,
        poll_s=0.2,
    )
    running = [MagicMock(done=MagicMock(return_value=False)) for _ in range(2)]
    admin._futures.add(running[0])
    users._futures.add(running[1])
    drains = []

    def drain(
        futures: Iterable[Future[object]], timeout: float | None
    ) -> tuple[set[Future[object]], set[Future[object]]]:
        drains.append((set(futures), timeout))
        # At the moment of the (single) drain neither watcher takes new work.
        for watcher in (admin, users):
            assert watcher._stopping.is_set()
            with patch.object(watcher.executor, "submit") as submit:
                watcher._submit_new(watcher.import_dir / "late.mp3")
            submit.assert_not_called()
        return set(), set(futures)

    with patch("app.services.file_watcher.wait", side_effect=drain):
        not_done = stop_watchers([admin, users], timeout=30.0)

    assert [futures for futures, _ in drains] == [set(running)]
    # The drain waits what is left of the one deadline, not a fresh time-out.
    # The observers in this test join at once, so all of it is left.
    assert 29.0 < drains[0][1] <= 30.0
    assert drains[0][1] == 30.0
    assert not_done == set(running)


def test_a_watcher_built_without_a_shared_flag_has_its_own(tmp_path: Path) -> None:
    a = FileWatcher(
        tmp_path / "a",
        MagicMock(),
        pool=None,
        threads=8,
        quiet_window_s=file_watcher.STABILITY_QUIET_WINDOW_S,
        poll_s=0.2,
    )
    b = FileWatcher(
        tmp_path / "b",
        MagicMock(),
        pool=None,
        threads=8,
        quiet_window_s=file_watcher.STABILITY_QUIET_WINDOW_S,
        poll_s=0.2,
    )
    assert a._stopping is not b._stopping


@pytest.fixture
def env(
    tmp_path: Path,
    db: OwnedTestDatabase,
    mp3_import_probes: ImportProbes,
    mp3_import_exact: list[tuple[Path, str | None]],
) -> tuple[OwnedTestDatabase, CoverArtManager, Path]:
    manager = CoverArtManager(CoverArtContext(cover_art_dir=tmp_path / "art", database=db))
    return db, manager, tmp_path


def test_an_archive_ingest_stops_at_the_next_member_and_leaves_no_file_without_a_row(
    env: tuple[OwnedTestDatabase, CoverArtManager, Path],
    mp3_import_probes: ImportProbes,
    caplog: pytest.LogCaptureFixture,
) -> None:
    db, manager, tmp = env
    sam = add_test_user(db, "Sam")
    stop = threading.Event()
    _, ingestor = make_pipeline(
        db.get_user(sam),
        database=db,
        cover_art_manager=manager,
        music_library_dir=tmp / "music",
        workspace_root=tmp / "data" / "workspace",
        on_track_added=lambda uuid, owner: stop.set(),  # shutdown begins after the first track
        stop_event=stop,
    )
    folder = tmp / "import-users" / "sam"
    archive = folder / "album.zip"
    folder.mkdir(parents=True)
    with zipfile.ZipFile(archive, "w") as z:
        for title in ("Airbag", "Lucky"):
            song = write_import_mp3(tmp / "src" / f"{title}.mp3")
            z.write(song, f"{title}.mp3")

    outcome = ingestor.ingest(archive, imported_dir=folder / ".imported")

    assert outcome is ImportOutcome.STOPPED
    # The next member is not even looked at once the stop is set.
    assert [
        cmd[-1].rsplit("/", 1)[-1]
        for site, cmd, _ in mp3_import_probes.calls
        if site == "ingestion"
    ] == ["Airbag.mp3"]
    tracks = stored_tracks(db, owner_id=sam)
    assert len(tracks) == 1
    library_files = sorted(p for p in (tmp / "music").rglob("*") if p.is_file())
    assert library_files == sorted(t.file_path for t in tracks)
    assert archive.exists() and not (folder / ".imported").exists()
    assert list((tmp / "data" / "workspace" / f"u{sam}").iterdir()) == []

    stop.clear()
    _, ingestor = make_pipeline(
        db.get_user(sam),
        database=db,
        cover_art_manager=manager,
        music_library_dir=tmp / "music",
        workspace_root=tmp / "data" / "workspace",
        stop_event=stop,
    )
    with caplog.at_level(logging.INFO):
        outcome = ingestor.ingest(archive, imported_dir=folder / ".imported")
    assert outcome is ImportOutcome.IMPORTED
    assert sorted(must(t.metadata.title) for t in stored_tracks(db, owner_id=sam)) == [
        "Airbag",
        "Lucky",
    ]
    assert len(stored_tracks(db, owner_id=sam)) == 2
    # Airbag is already in the library behind a live track holding the same
    # bytes and Lucky is imported now, so every member is in and the archive is
    # deleted, not set aside (the zip goes once every song in it is imported).
    assert not archive.exists()
    assert not (folder / ".imported").exists() or list((folder / ".imported").iterdir()) == []
    assert [r.getMessage() for r in caplog.records if r.name == "uvicorn.error"] == [
        (
            f"An archive in an import folder of user {sam} was imported in full (2 audio "
            "files) and deleted."
        )
    ]


def test_a_loose_file_is_not_organized_once_stopping(tmp_path: Path) -> None:
    from app.services.ingestion import Ingestor, IngestorContext

    song = tmp_path / "import" / "song.mp3"
    song.parent.mkdir()
    song.write_bytes(b"audio")
    organize = MagicMock(return_value=ImportOutcome.IMPORTED)
    ingestor = Ingestor(
        IngestorContext(
            workspace_dir=tmp_path / "ws",
            organize_function=organize,
            should_stop=lambda: True,
            archives=plain_unpacker(),
        )
    )

    with patch("app.services.ingestion.does_music_pass_quick_check", return_value=True):
        assert (
            ingestor.ingest(song, imported_dir=song.parent / ".imported") is ImportOutcome.STOPPED
        )

    organize.assert_not_called()
    assert song.read_bytes() == b"audio"


def test_the_lock_is_kept_until_an_ingest_that_outlives_the_bound_ends(
    configure_app: ConfigureApp,
    inert_observer: type[InertObserver],
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
) -> None:
    monkeypatch.setattr("app.services.audio_identity._tool_versions_cache", "ffmpeg 7.1")
    main = configure_app(encoders=(), env=WATCH)
    monkeypatch.setattr(main, "WATCHER_STOP_TIMEOUT_S", 0)
    started, release = threading.Event(), threading.Event()
    real_wait, drain_waits = file_watcher.wait, []

    def recording_wait(
        pending: Iterable[Future[object]], timeout: float | None = None
    ) -> tuple[set[Future[object]], set[Future[object]]]:
        drain_waits.append((set(pending), timeout))
        return real_wait(pending, timeout=timeout)

    monkeypatch.setattr(file_watcher, "wait", recording_wait)

    def slow_ingest(path: Path) -> ImportOutcome:
        started.set()
        assert release.wait(10)
        return ImportOutcome.IMPORTED

    try:
        with TestClient(main.app) as client:
            watcher = client.app.state.user_file_watcher
            watcher.on_file = slow_ingest
            song = tmp_path / "import-users" / "x" / "a.mp3"
            song.parent.mkdir(parents=True, exist_ok=True)
            song.write_bytes(b"audio")
            with patch(
                "app.services.file_watcher.wait_until_ready",
                side_effect=lambda path, **kw: file_watcher.file_signature(path),
            ):
                watcher._submit_new(song)
                assert started.wait(10)
                (future,) = list(watcher._futures)
                caplog.set_level(logging.INFO, logger="uvicorn.error")
        # TestClient exit ran the shutdown: the bound passed with the ingest still running.

        assert drain_waits == [({future}, 0.0)]
        with pytest.raises(InstanceLockHeld):
            acquire_instance_lock(tmp_path / "data").release()
        told = [
            r.getMessage()
            for r in caplog.records
            if r.name == "uvicorn.error" and "lock" in r.getMessage()
        ]
        assert told == [
            "The data folder's lock is kept until 1 task that is still running ends; "
            "a new start is refused until then."
        ]
    finally:
        release.set()
    future.result(timeout=10)
    watcher.executor.shutdown(wait=True)  # its done-callbacks have run
    lock = acquire_instance_lock(tmp_path / "data")  # released once it ended
    lock.release()
    told = [
        r.getMessage()
        for r in caplog.records
        if r.name == "uvicorn.error" and "lock" in r.getMessage()
    ]
    assert told[-1] == "The data folder's lock is released."
    assert told[-2].startswith("The data folder's lock is kept until 1 task")
