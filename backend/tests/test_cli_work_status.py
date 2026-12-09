"""``python -m app.cli work status``: it prints the figures the work monitor stored in
``app_settings`` and takes no instance lock."""

import json
from collections.abc import Iterator
from pathlib import Path

import pytest

from app.config import Settings
from app.core.instance_lock import acquire_instance_lock
from app.database.database import Database
from app.services.work_monitor import MONITOR_INTERVAL_S, WORK_STATUS_KEY
from tests.cli_fixtures import cli_settings, open_server_database, run_cli
from tests.manual_clock import ManualClock

NO_FIGURES = "No figures yet: the server has not measured its work since this database was created."
NOW = 1_700_000_000


@pytest.fixture
def settings(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Settings:
    monkeypatch.chdir(tmp_path)
    return cli_settings(tmp_path)


@pytest.fixture(autouse=True)
def clock(monkeypatch: pytest.MonkeyPatch) -> ManualClock:
    """The command's wall clock stands still, so every age below is exact."""
    fixed = ManualClock(now=NOW)
    monkeypatch.setattr("app.cli.time", fixed)
    return fixed


@pytest.fixture
def db(settings: Settings) -> Iterator[Database]:
    database = open_server_database(settings)
    database.hold_open()
    try:
        yield database
    finally:
        database.close()


def _status(taken_at: int, *, samples: list[dict] | None = None) -> dict:
    return {
        "v": 2,
        "taken_at": taken_at,
        "hard_maximum": 4,
        "budget": 2,
        "budget_zero_s_24h": 600,
        "sources": {
            "upload_check": {
                "interactive": {"waiting": 3, "oldest_age_s": 40},
                "bulk": {"waiting": 4812, "oldest_age_s": None},
            },
            "upload_import": {"bulk": {"waiting": 0, "oldest_age_s": None}},
            "identity": {
                "maintenance": {"waiting": 7, "oldest_age_s": 120},
                "layers": {"exact": 5, "fingerprint": 4, "match": 1},
            },
            "import_folder": {"bulk": {"waiting": 2, "oldest_age_s": 9}},
        },
        "samples": samples if samples is not None else [],
        "warned_at": {},
        "identity_zero_at": taken_at - 120,
    }


def _store(db: Database, value: dict) -> None:
    db.set_setting(WORK_STATUS_KEY, json.dumps(value))


def test_it_prints_one_line_per_source_and_level_then_the_budget_line(
    db: Database, settings: Settings, tmp_path: Path
) -> None:
    _store(db, _status(NOW - 5))

    result = run_cli(settings, tmp_path, "work", "status")

    assert result.code == 0, result.err
    lines = result.out.splitlines()
    assert [line.split(" level=")[0] for line in lines[:5]] == [
        "work backlog: source=upload_check",
        "work backlog: source=upload_check",
        "work backlog: source=upload_import",
        "work backlog: source=identity",
        "work backlog: source=import_folder",
    ]
    assert [line.split()[3] for line in lines[:5]] == [
        "level=interactive",
        "level=bulk",
        "level=bulk",
        "level=maintenance",
        "level=bulk",
    ]
    assert lines[0].startswith(
        "work backlog: source=upload_check level=interactive waiting=3 oldest_age_s=40"
    )
    assert "waiting=4812 oldest_age_s=unknown" in lines[1]
    assert lines[3].endswith(" exact=5 fingerprint=4 match=1")
    assert lines[3].startswith(
        "work backlog: source=identity level=maintenance waiting=7 oldest_age_s=120"
    )
    assert not any("reason=" in line for line in lines)
    assert not any("exact=" in line for line in lines[:3] + lines[4:5])
    assert lines[5].startswith(
        "budget=2 base=unknown playback=unknown other_load=unknown hard_maximum=4 taken_s_ago="
    )
    assert (
        lines[5]
        == "budget=2 base=unknown playback=unknown other_load=unknown hard_maximum=4 taken_s_ago=5"
    )
    assert len(lines) == 6  # fresh figures: no stale line


def test_a_snapshot_without_identity_prints_the_other_sources(
    db: Database, settings: Settings, tmp_path: Path
) -> None:
    value = _status(NOW - 5)
    del value["sources"]["identity"]
    _store(db, value)

    result = run_cli(settings, tmp_path, "work", "status")

    assert result.code == 0, result.err
    lines = result.out.splitlines()
    assert NO_FIGURES not in lines
    assert [line.split(" level=")[0] for line in lines[:-1]] == [
        "work backlog: source=upload_check",
        "work backlog: source=upload_check",
        "work backlog: source=upload_import",
        "work backlog: source=import_folder",
    ]
    assert not any("source=identity" in line for line in lines)
    assert lines[-1].startswith(
        "budget=2 base=unknown playback=unknown other_load=unknown hard_maximum=4 taken_s_ago="
    )
    assert (
        lines[-1]
        == "budget=2 base=unknown playback=unknown other_load=unknown hard_maximum=4 taken_s_ago=5"
    )


def test_the_budget_line_shows_the_base_the_playback_and_the_other_load(
    db: Database, settings: Settings, tmp_path: Path
) -> None:
    value = _status(NOW - 12)
    value.update({"budget": 0, "base_budget": 3, "playback": 1, "other_load": 2.6})
    _store(db, value)

    result = run_cli(settings, tmp_path, "work", "status")

    assert result.code == 0, result.err
    assert result.out.splitlines()[-1] == (
        "budget=0 base=3 playback=1 other_load=2.6 hard_maximum=4 taken_s_ago=12"
    )


def test_a_load_that_is_none_prints_unknown_and_not_zero(
    db: Database, settings: Settings, tmp_path: Path
) -> None:
    value = _status(NOW - 5)
    value.update({"base_budget": 3, "playback": 0, "other_load": None})
    _store(db, value)

    result = run_cli(settings, tmp_path, "work", "status")

    assert result.out.splitlines()[-1] == (
        "budget=2 base=3 playback=0 other_load=unknown hard_maximum=4 taken_s_ago=5"
    )


def test_the_figures_of_a_day_are_the_ones_the_monitor_stored(
    db: Database, settings: Settings, tmp_path: Path
) -> None:
    now = NOW
    day = 24 * 3600
    samples = [
        {
            "at": now - day - 100,
            "boot_id": "b",
            "finished": {"upload_check/interactive": 100},
            "budget_zero_s": 0,
            "waiting": {"upload_check/interactive": 1},
        },
        {
            "at": now - 10,
            "boot_id": "b",
            "finished": {"upload_check/interactive": 130},
            "budget_zero_s": 0,
            "waiting": {"upload_check/interactive": 3},
        },
    ]
    value = _status(now - 5, samples=samples)
    value["finished_24h"] = {"upload_check/interactive": 30}
    value["change_24h"] = {"upload_check/interactive": 2}
    _store(db, value)

    result = run_cli(settings, tmp_path, "work", "status")

    first = result.out.splitlines()[0]
    assert first.endswith(" change_24h=+2 finished_24h=30 budget_now=2 budget_zero_s_24h=600")


def test_a_change_with_no_sample_a_day_old_is_unknown(
    db: Database, settings: Settings, tmp_path: Path
) -> None:
    _store(db, _status(NOW - 5))

    result = run_cli(settings, tmp_path, "work", "status")

    assert "change_24h=unknown" in result.out.splitlines()[0]


def test_figures_older_than_three_intervals_add_the_stale_line(
    db: Database, settings: Settings, tmp_path: Path
) -> None:
    age = 3 * MONITOR_INTERVAL_S + 1
    _store(db, _status(NOW - age))

    result = run_cli(settings, tmp_path, "work", "status")

    last = result.out.splitlines()[-1]
    assert last.startswith("The figures are ")
    assert last.endswith(
        " s old: the server may not be running, or its work monitor could not measure"
        " (see the server's log)."
    )
    seconds = int(last.split()[3])
    assert age <= seconds <= age + 5
    assert last == (
        f"The figures are {age} s old: the server may not be running, or its work monitor "
        "could not measure (see the server's log)."
    )
    assert result.out.splitlines()[-2] == (
        "budget=2 base=unknown playback=unknown other_load=unknown "
        f"hard_maximum=4 taken_s_ago={age}"
    )


def test_figures_of_exactly_three_intervals_or_less_add_no_stale_line(
    db: Database, settings: Settings, tmp_path: Path
) -> None:
    _store(db, _status(NOW - 3 * MONITOR_INTERVAL_S))

    result = run_cli(settings, tmp_path, "work", "status")

    assert "may not be running" not in result.out
    assert result.out.splitlines()[-1] == (
        "budget=2 base=unknown playback=unknown other_load=unknown hard_maximum=4 "
        f"taken_s_ago={3 * MONITOR_INTERVAL_S}"
    )


def test_with_no_snapshot_it_prints_the_no_figures_line_and_exits_0(
    db: Database, settings: Settings, tmp_path: Path
) -> None:
    result = run_cli(settings, tmp_path, "work", "status")

    assert result.code == 0, result.err
    assert result.out.splitlines() == [NO_FIGURES]


def test_it_runs_while_the_server_holds_the_instance_lock(
    db: Database, settings: Settings, tmp_path: Path
) -> None:
    _store(db, _status(NOW - 5))
    lock = acquire_instance_lock(settings.app_data_dir)
    try:
        result = run_cli(settings, tmp_path, "work", "status")
    finally:
        lock.release()

    assert result.code == 0, result.err
    assert result.out.splitlines()[-1].startswith("budget=")


def test_there_is_no_per_user_option(db: Database, settings: Settings, tmp_path: Path) -> None:
    result = run_cli(settings, tmp_path, "work", "status", "--by-user")

    assert result.code == 2
    assert "--by-user" in result.err
