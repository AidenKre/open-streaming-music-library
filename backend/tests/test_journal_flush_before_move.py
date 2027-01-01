"""The journal row is on disk before a file moves.

A tag edit that moves the file and a conversion that changes its path insert
their ``edit_journal`` row (a commit), then move the staged copy to the new
path. A commit is not necessarily flushed to disk (``synchronous=NORMAL`` in WAL
mode), so a power cut could keep the move and lose the row and the later commit:
the track keeps its old file and a second copy sits at the new path with no row
and no track. Both writers take a durable point between the row insert and the
move. Every commit is now flushed when it returns, so the point is a second line
of defence. Best effort: when it answers False or raises, the operation goes
ahead and one path-free operator line (entry id and track uuid) says so; it
never fails the edit or the job.

Startup recovery moves staged copies too. It takes one durable point before the
first row is settled, only when rows exist; a failure does not keep any row by
itself (the per-row point still guards every deletion).
"""

import logging
import sqlite3
from pathlib import Path

import pytest

import tests.conversion_fixtures as conv
from app.models.track import Track
from app.models.write_mode import WriteMode
from app.services.conversion import ConversionOrchestrator
from app.services.track_editor import PendingOldMasters, TrackEditor, reconcile_journal
from tests.conversion_fixtures import _FakeCoordinator
from tests.durable_point_stand_in import (
    FAILURE_IDS,
    FAILURES,
    OPERATOR,
    entry_ids,
    operator_lines,
    stand_in_durable_point,
)
from tests.identity_editor_fixtures import _world
from tests.owned_database import OwnedTestDatabase
from tests.rows import must
from tests.test_journal_settle import (
    C_TEMP,
    INITIAL,
    World,
    _add,
    _db_path,
    _rows,
    fake_read,
    run,
    world,
)
from tests.track_editor_fixtures import _db, _lib


def _move_edit(library: Path, db: OwnedTestDatabase, track: Track) -> tuple[int, bool]:
    return TrackEditor(
        library, library / ".staging", pending_old_masters=PendingOldMasters()
    ).apply_edit(
        _lib(db),
        track.uuid_id,
        {"artist": "New"},
        must(db.get_track_by_uuid(track.uuid_id)).revision,
        WriteMode.db_and_master,
    )


# --- the moving tag edit --------------------------------------------------------------------------


@pytest.mark.requires_ffmpeg
def test_a_moving_edit_flushes_its_journal_row_before_the_move(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    library, audio, db, track, _ = _world(tmp_path)
    dest = library / "owner" / "New" / audio.name
    point = stand_in_durable_point(
        monkeypatch,
        db,
        [True],
        lambda: (
            len(entry_ids(db)),
            db.get_track_file_path(track.uuid_id),
            audio.exists(),
            dest.exists(),
        ),
    )

    _move_edit(library, db, track)

    assert point.seen == [
        (1, str(audio), True, False),  # the row is in, nothing has moved, nothing committed
        (1, str(dest), True, True),  # after the commit, before the old file goes (Part 1)
    ]
    assert not audio.exists() and dest.exists() and db.list_journal_entries() == []


# --- the path-changing conversion -----------------------------------------------------------------


def _flac_track(
    tmp_path: Path,
) -> tuple[OwnedTestDatabase, ConversionOrchestrator, _FakeCoordinator, Path, Track]:
    db, orch, coordinator = conv._make_orchestrator(tmp_path)
    source = conv._root(tmp_path) / "song.flac"
    conv._make_audio(source, codec="flac")
    track = conv._add_track(db, source, codec="flac")
    return db, orch, coordinator, source, track


@pytest.mark.requires_ffmpeg
def test_a_path_changing_conversion_flushes_its_journal_row_before_the_move(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, orch, coordinator, source, track = _flac_track(tmp_path)
    dest = source.with_suffix(".m4a")
    point = stand_in_durable_point(
        monkeypatch,
        db,
        [True],
        lambda: (
            len(entry_ids(db)),
            db.get_track_file_path(track.uuid_id),
            source.exists(),
            dest.exists(),
        ),
    )

    job_id = orch.enqueue(conv._lib(orch), track.uuid_id, "aac", 192, track.revision)
    conv._run_submitted(coordinator)

    assert must(db.get_conversion_job(job_id))["status"] == "done"
    assert point.seen == [
        (1, str(source), True, False),  # the row is in, nothing has moved, nothing committed
        (1, str(dest), True, True),  # after the commit, before the original goes (Part 1)
    ]
    assert not source.exists() and dest.exists() and db.list_journal_entries() == []


# --- startup recovery -----------------------------------------------------------------------------


def _two_rows_that_need_no_point_of_their_own(tmp_path: Path) -> World:
    """Convert row 15 (the track at N, its file missing, the staged copy present:
    the copy moves to N) and an in-place row with nothing to replace (mark, drop).
    Neither deletes anything, so neither takes a durable point of its own."""
    w = world(tmp_path, intent="convert", db_at="N", o=0, n=0, t=1)
    other = w.root / "Two" / "two.m4a"
    other.parent.mkdir()
    other.write_bytes(b"A|two")
    second = _add(w.db, other, INITIAL, title="Two")
    w.db.insert_journal_entry("inplace", second.uuid_id, str(other), None, None)
    return w


def test_startup_flushes_once_before_the_first_row_is_settled(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    w = _two_rows_that_need_no_point_of_their_own(tmp_path)
    point = stand_in_durable_point(
        monkeypatch,
        w.db,
        [True],
        lambda: (len(_rows(w)), w.paths["T"].exists(), w.paths["N"].exists()),
    )

    run(w)

    assert point.seen == [(2, True, False)]  # once, both rows still there, the copy not yet moved
    assert _rows(w) == []
    assert _db_path(w) == str(w.paths["N"]) and w.paths["N"].read_bytes() == C_TEMP


def test_startup_with_no_rows_takes_no_durable_point(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db = _db(tmp_path)
    point = stand_in_durable_point(monkeypatch, db, [True])

    reconcile_journal(db, tmp_path, read_audio=fake_read)

    assert point.waits == []


@pytest.mark.parametrize("failure", FAILURES, ids=FAILURE_IDS)
def test_a_failed_startup_flush_lets_recovery_go_ahead_with_one_line(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    failure: bool | sqlite3.OperationalError,
) -> None:
    w = _two_rows_that_need_no_point_of_their_own(tmp_path)
    point = stand_in_durable_point(monkeypatch, w.db, [failure])

    with caplog.at_level(logging.WARNING, logger=OPERATOR):
        run(w)

    assert len(point.waits) == 1
    assert _rows(w) == []  # the failure keeps no row by itself
    assert _db_path(w) == str(w.paths["N"]) and w.paths["N"].read_bytes() == C_TEMP
    lines = operator_lines(caplog)
    assert (
        len(
            [
                line
                for line in lines
                if "recovery goes ahead although it could not be confirmed that database.db holds"
                in line
            ]
        )
        == 1
    )
    for line in lines:
        assert str(tmp_path) not in line and "song" not in line and "two" not in line
