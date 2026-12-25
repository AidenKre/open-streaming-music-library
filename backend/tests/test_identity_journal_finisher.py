"""A journal row kept after a failed identity mark is finished while the server runs.

After an in-place write the new bytes are in place and the edit is committed;
if the short identity mark then fails (for example a locked database), the
journal row is kept so recovery can mark the identity. Until that row is gone
every conversion of the track is refused and the identity worker skips it, so
waiting for a restart turns a transient fault into a lockout. The journal
finisher finishes such rows through the same per-intent recovery
startup uses. A row is finished only when its staged temp is gone (the file
operation is over) or it is an in-place edit's (its staged copy is replayed),
and no writer holds the track's lock (none is in flight).
"""

from collections.abc import Callable
from pathlib import Path
from typing import NoReturn

import pytest

from app.core.owner import Owner
from app.database.database import Database
from app.database.track_writes import JournalRow
from app.models.track import Track
from app.models.write_mode import WriteMode
from app.services import journal_recovery
from app.services.journal_finisher import JournalFinisher
from app.services.journal_recovery import PendingOldMasters
from app.services.track_editor import finish_kept_journal_rows
from app.services.track_locks import TrackLocks
from tests.identity_editor_fixtures import SpyWakeup, _editor, _identity, _world
from tests.owned_database import OwnedTestDatabase
from tests.rows import must
from tests.sqlite_helpers import sqlite_error
from tests.test_identity_editor import _tag_write_marked
from tests.track_editor_fixtures import _add_track, _db, _lib


def _edit_with_a_failing_mark(
    monkeypatch: pytest.MonkeyPatch,
    library: Path,
    db: OwnedTestDatabase,
    track: Track,
    wakeup: SpyWakeup | None,
) -> None:
    def locked(*args: object, **kwargs: object) -> NoReturn:
        raise sqlite_error("database is locked")

    monkeypatch.setattr(db, "mark_audio_identity_stale", locked)
    _editor(library, wakeup).apply_edit(
        _lib(db), track.uuid_id, {"title": "New"}, track.revision, WriteMode.db_and_master
    )
    monkeypatch.undo()
    assert [e["intent"] for e in db.list_journal_entries()] == ["inplace"]


@pytest.mark.requires_ffmpeg
def test_a_kept_row_is_finished_and_the_track_can_be_converted_again(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    library, _audio, db, track, _before = _world(tmp_path)
    wakeup = SpyWakeup(db, track.uuid_id)
    _edit_with_a_failing_mark(monkeypatch, library, db, track, wakeup)
    assert _lib(db).has_journal_entry_for_uuid(track.uuid_id)

    finished = finish_kept_journal_rows(db, library, TrackLocks(), identity_signal=wakeup)

    assert finished == 1
    assert db.list_journal_entries() == []
    assert not _lib(db).has_journal_entry_for_uuid(track.uuid_id)
    assert _tag_write_marked(must(_identity(db, track.uuid_id)))
    assert wakeup.seen == [4]  # woken after the mark committed


@pytest.mark.requires_ffmpeg
def test_a_row_whose_track_lock_is_held_is_left_for_later(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    library, _audio, db, track, before = _world(tmp_path)
    _edit_with_a_failing_mark(monkeypatch, library, db, track, None)
    locks = TrackLocks()

    with locks.lock(track.uuid_id):  # a writer for this track is in flight
        assert finish_kept_journal_rows(db, library, locks) == 0
        assert [e["intent"] for e in db.list_journal_entries()] == ["inplace"]
        assert _identity(db, track.uuid_id) == before

    assert finish_kept_journal_rows(db, library, locks) == 1
    assert db.list_journal_entries() == []


@pytest.mark.requires_ffmpeg
def test_an_in_place_row_whose_temp_still_exists_is_replayed_onto_the_master(
    tmp_path: Path,
) -> None:
    library, audio, db, track, _before = _world(tmp_path)
    staging = library / ".staging"
    staging.mkdir(parents=True, exist_ok=True)
    temp = staging / f"{track.uuid_id}.m4a"
    temp.write_bytes(b"staged bytes not yet in place")
    _lib(db).insert_journal_entries(
        [JournalRow("inplace", track.uuid_id, old_path=str(audio), temp_path=str(temp))]
    )

    assert finish_kept_journal_rows(db, library, TrackLocks()) == 1

    assert db.list_journal_entries() == []
    assert not temp.exists()
    assert audio.read_bytes() == b"staged bytes not yet in place"
    assert _tag_write_marked(must(_identity(db, track.uuid_id)))


# --- the worker that runs it ----------------------------------------------------------------------


def test_the_finisher_goes_on_after_a_failed_pass_and_logs_a_failing_row_once(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    db = _db(tmp_path)
    library = tmp_path / "music"
    audio = library / "owner" / "a.m4a"
    track = _add_track(db, audio, "T", "Art")
    _lib(db).insert_journal_entries([JournalRow("inplace", track.uuid_id, old_path=str(audio))])
    finisher = JournalFinisher(
        db,
        library,
        TrackLocks(),
        identity_signal=SpyWakeup(db, track.uuid_id),
        pending_old_masters=PendingOldMasters(),
    )

    def locked(*args: object, **kwargs: object) -> NoReturn:
        raise sqlite_error("database is locked")

    with monkeypatch.context() as patch:
        patch.setattr(db, "list_journal_entries", locked)
        assert finisher.run_step() == 60.0
    caplog.clear()
    with monkeypatch.context() as patch:
        patch.setattr(journal_recovery, "reconcile_one", locked)
        assert [finisher.run_step() for _ in range(3)] == [60.0] * 3
    assert len([r for r in caplog.records if "journal finish failed" in r.getMessage()]) == 1

    assert finisher.run_step() == 60.0
    assert db.list_journal_entries() == []


def test_a_row_that_keeps_failing_is_logged_once_not_on_every_pass(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    db = _db(tmp_path)
    library = tmp_path / "music"
    track = _add_track(db, library / "owner" / "a.m4a", "T", "Art")
    _lib(db).insert_journal_entries(
        [JournalRow("inplace", track.uuid_id, old_path=str(library / "owner" / "a.m4a"))]
    )

    def boom(*args: object, **kwargs: object) -> NoReturn:
        raise sqlite_error("database is locked")

    monkeypatch.setattr(journal_recovery, "reconcile_one", boom)
    caplog.set_level("WARNING", logger="app.services.track_editor")
    reported = set()

    for _ in range(5):
        assert finish_kept_journal_rows(db, library, TrackLocks(), reported=reported) == 0

    assert len([r for r in caplog.records if "journal finish failed" in r.getMessage()]) == 1
    assert [e["intent"] for e in db.list_journal_entries()] == ["inplace"]  # still kept for later


def test_a_new_failing_row_after_a_finished_one_is_logged_again(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    """Journal ids are never reused (AUTOINCREMENT). A row that failed, was
    logged and was then finished must not silence a later failing row, for
    another track."""
    db = _db(tmp_path)
    library = tmp_path / "music"
    first = _add_track(db, library / "owner" / "a.m4a", "A", "Art")
    second = _add_track(db, library / "owner" / "b.m4a", "B", "Art")
    real: Callable[..., None] = journal_recovery.reconcile_one
    failing = {first.uuid_id}

    def flaky(database: Database, entry: dict, *args: object, **kwargs: object) -> None:
        if entry["uuid_id"] in failing:
            raise sqlite_error("database is locked")
        return real(database, entry, *args, **kwargs)

    monkeypatch.setattr(journal_recovery, "reconcile_one", flaky)
    caplog.set_level("WARNING", logger="app.services.track_editor")
    reported = set()

    first_id = _lib(db).insert_journal_entries(
        [JournalRow("inplace", first.uuid_id, old_path=str(library / "owner" / "a.m4a"))]
    )[0]
    assert finish_kept_journal_rows(db, library, TrackLocks(), reported=reported) == 0
    failing.clear()
    assert finish_kept_journal_rows(db, library, TrackLocks(), reported=reported) == 1  # finished

    failing.add(second.uuid_id)
    second_id = _lib(db).insert_journal_entries(
        [JournalRow("inplace", second.uuid_id, old_path=str(library / "owner" / "b.m4a"))]
    )[0]
    assert second_id > first_id  # the finished row's id is not handed out again
    for _ in range(3):
        assert finish_kept_journal_rows(db, library, TrackLocks(), reported=reported) == 0

    warnings = [r for r in caplog.records if "journal finish failed" in r.getMessage()]
    assert len(warnings) == 2  # once for each failing row, not once in all
    # The finished row is forgotten: the set kept across passes holds only
    # rows still in the journal, so it does not grow for the server's life.
    assert reported == {journal_recovery._row_key(e) for e in db.list_journal_entries()}
    assert len(reported) == 1


def test_a_journal_id_is_not_handed_out_again_after_the_table_empties_and_the_server_restarts(
    tmp_path: Path,
) -> None:
    """A row's "(recovered <id>)" file name carries its id, so a later row
    must never get an earlier row's id. Without AUTOINCREMENT SQLite gives the
    highest id in the table plus one, which is 1 again once the table is empty."""
    db = _db(tmp_path)
    old_path = str(tmp_path / "music" / "owner" / "a.m4a")
    track = _add_track(db, tmp_path / "music" / "owner" / "a.m4a", "A", "Art")
    first_id = _lib(db).insert_journal_entries(
        [JournalRow("inplace", track.uuid_id, old_path=old_path)]
    )[0]
    _lib(db).delete_journal_entry(first_id)

    restarted = _db(tmp_path)  # the next start opens the same file
    assert restarted.list_journal_entries() == []
    later_id = _lib(restarted).insert_journal_entries(
        [JournalRow("inplace", track.uuid_id, old_path=old_path)]
    )[0]

    assert later_id > first_id


def test_a_pass_lists_the_journal_once_and_skips_an_entry_finished_meanwhile(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db = _db(tmp_path)
    ids = _lib(db).insert_journal_entries(
        [JournalRow("inplace", f"track-{i}", old_path=f"/m/{i}.flac") for i in range(50)]
    )
    kept = db.list_journal_entries()
    listings, looked_at = [], []
    list_entries = db.list_journal_entries

    def counted(*, owner_id: Owner) -> list[dict]:
        listings.append(owner_id)
        return list_entries(owner_id=owner_id)

    def refused(_database: Database, entry: dict, *args: object, **kwargs: object) -> NoReturn:
        looked_at.append(entry)
        if entry["id"] == ids[0]:
            db.delete_journal_entry(ids[1])  # another worker finishes the next one
        raise sqlite_error("database is locked")

    monkeypatch.setattr(db, "list_journal_entries", counted)
    monkeypatch.setattr(journal_recovery, "reconcile_one", refused)

    assert finish_kept_journal_rows(db, tmp_path / "music", TrackLocks()) == 0

    assert len(listings) == 1
    assert looked_at == [kept[0], *kept[2:]]
