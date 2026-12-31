"""The size pass fills in the file sizes that are unknown: per owner through
``idx_tracks_owner_size``, at most a batch per pass, owners in ID order with the next pass
starting after the last owner served, a track with a kept journal row left alone, and one
operator line for a pass that recorded something."""

import logging
import threading
import uuid
from collections.abc import Callable
from pathlib import Path
from typing import NoReturn, NotRequired, TypedDict, Unpack, overload
from unittest.mock import MagicMock

import pytest
from fastapi.testclient import TestClient

from app.database import DatabaseContext
from app.database.core import track_path_values
from app.database.database import Database
from app.database.size_pass_queries import (
    ChangedSize,
    FoundSize,
    KnownSize,
    MissingSize,
    SizePassQueriesPart,
)
from app.models import Track, TrackMetaData
from app.services.settle_check import SETTLE_WINDOW_S, Refresh, SettleCheck, make_settle_refresh
from app.services.size_pass import SIZE_CHECK_GAP_S, SIZE_PASS_BATCH, SIZE_PASS_INTERVAL_S, SizePass
from app.services.track_locks import TrackLocks
from tests.conftest import ConfigureApp
from tests.identity_rows import DIGEST
from tests.manual_clock import ManualClock
from tests.owned_database import add_test_user
from tests.schema_fixtures import INIT_SQL
from tests.sqlite_helpers import sql_exec, sql_rows
from tests.test_query_plans import _real_connect, _traced
from tests.worker_app_fixtures import _lock_is_held


class _SizeDatabase(Database, SizePassQueriesPart):
    """The product's database with the size pass's queries mixed in."""


class _MissingKeywords(TypedDict):
    limit: int
    last_owner: NotRequired[int | None]
    resume: NotRequired[dict[int, int] | None]


class _KnownKeywords(TypedDict):
    limit: int
    after_id: int


class _SizePassOptions(TypedDict, total=False):
    interval_s: float
    batch: int
    clock: Callable[[], float]


@pytest.fixture
def sizes_db(tmp_path: Path) -> _SizeDatabase:
    database = _SizeDatabase(
        DatabaseContext(database_path=tmp_path / "db.sqlite", init_sql_path=INIT_SQL)
    )
    assert database.initialize()
    return database


def _size_pass(db: _SizeDatabase, **kwargs: Unpack[_SizePassOptions]) -> SizePass:
    """The size pass with a real settle check that is never started."""
    return SizePass(db, settle_check=_settle_check(ManualClock())[0], **kwargs)


def _track(db: _SizeDatabase, owner: int, path: Path, *, size: int | None = None) -> str:
    uuid_id = str(uuid.uuid4())
    sql_exec(
        db,
        "INSERT INTO tracks (uuid_id, file_path, file_path_fold, file_folder_fold, "
        "owner_id, file_size) VALUES (?, ?, ?, ?, ?, ?)",
        (uuid_id, *track_path_values(str(path)), owner, size),
    )
    return uuid_id


def _file(directory: Path, name: str, size: int) -> Path:
    path = directory / name
    path.write_bytes(b"x" * size)
    return path


def _size_of(db: _SizeDatabase, uuid_id: str) -> int | None:
    return sql_rows(db, "SELECT file_size FROM tracks WHERE uuid_id = ?", (uuid_id,))[0][0]


def _plant_journal(db: _SizeDatabase, uuid_id: str, owner: int) -> None:
    sql_exec(
        db,
        "INSERT INTO edit_journal (intent, uuid_id, created_at, owner_id) VALUES "
        "('inplace', ?, 0, ?)",
        (uuid_id, owner),
    )


def _owners(db: _SizeDatabase, count: int) -> list[int]:
    return [add_test_user(db, f"owner{i}") for i in range(count)]


def test_the_check_needs_a_settle_check_and_the_database_has_no_second_size_writer(
    sizes_db: _SizeDatabase,
) -> None:
    with pytest.raises(TypeError):
        SizePass(sizes_db)
    assert not hasattr(sizes_db, "remeasure_changed_tracks")


def test_the_constants_are_the_specified_ones() -> None:
    assert SIZE_PASS_BATCH == 500
    assert SIZE_PASS_INTERVAL_S == 60.0


def test_a_pass_fills_the_unknown_sizes_and_leaves_the_known_ones(
    sizes_db: _SizeDatabase, tmp_path: Path
) -> None:
    (owner,) = _owners(sizes_db, 1)
    unknown = _track(sizes_db, owner, _file(tmp_path, "a.flac", 11))
    known = _track(sizes_db, owner, _file(tmp_path, "b.flac", 5), size=5)

    _size_pass(sizes_db).run_step()

    assert _size_of(sizes_db, unknown) == 11
    assert _size_of(sizes_db, known) == 5


def _owner_reads(statements: list[str]) -> list[str]:
    return [s for s in statements if s.startswith("SELECT t.id")]


def test_the_read_goes_per_owner_through_the_size_index_and_scans_no_tracks(
    sizes_db: _SizeDatabase, tmp_path: Path
) -> None:
    first, second = _owners(sizes_db, 2)
    _track(sizes_db, first, tmp_path / "a.flac")
    _track(sizes_db, second, tmp_path / "b.flac")

    statements, tracing = _traced(sizes_db)
    with tracing:
        assert len(sizes_db.tracks_missing_size(limit=10)) == 2
    reads = _owner_reads(statements)
    assert len(reads) == 2  # one probe per owner
    (listing,) = [s for s in statements if "FROM live_users" in s]
    conn = _real_connect(sizes_db.context.database_path)
    try:
        plan = "\n".join(row[3] for row in conn.execute("EXPLAIN QUERY PLAN " + listing))
        assert "idx_tracks_owner_size (owner_id=? AND file_size=?)" in plan, plan
        assert "SCAN t" not in plan, plan
        for read in reads:
            plan = "\n".join(row[3] for row in conn.execute("EXPLAIN QUERY PLAN " + read))
            assert (
                "SEARCH t USING INDEX idx_tracks_owner_size (owner_id=? AND file_size=?)" in plan
            ), plan
            assert "SCAN t" not in plan and "SCAN tracks" not in plan, plan
    finally:
        conn.close()


def test_the_resumed_read_goes_through_the_size_index_without_a_scan_or_a_sort(
    sizes_db: _SizeDatabase, tmp_path: Path
) -> None:
    first, second = _owners(sizes_db, 2)
    _track(sizes_db, first, tmp_path / "a.flac")
    _track(sizes_db, first, tmp_path / "b.flac")
    _track(sizes_db, second, tmp_path / "c.flac")
    resume = {first: 0, second: 0}

    statements, tracing = _traced(sizes_db)
    with tracing:
        assert len(sizes_db.tracks_missing_size(limit=10, resume=resume)) == 3
    reads = _owner_reads(statements)
    assert len(reads) == 2  # one probe per owner
    assert all("t.id > 0" in read for read in reads)  # the form the running server uses
    conn = _real_connect(sizes_db.context.database_path)
    try:
        for read in reads:
            plan = "\n".join(row[3] for row in conn.execute("EXPLAIN QUERY PLAN " + read))
            assert (
                "SEARCH t USING INDEX idx_tracks_owner_size (owner_id=? AND file_size=?" in plan
            ), plan
            assert "SCAN t" not in plan and "SCAN tracks" not in plan, plan
            assert "TEMP B-TREE" not in plan, plan
    finally:
        conn.close()


def _served(rows: list[MissingSize]) -> list[tuple[int, str]]:
    return [(owner, Path(path).name) for owner, _uuid, path, _revision in rows]


def test_owners_are_read_in_id_order_up_to_the_limit_in_total(
    sizes_db: _SizeDatabase, tmp_path: Path
) -> None:
    one, two, three = _owners(sizes_db, 3)
    for owner, label in ((three, "c"), (one, "a"), (two, "b")):
        for n in range(2):
            _track(sizes_db, owner, tmp_path / f"{label}{n}.flac")

    assert _served(sizes_db.tracks_missing_size(limit=3)) == [
        (one, "a0.flac"),
        (one, "a1.flac"),
        (two, "b0.flac"),
    ]


def test_the_read_starts_above_the_last_owner_and_wraps_to_the_lowest_ids(
    sizes_db: _SizeDatabase, tmp_path: Path
) -> None:
    one, two, three = _owners(sizes_db, 3)
    for owner, label in ((one, "a"), (two, "b"), (three, "c")):
        for n in range(2):
            _track(sizes_db, owner, tmp_path / f"{label}{n}.flac")

    assert _served(sizes_db.tracks_missing_size(limit=3, last_owner=two)) == [
        (three, "c0.flac"),
        (three, "c1.flac"),
        (one, "a0.flac"),
    ]
    # An owner above the last one: everything wraps. The owner served last is read again at the end.
    assert _served(sizes_db.tracks_missing_size(limit=10, last_owner=three)) == [
        (one, "a0.flac"),
        (one, "a1.flac"),
        (two, "b0.flac"),
        (two, "b1.flac"),
        (three, "c0.flac"),
        (three, "c1.flac"),
    ]
    assert _served(sizes_db.tracks_missing_size(limit=10, last_owner=two))[-2:] == [
        (two, "b0.flac"),
        (two, "b1.flac"),
    ]


def test_a_user_being_deleted_is_not_served(sizes_db: _SizeDatabase, tmp_path: Path) -> None:
    leaving, staying = _owners(sizes_db, 2)
    _track(sizes_db, leaving, tmp_path / "a.flac")
    _track(sizes_db, staying, tmp_path / "b.flac")
    sizes_db.mark_user_deleting(leaving, 1)

    assert _served(sizes_db.tracks_missing_size(limit=10)) == [(staying, "b.flac")]


def test_only_owners_with_an_unknown_size_get_a_probe(
    sizes_db: _SizeDatabase, tmp_path: Path
) -> None:
    _none, known, unknown = _owners(sizes_db, 3)
    _track(sizes_db, known, tmp_path / "a.flac", size=5)
    _track(sizes_db, unknown, tmp_path / "b.flac")

    statements, tracing = _traced(sizes_db)
    with tracing:
        assert _served(sizes_db.tracks_missing_size(limit=10)) == [(unknown, "b.flac")]
    assert len(_owner_reads(statements)) == 1


def test_an_owner_no_longer_listed_loses_its_resume_entry(
    sizes_db: _SizeDatabase, tmp_path: Path
) -> None:
    done, leaving, going_on = _owners(sizes_db, 3)
    _track(sizes_db, done, tmp_path / "a.flac", size=5)
    _track(sizes_db, leaving, tmp_path / "b.flac")
    _track(sizes_db, going_on, tmp_path / "c0.flac")
    _track(sizes_db, going_on, tmp_path / "c1.flac")
    sizes_db.mark_user_deleting(leaving, 1)
    resume = {done: 1, leaving: 1, going_on: 0}

    assert _served(sizes_db.tracks_missing_size(limit=1, resume=resume)) == [(going_on, "c0.flac")]
    assert list(resume) == [going_on]


def test_a_pass_starts_after_the_last_owner_the_pass_before_served(
    sizes_db: _SizeDatabase, tmp_path: Path
) -> None:
    one, two, three = _owners(sizes_db, 3)
    paths = {}
    for owner, label in ((one, "a"), (two, "b"), (three, "c")):
        for n in range(2):
            paths[(owner, n)] = _track(sizes_db, owner, _file(tmp_path, f"{label}{n}.flac", 7))
    worker = _size_pass(sizes_db, batch=3)

    worker.run_step()  # owner one's two rows, owner two's first
    assert [_size_of(sizes_db, paths[key]) for key in sorted(paths)] == [7, 7, 7, None, None, None]

    # starts after owner two: owner three's rows, then wraps (one is done, two's second)
    worker.run_step()
    assert [_size_of(sizes_db, paths[key]) for key in sorted(paths)] == [7, 7, 7, 7, 7, 7]


def test_three_passes_in_a_row_serve_the_owners_in_turn_and_wrap_to_the_first(
    sizes_db: _SizeDatabase, tmp_path: Path
) -> None:
    owners = _owners(sizes_db, 5)
    tracks = {}
    for index, owner in enumerate(owners):
        # The first two owners' files are missing: their sizes stay unknown, so only the
        # rotation lets the pass reach the owners behind them.
        path = tmp_path / f"t{index}.flac"
        if index >= 2:
            path.write_bytes(b"x" * 5)
        tracks[owner] = _track(sizes_db, owner, path)
    served = []
    read = sizes_db.tracks_missing_size

    def spy(**kwargs: Unpack[_MissingKeywords]) -> list[MissingSize]:
        rows = read(**kwargs)
        served.append([owner for owner, _uuid, _path, _revision in rows])
        return rows

    sizes_db.tracks_missing_size = spy
    worker = _size_pass(sizes_db, batch=2)

    worker.run_step()
    assert served[-1] == [owners[0], owners[1]]

    worker.run_step()  # starts after the last owner the first pass served
    assert served[-1] == [owners[2], owners[3]]
    assert [_size_of(sizes_db, tracks[owner]) for owner in owners] == [None, None, 5, 5, None]

    worker.run_step()  # the fifth owner, then the turn wraps to the first owner again
    assert served[-1] == [owners[4], owners[0]]
    assert [_size_of(sizes_db, tracks[owner]) for owner in owners] == [None, None, 5, 5, 5]


def test_a_path_that_changed_or_a_size_filled_meanwhile_is_not_written(
    sizes_db: _SizeDatabase, tmp_path: Path
) -> None:
    (owner,) = _owners(sizes_db, 1)
    moved = _track(sizes_db, owner, tmp_path / "old.flac")
    filled = _track(sizes_db, owner, tmp_path / "filled.flac")
    untouched = _track(sizes_db, owner, tmp_path / "plain.flac")

    sql_exec(
        sizes_db,
        "UPDATE tracks SET file_path = ?, file_path_fold = ?, file_folder_fold = "
        "? WHERE uuid_id = ?",
        (*track_path_values(str(tmp_path / "new.flac")), moved),
    )
    sql_exec(sizes_db, "UPDATE tracks SET file_size = 99 WHERE uuid_id = ?", (filled,))

    written = sizes_db.fill_track_sizes(
        [
            FoundSize(moved, str(tmp_path / "old.flac"), 0, 10),
            FoundSize(filled, str(tmp_path / "filled.flac"), 0, 10),
            FoundSize(untouched, str(tmp_path / "plain.flac"), 0, 10),
        ]
    )

    assert written == 1
    assert _size_of(sizes_db, moved) is None
    assert _size_of(sizes_db, filled) == 99
    assert _size_of(sizes_db, untouched) == 10


def test_a_size_measured_before_an_in_place_write_is_not_written_after_it(
    sizes_db: _SizeDatabase, tmp_path: Path
) -> None:
    (owner,) = _owners(sizes_db, 1)
    rewritten = _track(sizes_db, owner, _file(tmp_path, "rewritten.flac", 21))
    sql_exec(
        sizes_db,
        "INSERT INTO trackmetadata (track_id, uuid_id, has_album_art)"
        " SELECT id, uuid_id, 0 FROM tracks WHERE uuid_id = ?",
        (rewritten,),
    )
    untouched = _track(sizes_db, owner, _file(tmp_path, "untouched.flac", 22))
    fill = sizes_db.fill_track_sizes

    def write_in_place_first(rows: list[FoundSize]) -> int:
        # An in-place writer commits between the pass's read and its write, and could not
        # read the new file: it leaves an unknown size of its own, with the path unchanged.
        sizes_db.refresh_track_audio_properties(
            rewritten,
            codec=None,
            bitrate_kbps=None,
            sample_rate_hz=None,
            channels=None,
            duration=None,
            owner_id=owner,
            file_size=None,
        )
        return fill(rows)

    sizes_db.fill_track_sizes = write_in_place_first
    _size_pass(sizes_db).run_step()

    assert _size_of(sizes_db, rewritten) is None  # the earlier file's size is not written over it
    assert _size_of(sizes_db, untouched) == 22


def test_an_unreadable_file_stays_unknown_and_is_tried_again(
    sizes_db: _SizeDatabase, tmp_path: Path
) -> None:
    (owner,) = _owners(sizes_db, 1)
    later = _track(sizes_db, owner, tmp_path / "later.flac")
    worker = _size_pass(sizes_db)

    worker.run_step()
    assert _size_of(sizes_db, later) is None  # unknown, never zero

    _file(tmp_path, "later.flac", 33)
    worker.run_step()
    assert _size_of(sizes_db, later) == 33


def test_a_track_with_a_kept_journal_row_keeps_its_size(
    sizes_db: _SizeDatabase, tmp_path: Path
) -> None:
    (owner,) = _owners(sizes_db, 1)
    journaled = _track(sizes_db, owner, _file(tmp_path, "other-tracks-file.flac", 44))
    _plant_journal(sizes_db, journaled, owner)
    plain = _track(sizes_db, owner, _file(tmp_path, "plain.flac", 55))

    assert [row[1] for row in sizes_db.tracks_missing_size(limit=10)] == [plain]
    _size_pass(sizes_db).run_step()

    assert _size_of(sizes_db, journaled) is None
    assert _size_of(sizes_db, plain) == 55


def test_a_track_whose_edit_began_after_the_read_is_written_only_once_the_edit_is_over(
    sizes_db: _SizeDatabase, tmp_path: Path
) -> None:
    (owner,) = _owners(sizes_db, 1)
    editing = _track(sizes_db, owner, _file(tmp_path, "editing.flac", 66))
    (row,) = sizes_db.tracks_missing_size(limit=10)
    _owner, uuid_id, path, revision = row

    # The edit writes its journal row between the pass's read and its write: the file at
    # the path may be swapped at any moment, so the size measured now is left unwritten.
    _plant_journal(sizes_db, editing, owner)
    assert sizes_db.fill_track_sizes([FoundSize(uuid_id, path, revision, 66)]) == 0
    assert _size_of(sizes_db, editing) is None

    sql_exec(sizes_db, "DELETE FROM edit_journal WHERE uuid_id = ?", (editing,))
    assert sizes_db.fill_track_sizes([FoundSize(uuid_id, path, revision, 66)]) == 1
    assert _size_of(sizes_db, editing) == 66


def _size_pass_lines(caplog: pytest.LogCaptureFixture) -> list[str]:
    return [r.getMessage() for r in caplog.records if r.name == "uvicorn.error"]


def test_one_line_for_a_pass_that_recorded_sizes_and_none_for_a_pass_that_changed_nothing(
    sizes_db: _SizeDatabase, tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    (owner,) = _owners(sizes_db, 1)
    _track(sizes_db, owner, _file(tmp_path, "a.flac", 1))
    _track(sizes_db, owner, _file(tmp_path, "b.flac", 2))
    _track(sizes_db, owner, tmp_path / "missing.flac")
    worker = _size_pass(sizes_db)

    with caplog.at_level(logging.INFO, logger="uvicorn.error"):
        worker.run_step()
        assert _size_pass_lines(caplog) == [
            "Size pass: 2 file sizes recorded, 1 files could not be read."
        ]
        caplog.clear()
        worker.run_step()  # only the unreadable file is left: nothing changed
        assert _size_pass_lines(caplog) == []


def test_a_pass_with_nothing_unknown_writes_no_line_and_waits_an_interval(
    sizes_db: _SizeDatabase, tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    (owner,) = _owners(sizes_db, 1)
    _track(sizes_db, owner, _file(tmp_path, "a.flac", 3), size=3)

    with caplog.at_level(logging.INFO, logger="uvicorn.error"):
        assert _size_pass(sizes_db, interval_s=7.0).run_step() == 7.0
    assert _size_pass_lines(caplog) == []


def test_a_stop_request_ends_the_pass_before_it_reads_another_file(
    sizes_db: _SizeDatabase, tmp_path: Path
) -> None:
    (owner,) = _owners(sizes_db, 1)
    uuid_id = _track(sizes_db, owner, _file(tmp_path, "a.flac", 9))
    worker = _size_pass(sizes_db)

    worker.request_stop()
    worker.run_step()

    assert _size_of(sizes_db, uuid_id) is None


def test_the_started_app_runs_a_size_pass_that_keeps_the_instance_lock_while_it_lives(
    configure_app: ConfigureApp,
) -> None:
    main = configure_app()
    assert ("size_pass", None) in main._BACKGROUND_WORKERS
    with TestClient(main.app):
        size_pass = main.app.state.size_pass
        assert isinstance(size_pass, SizePass)
        assert size_pass.is_alive()
        assert _lock_is_held(main.settings.app_data_dir)
    assert not size_pass.is_alive()
    assert not _lock_is_held(main.settings.app_data_dir)


def test_readable_rows_behind_unreadable_rows_get_sized(
    sizes_db: _SizeDatabase, tmp_path: Path
) -> None:
    (owner,) = _owners(sizes_db, 1)
    for n in range(3):
        _track(sizes_db, owner, tmp_path / f"missing{n}.flac")
    readable = [_track(sizes_db, owner, _file(tmp_path, f"r{n}.flac", 4)) for n in range(2)]
    served = []
    read = sizes_db.tracks_missing_size

    def spy(**kwargs: Unpack[_MissingKeywords]) -> list[MissingSize]:
        rows = read(**kwargs)
        served.append([Path(path).name for _owner, _uuid, path, _revision in rows])
        return rows

    sizes_db.tracks_missing_size = spy
    worker = _size_pass(sizes_db, batch=2)

    for _ in range(3):
        worker.run_step()
    assert [_size_of(sizes_db, uuid_id) for uuid_id in readable] == [4, 4]

    worker.run_step()  # the owner's rows were all read: the unreadable ones are tried again
    assert served[-1] == ["missing0.flac", "missing1.flac"]


class _Clock:
    def __init__(self) -> None:
        self.now = 1000.0

    def __call__(self) -> float:
        return self.now


def test_a_repeating_failure_is_logged_once_an_hour(
    sizes_db: _SizeDatabase, caplog: pytest.LogCaptureFixture
) -> None:
    def broken(**kwargs: object) -> NoReturn:
        raise RuntimeError("the read broke")

    sizes_db.tracks_missing_size = broken
    clock = _Clock()
    worker = _size_pass(sizes_db, clock=clock)

    def warnings() -> list[str]:
        return [r.getMessage() for r in caplog.records if r.levelname == "WARNING"]

    with caplog.at_level(logging.WARNING, logger="app.services.size_pass"):
        for _ in range(5):
            worker.run_step()
            clock.now += 60
        assert warnings() == ["size pass failed: RuntimeError"]
        clock.now = 1000.0 + 3600
        worker.run_step()
    assert warnings() == ["size pass failed: RuntimeError"] * 2


# --- the check after start: a recorded size that no longer matches its file -------------


def _plant_identity(db: _SizeDatabase, uuid_id: str) -> None:
    sql_exec(
        db,
        "INSERT INTO track_audio_identity (uuid_id, generation, exact_state, "
        "exact_kind, exact_digest, fp_state, match_state) VALUES (?, 3, 'current', 'pcm_sha256', "
        "?, 'current', 'current')",
        (uuid_id, DIGEST),
    )


def _identity_of(db: _SizeDatabase, uuid_id: str) -> tuple[object, ...]:
    return sql_rows(
        db,
        "SELECT generation, exact_state, exact_digest, fp_state, match_state"
        " FROM track_audio_identity WHERE uuid_id = ?",
        (uuid_id,),
    )[0]


CURRENT = (3, "current", DIGEST, "current", "current")
MARKED = (4, "pending", None, "pending", "pending")


class _Signal:
    def __init__(self) -> None:
        self.notified = 0

    def notify(self) -> None:
        self.notified += 1


def _check_lines(caplog: pytest.LogCaptureFixture) -> list[str]:
    return [line for line in _size_pass_lines(caplog) if line.startswith("Size check after start:")]


def test_the_check_gap_is_one_second() -> None:
    assert SIZE_CHECK_GAP_S == 1.0


def test_a_file_whose_size_changed_is_handed_to_the_settle_check_and_nothing_is_written(
    sizes_db: _SizeDatabase, tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    (owner,) = _owners(sizes_db, 1)
    changed = _track(sizes_db, owner, _file(tmp_path, "changed.flac", 12), size=5)
    _plant_identity(sizes_db, changed)
    check, _refresh = _settle_check(ManualClock())

    with caplog.at_level(logging.INFO, logger="uvicorn.error"):
        assert SizePass(sizes_db, settle_check=check, interval_s=7.0).run_step() == 7.0

    assert check.pending() == [changed]
    assert _size_of(sizes_db, changed) == 5
    assert _identity_of(sizes_db, changed) == CURRENT
    assert _check_lines(caplog) == [
        "Size check after start: 1 file is no longer the size recorded for it; it "
        "is read again (size, duration, bitrate and codec) and its audio "
        "identity is checked again."
    ]


def test_a_file_of_the_recorded_size_keeps_its_size_and_its_identity(
    sizes_db: _SizeDatabase, tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    (owner,) = _owners(sizes_db, 1)
    same = _track(sizes_db, owner, _file(tmp_path, "same.flac", 5), size=5)
    _plant_identity(sizes_db, same)

    with caplog.at_level(logging.INFO, logger="uvicorn.error"):
        _size_pass(sizes_db).run_step()

    assert _size_of(sizes_db, same) == 5
    assert _identity_of(sizes_db, same) == CURRENT
    assert _size_pass_lines(caplog) == []


def test_a_file_that_cannot_be_read_keeps_its_recorded_size(
    sizes_db: _SizeDatabase, tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    (owner,) = _owners(sizes_db, 1)
    gone = _track(sizes_db, owner, tmp_path / "gone.flac", size=5)
    _plant_identity(sizes_db, gone)

    with caplog.at_level(logging.INFO, logger="uvicorn.error"):
        _size_pass(sizes_db).run_step()

    assert _size_of(sizes_db, gone) == 5  # unknown stays unknown: nothing is written
    assert _identity_of(sizes_db, gone) == CURRENT
    assert _check_lines(caplog) == [
        "Size check after start: 1 file could not be read and keeps the size recorded for it."
    ]


def test_the_check_goes_in_batches_a_second_apart_and_writes_one_line_at_its_end(
    sizes_db: _SizeDatabase, tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    (owner,) = _owners(sizes_db, 1)
    first = _track(sizes_db, owner, _file(tmp_path, "a.flac", 8), size=1)
    gone = _track(sizes_db, owner, tmp_path / "gone.flac", size=3)
    second = _track(sizes_db, owner, _file(tmp_path, "c.flac", 9), size=4)
    check, _refresh = _settle_check(ManualClock())
    worker = SizePass(sizes_db, settle_check=check, batch=2, interval_s=7.0)

    with caplog.at_level(logging.INFO, logger="uvicorn.error"):
        assert worker.run_step() == SIZE_CHECK_GAP_S
        assert _check_lines(caplog) == []
        assert worker.run_step() == 7.0

    assert [_size_of(sizes_db, t) for t in (first, gone, second)] == [1, 3, 4]
    assert check.pending() == [first, second]
    assert _check_lines(caplog) == [
        "Size check after start: 2 files are no longer the size recorded for them; "
        "each is read again (size, duration, bitrate and codec) and its audio "
        "identity is checked again.",
        "Size check after start: 1 file could not be read and keeps the size recorded for it.",
    ]


def test_the_check_runs_once_after_each_start(sizes_db: _SizeDatabase, tmp_path: Path) -> None:
    (owner,) = _owners(sizes_db, 1)
    path = _file(tmp_path, "a.flac", 5)
    track = _track(sizes_db, owner, path, size=5)
    check, _refresh = _settle_check(ManualClock())
    worker = SizePass(sizes_db, settle_check=check)
    worker.run_step()

    _file(tmp_path, "a.flac", 6)
    worker.run_step()
    assert check.pending() == []  # the check is done for this run

    next_check, _next_refresh = _settle_check(ManualClock())
    SizePass(sizes_db, settle_check=next_check).run_step()  # the next start checks again
    assert next_check.pending() == [track]


def test_a_track_with_a_kept_journal_row_is_not_checked(
    sizes_db: _SizeDatabase, tmp_path: Path
) -> None:
    (owner,) = _owners(sizes_db, 1)
    journaled = _track(sizes_db, owner, _file(tmp_path, "other-tracks-file.flac", 44), size=5)
    _plant_journal(sizes_db, journaled, owner)
    _plant_identity(sizes_db, journaled)

    assert sizes_db.tracks_with_known_size(limit=10, after_id=0) == []
    _size_pass(sizes_db).run_step()

    assert _size_of(sizes_db, journaled) == 5
    assert _identity_of(sizes_db, journaled) == CURRENT


def test_a_stop_request_ends_the_check_before_it_reads_another_file(
    sizes_db: _SizeDatabase, tmp_path: Path
) -> None:
    (owner,) = _owners(sizes_db, 1)
    track = _track(sizes_db, owner, _file(tmp_path, "a.flac", 9), size=5)
    check, _refresh = _settle_check(ManualClock())
    worker = SizePass(sizes_db, settle_check=check, interval_s=7.0)

    worker.request_stop()
    assert worker.run_step() == 7.0

    assert _size_of(sizes_db, track) == 5
    assert check.pending() == []  # no file was read, so none was handed on


@overload
def _settle_check(clock: ManualClock) -> tuple[SettleCheck, MagicMock]: ...
@overload
def _settle_check(
    clock: ManualClock, refresh: Callable[[str, int, Path], Refresh]
) -> tuple[SettleCheck, Callable[[str, int, Path], Refresh]]: ...
def _settle_check(
    clock: ManualClock, refresh: Callable[[str, int, Path], Refresh] | None = None
) -> tuple[SettleCheck, Callable[[str, int, Path], Refresh]]:
    """A real settle check, never started: the test runs its due entries itself."""
    refresh = MagicMock(return_value=Refresh.KEEP_CHECKING) if refresh is None else refresh
    return SettleCheck(refresh=refresh, clock=clock, stop_event=threading.Event()), refresh


def test_a_track_the_check_remeasured_is_handed_to_the_settle_refresh(
    sizes_db: _SizeDatabase, tmp_path: Path
) -> None:
    (owner,) = _owners(sizes_db, 1)
    path = _file(tmp_path, "grown.flac", 22)
    track = _track(sizes_db, owner, path, size=5)
    clock = ManualClock()
    check, refresh = _settle_check(clock)

    SizePass(sizes_db, settle_check=check).run_step()
    assert check.pending() == [track]

    clock.advance(SETTLE_WINDOW_S)
    check.run_due()
    refresh.assert_called_once_with(track, owner, path)


def test_a_track_of_its_recorded_size_or_unreadable_is_not_handed_on(
    sizes_db: _SizeDatabase, tmp_path: Path
) -> None:
    (owner,) = _owners(sizes_db, 1)
    _track(sizes_db, owner, _file(tmp_path, "same.flac", 22), size=22)
    _track(sizes_db, owner, tmp_path / "gone.flac", size=5)
    check, _refresh = _settle_check(ManualClock())

    SizePass(sizes_db, settle_check=check).run_step()

    assert check.pending() == []


def test_a_track_changed_meanwhile_is_not_handed_on(
    sizes_db: _SizeDatabase, tmp_path: Path
) -> None:
    (owner,) = _owners(sizes_db, 1)
    moved = _track(sizes_db, owner, _file(tmp_path, "old.flac", 22), size=5)
    check, _refresh = _settle_check(ManualClock())
    read = sizes_db.tracks_with_known_size

    def read_then_move(**kwargs: Unpack[_KnownKeywords]) -> list[KnownSize]:
        rows = read(**kwargs)
        sql_exec(
            sizes_db,
            "UPDATE tracks SET file_path = ?, file_path_fold = ?, file_folder_fold = "
            "? WHERE uuid_id = ?",
            (*track_path_values(str(tmp_path / "new.flac")), moved),
        )
        return rows

    sizes_db.tracks_with_known_size = read_then_move
    SizePass(sizes_db, settle_check=check).run_step()

    assert check.pending() == []


def _handed_on_after(
    sizes_db: _SizeDatabase, tmp_path: Path, change: Callable[[str, int], object]
) -> list[str]:
    """Run the check on one changed track with a settle check; ``change(uuid_id, owner)`` alters
    the row between the read and the hand-over. Returns what the check handed on."""
    (owner,) = _owners(sizes_db, 1)
    track = _track(sizes_db, owner, _file(tmp_path, "grown.flac", 22), size=5)
    check, _refresh = _settle_check(ManualClock())
    read = sizes_db.tracks_with_known_size

    def read_then_change(**kwargs: Unpack[_KnownKeywords]) -> list[KnownSize]:
        rows = read(**kwargs)
        change(track, owner)
        return rows

    sizes_db.tracks_with_known_size = read_then_change
    SizePass(sizes_db, settle_check=check).run_step()
    return check.pending()


def test_a_track_whose_revision_moved_meanwhile_is_not_handed_on(
    sizes_db: _SizeDatabase, tmp_path: Path
) -> None:
    handed = _handed_on_after(
        sizes_db,
        tmp_path,
        lambda track, _owner: sql_exec(
            sizes_db, "UPDATE tracks SET revision = revision + 1 WHERE uuid_id = ?", (track,)
        ),
    )

    assert handed == []


def test_a_track_whose_recorded_size_changed_meanwhile_is_not_handed_on(
    sizes_db: _SizeDatabase, tmp_path: Path
) -> None:
    handed = _handed_on_after(
        sizes_db,
        tmp_path,
        lambda track, _owner: sql_exec(
            sizes_db, "UPDATE tracks SET file_size = 7 WHERE uuid_id = ?", (track,)
        ),
    )

    assert handed == []


def test_a_track_a_journal_names_meanwhile_is_not_handed_on(
    sizes_db: _SizeDatabase, tmp_path: Path
) -> None:
    handed = _handed_on_after(
        sizes_db, tmp_path, lambda track, owner: _plant_journal(sizes_db, track, owner)
    )

    assert handed == []


HANDED_LINE = (
    "Size check after start: 2 files are no longer the size recorded for them; each is read again"
    " (size, duration, bitrate and codec) and its audio identity is checked again."
)


def _handed_lines(caplog: pytest.LogCaptureFixture) -> list[str]:
    return [line for line in _size_pass_lines(caplog) if "is read again" in line]


def test_one_line_counts_the_tracks_handed_to_the_refresh(
    sizes_db: _SizeDatabase, tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    (owner,) = _owners(sizes_db, 1)
    _track(sizes_db, owner, _file(tmp_path, "a.flac", 8), size=1)
    _track(sizes_db, owner, _file(tmp_path, "b.flac", 9), size=2)
    check, _refresh = _settle_check(ManualClock())
    worker = SizePass(sizes_db, settle_check=check, batch=1, interval_s=7.0)

    with caplog.at_level(logging.INFO, logger="uvicorn.error"):
        assert worker.run_step() == SIZE_CHECK_GAP_S
        assert worker.run_step() == SIZE_CHECK_GAP_S
        assert _handed_lines(caplog) == []  # written when the check ends, not per batch
        assert worker.run_step() == 7.0
    assert _handed_lines(caplog) == [HANDED_LINE]

    caplog.clear()
    with caplog.at_level(logging.INFO, logger="uvicorn.error"):
        SizePass(
            sizes_db, settle_check=_settle_check(ManualClock())[0]
        ).run_step()  # the refresh never wrote
    assert _handed_lines(caplog) == [HANDED_LINE]


def test_the_real_refresh_corrects_the_columns_after_the_size_check(
    sizes_db: _SizeDatabase, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    (owner,) = _owners(sizes_db, 1)
    path = _file(tmp_path, "grown.m4a", 10)
    track = Track(
        file_path=path,
        metadata=TrackMetaData(
            codec="aac",
            duration=1.0,
            bitrate_kbps=128.0,
            sample_rate_hz=44100,
            channels=2,
            title="T",
        ),
    )
    assert sizes_db.add_track(track, owner_id=owner)
    assert _size_of(sizes_db, track.uuid_id) == 10  # the import recorded the size
    (before,) = sql_rows(
        sizes_db, "SELECT revision FROM tracks WHERE uuid_id = ?", (track.uuid_id,)
    )[0]
    with path.open("ab") as file:
        file.write(b"y" * 7)
    encoder_coordinator = MagicMock()
    refresh = make_settle_refresh(
        database=sizes_db,
        track_locks=TrackLocks(),
        cache=MagicMock(),
        default_cache=None,
        encoder_coordinator=encoder_coordinator,
        pool=None,
    )
    monkeypatch.setattr(
        "app.services.settle_check.get_track_metadata",
        lambda p: TrackMetaData(
            codec="aac", duration=2.0, bitrate_kbps=256.0, sample_rate_hz=48000, channels=2
        ),
    )
    clock = ManualClock()
    check, _refresh = _settle_check(clock, refresh)

    SizePass(sizes_db, settle_check=check).run_step()
    clock.advance(SETTLE_WINDOW_S)
    check.run_due()

    ((duration, bitrate, sample_rate, revision, size),) = sql_rows(
        sizes_db,
        "SELECT m.duration, m.bitrate_kbps, m.sample_rate_hz, t.revision, t.file_size"
        " FROM tracks t JOIN trackmetadata m ON m.uuid_id = t.uuid_id WHERE t.uuid_id = ?",
        (track.uuid_id,),
    )
    assert (duration, bitrate, sample_rate) == (2.0, 256.0, 48000)
    assert revision > before
    assert size == path.stat().st_size == 17
    encoder_coordinator.warm_imported.assert_called_once_with(track.uuid_id, owner)


def test_a_batch_the_database_refused_is_checked_again_in_the_next_step(
    sizes_db: _SizeDatabase, tmp_path: Path
) -> None:
    import sqlite3

    (owner,) = _owners(sizes_db, 1)
    track = _track(sizes_db, owner, _file(tmp_path, "changed.flac", 12), size=5)
    real = sizes_db.changed_tracks_still_as_read
    calls = []

    def refused_once(rows: list[ChangedSize]) -> list[str]:
        calls.append(len(rows))
        if len(calls) == 1:
            raise sqlite3.OperationalError("database is locked")
        return real(rows)

    sizes_db.changed_tracks_still_as_read = refused_once
    check, _refresh = _settle_check(ManualClock())
    worker = SizePass(sizes_db, settle_check=check, interval_s=7.0)

    worker.run_step()
    assert check.pending() == []  # the read was refused

    worker.run_step()
    assert calls == [1, 1]  # the same track was measured again
    assert check.pending() == [track]


def test_a_refused_batch_with_an_unreadable_file_counts_it_once(
    sizes_db: _SizeDatabase, tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    import sqlite3

    (owner,) = _owners(sizes_db, 1)
    track = _track(sizes_db, owner, _file(tmp_path, "changed.flac", 12), size=5)
    _track(sizes_db, owner, tmp_path / "gone.flac", size=3)
    real = sizes_db.changed_tracks_still_as_read
    calls = []

    def refused_once(rows: list[ChangedSize]) -> list[str]:
        calls.append(len(rows))
        if len(calls) == 1:
            raise sqlite3.OperationalError("database is locked")
        return real(rows)

    sizes_db.changed_tracks_still_as_read = refused_once
    check, _refresh = _settle_check(ManualClock())
    worker = SizePass(sizes_db, settle_check=check, interval_s=7.0)

    with caplog.at_level(logging.INFO, logger="uvicorn.error"):
        worker.run_step()
        worker.run_step()

    assert calls == [1, 1]
    assert check.pending() == [track]
    assert [line for line in _check_lines(caplog) if "could not be read" in line] == [
        "Size check after start: 1 file could not be read and keeps the size recorded for it."
    ]


def _real_refresh(
    db: _SizeDatabase, monkeypatch: pytest.MonkeyPatch, *, identity_signal: _Signal | None = None
) -> Callable[[str, int, Path], Refresh]:
    """The settle refresh as the app builds it, with the probe answering for any file."""
    monkeypatch.setattr(
        "app.services.settle_check.get_track_metadata",
        lambda p: TrackMetaData(
            codec="flac", duration=2.0, bitrate_kbps=900.0, sample_rate_hz=48000, channels=2
        ),
    )
    return make_settle_refresh(
        database=db,
        track_locks=TrackLocks(),
        cache=MagicMock(),
        default_cache=None,
        encoder_coordinator=MagicMock(),
        identity_signal=identity_signal,
        pool=None,
    )


def _revision_of(db: _SizeDatabase, uuid_id: str) -> int:
    return sql_rows(db, "SELECT revision FROM tracks WHERE uuid_id = ?", (uuid_id,))[0][0]


def test_with_a_settle_check_the_size_and_identity_wait_for_the_refresh(
    sizes_db: _SizeDatabase, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    (owner,) = _owners(sizes_db, 1)
    path = _file(tmp_path, "changed.flac", 5)
    track = Track(
        file_path=path,
        metadata=TrackMetaData(
            codec="flac",
            duration=1.0,
            bitrate_kbps=800.0,
            sample_rate_hz=44100,
            channels=2,
            title="T",
        ),
    )
    assert sizes_db.add_track(track, owner_id=owner)
    changed = track.uuid_id
    sql_exec(sizes_db, "DELETE FROM track_audio_identity WHERE uuid_id = ?", (changed,))
    _plant_identity(sizes_db, changed)
    with path.open("ab") as file:
        file.write(b"y" * 7)
    before = _revision_of(sizes_db, changed)
    refresh_signal = _Signal()
    clock = ManualClock()
    check, _refresh = _settle_check(
        clock, _real_refresh(sizes_db, monkeypatch, identity_signal=refresh_signal)
    )

    SizePass(sizes_db, settle_check=check).run_step()

    assert check.pending() == [changed]
    assert _size_of(sizes_db, changed) == 5
    assert _identity_of(sizes_db, changed) == CURRENT
    assert _revision_of(sizes_db, changed) == before

    clock.advance(SETTLE_WINDOW_S)
    check.run_due()

    assert _size_of(sizes_db, changed) == 12
    assert _identity_of(sizes_db, changed) == MARKED
    assert _revision_of(sizes_db, changed) > before
    assert refresh_signal.notified == 1


def test_a_refresh_dropped_for_an_unreadable_file_is_handed_on_again_at_the_next_start(
    sizes_db: _SizeDatabase, tmp_path: Path
) -> None:
    (owner,) = _owners(sizes_db, 1)
    path = _file(tmp_path, "changed.flac", 12)
    changed = _track(sizes_db, owner, path, size=5)
    clock = ManualClock()
    check, refresh = _settle_check(clock)

    SizePass(sizes_db, settle_check=check).run_step()
    assert check.pending() == [changed]
    path.rename(tmp_path / "away.flac")  # unreadable at the window: the entry is dropped untouched
    clock.advance(SETTLE_WINDOW_S)
    check.run_due()
    assert check.pending() == []
    refresh.assert_not_called()
    (tmp_path / "away.flac").rename(path)

    next_check, _next_refresh = _settle_check(ManualClock())
    SizePass(sizes_db, settle_check=next_check).run_step()  # the next start
    assert next_check.pending() == [changed]
    assert _size_of(sizes_db, changed) == 5


def test_with_a_settle_check_one_changed_and_one_unreadable_file_give_one_line_each(
    sizes_db: _SizeDatabase, tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    (owner,) = _owners(sizes_db, 1)
    _track(sizes_db, owner, _file(tmp_path, "a.flac", 8), size=1)
    _track(sizes_db, owner, tmp_path / "gone.flac", size=3)
    check, _refresh = _settle_check(ManualClock())

    with caplog.at_level(logging.INFO, logger="uvicorn.error"):
        SizePass(sizes_db, settle_check=check).run_step()

    assert _check_lines(caplog) == [
        "Size check after start: 1 file is no longer the size recorded for it; it "
        "is read again (size, duration, bitrate and codec) and its audio "
        "identity is checked again.",
        "Size check after start: 1 file could not be read and keeps the size recorded for it.",
    ]


def test_several_unreadable_files_give_one_line_and_no_changed_line(
    sizes_db: _SizeDatabase, tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    (owner,) = _owners(sizes_db, 1)
    _track(sizes_db, owner, tmp_path / "gone.flac", size=3)
    _track(sizes_db, owner, tmp_path / "lost.flac", size=4)

    with caplog.at_level(logging.INFO, logger="uvicorn.error"):
        _size_pass(sizes_db).run_step()

    assert _check_lines(caplog) == [
        "Size check after start: 2 files could not be read and keep the size recorded for them."
    ]


def test_a_check_stopped_before_its_end_writes_no_line(
    sizes_db: _SizeDatabase, tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    (owner,) = _owners(sizes_db, 1)
    _track(sizes_db, owner, _file(tmp_path, "a.flac", 8), size=1)
    _track(sizes_db, owner, _file(tmp_path, "b.flac", 9), size=2)
    check, _refresh = _settle_check(ManualClock())
    worker = SizePass(sizes_db, settle_check=check, batch=1, interval_s=7.0)

    with caplog.at_level(logging.INFO, logger="uvicorn.error"):
        assert worker.run_step() == SIZE_CHECK_GAP_S
        worker.request_stop()
        assert worker.run_step() == 7.0

    assert _check_lines(caplog) == []
