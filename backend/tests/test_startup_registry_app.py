"""The edit-journal, conversion and audio-identity reconciles run
through the startup recovery registry.

They run in a fixed order; the registry runs after ``CoverArtManager`` and
both encoded caches exist and before the cover-art backfill and the first
worker (``encoder_coordinator.startup()``). The interrupted-conversion cache
eviction is part of the conversion step. A failure in any of the three stops
startup.
"""

import sqlite3
from collections.abc import Callable
from pathlib import Path
from types import ModuleType
from typing import NoReturn

import pytest
from fastapi.testclient import TestClient

from app.core.instance_lock import InstanceLockHeld, acquire_instance_lock
from app.database import DatabaseContext
from app.database.database import Database
from app.database.track_writes import JournalRow
from app.services.encoded_cache import EncodedCache, EncodedCacheContext
from tests.conftest import ConfigureApp
from tests.identity_worker_fixtures import add_track, identity
from tests.recovery_steps import capture_steps
from tests.rows import must
from tests.schema_fixtures import INIT_SQL


def _wrap[T](calls: list[str], label: str, real: Callable[..., T]) -> Callable[..., T]:
    def wrapper(*args: object, **kwargs: object) -> T:
        calls.append(label)
        return real(*args, **kwargs)

    return wrapper


@pytest.fixture
def spied(
    configure_app: ConfigureApp, monkeypatch: pytest.MonkeyPatch
) -> tuple[ModuleType, list[str]]:
    """A configured app whose startup records every step the registry orders."""
    main = configure_app()
    calls: list[str] = []
    for cls, attr, label in (
        (main.CoverArtManager, "__init__", "cover art manager"),
        (main.EncodedCache, "__init__", "encoded cache"),
        (main.CoverArtManager, "backfill_cover_art", "backfill"),
        (main.EncoderCoordinator, "startup", "encoder startup"),
    ):
        monkeypatch.setattr(cls, attr, _wrap(calls, label, getattr(cls, attr)))
    for name, label in (
        ("reconcile_journal", "journal"),
        ("reconcile_conversion_jobs", "conversion"),
        ("reconcile_audio_identity", "identity"),
        ("evict_track_caches", "evict"),
    ):
        monkeypatch.setattr(main, name, _wrap(calls, label, getattr(main, name)))
    return main, calls


def test_reconciles_run_in_order_after_the_art_manager_and_caches_and_before_backfill_and_workers(
    spied: tuple[ModuleType, list[str]], monkeypatch: pytest.MonkeyPatch
) -> None:
    main, calls = spied
    interrupted = "00000000-0000-4000-8000-000000000001"

    def capture(database: Database) -> set[str]:
        calls.append("capture interrupted")
        return {interrupted}

    monkeypatch.setattr(main, "_interrupted_conversion_uuids", capture)

    with TestClient(main.app):
        pass

    assert calls == [
        "cover art manager",
        "encoded cache",
        "encoded cache",
        # The convert rows are read before journal recovery deletes them.
        "capture interrupted",
        "journal",
        "conversion",
        "evict",
        "identity",
        "backfill",
        "encoder startup",
    ]


@pytest.mark.parametrize(
    ("failing", "expected"),
    [
        ("reconcile_journal", ["journal"]),
        ("reconcile_conversion_jobs", ["journal", "conversion"]),
        ("reconcile_audio_identity", ["journal", "conversion", "identity"]),
    ],
)
def test_a_failing_reconcile_still_stops_startup_and_releases_the_lock(
    spied: tuple[ModuleType, list[str]],
    monkeypatch: pytest.MonkeyPatch,
    tmp_path: Path,
    failing: str,
    expected: list[str],
) -> None:
    main, calls = spied
    label = expected[-1]

    def boom(*args: object, **kwargs: object) -> NoReturn:
        calls.append(label)
        raise RuntimeError("reconcile failed")

    monkeypatch.setattr(main, failing, boom)

    with pytest.raises(RuntimeError, match="reconcile failed"), TestClient(main.app):
        pass

    assert [c for c in calls if c not in ("cover art manager", "encoded cache")] == expected
    acquire_instance_lock(tmp_path / "data").release()


def test_startup_refused_by_the_instance_lock_runs_no_recovery_step(
    spied: tuple[ModuleType, list[str]], tmp_path: Path
) -> None:
    main, calls = spied
    data_dir = tmp_path / "data"
    data_dir.mkdir()
    other_instance = acquire_instance_lock(data_dir)
    try:
        with pytest.raises(InstanceLockHeld), TestClient(main.app):
            pass
    finally:
        other_instance.release()

    assert calls == []


# --- every step runs twice idempotently ----------------------------------------------------------


def _snapshot(db_path: Path, music: Path) -> dict:
    conn = sqlite3.connect(db_path)
    try:
        tables = {
            "edit_journal": (
                "SELECT intent, uuid_id, old_path, new_path, temp_path FROM "
                "edit_journal ORDER BY id"
            ),
            "conversion_jobs": "SELECT id, status, error_text FROM conversion_jobs ORDER BY id",
            "tracks": "SELECT uuid_id, file_path, revision FROM tracks ORDER BY uuid_id",
            "identity": (
                "SELECT uuid_id, generation, exact_state, fp_state, match_state "
                "FROM track_audio_identity ORDER BY uuid_id"
            ),
        }
        rows = {name: conn.execute(query).fetchall() for name, query in tables.items()}
    finally:
        conn.close()
    files = {
        str(p.relative_to(music)): p.read_bytes() for p in sorted(music.rglob("*")) if p.is_file()
    }
    return {"rows": rows, "files": files}


def test_every_recovery_step_runs_twice_with_the_same_result(
    configure_app: ConfigureApp, monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    main = configure_app()
    with TestClient(main.app):
        db_path = main.app.state.database.context.database_path
        owner = main.app.state.admin_user_id
        root = main.settings.music_library_dir / "admin"
    music = tmp_path / "music"
    staging = music / ".staging"
    database = Database(DatabaseContext(database_path=db_path, init_sql_path=INIT_SQL))

    # A same-path conversion that committed but crashed before its os.replace.
    root.mkdir(parents=True, exist_ok=True)
    master = root / "song.flac"
    master.write_bytes(b"pre-conversion bytes")
    converted_uuid = add_track(database, master, owner_id=owner)
    converted_temp = staging / f"{converted_uuid}.7.tagged.flac"
    converted_temp.write_bytes(b"converted bytes")
    database.insert_journal_entries(
        [JournalRow("convert", converted_uuid, str(master), None, str(converted_temp))],
        owner_id=owner,
    )
    # A conversion job a dead worker left running.
    conn = sqlite3.connect(db_path)
    try:
        conn.execute(
            "INSERT INTO conversion_jobs (uuid_id, target_codec, target_container, "
            "status, owner_id) VALUES (?, 'flac', 'flac', 'running', ?)",
            (converted_uuid, owner),
        )
        conn.commit()
    finally:
        conn.close()
    # Staged temps no journal row owns: only the top level of .staging is swept.
    orphan_temp = staging / "11111111-1111-4111-8111-111111111111.3.convert.flac"
    orphan_temp.write_bytes(b"orphan")
    nested_temp = staging / "nested" / "22222222-2222-4222-8222-222222222222.3.convert.flac"
    nested_temp.parent.mkdir()
    nested_temp.write_bytes(b"nested")
    unrelated = staging / "notes.txt"
    unrelated.write_bytes(b"not a temp")
    # A track whose master was missing and is back.
    (root / "other.flac").write_bytes(b"other bytes")
    back_uuid = add_track(
        database,
        root / "other.flac",
        owner_id=owner,
        identity={"exact_state": "failed", "failure_reason": "master_missing"},
    )
    # Encodes made from the pre-conversion bytes.
    data = tmp_path / "data"
    stale_encodes = [
        EncodedCache(EncodedCacheContext(cache_dir=data / name, max_size_bytes=0)).path_for(
            converted_uuid, "320"
        )
        for name in ("encoded_cache", "default_cache")
    ]
    for path in stale_encodes:
        path.write_bytes(b"encode of the pre-conversion bytes")

    real_run = main.run_startup_recovery
    captured = capture_steps(main, monkeypatch)

    with TestClient(main.app):
        pass

    assert len(captured) == 1, "startup runs the recovery registry once"
    [steps] = captured
    assert [s.name for s in steps][:3] == ["edit journal", "conversion jobs", "audio identity"]
    assert all(s.fatal for s in steps[:3])

    # The first run recovered everything.
    assert master.read_bytes() == b"converted bytes"
    assert not converted_temp.exists()
    assert not orphan_temp.exists()
    assert nested_temp.read_bytes() == b"nested"
    assert unrelated.read_bytes() == b"not a temp"
    assert not any(p.exists() for p in stale_encodes)
    first = _snapshot(db_path, music)
    assert first["rows"]["edit_journal"] == []
    assert first["rows"]["conversion_jobs"] == [(1, "failed", "Interrupted by a server restart.")]
    assert must(identity(database, back_uuid))["exact_state"] == "pending"

    # The second run of the same steps changes nothing.
    real_run(steps)

    assert _snapshot(db_path, music) == first
    assert not any(p.exists() for p in stale_encodes)


def test_a_failing_conversion_reconcile_still_evicts_the_interrupted_conversions_encodes(
    configure_app: ConfigureApp, monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    # Journal recovery has already deleted the convert rows by the time the
    # conversion step runs, so a later start could not find them again.
    main = configure_app()
    interrupted = "00000000-0000-4000-8000-000000000002"
    data = tmp_path / "data"
    stale = [
        EncodedCache(EncodedCacheContext(cache_dir=data / name, max_size_bytes=0)).path_for(
            interrupted, "320"
        )
        for name in ("encoded_cache", "default_cache")
    ]
    for path in stale:
        path.write_bytes(b"encode of the pre-conversion bytes")

    def boom(*args: object, **kwargs: object) -> NoReturn:
        raise RuntimeError("reconcile failed")

    monkeypatch.setattr(main, "_interrupted_conversion_uuids", lambda database: {interrupted})
    monkeypatch.setattr(main, "reconcile_conversion_jobs", boom)

    with pytest.raises(RuntimeError, match="reconcile failed"), TestClient(main.app):
        pass

    assert not any(p.exists() for p in stale)
