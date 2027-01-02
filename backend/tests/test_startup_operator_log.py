"""At the server's default log level
nothing said that the schema was upgraded, what the identity startup
reconcile did, or that fingerprinting is off because fpcalc is missing.

The app's own loggers have no handler or level of their own, so their INFO
lines are dropped. uvicorn configures ``uvicorn.error`` at INFO with a handler
(the logger its "Application startup complete." line uses), so these three
operator lines go there. No line carries a path, a secret or a token.
"""

import logging
import sqlite3
import uuid
from pathlib import Path

import pytest

from app.config import Settings
from app.database.database import Database, DatabaseContext
from app.services.fingerprinter import detect_fingerprinter
from app.services.identity_worker import reconcile_audio_identity
from tests.identity_worker_fixtures import add_track, make_db
from tests.owned_database import OwnedTestDatabase
from tests.schema_fixtures import INIT_SQL

OPERATOR = "uvicorn.error"


def _operator_lines(caplog: pytest.LogCaptureFixture) -> list[str]:
    return [
        r.getMessage() for r in caplog.records if r.name == OPERATOR and r.levelno == logging.INFO
    ]


def _database(path: Path) -> Database:
    return Database(DatabaseContext(database_path=path, init_sql_path=INIT_SQL))


# --- the schema upgrade ---------------------------------------------------------------------------


# The upgrade line itself ("database schema upgraded from N to M", once, no path) is
# tested with a fake step in test_schema_steps.py: today the server has no step to run.


def test_no_upgrade_line_for_a_new_or_current_database(
    tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    path = tmp_path / "osml.db"
    with caplog.at_level(logging.INFO, logger=OPERATOR):
        _database(path).initialize()  # created at the latest version
        _database(path).initialize()  # already current
    assert [m for m in _operator_lines(caplog) if "schema" in m] == []
    conn = sqlite3.connect(path)
    try:
        assert conn.execute("PRAGMA user_version").fetchone()[0] == Database.LATEST_SCHEMA_VERSION
    finally:
        conn.close()


# --- the identity startup reconcile ---------------------------------------------------------------


def _add_tracks(db: OwnedTestDatabase, folder: Path, count: int, **values: object) -> None:
    for _ in range(count):
        path = folder / f"Private Song {uuid.uuid4()}.flac"
        path.write_bytes(b"x")
        add_track(db, path, identity=values)


def test_the_identity_reconcile_line_counts_what_each_step_changed(
    tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    db = make_db(tmp_path)
    tools = "ffmpeg 9.0.2; fpcalc 1.6.2"
    printed = {"exact_state": "current", "fp_state": "current", "fp_algorithm": "chromaprint-2"}
    failed = {**printed, "exact_state": "failed", "failure_reason": "decode_error"}
    # A different number of tracks per step, so no count can stand in for another.
    _add_tracks(db, tmp_path, 1, exact_state="current", fp_state="unavailable")
    _add_tracks(db, tmp_path, 2, **{**printed, "fp_algorithm": "chromaprint-1"})
    _add_tracks(db, tmp_path, 3, **failed, tool_versions="ffmpeg 8.1; fpcalc 1.6.2")
    _add_tracks(
        db, tmp_path, 4, **{**failed, "failure_reason": "master_missing"}, tool_versions=tools
    )
    _add_tracks(db, tmp_path, 5, **printed, match_state="current")

    with caplog.at_level(logging.INFO, logger=OPERATOR):
        reconcile_audio_identity(
            db,
            tool_versions=tools,
            fingerprinter_present=True,
            fingerprint_algorithm="chromaprint-2",
            matcher_version="m2",
        )

    [line] = [m for m in _operator_lines(caplog) if m.startswith("identity reconcile")]
    assert line == (
        "identity reconcile: 1 fingerprint availability changes, "
        "2 prints re-queued for a new algorithm, 3 failed rows reset, "
        "4 missing masters back, 5 rows re-queued for matching, prints reclassified: not run"
    )


# --- a missing fingerprint tool -------------------------------------------------------------------


@pytest.fixture
def no_fpcalc(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    for var in ("AUDIO_FINGERPRINT_BACKEND", "FPCALC_PATH", "FPCALC_TIMEOUT_S"):
        monkeypatch.delenv(var, raising=False)
    empty = tmp_path / "empty-bin"
    empty.mkdir()
    monkeypatch.setenv("PATH", str(empty))
    return empty


def test_a_missing_fpcalc_is_logged_once_at_detection(
    no_fpcalc: Path, caplog: pytest.LogCaptureFixture
) -> None:
    with caplog.at_level(logging.INFO, logger=OPERATOR):
        assert detect_fingerprinter(Settings(_env_file=None)) is None

    assert _operator_lines(caplog) == ["fingerprinting unavailable: fpcalc not found"]


def test_fingerprinting_turned_off_is_not_reported_as_a_missing_tool(
    no_fpcalc: Path, caplog: pytest.LogCaptureFixture
) -> None:
    with caplog.at_level(logging.INFO, logger=OPERATOR):
        assert (
            detect_fingerprinter(Settings(_env_file=None, audio_fingerprint_backend="off")) is None
        )

    assert not any("not found" in m for m in _operator_lines(caplog))
