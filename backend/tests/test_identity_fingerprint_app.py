"""The fingerprinter in the app's startup.

``detect_fingerprinter(settings)`` runs once at startup and its result is
stored on ``app.state.fingerprinter`` before the identity reconcile and before
any pipeline is built, so the writers' fingerprint state, the reconcile's
transitions, the tool versions and the worker all come from that one value.
App tests run with ``AUDIO_FINGERPRINT_BACKEND=off`` unless they ask.
"""

import os
import sqlite3
import uuid as uuid_mod
from collections.abc import Callable
from pathlib import Path

import pytest
from fastapi.testclient import TestClient

from app.config import Settings
from app.services import audio_identity
from app.services import fingerprinter as fingerprinter_mod
from app.services import identity_worker as identity_worker_mod
from app.services import pipeline as pipeline_mod
from app.services.file_watcher import FileWatcher
from app.services.identity_worker import AudioIdentityWorker
from app.services.ingestion import Ingestor
from app.services.organizer import Organizer
from tests.conftest import ConfigureApp
from tests.identity_worker_fakes import FakeFingerprinter
from tests.import_stand_ins import ImportProbes, write_import_mp3
from tests.import_startup_fixtures import admin_pipeline
from tests.observer_stand_in import InertObserver
from tests.track_paths import PATH_COLUMNS, PATH_MARKS, path_values

WATCH = {"ENABLE_FILE_WATCHER": "true"}


def _add_track(db_path: Path, owner_id: int, fp_state: str) -> str:
    uuid_id = str(uuid_mod.uuid4())
    conn = sqlite3.connect(db_path)
    try:
        track_id = conn.execute(
            f"INSERT INTO tracks (uuid_id, {PATH_COLUMNS}, owner_id) VALUES (?, {PATH_MARKS}, ?)",
            (uuid_id, *path_values(f"/m/{uuid_id}.flac"), owner_id),
        ).lastrowid
        conn.execute(
            "INSERT INTO trackmetadata (track_id, uuid_id, codec, has_album_art) "
            "VALUES (?, ?, 'flac', 0)",
            (track_id, uuid_id),
        )
        conn.execute(
            "INSERT INTO track_audio_identity (uuid_id, exact_state, fp_state, match_state) "
            "VALUES (?, 'current', ?, 'current')",
            (uuid_id, fp_state),
        )
        conn.commit()
    finally:
        conn.close()
    return uuid_id


def _fp_state(db_path: Path, uuid_id: str) -> str:
    conn = sqlite3.connect(db_path)
    try:
        return conn.execute(
            "SELECT fp_state FROM track_audio_identity WHERE uuid_id = ?", (uuid_id,)
        ).fetchone()[0]
    finally:
        conn.close()


@pytest.fixture
def fake_detect(monkeypatch: pytest.MonkeyPatch) -> tuple[FakeFingerprinter, list[Settings]]:
    """detect_fingerprinter replaced by one that finds a fake fingerprinter."""
    found = FakeFingerprinter()
    calls = []

    def detect(settings: Settings) -> FakeFingerprinter:
        calls.append(settings)
        return found

    monkeypatch.setattr(fingerprinter_mod, "detect_fingerprinter", detect)
    return found, calls


@pytest.fixture
def spies(monkeypatch: pytest.MonkeyPatch) -> dict[str, list]:
    """Record the reconcile's and the pipelines' fingerprint arguments."""
    seen = {"reconcile": [], "pipeline": [], "order": []}
    real_reconcile: Callable[..., None] = identity_worker_mod.reconcile_audio_identity
    real_pipeline: Callable[..., tuple[Organizer, Ingestor]] = pipeline_mod.make_pipeline

    def reconcile(*args: object, **kwargs: object) -> None:
        seen["reconcile"].append(kwargs)
        seen["order"].append("reconcile")
        return real_reconcile(*args, **kwargs)

    def make_pipeline(*args: object, **kwargs: object) -> tuple[Organizer, Ingestor]:
        seen["pipeline"].append(kwargs.get("fingerprinter_present"))
        seen["order"].append("pipeline")
        return real_pipeline(*args, **kwargs)

    monkeypatch.setattr(identity_worker_mod, "reconcile_audio_identity", reconcile)
    monkeypatch.setattr(pipeline_mod, "make_pipeline", make_pipeline)
    return seen


def test_with_fingerprinting_off_there_is_no_fingerprinter_and_writers_say_unavailable(
    configure_app: ConfigureApp, spies: dict[str, list]
) -> None:
    with TestClient(configure_app(env=WATCH).app) as c:
        assert c.app.state.fingerprinter is None
        admin_pipeline(c)
        db_path = c.app.state.database.context.database_path
        owner = c.app.state.admin_user_id
    [kwargs] = spies["reconcile"]
    assert kwargs["fingerprinter_present"] is False and kwargs.get("fingerprint_algorithm") is None
    assert spies["pipeline"] and set(spies["pipeline"]) == {False}

    pending = _add_track(db_path, owner, "pending")
    with TestClient(configure_app().app):
        pass
    assert _fp_state(db_path, pending) == "unavailable"


def test_the_detected_fingerprinter_is_stored_once_before_reconcile_and_pipelines(
    configure_app: ConfigureApp,
    fake_detect: tuple[FakeFingerprinter, list[Settings]],
    spies: dict[str, list],
    monkeypatch: pytest.MonkeyPatch,
    tmp_path: Path,
    inert_observer: type[InertObserver],
    mp3_import_probes: ImportProbes,
    mp3_import_exact: list[tuple[Path, str | None]],
) -> None:
    monkeypatch.setattr(audio_identity, "_tool_versions_cache", "ffmpeg 9.0.2")
    found, calls = fake_detect
    real_scan = FileWatcher.scan_existing

    def scan_and_finish(watcher: FileWatcher, directory: Path | None = None) -> None:
        real_scan(watcher, directory)
        watcher.executor.shutdown(wait=True)

    # The start-up scan takes the file up and finishes it before start-up goes on, so a
    # reconcile placed after the watchers would come second.
    monkeypatch.setattr(FileWatcher, "scan_existing", scan_and_finish)
    waiting = write_import_mp3(tmp_path / "import" / "Airbag.mp3")
    os.utime(waiting, (0, 0))
    with TestClient(configure_app(env=WATCH).app) as c:
        assert c.app.state.fingerprinter is found
        settings = c.app.state.settings
    assert calls == [settings]
    [kwargs] = spies["reconcile"]
    assert kwargs["fingerprinter_present"] is True
    assert kwargs["fingerprint_algorithm"] == "chromaprint-2"
    assert kwargs["tool_versions"] == "ffmpeg 9.0.2; fakeprint 1.6.2"
    assert spies["pipeline"] and set(spies["pipeline"]) == {True}
    assert spies["order"][0] == "reconcile"


def test_a_fingerprinter_appearing_at_startup_queues_unavailable_prints(
    configure_app: ConfigureApp, fake_detect: tuple[FakeFingerprinter, list[Settings]]
) -> None:
    with TestClient(configure_app().app) as c:
        db_path = c.app.state.database.context.database_path
        owner = c.app.state.admin_user_id
    parked = _add_track(db_path, owner, "unavailable")
    with TestClient(configure_app().app):
        pass
    assert _fp_state(db_path, parked) == "pending"


def test_the_worker_gets_the_fingerprinter(
    configure_app: ConfigureApp,
    fake_detect: tuple[FakeFingerprinter, list[Settings]],
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    found, _ = fake_detect
    built = []

    def capture(
        *args: object,
        real: Callable[..., AudioIdentityWorker] = identity_worker_mod.AudioIdentityWorker,
        **kwargs: object,
    ) -> AudioIdentityWorker:
        built.append(kwargs)
        return real(*args, **kwargs)

    monkeypatch.setattr(identity_worker_mod, "AudioIdentityWorker", capture)
    with TestClient(configure_app(env={"ENABLE_IDENTITY_WORKER": "true"}).app):
        pass
    kwargs = built[0]
    assert kwargs["fingerprinter"] is found
