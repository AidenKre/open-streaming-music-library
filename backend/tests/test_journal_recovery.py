"""The regular pass finishes a tag edit whose swap was refused.

A "write to file" edit commits the new tags, then puts its staged copy over the
master. When that swap is refused, the journal row and the staged copy are
kept. While no writer holds the track's lock, the regular pass replays the staged
copy onto the master (through runtime recovery and its guards), so the file
catches up with the saved tags without waiting for the track's next edit or a
restart. A relocate row whose staged copy is still there is a move that was not
made: the pass ends the row and drops the copy. A conversion's row with its copy
stays for the next start.
"""

import os
from pathlib import Path
from typing import NoReturn

import pytest

import app.services.journal_recovery as journal_recovery
from app.models.track import Track
from app.services.journal_recovery import finish_kept_journal_rows
from app.services.track_locks import TrackLocks
from tests.identity_editor_fixtures import SpyWakeup, _identity, _settle
from tests.owned_database import OwnedTestDatabase
from tests.rows import must
from tests.track_editor_fixtures import _add_track, _db

STAGED = b"the master with the saved tags"
ORIGINAL = b"the master with the old tags"


def _world(tmp_path: Path) -> tuple[OwnedTestDatabase, Path, Path, Path, Track, dict | None]:
    music = tmp_path / "music"
    root = music / "owner"
    root.mkdir(parents=True)
    staging = music / ".staging"
    staging.mkdir()
    master = root / "song.m4a"
    master.write_bytes(ORIGINAL)
    db = _db(tmp_path)
    track = _add_track(db, master, "T", "Art")
    before = _settle(db, track.uuid_id)
    temp = staging / f"{track.uuid_id}.0a1b.edit.m4a"
    temp.write_bytes(STAGED)
    return db, music, master, temp, track, before


def test_an_in_place_row_with_its_staged_copy_is_replayed_in_one_idle_pass(tmp_path: Path) -> None:
    db, music, master, temp, track, before = _world(tmp_path)
    db.insert_journal_entry("inplace", track.uuid_id, str(master), None, str(temp))
    wakeup = SpyWakeup(db, track.uuid_id)

    assert finish_kept_journal_rows(db, music, TrackLocks(), identity_signal=wakeup) == 1

    assert db.list_journal_entries() == []
    assert master.read_bytes() == STAGED
    assert not temp.exists()
    after = must(_identity(db, track.uuid_id))
    assert after["exact_state"] == "pending"
    assert after["generation"] == must(before)["generation"] + 1
    assert wakeup.seen == [must(before)["generation"] + 1]


def test_a_convert_row_with_its_staged_copy_is_still_kept(tmp_path: Path) -> None:
    db, music, master, temp, track, before = _world(tmp_path)
    db.insert_journal_entry("convert", track.uuid_id, str(master), None, str(temp))

    assert finish_kept_journal_rows(db, music, TrackLocks()) == 0

    assert [e["intent"] for e in db.list_journal_entries()] == ["convert"]
    assert temp.read_bytes() == STAGED
    assert master.read_bytes() == ORIGINAL
    assert _identity(db, track.uuid_id) == before


def test_a_move_that_was_not_made_loses_its_row_and_its_copy_in_one_idle_pass(
    tmp_path: Path,
) -> None:
    db, music, master, temp, track, before = _world(tmp_path)
    new_path = master.with_suffix(".flac")
    db.insert_journal_entry("relocate", track.uuid_id, str(master), str(new_path), str(temp))

    assert finish_kept_journal_rows(db, music, TrackLocks()) == 1

    assert db.list_journal_entries() == []
    assert not temp.exists()
    assert not new_path.exists()
    assert master.read_bytes() == ORIGINAL
    assert _identity(db, track.uuid_id) == before


def test_an_in_place_row_is_kept_while_the_track_lock_is_held(tmp_path: Path) -> None:
    db, music, master, temp, track, before = _world(tmp_path)
    db.insert_journal_entry("inplace", track.uuid_id, str(master), None, str(temp))
    locks = TrackLocks()

    with locks.lock(track.uuid_id):  # a writer for this track is in flight
        assert finish_kept_journal_rows(db, music, locks) == 0
        assert [e["intent"] for e in db.list_journal_entries()] == ["inplace"]
        assert temp.read_bytes() == STAGED
        assert master.read_bytes() == ORIGINAL
        assert _identity(db, track.uuid_id) == before


def test_a_refused_replay_keeps_the_row_and_is_logged_once_over_two_passes(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    db, music, master, temp, track, before = _world(tmp_path)
    db.insert_journal_entry("inplace", track.uuid_id, str(master), None, str(temp))

    def refused(temp_path: Path, target: Path) -> NoReturn:
        raise PermissionError(os.strerror(13))

    monkeypatch.setattr(journal_recovery, "replay_staged_copy", refused)
    caplog.set_level("WARNING", logger="app.services.track_editor")
    reported: set[tuple] = set()

    for _ in range(2):
        assert finish_kept_journal_rows(db, music, TrackLocks(), reported=reported) == 0

    assert len([r for r in caplog.records if "journal finish failed" in r.getMessage()]) == 1
    assert [e["intent"] for e in db.list_journal_entries()] == ["inplace"]
    assert temp.read_bytes() == STAGED
    assert master.read_bytes() == ORIGINAL
    assert _identity(db, track.uuid_id) == before


def test_the_note_of_a_running_import_is_left_alone_and_not_reported(
    tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    db, music, master, _temp, _track, _before = _world(tmp_path)
    arriving = master.with_name("new.m4a")
    arriving.write_bytes(ORIGINAL)
    db.insert_journal_entry("relocate", "new-uuid", new_path=str(arriving))

    assert finish_kept_journal_rows(db, music, TrackLocks()) == 0

    assert [e["uuid_id"] for e in db.list_journal_entries()] == ["new-uuid"]
    assert arriving.read_bytes() == ORIGINAL
    assert caplog.records == []
