"""The work monitor's figures and what it stores: one measurement writes the ``work_status``
value, a sample is kept once per hour (25 at most), a restart keeps the history and the warning
times, and the 24-hour figures are never negative across a restart."""

import json
import logging
import sqlite3
from collections.abc import Callable, Iterator, Sequence
from pathlib import Path
from types import SimpleNamespace
from typing import NoReturn
from unittest.mock import MagicMock

import pytest
from pydantic import ValidationError

from app.config import Settings
from app.database.database import Database
from app.services.size_pass import SizePass
from app.services.work_monitor import (
    MAX_SAMPLES,
    MONITOR_INTERVAL_S,
    WORK_STATUS_KEY,
    BacklogThresholds,
    WorkMonitor,
)
from app.services.work_pool import PoolSnapshot
from tests.conftest import OpenAppClient
from tests.database_fixtures import plain_database
from tests.manual_clock import ManualClock
from tests.rows import must
from tests.sqlite_helpers import sqlite_error

type _BacklogLog = Callable[[str], list[str]]

THRESHOLDS = BacklogThresholds(interactive_age_s=900, bulk_age_s=86_400, maintenance_age_s=604_800)
HOUR = 3600


@pytest.fixture
def db(tmp_path: Path) -> Iterator[Database]:
    database = plain_database(tmp_path)
    database.hold_open()
    try:
        yield database
    finally:
        database.close()


def memory_status(db: Database, monkeypatch: pytest.MonkeyPatch) -> dict[str, str]:
    """This database's settings kept in a dictionary, for the tests of many measurements:
    the monitor still writes and reads its JSON value, only not through SQLite."""
    values: dict[str, str] = {}
    monkeypatch.setattr(db, "get_setting", values.get)
    monkeypatch.setattr(db, "set_setting", values.__setitem__)
    return values


@pytest.fixture
def folder_now(monkeypatch: pytest.MonkeyPatch) -> float:
    """The monitor's monotonic clock, standing still: the value a watcher's ``oldest`` is
    measured against, so the import folder's age is exact."""
    clock = ManualClock(now=500_000.0)
    monkeypatch.setattr(
        "app.services.work_monitor.time", SimpleNamespace(monotonic=clock.monotonic)
    )
    return clock.monotonic()


class FakePool:
    """A pool whose ``snapshot()`` gives the counters the test chose."""

    def __init__(self) -> None:
        self.budget = 2
        self.hard_maximum = 4
        self.base_budget = self.budget
        self.playback = 0
        self.other_load: float | None = None
        self.finished: dict[str, int] = {}
        self.finished_by_level: dict[str, int] = {}
        self.seconds_at_zero = 0.0

    def snapshot(self) -> PoolSnapshot:
        return PoolSnapshot(
            budget=self.budget,
            base_budget=self.base_budget,
            hard_maximum=self.hard_maximum,
            running={},
            waiting={},
            finished=dict(self.finished),
            seconds_at_zero=self.seconds_at_zero,
            adaptive=True,
            playback=self.playback,
            other_load=self.other_load,
            finished_by_level=dict(self.finished_by_level),
        )


class FakeWatcher:
    def __init__(self, count: int = 0, oldest: float | None = None) -> None:
        self.count = count
        self.oldest = oldest
        self.path: str | None = None

    def waiting_count(self) -> tuple[int, float | None]:
        return self.count, self.oldest


class Backlog:
    """Chosen answers for the database's three counting queries."""

    def __init__(self, db: Database) -> None:
        self.check: dict[str, tuple[int, int | None]] = {
            "interactive": (0, None),
            "bulk": (0, None),
        }
        self.imports: tuple[int, int | None] = (0, None)
        self.identity = {"pending": 0, "exact": 0, "fingerprint": 0, "match": 0}
        db.upload_check_backlog = lambda now, boot_id: self.check
        db.upload_import_backlog = lambda now, boot_id: self.imports
        db.identity_backlog = lambda: self.identity


def make_monitor(
    db: Database,
    pool: FakePool,
    clock: ManualClock,
    *,
    boot_id: str = "boot-1",
    watchers: Sequence[FakeWatcher] = (),
    identity_enabled: bool = True,
    thresholds: BacklogThresholds = THRESHOLDS,
) -> WorkMonitor:
    return WorkMonitor(
        db,
        pool=pool,
        watchers=lambda: list(watchers),
        identity_enabled=identity_enabled,
        thresholds=thresholds,
        boot_id=boot_id,
        clock=clock,
    )


def stored(db: Database) -> dict:
    return json.loads(must(db.get_setting(WORK_STATUS_KEY)))


def test_the_status_holds_the_base_budget_the_playback_and_the_other_load(
    db: Database, folder_now: float
) -> None:
    Backlog(db)
    pool = FakePool()
    pool.budget = 0
    pool.base_budget = 3
    pool.playback = 1
    pool.other_load = 2.6
    monitor = make_monitor(db, pool, ManualClock(now=1_000_000))

    monitor.measure()

    for status in (monitor.last_status, stored(db)):
        assert must(status)["budget"] == 0
        assert must(status)["base_budget"] == 3
        assert must(status)["playback"] == 1
        assert must(status)["other_load"] == 2.6


def test_a_pool_that_does_not_measure_load_stores_the_other_load_as_unknown(
    db: Database, folder_now: float
) -> None:
    Backlog(db)
    monitor = make_monitor(db, FakePool(), ManualClock(now=1_000_000))

    monitor.measure()

    assert stored(db)["other_load"] is None


def test_one_measurement_writes_the_sheets_format(db: Database, folder_now: float) -> None:
    backlog = Backlog(db)
    backlog.check = {"interactive": (3, 120), "bulk": (7, 5000)}
    backlog.imports = (2, 40)
    backlog.identity = {"pending": 5, "exact": 4, "fingerprint": 3, "match": 1}
    pool = FakePool()
    pool.finished = {"upload_check": 11}
    pool.finished_by_level = {"upload_check/interactive": 4, "upload_check/bulk": 7}
    pool.seconds_at_zero = 12.7
    clock = ManualClock(now=1_000_000)
    watcher = FakeWatcher(count=4, oldest=folder_now - 300)
    monitor = make_monitor(db, pool, clock, watchers=[watcher, FakeWatcher(count=1)])

    assert monitor.run_step() == MONITOR_INTERVAL_S

    value = stored(db)
    assert value["v"] == 2
    assert value["taken_at"] == clock.now
    assert value["hard_maximum"] == 4
    assert value["budget"] == 2
    assert value["budget_zero_s_24h"] == 0
    assert value["sources"]["upload_check"] == {
        "interactive": {"waiting": 3, "oldest_age_s": 120},
        "bulk": {"waiting": 7, "oldest_age_s": 5000},
    }
    assert value["sources"]["upload_import"] == {"bulk": {"waiting": 2, "oldest_age_s": 40}}
    identity = value["sources"]["identity"]
    assert identity["maintenance"] == {"waiting": 5, "oldest_age_s": 0}
    assert identity["layers"] == {"exact": 4, "fingerprint": 3, "match": 1}
    folder = value["sources"]["import_folder"]["bulk"]
    assert folder["waiting"] == 5
    assert folder["oldest_age_s"] == 300
    assert value["warned_at"] == {}
    assert value["identity_zero_at"] is None
    assert len(value["samples"]) == 1
    sample = value["samples"][0]
    assert sample["at"] == clock.now
    assert sample["boot_id"] == "boot-1"
    assert sample["finished"] == {
        "upload_check/interactive": 4,
        "upload_check/bulk": 7,
        "upload_import/bulk": 0,
        "identity/maintenance": 0,
        "import_folder/bulk": 0,
    }
    assert sample["budget_zero_s"] == 12
    assert sample["waiting"] == {
        "upload_check/interactive": 3,
        "upload_check/bulk": 7,
        "upload_import/bulk": 2,
        "identity/maintenance": 5,
        "import_folder/bulk": 5,
    }


def test_an_import_folder_with_nothing_waiting_stores_an_unknown_age(db: Database) -> None:
    Backlog(db)
    monitor = make_monitor(db, FakePool(), ManualClock(now=1_000_000), watchers=[FakeWatcher()])

    monitor.run_step()

    assert stored(db)["sources"]["import_folder"] == {"bulk": {"waiting": 0, "oldest_age_s": None}}


def test_identity_is_left_out_while_its_worker_is_off(db: Database) -> None:
    backlog = Backlog(db)
    backlog.identity = {"pending": 9, "exact": 9, "fingerprint": 0, "match": 0}
    monitor = make_monitor(db, FakePool(), ManualClock(now=1_000_000), identity_enabled=False)

    monitor.run_step()

    value = stored(db)
    assert "identity" not in value["sources"]
    assert "identity/maintenance" not in value["samples"][0]["waiting"]
    assert value["identity_zero_at"] is None


def test_a_sample_is_added_once_per_hour_and_25_are_kept(
    db: Database, monkeypatch: pytest.MonkeyPatch
) -> None:
    memory_status(db, monkeypatch)
    Backlog(db)
    clock = ManualClock(now=1_000_000)
    monitor = make_monitor(db, FakePool(), clock)

    monitor.run_step()
    clock.now += MONITOR_INTERVAL_S
    monitor.run_step()
    clock.now += HOUR - 2 * MONITOR_INTERVAL_S
    monitor.run_step()
    assert len(stored(db)["samples"]) == 1  # not yet an hour after the first

    clock.now += MONITOR_INTERVAL_S
    monitor.run_step()
    assert [s["at"] for s in stored(db)["samples"]] == [1_000_000, 1_000_000 + HOUR]

    for _ in range(40):
        clock.now += HOUR
        monitor.run_step()
    samples = stored(db)["samples"]
    assert len(samples) == MAX_SAMPLES
    assert samples[-1]["at"] == clock.now


def test_a_restart_keeps_the_history_the_warning_times_and_the_identity_zero(db: Database) -> None:
    backlog = Backlog(db)
    clock = ManualClock(now=1_000_000)
    first = make_monitor(db, FakePool(), clock)
    first.run_step()
    backlog.identity = {"pending": 2, "exact": 2, "fingerprint": 0, "match": 0}
    clock.now += HOUR
    first.run_step()
    value = stored(db)
    value["warned_at"] = {"identity/maintenance": clock.now - 100}
    db.set_setting(WORK_STATUS_KEY, json.dumps(value))
    zero_at = value["identity_zero_at"]
    assert zero_at == 1_000_000

    clock.now += 5 * HOUR
    second = make_monitor(db, FakePool(), clock, boot_id="boot-2")
    second.run_step()

    after = stored(db)
    assert after["warned_at"] == {"identity/maintenance": 1_000_000 + HOUR - 100}
    assert after["identity_zero_at"] == zero_at
    # The age does not count the stop: it runs from this run's first measurement.
    assert after["sources"]["identity"]["maintenance"]["oldest_age_s"] == 0
    assert [s["boot_id"] for s in after["samples"]] == ["boot-1", "boot-1", "boot-2"]


def test_without_a_stored_zero_the_identity_age_runs_from_the_first_measurement(
    db: Database,
) -> None:
    backlog = Backlog(db)
    backlog.identity = {"pending": 3, "exact": 3, "fingerprint": 0, "match": 0}
    clock = ManualClock(now=1_000_000)
    monitor = make_monitor(db, FakePool(), clock)

    monitor.run_step()
    clock.now += 600
    monitor.run_step()

    value = stored(db)
    assert value["identity_zero_at"] is None
    assert value["sources"]["identity"]["maintenance"]["oldest_age_s"] == 600


def test_the_identity_zero_moves_while_nothing_is_pending(db: Database) -> None:
    backlog = Backlog(db)
    clock = ManualClock(now=1_000_000)
    monitor = make_monitor(db, FakePool(), clock)
    monitor.run_step()
    clock.now += 300
    monitor.run_step()
    assert stored(db)["identity_zero_at"] == clock.now
    assert stored(db)["sources"]["identity"]["maintenance"]["oldest_age_s"] is None

    backlog.identity = {"pending": 1, "exact": 1, "fingerprint": 0, "match": 0}
    zero = clock.now
    clock.now += 200
    monitor.run_step()
    assert stored(db)["identity_zero_at"] == zero
    assert stored(db)["sources"]["identity"]["maintenance"]["oldest_age_s"] == 200


def test_a_sample_older_than_two_days_is_not_the_24_hour_start(
    db: Database, backlog_log: _BacklogLog
) -> None:
    backlog = Backlog(db)
    backlog.check = {"interactive": (0, None), "bulk": (5, 100)}
    clock = ManualClock(now=1_000_000)
    make_monitor(db, FakePool(), clock).run_step()

    clock.now += 3 * DAY  # the server was stopped meanwhile
    monitor = make_monitor(db, FakePool(), clock, boot_id="boot-2")
    monitor.run_step()

    assert must(monitor.last_figures)["change_24h"]["upload_check/bulk"] is None
    assert backlog_log("WARNING") == []


def test_identity_age_does_not_include_a_stop(db: Database, backlog_log: _BacklogLog) -> None:
    backlog = Backlog(db)
    backlog.identity = {"pending": 1, "exact": 1, "fingerprint": 0, "match": 0}
    clock = ManualClock(now=1_000_000)
    zero = clock.now - 8 * DAY
    db.set_setting(
        WORK_STATUS_KEY,
        json.dumps(
            {
                "v": 2,
                "samples": [],
                "warned_at": {},
                "identity_zero_at": zero,
                "zero_at": {"identity/maintenance": zero},
            }
        ),
    )
    monitor = make_monitor(db, FakePool(), clock, boot_id="boot-2")
    monitor.run_step()

    assert stored(db)["sources"]["identity"]["maintenance"]["oldest_age_s"] == 0
    assert backlog_log("WARNING") == []


def test_identity_age_is_zero_when_the_stored_zero_is_in_the_future(
    db: Database, backlog_log: _BacklogLog
) -> None:
    backlog = Backlog(db)
    backlog.identity = {"pending": 1, "exact": 1, "fingerprint": 0, "match": 0}
    clock = ManualClock(now=1_000_000)
    zero = clock.now + 600  # the wall clock was stepped back since the zero was stored
    db.set_setting(
        WORK_STATUS_KEY,
        json.dumps(
            {
                "v": 2,
                "samples": [],
                "warned_at": {},
                "identity_zero_at": zero,
                "zero_at": {"identity/maintenance": zero},
            }
        ),
    )
    monitor = make_monitor(db, FakePool(), clock, boot_id="boot-2")
    monitor.run_step()

    assert stored(db)["sources"]["identity"]["maintenance"]["oldest_age_s"] == 0


def test_the_24_hour_figures_across_a_restart_are_never_negative(db: Database) -> None:
    Backlog(db)
    clock = ManualClock(now=1_000_000)
    pool = FakePool()
    pool.finished_by_level = {"upload_check/bulk": 10}
    pool.seconds_at_zero = 100.0
    first = make_monitor(db, pool, clock, boot_id="boot-a")
    first.run_step()
    clock.now += HOUR
    pool.finished_by_level = {"upload_check/bulk": 30}
    pool.seconds_at_zero = 160.0
    first.run_step()

    # The server restarts: its counters start again at 0.
    clock.now += HOUR
    restarted = FakePool()
    restarted.finished_by_level = {"upload_check/bulk": 5}
    restarted.seconds_at_zero = 20.0
    second = make_monitor(db, restarted, clock, boot_id="boot-b")
    second.run_step()

    # (30 - 10) of boot a, then boot b's first sample as it stands.
    assert must(second.last_figures)["finished_24h"]["upload_check/bulk"] == 25
    assert must(second.last_figures)["finished_24h"]["upload_import/bulk"] == 0
    assert stored(db)["budget_zero_s_24h"] == 60 + 20

    clock.now += HOUR
    restarted.finished_by_level = {"upload_check/bulk": 8}
    restarted.seconds_at_zero = 50.0
    second.run_step()

    assert must(second.last_figures)["finished_24h"]["upload_check/bulk"] == 20 + 5 + 3
    assert stored(db)["budget_zero_s_24h"] == 60 + 20 + 30


def test_the_figures_include_the_current_counters_between_samples(db: Database) -> None:
    Backlog(db)
    clock = ManualClock(now=1_000_000)
    pool = FakePool()
    monitor = make_monitor(db, pool, clock)
    monitor.run_step()
    clock.now += 120
    pool.finished = {"identity": 6}
    pool.seconds_at_zero = 40.0

    monitor.run_step()

    assert must(monitor.last_figures)["finished_24h"]["identity/maintenance"] == 6
    assert stored(db)["budget_zero_s_24h"] == 40


def test_change_24h_is_the_count_now_minus_the_count_a_day_earlier(
    db: Database, monkeypatch: pytest.MonkeyPatch
) -> None:
    memory_status(db, monkeypatch)
    backlog = Backlog(db)
    backlog.check = {"interactive": (0, None), "bulk": (10, 100)}
    clock = ManualClock(now=1_000_000)
    monitor = make_monitor(db, FakePool(), clock)
    monitor.run_step()
    assert (
        must(monitor.last_figures)["change_24h"]["upload_check/bulk"] is None
    )  # no sample a day old

    for hour in range(1, 25):
        clock.now += HOUR
        backlog.check = {"interactive": (0, None), "bulk": (10 + hour, 100)}
        monitor.run_step()
    # 24 hours after the first sample (10 waiting) 34 wait.
    assert must(monitor.last_figures)["change_24h"]["upload_check/bulk"] == 24

    clock.now += HOUR
    backlog.check = {"interactive": (0, None), "bulk": (5, 100)}
    monitor.run_step()
    # The sample 24 hours earlier is the one of hour 1 (11 waiting).
    assert must(monitor.last_figures)["change_24h"]["upload_check/bulk"] == 5 - 11


def test_a_real_database_with_nothing_waiting_gives_zero_counts(tmp_path: Path) -> None:
    database = plain_database(tmp_path)
    database.hold_open()
    try:
        monitor = make_monitor(database, FakePool(), ManualClock(now=1_000_000))

        monitor.run_step()

        sources = stored(database)["sources"]
    finally:
        database.close()

    assert sources["upload_check"]["bulk"] == {"waiting": 0, "oldest_age_s": None}
    assert sources["upload_import"]["bulk"] == {"waiting": 0, "oldest_age_s": None}
    assert sources["identity"]["maintenance"]["waiting"] == 0
    assert sources["import_folder"]["bulk"] == {"waiting": 0, "oldest_age_s": None}


DAY = 24 * HOUR


@pytest.fixture
def backlog_log(caplog: pytest.LogCaptureFixture) -> _BacklogLog:
    caplog.set_level(logging.INFO, logger="uvicorn.error")

    def lines(level: str) -> list[str]:
        return [
            r.getMessage()
            for r in caplog.records
            if r.levelname == level and r.getMessage().startswith("work backlog")
        ]

    return lines


@pytest.mark.parametrize(
    "setting, threshold",
    [
        ("interactive", 900),
        ("bulk", 86_400),
        ("import", 86_400),
    ],
)
def test_too_old_fires_at_the_levels_threshold_and_not_a_second_before(
    db: Database, backlog_log: _BacklogLog, setting: str, threshold: int
) -> None:
    backlog = Backlog(db)

    def set_age(age: int) -> None:
        if setting == "import":
            backlog.imports = (1, age)
        else:
            backlog.check = {"interactive": (0, None), "bulk": (0, None), setting: (1, age)}

    set_age(threshold - 1)
    make_monitor(db, FakePool(), ManualClock(now=1_000_000)).run_step()
    assert backlog_log("WARNING") == []

    set_age(threshold)
    make_monitor(db, FakePool(), ManualClock(now=1_000_000)).run_step()
    [line] = backlog_log("WARNING")
    source, level = ("upload_import", "bulk") if setting == "import" else ("upload_check", setting)
    assert line == (
        f"work backlog: source={source} level={level} reason=too_old waiting=1 "
        f"oldest_age_s={threshold} change_24h=unknown finished_24h=0 budget_now=2 "
        "budget_zero_s_24h=0"
    )


def test_identity_is_too_old_at_the_maintenance_threshold(
    db: Database, backlog_log: _BacklogLog
) -> None:
    backlog = Backlog(db)
    backlog.identity = {"pending": 1, "exact": 1, "fingerprint": 0, "match": 0}
    clock = ManualClock(now=1_000_000)
    age = THRESHOLDS.maintenance_age_s
    # The age runs from this run's first measurement; `age - 1` seconds later nothing fires.
    monitor = make_monitor(db, FakePool(), clock)
    monitor.run_step()
    clock.now += age - 1
    monitor.run_step()
    assert backlog_log("WARNING") == []

    clock.now += 1
    monitor.run_step()
    [line] = backlog_log("WARNING")
    assert line.startswith(
        "work backlog: source=identity level=maintenance reason=too_old waiting=1"
    )
    assert f"oldest_age_s={age} " in line


def test_no_identity_warning_for_a_print_the_queue_never_takes(
    db: Database, backlog_log: _BacklogLog
) -> None:
    raw = sqlite3.connect(db.context.database_path)
    try:
        with raw:
            raw.execute(
                "INSERT INTO users (username, username_key, password_hash, library_folder,"
                " created_at) VALUES ('a', 'a', 'unused', 'a', 0)"
            )
            owner = raw.execute("SELECT id FROM users WHERE username = 'a'").fetchone()[0]
            raw.execute(
                "INSERT INTO tracks (uuid_id, file_path, file_path_fold, file_folder_fold,"
                " file_size, owner_id) VALUES ('t1', '/lib/t1.flac', '/lib/t1.flac', '/lib', 1, ?)",
                (owner,),
            )
            # The exact hash failed for good, so the queue never takes the pending print.
            raw.execute(
                "INSERT INTO track_audio_identity (uuid_id, exact_state, fp_state, match_state)"
                " VALUES ('t1', 'failed', 'pending', 'current')"
            )
    finally:
        raw.close()
    clock = ManualClock(now=1_000_000)
    db.set_setting(
        WORK_STATUS_KEY,
        json.dumps(
            {
                "v": 2,
                "samples": [],
                "warned_at": {},
                "identity_zero_at": clock.now - 2 * THRESHOLDS.maintenance_age_s,
            }
        ),
    )
    monitor = make_monitor(db, FakePool(), clock)
    for _ in range(3):
        monitor.run_step()
        clock.now += 7 * DAY

    assert stored(db)["sources"]["identity"]["maintenance"]["waiting"] == 0
    assert backlog_log("WARNING") == []


def test_import_folder_is_too_old_at_the_bulk_threshold(
    db: Database, backlog_log: _BacklogLog, folder_now: float
) -> None:
    Backlog(db)
    young = FakeWatcher(count=2, oldest=folder_now - 3000)
    make_monitor(db, FakePool(), ManualClock(now=1_000_000), watchers=[young]).run_step()
    assert backlog_log("WARNING") == []

    old = FakeWatcher(count=2, oldest=folder_now - 86_400 - 5)
    make_monitor(db, FakePool(), ManualClock(now=1_000_000), watchers=[old]).run_step()
    [line] = backlog_log("WARNING")
    assert line.startswith("work backlog: source=import_folder level=bulk reason=too_old waiting=2")


def run_hours(
    monitor: WorkMonitor,
    clock: ManualClock,
    start: int,
    hours: int,
    backlog: Backlog,
    count_at: Callable[[int], int],
    *,
    extra: Callable[[int], object] | None = None,
) -> None:
    """One measurement at each hour from ``start`` to ``start + hours`` (the clock set), the
    bulk upload count at hour h being ``count_at(h)``."""
    for hour in range(hours + 1):
        clock.now = start + hour * HOUR
        backlog.check = {"interactive": (0, None), "bulk": (count_at(hour), 100)}
        if extra:
            extra(hour)
        monitor.run_step()


def test_not_shrinking_fires_after_a_day_above_zero_with_no_smaller_count(
    db: Database, backlog_log: _BacklogLog, monkeypatch: pytest.MonkeyPatch
) -> None:
    memory_status(db, monkeypatch)
    backlog = Backlog(db)
    clock = ManualClock(now=1_000_000)
    monitor = make_monitor(db, FakePool(), clock)

    run_hours(monitor, clock, 1_000_000, 23, backlog, lambda h: 10)
    assert backlog_log("WARNING") == []

    run_hours(monitor, clock, 1_000_000 + 24 * HOUR, 0, backlog, lambda h: 15)
    [line] = backlog_log("WARNING")
    assert line == (
        "work backlog: source=upload_check level=bulk reason=not_shrinking waiting=15 "
        "oldest_age_s=100 change_24h=+5 finished_24h=0 budget_now=2 budget_zero_s_24h=0"
    )
    assert stored(db)["warned_at"] == {"upload_check/bulk": 1_000_000 + DAY}


def test_not_shrinking_does_not_fire_when_the_count_fell(
    db: Database, backlog_log: _BacklogLog, monkeypatch: pytest.MonkeyPatch
) -> None:
    memory_status(db, monkeypatch)
    backlog = Backlog(db)
    clock = ManualClock(now=1_000_000)
    monitor = make_monitor(db, FakePool(), clock)

    run_hours(monitor, clock, 1_000_000, 24, backlog, lambda h: 30 - h)

    assert backlog_log("WARNING") == []


def test_not_shrinking_does_not_fire_when_a_sample_inside_the_day_read_zero(
    db: Database, backlog_log: _BacklogLog, monkeypatch: pytest.MonkeyPatch
) -> None:
    memory_status(db, monkeypatch)
    backlog = Backlog(db)
    clock = ManualClock(now=1_000_000)
    monitor = make_monitor(db, FakePool(), clock)

    run_hours(monitor, clock, 1_000_000, 24, backlog, lambda h: 0 if h == 12 else 10)

    assert backlog_log("WARNING") == []


def test_not_shrinking_does_not_fire_when_a_zero_fell_between_two_samples(
    db: Database, backlog_log: _BacklogLog, monkeypatch: pytest.MonkeyPatch
) -> None:
    memory_status(db, monkeypatch)
    backlog = Backlog(db)
    clock = ManualClock(now=1_000_000)
    monitor = make_monitor(db, FakePool(), clock)

    def zero_for_a_minute(hour: int) -> None:
        if hour == 10:
            monitor.run_step()
            clock.now += 60
            backlog.check = {"interactive": (0, None), "bulk": (0, None)}
            monitor.run_step()
            clock.now += 60
            backlog.check = {"interactive": (0, None), "bulk": (10, 100)}

    run_hours(monitor, clock, 1_000_000, 24, backlog, lambda h: 10, extra=zero_for_a_minute)

    assert backlog_log("WARNING") == []


def test_a_zero_between_two_samples_survives_a_restart(
    db: Database, backlog_log: _BacklogLog
) -> None:
    backlog = Backlog(db)
    clock = ManualClock(now=1_000_000)
    start = 1_000_000
    first = make_monitor(db, FakePool(), clock)

    for hour in range(12):
        if hour == 10:
            # One zero reading a minute before the hour-10 sample: no hourly sample holds it.
            clock.now = start + hour * HOUR - 60
            backlog.check = {"interactive": (0, None), "bulk": (0, None)}
            first.run_step()
        clock.now = start + hour * HOUR
        backlog.check = {"interactive": (0, None), "bulk": (10, 100)}
        first.run_step()
    assert all(s["waiting"]["upload_check/bulk"] == 10 for s in stored(db)["samples"])

    second = make_monitor(db, FakePool(), clock, boot_id="boot-2")
    run_hours(second, clock, start + 12 * HOUR, 21, backlog, lambda h: 10)
    assert backlog_log("WARNING") == []

    run_hours(second, clock, start + 34 * HOUR, 0, backlog, lambda h: 10)
    [line] = backlog_log("WARNING")
    assert line.startswith("work backlog: source=upload_check level=bulk reason=not_shrinking")


def test_a_zero_in_the_sample_before_the_cutoff_blocks_the_warning(
    db: Database, backlog_log: _BacklogLog, monkeypatch: pytest.MonkeyPatch
) -> None:
    memory_status(db, monkeypatch)
    backlog = Backlog(db)
    clock = ManualClock(now=1_000_000)
    start = 1_000_000
    monitor = make_monitor(db, FakePool(), clock)

    clock.now = start
    backlog.check = {"interactive": (0, None), "bulk": (0, None)}
    monitor.run_step()
    # Above zero from half past the first hour on, one sample an hour.
    run_hours(monitor, clock, start + HOUR + HOUR // 2, 23, backlog, lambda h: 10)
    assert backlog_log("WARNING") == []

    run_hours(monitor, clock, start + 25 * HOUR + HOUR // 2, 0, backlog, lambda h: 10)
    [line] = backlog_log("WARNING")
    assert line.startswith("work backlog: source=upload_check level=bulk reason=not_shrinking")


def test_a_source_that_empties_and_fills_again_warns_once_in_24_hours(
    db: Database, backlog_log: _BacklogLog
) -> None:
    backlog = Backlog(db)
    clock = ManualClock(now=1_000_000)
    monitor = make_monitor(db, FakePool(), clock)
    backlog.check = {"interactive": (3, 5000), "bulk": (0, None)}
    monitor.run_step()
    assert len(backlog_log("WARNING")) == 1

    clock.now += MONITOR_INTERVAL_S
    backlog.check = {"interactive": (0, None), "bulk": (0, None)}
    monitor.run_step()
    assert stored(db)["warned_at"] == {"upload_check/interactive": 1_000_000}

    backlog.check = {"interactive": (2, 5000), "bulk": (0, None)}
    clock.now = 1_000_000 + DAY - 1
    monitor.run_step()
    assert len(backlog_log("WARNING")) == 1

    clock.now = 1_000_000 + DAY
    monitor.run_step()
    assert len(backlog_log("WARNING")) == 2


def test_one_warning_per_source_and_level_in_24_hours(
    db: Database, backlog_log: _BacklogLog
) -> None:
    backlog = Backlog(db)
    backlog.check = {"interactive": (3, 5000), "bulk": (0, None)}
    clock = ManualClock(now=1_000_000)
    monitor = make_monitor(db, FakePool(), clock)

    monitor.run_step()
    for _ in range(5):
        clock.now += MONITOR_INTERVAL_S
        monitor.run_step()
    assert len(backlog_log("WARNING")) == 1

    clock.now = 1_000_000 + DAY - 1
    monitor.run_step()
    assert len(backlog_log("WARNING")) == 1

    clock.now = 1_000_000 + DAY
    monitor.run_step()
    assert len(backlog_log("WARNING")) == 2


def test_each_level_warns_on_its_own(db: Database, backlog_log: _BacklogLog) -> None:
    backlog = Backlog(db)
    backlog.check = {"interactive": (3, 5000), "bulk": (4, 90_000)}

    make_monitor(db, FakePool(), ManualClock(now=1_000_000)).run_step()

    levels = sorted(line.split()[3] for line in backlog_log("WARNING"))
    assert levels == ["level=bulk", "level=interactive"]


def test_each_upload_check_line_shows_the_jobs_finished_at_its_own_level(
    db: Database, backlog_log: _BacklogLog
) -> None:
    backlog = Backlog(db)
    clock = ManualClock(now=1_000_000)
    pool = FakePool()
    monitor = make_monitor(db, pool, clock)
    monitor.run_step()
    clock.now += HOUR
    backlog.check = {"interactive": (3, 90_000), "bulk": (4, 90_000)}
    pool.finished_by_level = {"upload_check/bulk": 812}
    pool.finished = {"upload_check": 812}

    monitor.run_step()

    lines = {line.split()[3]: line for line in backlog_log("WARNING")}
    assert "finished_24h=0 " in lines["level=interactive"]
    assert "finished_24h=812 " in lines["level=bulk"]
    assert stored(db)["finished_24h"]["upload_check/interactive"] == 0


def test_a_restart_does_not_repeat_a_warning_inside_24_hours(
    db: Database, backlog_log: _BacklogLog
) -> None:
    backlog = Backlog(db)
    backlog.check = {"interactive": (3, 5000), "bulk": (0, None)}
    clock = ManualClock(now=1_000_000)
    make_monitor(db, FakePool(), clock).run_step()
    assert len(backlog_log("WARNING")) == 1

    clock.now += HOUR
    make_monitor(db, FakePool(), clock, boot_id="boot-2").run_step()
    assert len(backlog_log("WARNING")) == 1


def test_one_info_line_when_a_warned_source_is_empty_again(
    db: Database, backlog_log: _BacklogLog
) -> None:
    backlog = Backlog(db)
    backlog.check = {"interactive": (3, 5000), "bulk": (0, None)}
    clock = ManualClock(now=1_000_000)
    monitor = make_monitor(db, FakePool(), clock)
    monitor.run_step()
    assert backlog_log("INFO") == []

    backlog.check = {"interactive": (0, None), "bulk": (0, None)}
    clock.now += MONITOR_INTERVAL_S
    monitor.run_step()
    clock.now += MONITOR_INTERVAL_S
    monitor.run_step()
    assert backlog_log("INFO") == [
        "work backlog: source=upload_check level=interactive reason=cleared"
    ]
    assert stored(db)["warned_at"] == {"upload_check/interactive": 1_000_000}

    # A new episode inside 24 hours does not warn again.
    backlog.check = {"interactive": (2, 5000), "bulk": (0, None)}
    clock.now += MONITOR_INTERVAL_S
    monitor.run_step()
    assert len(backlog_log("WARNING")) == 1


def test_a_source_that_never_warned_says_nothing_when_empty(
    db: Database, backlog_log: _BacklogLog
) -> None:
    backlog = Backlog(db)
    backlog.check = {"interactive": (3, 10), "bulk": (0, None)}
    clock = ManualClock(now=1_000_000)
    monitor = make_monitor(db, FakePool(), clock)
    monitor.run_step()
    backlog.check = {"interactive": (0, None), "bulk": (0, None)}
    clock.now += MONITOR_INTERVAL_S
    monitor.run_step()

    assert backlog_log("INFO") == []
    assert backlog_log("WARNING") == []


def test_the_identity_source_is_not_warned_about_while_its_worker_is_off(
    db: Database, backlog_log: _BacklogLog
) -> None:
    backlog = Backlog(db)
    backlog.identity = {"pending": 9, "exact": 9, "fingerprint": 0, "match": 0}
    clock = ManualClock(now=1_000_000)
    monitor = make_monitor(db, FakePool(), clock, identity_enabled=False)
    monitor.run_step()
    clock.now += 2 * THRESHOLDS.maintenance_age_s
    monitor.run_step()

    assert backlog_log("WARNING") == []
    assert "identity" not in stored(db)["sources"]


WARNING_FIELDS = [
    "source",
    "level",
    "reason",
    "waiting",
    "oldest_age_s",
    "change_24h",
    "finished_24h",
    "budget_now",
    "budget_zero_s_24h",
]


def field_names(line: str) -> list[str]:
    assert line.startswith("work backlog: ")
    return [part.split("=", 1)[0] for part in line[len("work backlog: ") :].split(" ")]


def test_the_warning_has_exactly_the_contracts_fields_in_order_with_a_signed_change(
    db: Database, backlog_log: _BacklogLog
) -> None:
    backlog = Backlog(db)
    clock = ManualClock(now=1_000_000)
    pool = FakePool()
    pool.budget = 0
    monitor = make_monitor(db, pool, clock)

    for hour in range(25):
        clock.now = 1_000_000 + hour * HOUR
        pool.finished = {"upload_check": hour}
        pool.finished_by_level = {"upload_check/bulk": hour}
        pool.seconds_at_zero = 100.0 * hour
        backlog.check = {"interactive": (0, None), "bulk": (30 if hour < 24 else 10, 90_000)}
        monitor.run_step()

    first, second = backlog_log("WARNING")
    assert field_names(first) == WARNING_FIELDS
    assert field_names(second) == WARNING_FIELDS
    assert first.endswith("change_24h=unknown finished_24h=0 budget_now=0 budget_zero_s_24h=0")
    assert second == (
        "work backlog: source=upload_check level=bulk reason=too_old waiting=10 "
        "oldest_age_s=90000 change_24h=-20 finished_24h=24 budget_now=0 budget_zero_s_24h=2400"
    )


def test_the_warning_shows_a_rise_with_a_plus_sign(db: Database, backlog_log: _BacklogLog) -> None:
    backlog = Backlog(db)
    clock = ManualClock(now=1_000_000)
    monitor = make_monitor(db, FakePool(), clock)
    for hour in range(25):
        clock.now = 1_000_000 + hour * HOUR
        backlog.check = {"interactive": (0, None), "bulk": (10 if hour < 24 else 12, 90_000)}
        monitor.run_step()

    assert " change_24h=+2 " in backlog_log("WARNING")[-1]


def test_no_log_line_holds_a_username_a_file_name_a_path_or_an_id(
    open_app_client: OpenAppClient,
    tmp_path: Path,
    caplog: pytest.LogCaptureFixture,
    folder_now: float,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    from app.services import audio_identity
    from tests.cli_fixtures import cli_settings, run_cli
    from tests.test_size_pass import _file, _track
    from tests.test_work_backlog_queries import check_item, journal, track, user

    caplog.set_level(logging.DEBUG)
    secrets = ["zz-user-4821", "ZZ-secret-name.flac", "zz/secret/dir", "zz-batch-id-6613"]
    secret_dir = tmp_path / "zz" / "secret" / "dir"
    secret_dir.mkdir(parents=True)
    monkeypatch.setattr(audio_identity, "_tool_versions_cache", "ffmpeg 7.1")
    with open_app_client(encoders=()) as client:
        database = client.app.state.database
        pool = client.app.state.work_pool
        owner = user(database, secrets[0])
        check_item(
            database,
            owner,
            progress_at=10,
            auto_import=0,
            batch=secrets[3],
            source=f"{secret_dir}/{secrets[1]}",
        )
        check_item(database, owner, progress_at=10, auto_import=1, batch=secrets[3] + "b")
        journal(database, owner, created_at=10)
        track(database, owner, exact="pending")
        _track(database, owner, _file(secret_dir, secrets[1], 5))
        watcher = FakeWatcher(count=3, oldest=folder_now - 100_000)
        watcher.path = str(secret_dir)
        clock = ManualClock(now=1_000_000)
        monitor = make_monitor(database, pool, clock, watchers=[watcher])

        SizePass(database, settle_check=MagicMock()).run_step()
        monitor.run_step()
        clock.now += THRESHOLDS.maintenance_age_s + 1
        monitor.run_step()
        status = run_cli(cli_settings(tmp_path), tmp_path, "work", "status")

    assert status.code == 0
    texts = [(r.name, r.getMessage()) for r in caplog.records]
    monitor_lines = [text for _name, text in texts if text.startswith("work backlog")]
    assert {line.split()[2] for line in monitor_lines} == {
        "source=upload_check",
        "source=upload_import",
        "source=identity",
        "source=import_folder",
    }
    assert any(text.startswith("Work pool:") for _name, text in texts)
    assert any(text.startswith("Size pass:") for _name, text in texts)
    assert len({name for name, _text in texts}) > 3
    for _name, text in texts:
        for secret in secrets:
            assert secret not in text
    for secret in secrets:
        assert secret not in status.out
        assert secret not in status.err


# --- the server's start-up ----------------------------------------------------------


@pytest.mark.parametrize("identity", ["true", "false"])
def test_a_started_server_has_a_listed_monitor_built_from_the_settings(
    open_app_client: OpenAppClient, identity: str
) -> None:
    env = {
        "ENABLE_IDENTITY_WORKER": identity,
        "WORK_BACKLOG_INTERACTIVE_AGE_S": "120",
        "WORK_BACKLOG_BULK_AGE_S": "240",
        "WORK_BACKLOG_MAINTENANCE_AGE_S": "360",
    }
    with open_app_client(env=env) as client:
        state = client.app.state
        monitor = state.work_monitor
        assert isinstance(monitor, WorkMonitor)
        assert monitor.is_alive()
        assert monitor._thresholds == BacklogThresholds(
            interactive_age_s=120, bulk_age_s=240, maintenance_age_s=360
        )
        assert monitor._identity_enabled is (identity == "true")
        assert monitor._boot_id == state.boot_id
        assert monitor._pool is state.work_pool
        from app import main

        assert ("work_monitor", None) in main._BACKGROUND_WORKERS
    assert not monitor.is_alive()


def test_the_default_thresholds_are_the_documented_ones(open_app_client: OpenAppClient) -> None:
    with open_app_client() as client:
        thresholds = client.app.state.work_monitor._thresholds

    assert thresholds == THRESHOLDS


@pytest.mark.parametrize(
    "field",
    ["work_backlog_interactive_age_s", "work_backlog_bulk_age_s", "work_backlog_maintenance_age_s"],
)
def test_a_threshold_below_sixty_seconds_is_refused_and_sixty_is_allowed(field: str) -> None:
    with pytest.raises(ValidationError):
        Settings(_env_file=None, **{field: 59})

    assert getattr(Settings(_env_file=None, **{field: 60}), field) == 60


def test_a_slow_drain_past_24_hours_still_gets_one_cleared_line(
    db: Database, backlog_log: _BacklogLog
) -> None:
    backlog = Backlog(db)
    backlog.check = {"interactive": (50, 5000), "bulk": (0, None)}
    clock = ManualClock(now=1_000_000)
    start = clock.now
    monitor = make_monitor(db, FakePool(), clock)
    monitor.run_step()
    assert len(backlog_log("WARNING")) == 1

    # Above zero for 30 hours, young enough and shrinking, so no second warning.
    for hour in range(1, 31):
        clock.now = start + hour * HOUR
        backlog.check = {"interactive": (40 - hour, 100), "bulk": (0, None)}
        if hour == 15:
            monitor = make_monitor(db, FakePool(), clock, boot_id="boot-2")
        monitor.run_step()
    assert len(backlog_log("WARNING")) == 1
    assert backlog_log("INFO") == []

    clock.now += MONITOR_INTERVAL_S
    backlog.check = {"interactive": (0, None), "bulk": (0, None)}
    monitor.run_step()
    clock.now += MONITOR_INTERVAL_S
    monitor.run_step()
    assert backlog_log("INFO") == [
        "work backlog: source=upload_check level=interactive reason=cleared"
    ]
    assert len(backlog_log("WARNING")) == 1


def test_a_failed_write_is_logged_and_the_next_measurement_is_stored(
    db: Database, caplog: pytest.LogCaptureFixture
) -> None:
    caplog.set_level(logging.INFO, logger="uvicorn.error")
    Backlog(db)
    clock = ManualClock(now=1_000_000)
    monitor = make_monitor(db, FakePool(), clock)
    real_set = db.set_setting
    calls = []

    def set_once_failing(key: str, value: str) -> None:
        calls.append(key)
        if len(calls) == 1:
            raise sqlite_error("database or disk is full")
        return real_set(key, value)

    db.set_setting = set_once_failing
    assert monitor.run_step() == MONITOR_INTERVAL_S
    errors = [r for r in caplog.records if r.levelname == "ERROR"]
    assert len(errors) == 1
    assert "disk is full" not in errors[0].getMessage()
    assert "OperationalError" in errors[0].getMessage()
    assert db.get_setting(WORK_STATUS_KEY) is None

    clock.now += MONITOR_INTERVAL_S
    assert monitor.run_step() == MONITOR_INTERVAL_S
    assert stored(db)["taken_at"] == clock.now
    assert len([r for r in caplog.records if r.levelname == "ERROR"]) == 1


def _figures_of(line: str) -> tuple[tuple[str, str], dict[str, str]]:
    fields = dict(part.split("=", 1) for part in line.split()[2:] if "=" in part)
    names = ("oldest_age_s", "change_24h", "finished_24h", "budget_zero_s_24h")
    return (fields["source"], fields["level"]), {name: fields[name] for name in names}


def test_work_status_prints_the_figures_the_warning_printed(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, backlog_log: _BacklogLog, folder_now: float
) -> None:
    from tests.cli_fixtures import cli_settings, open_server_database, run_cli

    monkeypatch.chdir(tmp_path)
    settings = cli_settings(tmp_path)
    database = open_server_database(settings)
    backlog = Backlog(database)
    pool = FakePool()
    clock = ManualClock(now=1_000_000)
    folder = FakeWatcher()
    monitor = make_monitor(
        database,
        pool,
        clock,
        watchers=[folder],
        thresholds=BacklogThresholds(interactive_age_s=60, bulk_age_s=60, maintenance_age_s=60),
    )
    start = clock.now
    for hour, done, at_zero in ((1, 5, 100.0), (2, 8, 200.0)):
        clock.now = start + hour * HOUR
        pool.finished = dict.fromkeys(
            ("upload_check", "upload_import", "identity", "import_folder"), done
        )
        pool.finished_by_level = {"upload_check/interactive": done, "upload_check/bulk": done}
        pool.seconds_at_zero = at_zero
        monitor.run_step()
    assert backlog_log("WARNING") == []

    # Twelve more jobs of each source finished since the last sample, then every source warns.
    clock.now = start + 2 * HOUR + HOUR // 2
    pool.finished = dict.fromkeys(pool.finished, 20)
    pool.finished_by_level = {"upload_check/interactive": 20, "upload_check/bulk": 20}
    pool.seconds_at_zero = 500.0
    backlog.check = {"interactive": (3, 5000), "bulk": (4, 90_000)}
    backlog.imports = (2, 7000)
    backlog.identity = {"pending": 6, "exact": 3, "fingerprint": 2, "match": 1}
    folder.count, folder.oldest = 2, folder_now - 300
    monitor.run_step()
    warned = dict(_figures_of(line) for line in backlog_log("WARNING"))
    assert len(warned) == 5
    assert warned[("upload_check", "interactive")]["finished_24h"] == "15"

    result = run_cli(settings, tmp_path, "work", "status")

    assert result.code == 0, result.err
    printed = dict(
        _figures_of(line) for line in result.out.splitlines() if line.startswith("work backlog:")
    )
    assert printed == warned


def test_upload_check_backlog_ignores_leased_cancelled_and_deleting_rows(db: Database) -> None:
    from tests.test_work_backlog_queries import check_item, journal, run, user

    owner, leaving = user(db, "a"), user(db, "b", deleting_at=1)
    check_item(db, owner, progress_at=4000)
    stale_lease = check_item(db, owner, progress_at=3000)
    leased = check_item(db, owner, progress_at=1000)
    cancelled = check_item(db, owner, progress_at=1000)
    check_item(db, leaving, progress_at=1000, batch="b2")
    run(db, "UPDATE upload_items SET lease_boot_id = 'boot-0' WHERE item_uuid = ?", (stale_lease,))
    run(db, "UPDATE upload_items SET lease_boot_id = 'boot-1' WHERE item_uuid = ?", (leased,))
    run(db, "UPDATE upload_items SET cancel_requested = 1 WHERE item_uuid = ?", (cancelled,))
    # Waiting: the plain item and the one whose lease is an earlier boot's.
    assert db.upload_check_backlog(5000, "boot-1") == {"interactive": (2, 2000), "bulk": (0, None)}

    journal(db, owner, created_at=4000)
    leased_op = journal(db, owner, created_at=1000)
    journal(db, leaving, created_at=1000)
    run(
        db,
        "UPDATE upload_commit_journal SET lease_boot_id = 'boot-1' WHERE operation_uuid = ?",
        (leased_op,),
    )
    assert db.upload_import_backlog(5000, "boot-1") == (1, 1000)


def test_a_repeating_measurement_failure_is_logged_once_an_hour(
    db: Database, caplog: pytest.LogCaptureFixture
) -> None:
    caplog.set_level(logging.INFO, logger="uvicorn.error")

    def broken(now: object, boot_id: object) -> NoReturn:
        raise RuntimeError("the query broke")

    Backlog(db)
    db.upload_check_backlog = broken
    clock = ManualClock(now=1_000_000)
    monitor = make_monitor(db, FakePool(), clock)

    def errors() -> list[str]:
        return [r.getMessage() for r in caplog.records if r.levelname == "ERROR"]

    first = clock.now
    for _ in range(5):
        assert monitor.run_step() == MONITOR_INTERVAL_S
        clock.now += MONITOR_INTERVAL_S
    assert errors() == ["work monitor measurement failed: RuntimeError"]

    clock.now = first + HOUR
    monitor.run_step()
    assert errors() == ["work monitor measurement failed: RuntimeError"] * 2


def test_a_busy_database_is_logged_once_an_hour_as_a_warning(
    db: Database, caplog: pytest.LogCaptureFixture
) -> None:
    caplog.set_level(logging.INFO, logger="uvicorn.error")

    def busy(now: object, boot_id: object) -> NoReturn:
        raise sqlite_error("database is locked")

    Backlog(db)
    db.upload_check_backlog = busy
    clock = ManualClock(now=1000)
    monitor = make_monitor(db, FakePool(), clock)

    def lines() -> list[tuple[str, str]]:
        return [(r.levelname, r.getMessage()) for r in caplog.records]

    monitor.run_step()
    clock.now = 1010
    monitor.run_step()
    assert lines() == [("WARNING", "work monitor measurement failed: the database was busy")]

    clock.now = 4601
    monitor.run_step()
    assert lines() == [("WARNING", "work monitor measurement failed: the database was busy")] * 2


def test_a_busy_line_and_an_error_of_another_kind_keep_separate_hours(
    db: Database, caplog: pytest.LogCaptureFixture
) -> None:
    caplog.set_level(logging.INFO, logger="uvicorn.error")
    fault = {}

    def failing(now: object, boot_id: object) -> NoReturn:
        raise fault["error"]

    Backlog(db)
    db.upload_check_backlog = failing
    clock = ManualClock(now=1000)
    monitor = make_monitor(db, FakePool(), clock)
    busy = ("WARNING", "work monitor measurement failed: the database was busy")
    other = ("ERROR", "work monitor measurement failed: RuntimeError")

    def lines() -> list[tuple[str, str]]:
        return [(r.levelname, r.getMessage()) for r in caplog.records]

    fault["error"] = sqlite_error("database is locked")
    monitor.run_step()
    assert lines() == [busy]

    clock.now = 1010  # within the hour: an error of another kind is its own line
    fault["error"] = RuntimeError("the query broke")
    monitor.run_step()
    assert lines() == [busy, other]

    clock.now = 1020  # a second busy failure in that hour is not written again
    fault["error"] = sqlite_error("database is locked")
    monitor.run_step()
    assert lines() == [busy, other]

    clock.now = 4601  # after the hour the busy line is written again
    monitor.run_step()
    assert lines() == [busy, other, busy]


def test_a_failure_line_is_written_again_after_the_clock_steps_back(
    db: Database, caplog: pytest.LogCaptureFixture
) -> None:
    caplog.set_level(logging.INFO, logger="uvicorn.error")

    def broken(now: object, boot_id: object) -> NoReturn:
        raise RuntimeError("the query broke")

    Backlog(db)
    db.upload_check_backlog = broken
    clock = ManualClock(now=1_000_000)
    monitor = make_monitor(db, FakePool(), clock)

    monitor.run_step()
    clock.now -= 600  # the wall clock was stepped back
    monitor.run_step()

    errors = [r.getMessage() for r in caplog.records if r.levelname == "ERROR"]
    assert errors == ["work monitor measurement failed: RuntimeError"] * 2


def test_after_a_backward_clock_step_the_samples_and_warnings_resume_at_once(
    db: Database, backlog_log: _BacklogLog
) -> None:
    backlog = Backlog(db)
    backlog.check = {"interactive": (0, None), "bulk": (1, THRESHOLDS.bulk_age_s)}
    clock = ManualClock(now=1_000_000)
    monitor = make_monitor(db, FakePool(), clock)

    monitor.run_step()
    assert len(backlog_log("WARNING")) == 1
    assert stored(db)["warned_at"] == {"upload_check/bulk": 1_000_000}

    clock.now = 1_000_000 - 10 * HOUR  # the wall clock was corrected back by ten hours
    monitor.run_step()

    value = stored(db)
    assert [s["at"] for s in value["samples"]] == [clock.now]
    assert value["warned_at"] == {"upload_check/bulk": clock.now}
    assert len(backlog_log("WARNING")) == 2
