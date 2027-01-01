"""Journal recovery never deletes a file at ``new_path`` that is not its own.

A relocate or convert row is reverted when the database never moved to its
``new_path``. A row can be kept (its delete failed) after its move was refused
because another file already sat at the destination, or after the in-process
revert already removed its copy; the file found there later is then someone
else's, possibly another track's master. Recovery (at startup, and the
journal finisher) deletes ``new_path`` only when the row shows the
file is its own output: the staged temp it recorded was consumed by the move,
and no track's master is that path. A temp still present means the move never
happened (or was undone): the destination is left alone. When ownership cannot
be shown, the file stays, the row stays and the failure is logged (once by the
finisher).
"""

import logging
from collections.abc import Iterator
from pathlib import Path
from typing import NoReturn

import pytest

import tests.conversion_fixtures as conv
from app.database import ANY_OWNER
from app.database.track_writes import AudioColumns, ConversionResult
from app.library import Library
from app.models import TrackMetaData
from app.models.track import Track
from app.services.audio_identity import AudioIdentity
from app.services.conversion import ConversionOrchestrator
from app.services.deletion_worker import DeletionExecutor
from app.services.encoded_cache import EncodedCache, EncodedCacheContext
from app.services.journal_recovery import finish_kept_journal_rows
from app.services.recovery_audio import PROBE_OK, AudioReading
from app.services.storage_ledger import StorageLedger
from app.services.track_editor import reconcile_journal
from app.services.track_locks import TrackLocks
from tests.bare_file_errors import bare_file_errors
from tests.conversion_fixtures import _FakeCoordinator
from tests.conversion_stand_ins import install_conversion_tools, install_media_tools, write_master
from tests.owned_database import OwnedTestDatabase
from tests.rows import must
from tests.sqlite_helpers import sqlite_error
from tests.track_editor_fixtures import _add_track, _db

INTENTS = ["relocate", "convert"]


def _other_audio(path: Path) -> bytes:
    """A test master at ``path`` whose audio is not the track's (aac at 192 kbps, an
    audio ID neither the flac source, its converted output nor an edit's master
    carries). Startup settles every row: a file at the destination that is
    audio of its own becomes a track; a file ffprobe refuses is removed when
    the track's file hashed."""
    write_master(path, "aac_192", title="B", artist="Other")
    return path.read_bytes()


def _world(tmp_path: Path) -> tuple[OwnedTestDatabase, Path, Path, Path, Track]:
    db = _db(tmp_path)
    root = tmp_path / "owner"
    root.mkdir()
    staging = tmp_path / ".staging"
    staging.mkdir()
    old = root / "old.flac"
    old.write_bytes(b"old master")
    track = _add_track(db, old, "T", "Art")  # the database never moved to new_path
    return db, root, staging, old, track


def _finisher_passes(
    db: OwnedTestDatabase, tmp_path: Path, caplog: pytest.LogCaptureFixture, passes: int = 3
) -> tuple[list[int], list[logging.LogRecord]]:
    caplog.set_level("WARNING", logger="app.services.track_editor")
    reported = set()
    finished = [
        finish_kept_journal_rows(db, tmp_path, TrackLocks(), reported=reported)
        for _ in range(passes)
    ]
    warnings = [r for r in caplog.records if "journal finish failed" in r.getMessage()]
    return finished, warnings


# --- another track's master at new_path --------------------------------------------------------


@pytest.mark.parametrize("intent", INTENTS)
def test_startup_keeps_another_tracks_master_at_new_path(tmp_path: Path, intent: str) -> None:
    db, root, staging, old, track = _world(tmp_path)
    new = root / "song.m4a"
    new.write_bytes(b"another track's master")
    _add_track(db, new, "Other", "Art")
    db.insert_journal_entry(intent, track.uuid_id, str(old), str(new), str(staging / "gone.m4a"))

    reconcile_journal(db, tmp_path)

    assert new.read_bytes() == b"another track's master"
    assert old.read_bytes() == b"old master"
    # Another track's master is never touched and the row goes.
    assert db.list_journal_entries() == []


@pytest.mark.parametrize("intent", INTENTS)
def test_the_idle_finisher_keeps_another_tracks_master_and_logs_once(
    tmp_path: Path, intent: str, caplog: pytest.LogCaptureFixture
) -> None:
    db, root, staging, old, track = _world(tmp_path)
    new = root / "song.m4a"
    new.write_bytes(b"another track's master")
    _add_track(db, new, "Other", "Art")
    db.insert_journal_entry(intent, track.uuid_id, str(old), str(new), str(staging / "gone.m4a"))

    finished, warnings = _finisher_passes(db, tmp_path, caplog)

    assert finished == [0, 0, 0]
    assert new.read_bytes() == b"another track's master"
    assert old.read_bytes() == b"old master"
    assert [e["intent"] for e in db.list_journal_entries()] == [intent]
    assert len(warnings) == 1


# --- the staged temp is still there: the move never happened -----------------------------------


@pytest.mark.parametrize("intent", INTENTS)
def test_a_present_temp_means_the_move_never_happened_so_new_path_is_left(
    tmp_path: Path, intent: str
) -> None:
    db, root, staging, old, track = _world(tmp_path)
    new = root / "song.m4a"
    new.write_bytes(b"a file that is not a track")
    temp = staging / f"{track.uuid_id}.7.tagged.m4a"
    temp.write_bytes(b"staged copy")
    db.insert_journal_entry(intent, track.uuid_id, str(old), str(new), str(temp))

    reconcile_journal(db, tmp_path)

    assert new.read_bytes() == b"a file that is not a track"
    assert old.read_bytes() == b"old master"
    assert not temp.exists()
    assert db.list_journal_entries() == []


# --- nothing recorded to show ownership ----------------------------------------------------------


@pytest.mark.parametrize("intent", INTENTS)
def test_a_row_without_a_recorded_temp_leaves_a_file_nothing_can_read_and_the_row_goes(
    tmp_path: Path, intent: str, caplog: pytest.LogCaptureFixture
) -> None:
    """M4: with no recorded temp the file at new_path goes to the content rule;
    here neither it nor the track's own file is audio, so nothing proves
    anything: the file stays, the row goes."""
    db, root, _staging, old, track = _world(tmp_path)
    new = root / "song.m4a"
    new.write_bytes(b"a file that is not a track")
    db.insert_journal_entry(intent, track.uuid_id, str(old), str(new), None)

    reconcile_journal(db, tmp_path)
    finished, warnings = _finisher_passes(db, tmp_path, caplog)

    assert finished == [0, 0, 0] and warnings == []
    assert new.read_bytes() == b"a file that is not a track"
    assert old.read_bytes() == b"old master"
    assert db.list_journal_entries() == []


# --- the row's own copy is still removed -------------------------------------------------------


@pytest.mark.parametrize("intent", INTENTS)
def test_the_rows_own_copy_is_removed_when_its_temp_was_consumed(
    tmp_path: Path, intent: str
) -> None:
    """Crash between the move and the commit: the temp became new_path, nothing else
    names that path, so the uncommitted copy is the row's own and is removed."""
    db, root, staging, old, track = _world(tmp_path)
    new = root / "Sub" / "song.m4a"
    new.parent.mkdir()
    new.write_bytes(b"the row's own converted copy")
    db.insert_journal_entry(intent, track.uuid_id, str(old), str(new), str(staging / "moved.m4a"))

    reconcile_journal(db, tmp_path)

    assert not new.exists() and not new.parent.exists()
    assert old.read_bytes() == b"old master"
    assert db.list_journal_entries() == []


# --- the writers: a kept row keeps the evidence that its move did not happen ------------------
#
# Two faults at once: a file appears at the conversion's destination while it
# transcodes (an import, another track's move), so the move is refused; and the
# journal row's delete then hits a locked database, so the row is kept. Neither
# the idle finisher nor startup recovery may delete that file.


def _locked_once(monkeypatch: pytest.MonkeyPatch, db: OwnedTestDatabase) -> None:

    real = db.delete_journal_entry
    calls = []

    def flaky(*args: object, **kwargs: object) -> None:
        calls.append(args)
        if len(calls) == 1:
            raise sqlite_error("database is locked")
        return real(*args, **kwargs)

    monkeypatch.setattr(db, "delete_journal_entry", flaky)


def _recover_both_ways(
    db: OwnedTestDatabase, tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> list[int]:
    """The idle worker's finisher (a few passes), then a restart's recovery."""
    finished, _ = _finisher_passes(db, tmp_path, caplog)
    reconcile_journal(db, tmp_path)
    return finished


@pytest.fixture
def media_tools() -> Iterator[pytest.MonkeyPatch]:
    """The media tool stand-ins, kept in place across a test's own ``monkeypatch.undo()``."""
    patch = pytest.MonkeyPatch()
    yield patch
    patch.undo()


def _conversion_world(
    tmp_path: Path, tools: pytest.MonkeyPatch
) -> tuple[OwnedTestDatabase, ConversionOrchestrator, _FakeCoordinator, Track, Path, int]:
    """A flac track converting to aac 192 on the tool stand-ins: like a lossless
    target, it relocates ``.flac`` to ``.m4a``."""
    db, orch, coordinator = conv._make_orchestrator(tmp_path)
    install_conversion_tools(tools, orch)
    source = conv._root(tmp_path) / "song.flac"
    write_master(source, "flac")
    track = conv._add_track(db, source, codec="flac")
    job_id = orch.enqueue(conv._lib(orch), track.uuid_id, "aac", 192, track.revision)
    return db, orch, coordinator, track, source, job_id


def test_a_conversion_whose_move_was_refused_never_costs_the_file_at_its_destination(
    tmp_path: Path,
    media_tools: pytest.MonkeyPatch,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
) -> None:
    db, orch, coordinator, track, source, job_id = _conversion_world(tmp_path, media_tools)
    dest = source.with_suffix(".m4a")
    real = orch.compute_identity

    def foreign_file_appears(
        path: str | Path, codec_hint: str | None, **kwargs: object
    ) -> AudioIdentity:
        if ".tagged." in Path(path).name and not dest.exists():
            _other_audio(dest)
        return real(path, codec_hint, **kwargs)

    orch.compute_identity = foreign_file_appears
    _locked_once(monkeypatch, db)
    original = source.read_bytes()

    conv._run_submitted(coordinator)
    monkeypatch.undo()

    assert must(db.get_conversion_job(job_id))["status"] == "failed"
    assert [e["intent"] for e in db.list_journal_entries()] == ["convert"]  # the kept row
    foreign = dest.read_bytes()
    _recover_both_ways(db, tmp_path, caplog)

    assert dest.read_bytes() == foreign  # other audio: kept, now a track of its own
    assert db.track_path_in_use(str(dest), owner_id=ANY_OWNER, exclude_uuid=track.uuid_id)
    assert source.read_bytes() == original
    assert db.list_journal_entries() == []
    assert conv._staging_files(tmp_path) == []


def test_a_conversion_whose_commit_failed_never_costs_a_file_that_appears_later(
    tmp_path: Path,
    media_tools: pytest.MonkeyPatch,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
) -> None:
    """The commit fails, the in-process revert takes its copy back, the row's delete
    fails: a file that later lands at the destination is not the row's."""

    db, _orch, coordinator, track, source, job_id = _conversion_world(tmp_path, media_tools)
    dest = source.with_suffix(".m4a")

    def commit_fails(*args: object, **kwargs: object) -> NoReturn:
        raise sqlite_error("database is locked")

    monkeypatch.setattr(db, "complete_conversion_job", commit_fails)
    _locked_once(monkeypatch, db)
    original = source.read_bytes()

    conv._run_submitted(coordinator)
    monkeypatch.undo()

    assert must(db.get_conversion_job(job_id))["status"] == "failed"
    assert [e["intent"] for e in db.list_journal_entries()] == ["convert"]
    assert not dest.exists()
    foreign = _other_audio(dest)
    _recover_both_ways(db, tmp_path, caplog)

    assert dest.read_bytes() == foreign  # other audio: kept, now a track of its own
    assert db.track_path_in_use(str(dest), owner_id=ANY_OWNER, exclude_uuid=track.uuid_id)
    assert source.read_bytes() == original
    assert db.list_journal_entries() == []
    assert conv._staging_files(tmp_path) == []


def test_a_master_edit_whose_commit_failed_never_costs_a_file_that_appears_later(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    media_tools: pytest.MonkeyPatch,
) -> None:
    """The same for a tag edit that relocates the master."""
    import sqlite3

    from app.models.write_mode import WriteMode
    from tests.identity_editor_fixtures import _editor, _world
    from tests.track_editor_fixtures import _lib

    install_media_tools(media_tools)
    library, audio, db, track, _before = _world(
        tmp_path,
        write_audio=lambda path, title, artist: write_master(
            path, "aac_edit_source", title=title, artist=artist
        ),
    )
    dest = library / "owner" / "New" / audio.name

    def commit_fails(*args: object, **kwargs: object) -> NoReturn:
        raise sqlite_error("database is locked")

    monkeypatch.setattr(db, "apply_track_metadata_edit", commit_fails)
    _locked_once(monkeypatch, db)
    original = audio.read_bytes()

    with pytest.raises(sqlite3.OperationalError):
        _editor(library).apply_edit(
            _lib(db), track.uuid_id, {"artist": "New"}, track.revision, WriteMode.db_and_master
        )
    monkeypatch.undo()

    assert [e["intent"] for e in db.list_journal_entries()] == ["relocate"]
    assert not dest.exists()
    foreign = _other_audio(dest)
    _recover_both_ways(db, library, caplog)

    assert dest.read_bytes() == foreign  # other audio: kept, now a track of its own
    assert db.track_path_in_use(str(dest), owner_id=ANY_OWNER, exclude_uuid=track.uuid_id)
    assert audio.read_bytes() == original
    assert db.list_journal_entries() == []
    assert not any((library / ".staging").iterdir())


@pytest.mark.parametrize("recovery", ["finisher", "startup"])
def test_a_later_edit_of_the_same_track_never_consumes_a_kept_rows_temp(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    recovery: str,
    media_tools: pytest.MonkeyPatch,
) -> None:
    """Edit 1's move is refused (a file that is not a track sits at its destination)
    and its row is kept; the user retries with other metadata and it succeeds. The
    retry first finishes edit 1's row (its temp shows the move never happened, so
    the file at the destination is left alone), then stages its own temp."""
    import sqlite3

    from app.models.write_mode import WriteMode
    from tests.identity_editor_fixtures import _editor, _world
    from tests.track_editor_fixtures import _lib

    install_media_tools(media_tools)
    library, audio, db, track, _before = _world(
        tmp_path,
        write_audio=lambda path, title, artist: write_master(
            path, "aac_edit_source", title=title, artist=artist
        ),
    )
    blocked = library / "owner" / "New" / audio.name
    blocked.parent.mkdir(parents=True)
    blocked.write_bytes(b"a file that is not a track")
    _locked_once(monkeypatch, db)

    with pytest.raises(sqlite3.OperationalError):
        _editor(library).apply_edit(
            _lib(db), track.uuid_id, {"artist": "New"}, track.revision, WriteMode.db_and_master
        )
    monkeypatch.undo()
    assert [e["intent"] for e in db.list_journal_entries()] == ["relocate"]

    _editor(library).apply_edit(
        _lib(db), track.uuid_id, {"artist": "Other"}, track.revision, WriteMode.db_and_master
    )
    moved = library / "owner" / "Other" / audio.name
    assert db.get_track_file_path(track.uuid_id) == str(moved)

    if recovery == "finisher":
        _finisher_passes(db, library, caplog)
    reconcile_journal(db, library)

    assert blocked.read_bytes() == b"a file that is not a track"
    assert moved.exists()
    assert db.list_journal_entries() == []


def test_the_startup_sweep_removes_an_edit_temp_no_journal_row_owns(tmp_path: Path) -> None:
    """Edit temps are named per operation, so one left by a crash before its
    journal row existed is swept at startup like a conversion temp; one a kept
    row owns stays."""
    from app.services.conversion import reconcile_conversion_jobs

    db, root, staging, old, track = _world(tmp_path)
    leaked = staging / f"{track.uuid_id}.0a1b2c.edit.m4a"  # the editor's per-operation name
    owned = staging / f"{track.uuid_id}.3d4e5f.edit.m4a"
    leaked.write_bytes(b"leaked")
    owned.write_bytes(b"owned")
    db.insert_journal_entry("relocate", track.uuid_id, str(old), str(root / "x.m4a"), str(owned))

    reconcile_conversion_jobs(db, staging)

    assert not leaked.exists()
    assert owned.read_bytes() == b"owned"


# --- a master named with another letter case is still a track's master ---------------------------


@pytest.mark.parametrize("intent", INTENTS)
def test_a_new_path_that_differs_from_a_tracks_master_only_in_case_is_never_touched(
    tmp_path: Path, intent: str
) -> None:
    """On a case-insensitive filesystem (macOS) ``art/song.m4a`` is the same file as
    ``Art/song.m4a``. Recovery treats a case-only difference as the same path."""
    db, root, staging, old, track = _world(tmp_path)
    master = root / "Art" / "song.m4a"
    master.parent.mkdir()
    master.write_bytes(b"another track's master")
    _add_track(db, master, "Other", "Art")
    variant = root / "art" / "song.m4a"
    if not variant.exists():  # case-sensitive filesystem: a separate file of the same name
        variant.parent.mkdir()
        variant.write_bytes(b"another track's master")
    db.insert_journal_entry(
        intent, track.uuid_id, str(old), str(variant), str(staging / "gone.m4a")
    )

    reconcile_journal(db, tmp_path)

    assert master.read_bytes() == b"another track's master"
    assert variant.read_bytes() == b"another track's master"
    # A claimed path is never touched; the row goes.
    assert db.list_journal_entries() == []


# --- the finish branch: a file at old_path that is another track's master ------------------------


@pytest.mark.parametrize("intent", INTENTS)
@pytest.mark.parametrize("recovery", ["finisher", "startup"])
def test_finishing_a_committed_row_keeps_another_tracks_master_at_old_path(
    tmp_path: Path, intent: str, recovery: str, caplog: pytest.LogCaptureFixture
) -> None:
    """The move committed and the old master was removed, but the row's delete failed.
    Another track has since landed at the old path; finishing the row must not delete it."""
    db = _db(tmp_path)
    root = tmp_path / "owner"
    root.mkdir()
    (tmp_path / ".staging").mkdir()
    old = root / "song.flac"
    new = root / "song.m4a"
    new.write_bytes(b"the moved master")
    track = _add_track(db, new, "T", "Art")  # the database moved to new_path
    old.write_bytes(b"a later track's master")
    _add_track(db, old, "Later", "Art")
    db.insert_journal_entry(
        intent, track.uuid_id, str(old), str(new), str(tmp_path / ".staging" / "moved.m4a")
    )

    if recovery == "finisher":
        _finisher_passes(db, tmp_path, caplog)
    reconcile_journal(db, tmp_path)

    assert old.read_bytes() == b"a later track's master"
    assert new.read_bytes() == b"the moved master"
    assert db.list_journal_entries() == []


# --- a case-only move of the track itself ---------------------------------------------------------


def _case_world(tmp_path: Path, *, db_at: str) -> tuple[OwnedTestDatabase, Path, Path, Track]:
    """A track moved between ``Art/song.m4a`` and ``art/song.m4a`` (a case-only
    rename). On a case-insensitive filesystem both names are one file."""
    db = _db(tmp_path)
    root = tmp_path / "owner"
    (tmp_path / ".staging").mkdir()
    upper, lower = root / "Art" / "song.m4a", root / "art" / "song.m4a"
    upper.parent.mkdir(parents=True)
    upper.write_bytes(b"the master")
    if not lower.exists():  # case-sensitive: the other spelling is a separate copy
        lower.parent.mkdir()
        lower.write_bytes(b"the master")
    track = _add_track(db, upper if db_at == "upper" else lower, "T", "Art")
    return db, upper, lower, track


@pytest.mark.parametrize("intent", INTENTS)
def test_reverting_a_case_only_move_of_the_track_itself_keeps_its_master(
    tmp_path: Path, intent: str
) -> None:
    db, upper, lower, track = _case_world(tmp_path, db_at="upper")
    db.insert_journal_entry(
        intent, track.uuid_id, str(upper), str(lower), str(tmp_path / ".staging" / "moved.m4a")
    )

    reconcile_journal(db, tmp_path)

    assert upper.read_bytes() == b"the master"
    assert not lower.exists() or lower.samefile(upper)  # the copy goes; the master never
    assert db.list_journal_entries() == []


@pytest.mark.parametrize("intent", INTENTS)
def test_finishing_a_case_only_move_of_the_track_itself_keeps_its_master(
    tmp_path: Path, intent: str
) -> None:
    db, upper, lower, track = _case_world(tmp_path, db_at="lower")
    db.insert_journal_entry(
        intent, track.uuid_id, str(upper), str(lower), str(tmp_path / ".staging" / "moved.m4a")
    )

    reconcile_journal(db, tmp_path)

    assert lower.read_bytes() == b"the master"
    assert not upper.exists() or upper.samefile(lower)  # the old name goes; the master never
    assert db.list_journal_entries() == []


# --- an in-place row replays only while the track is still at its path --------------------------


@pytest.mark.parametrize("intent", ["inplace", "convert"])
@pytest.mark.parametrize("at_old_path", ["another track", "nothing"])
def test_an_in_place_row_never_replays_after_the_track_moved(
    tmp_path: Path, caplog: pytest.LogCaptureFixture, intent: str, at_old_path: str
) -> None:
    """A kept in-place row (edit or same-path conversion) whose temp is still staged
    is replayed onto ``old_path`` only while the track's master is still that path.
    Once the track has moved, whatever is at ``old_path`` is not the row's to
    overwrite: nothing is written, the row's own temp and the row are cleared, and
    a warning is logged."""
    caplog.set_level("WARNING", logger="app.services.track_editor")
    db = _db(tmp_path)
    root = tmp_path / "owner"
    (root / "Other").mkdir(parents=True)
    staging = tmp_path / ".staging"
    staging.mkdir()
    moved = root / "Other" / "song.m4a"
    moved.write_bytes(b"the track's current master")
    track = _add_track(db, moved, "T", "Other")
    old = root / "song.m4a"
    if at_old_path == "another track":
        old.write_bytes(b"track B master")
        _add_track(db, old, "B", "Art")
    temp = staging / f"{track.uuid_id}.0a1b.edit.m4a"
    temp.write_bytes(b"stale bytes of an earlier operation")
    db.insert_journal_entry(intent, track.uuid_id, str(old), None, str(temp))

    reconcile_journal(db, tmp_path)

    if at_old_path == "another track":
        assert old.read_bytes() == b"track B master"
    else:
        assert not old.exists()
    assert moved.read_bytes() == b"the track's current master"
    assert not temp.exists()
    assert db.list_journal_entries() == []
    assert any(r.levelname == "WARNING" for r in caplog.records)


# --- another track's master at a Unicode variant of the row's path ------------------------

UNICODE_VARIANTS = [
    ("Élan", "élan"),  # non-ASCII case: SQLite's NOCASE folds ASCII only
    ("Café", "Café"),  # NFC vs NFD: APFS ignores the difference
]


def _variant_master(db: OwnedTestDatabase, root: Path, spelling: str) -> Path:
    b = root / spelling / "song.m4a"
    b.parent.mkdir(parents=True, exist_ok=True)
    b.write_bytes(b"track B master")
    _add_track(db, b, "B", spelling)
    return b


@pytest.mark.parametrize("row_spelling,other_spelling", UNICODE_VARIANTS)
@pytest.mark.parametrize("intent", INTENTS)
@pytest.mark.parametrize("recovery", ["finisher", "startup"])
def test_finishing_a_row_keeps_a_master_at_a_unicode_variant_of_old_path(
    tmp_path: Path,
    caplog: pytest.LogCaptureFixture,
    row_spelling: str,
    other_spelling: str,
    intent: str,
    recovery: str,
) -> None:
    db = _db(tmp_path)
    root = tmp_path / "owner"
    (root / "Other").mkdir(parents=True)
    (tmp_path / ".staging").mkdir()
    new = root / "Other" / "song.m4a"
    new.write_bytes(b"the moved master")
    track = _add_track(db, new, "T", "Other")  # the move committed
    b = _variant_master(db, root, other_spelling)
    old = root / row_spelling / "song.m4a"
    db.insert_journal_entry(
        intent, track.uuid_id, str(old), str(new), str(tmp_path / ".staging" / "moved.m4a")
    )

    if recovery == "finisher":
        _finisher_passes(db, tmp_path, caplog)
    reconcile_journal(db, tmp_path)

    assert b.read_bytes() == b"track B master"
    assert new.read_bytes() == b"the moved master"


@pytest.mark.parametrize("row_spelling,other_spelling", UNICODE_VARIANTS)
@pytest.mark.parametrize("intent", INTENTS)
@pytest.mark.parametrize("recovery", ["finisher", "startup"])
def test_reverting_a_row_keeps_a_master_at_a_unicode_variant_of_new_path(
    tmp_path: Path,
    caplog: pytest.LogCaptureFixture,
    row_spelling: str,
    other_spelling: str,
    intent: str,
    recovery: str,
) -> None:
    db, root, staging, old, track = _world(tmp_path)  # the database never moved
    b = _variant_master(db, root, other_spelling)
    new = root / row_spelling / "song.m4a"
    db.insert_journal_entry(intent, track.uuid_id, str(old), str(new), str(staging / "gone.m4a"))

    if recovery == "finisher":
        _finisher_passes(db, tmp_path, caplog)
    reconcile_journal(db, tmp_path)

    assert b.read_bytes() == b"track B master"
    assert old.read_bytes() == b"old master"
    # Startup leaves the claimed path alone and drops the row.
    assert db.list_journal_entries() == []


@pytest.mark.parametrize("first_artist,other_spelling", UNICODE_VARIANTS)
def test_a_kept_committed_edit_row_never_deletes_a_master_at_a_unicode_variant(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    first_artist: str,
    other_spelling: str,
    media_tools: pytest.MonkeyPatch,
) -> None:
    """A is edited to ``first_artist``, then edited again; that second move
    commits but its row's delete hits a locked database. Track B lands at
    another spelling of A's first folder; the finisher finishes the row."""
    from app.models.write_mode import WriteMode
    from tests.identity_editor_fixtures import _editor
    from tests.identity_editor_fixtures import _world as _editor_world
    from tests.track_editor_fixtures import _lib

    install_media_tools(media_tools)
    library, _audio, db, track, _before = _editor_world(
        tmp_path,
        write_audio=lambda path, title, artist: write_master(
            path, "aac_edit_source", title=title, artist=artist
        ),
    )
    _editor(library).apply_edit(
        _lib(db), track.uuid_id, {"artist": first_artist}, track.revision, WriteMode.db_and_master
    )
    first = Path(must(db.get_track_file_path(track.uuid_id)))
    rev = must(db.get_track_by_uuid(track.uuid_id)).revision
    _locked_once(monkeypatch, db)
    _editor(library).apply_edit(
        _lib(db), track.uuid_id, {"artist": "Other"}, rev, WriteMode.db_and_master
    )
    monkeypatch.undo()
    assert [e["old_path"] for e in db.list_journal_entries()] == [str(first)]
    assert not first.exists()
    b = _variant_master(db, library / "owner", other_spelling)

    _recover_both_ways(db, library, caplog)

    assert b.read_bytes() == b"track B master"
    assert db.list_journal_entries() == []


# --- a refused same-file conversion whose job could not be failed and whose staged copy is gone --


def _the_original_reads_as_aac(path: str | Path) -> AudioReading:
    """The reading start-up recovery makes of the original on disk (no ffprobe)."""
    meta = TrackMetaData(
        codec="aac",
        bitrate_kbps=128.0,
        sample_rate_hz=44100,
        channels=2,
        duration=1.0,
        title="T",
        artist="Art",
    )
    return AudioReading(PROBE_OK, meta, None)


def _converted_columns_over_the_original(
    tmp_path: Path, recorded_size: int | str | None
) -> tuple[OwnedTestDatabase, Path, Track]:
    """A same-file conversion committed (job done, converted columns, its row),
    then its swap was refused; the undo could not run (the staged copy is gone)
    and the job could not be marked failed either. The file on disk is still
    the original."""
    db = _db(tmp_path)
    root = tmp_path / "owner"
    root.mkdir()
    staging = tmp_path / ".staging"
    staging.mkdir()
    master = root / "song.m4a"
    master.write_bytes(b"the original aac master")
    track = _add_track(db, master, "T", "Art")  # aac, 128 kbps: the original
    job_id = db.insert_conversion_job(
        track.uuid_id, "alac", "m4a", None, base_revision=track.revision
    )
    assert db.mark_conversion_job_running(job_id)
    temp = staging / f"{track.uuid_id}.{job_id}.tagged.m4a"  # never there: lost before the swap
    size = master.stat().st_size if recorded_size == "the file's" else recorded_size
    db.complete_conversion_job(
        job_id,
        track.uuid_id,
        result=ConversionResult(
            AudioColumns("alac", 900.0, 48000, 2), inplace_journal=(str(master), str(temp))
        ),
        file_size=size,
    )
    assert must(db.get_conversion_job(job_id))["status"] == "done"
    return db, master, track


def _columns(db: OwnedTestDatabase, track: Track) -> tuple[str | None, float | None, int | None]:
    meta = must(db.get_track_by_uuid(track.uuid_id)).metadata
    return (meta.codec, meta.bitrate_kbps, meta.sample_rate_hz)


@pytest.mark.parametrize("recorded_size", [None, 1], ids=["unknown size", "another size"])
def test_the_idle_finisher_leaves_converted_columns_it_cannot_prove_to_the_next_start(
    tmp_path: Path, caplog: pytest.LogCaptureFixture, recorded_size: int | None
) -> None:
    db, master, track = _converted_columns_over_the_original(tmp_path, recorded_size)
    caplog.set_level("WARNING", logger="uvicorn.error")

    finished, _ = _finisher_passes(db, tmp_path, caplog)

    assert finished == [0, 0, 0]
    assert [e["intent"] for e in db.list_journal_entries()] == ["convert"]
    assert _columns(db, track) == ("alac", 900.0, 48000)  # untouched by the pass
    kept = [r for r in caplog.records if r.name == "uvicorn.error" and r.getMessage() == _KEPT_LINE]
    assert len(kept) == 1

    _the_start_puts_the_catalog_on_the_original(db, master, track, tmp_path)


_KEPT_LINE = (
    "a conversion's unfinished record for one track is kept: the track cannot be "
    "edited or converted until the server is next started, and the start settles it "
    "when it can read the file"
)


def _the_start_puts_the_catalog_on_the_original(
    db: OwnedTestDatabase, master: Path, track: Track, tmp_path: Path
) -> None:
    generation = must(db.get_audio_identity(track.uuid_id, owner_id=db.owner_id))["generation"]

    reconcile_journal(db, tmp_path, read_audio=_the_original_reads_as_aac)

    assert master.read_bytes() == b"the original aac master"
    assert _columns(db, track) == ("aac", 128.0, 44100)
    assert (
        must(db.get_track_file(track.uuid_id, owner_id=db.owner_id)).size == master.stat().st_size
    )
    identity = must(db.get_audio_identity(track.uuid_id, owner_id=db.owner_id))
    assert identity["generation"] > generation and identity["exact_state"] == "pending"
    assert db.list_journal_entries() == []


def _owner_library(db: OwnedTestDatabase, tmp_path: Path) -> Library:
    from app.library import Library

    return Library(db, db.owner_id, root=tmp_path / "owner")


def _a_tag_edit(
    db: OwnedTestDatabase, track: Track, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> Exception:
    from app.models.write_mode import WriteMode
    from app.services import track_editor

    def no_tool_runs(*args: object, **kwargs: object) -> NoReturn:
        raise AssertionError("the edit went past the kept row")

    monkeypatch.setattr(track_editor, "write_metadata_tags", no_tool_runs)
    editor = track_editor.TrackEditor(tmp_path, tmp_path / ".staging")
    revision = must(db.get_track_by_uuid(track.uuid_id)).revision
    with pytest.raises(Exception) as raised, bare_file_errors():
        editor.apply_edit(
            _owner_library(db, tmp_path),
            track.uuid_id,
            {"title": "New"},
            revision,
            WriteMode.db_and_master,
        )
    return raised.value


class _NoArt:
    def release_if_unreferenced(self, cover_art_id: int, /) -> bool:
        return False


class _NoCache:
    def remove_all_for_uuid(self, uuid_id: str, /) -> None:
        return None


def _a_conversion_start(
    db: OwnedTestDatabase, track: Track, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> Exception:
    orchestrator = ConversionOrchestrator(
        database=db,
        music_library_dir=tmp_path,
        staging_dir=tmp_path / ".staging",
        cover_art_dir=tmp_path / "cover_art",
        track_locks=TrackLocks(),
        encoder_coordinator=conv._FakeCoordinator(),
        cache=EncodedCache(EncodedCacheContext(cache_dir=tmp_path / "cache", max_size_bytes=10**9)),
        default_cache=None,
        available_encoders=frozenset({"aac", "alac", "flac"}),
        storage_ledger=StorageLedger(
            db, path=tmp_path, floor_bytes=0, boot_id="test-boot", default_limit_bytes=None
        ),
    )
    revision = must(db.get_track_by_uuid(track.uuid_id)).revision
    with pytest.raises(Exception) as raised:
        orchestrator.enqueue(_owner_library(db, tmp_path), track.uuid_id, "flac", None, revision)
    return raised.value


def _a_deletion(
    db: OwnedTestDatabase, track: Track, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> dict:
    executor = DeletionExecutor(
        db,
        music_library_dir=tmp_path,
        track_locks=TrackLocks(),
        cover_art=_NoArt(),
        cache=_NoCache(),
        default_cache=None,
        boot_id="test-boot",
    )
    return executor._read_target(track.uuid_id, db.owner_id)


def _answered_as_refused(path: str, answer: Exception | dict) -> None:
    from app.services.conversion import PendingRecovery
    from app.services.track_editor import MasterWriteError

    if path == "a tag edit":
        assert type(answer) is MasterWriteError
        assert str(answer) == "an earlier file operation on this track could not be finished"
    elif path == "a conversion start":
        assert type(answer) is PendingRecovery and answer.message is None
    else:
        assert isinstance(answer, dict)
        assert answer["state"] == "live" and answer["busy"] is True


_ON_DEMAND = {
    "a tag edit": _a_tag_edit,
    "a conversion start": _a_conversion_start,
    "a deletion": _a_deletion,
}


@pytest.mark.parametrize("recorded_size", [None, 1], ids=["unknown size", "another size"])
@pytest.mark.parametrize("path", list(_ON_DEMAND))
def test_no_path_settles_converted_columns_it_cannot_prove_before_the_next_start(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, recorded_size: int | None, path: str
) -> None:
    db, master, track = _converted_columns_over_the_original(tmp_path, recorded_size)

    answer = _ON_DEMAND[path](db, track, tmp_path, monkeypatch)

    assert [e["intent"] for e in db.list_journal_entries()] == ["convert"]
    assert _columns(db, track) == ("alac", 900.0, 48000)
    _answered_as_refused(path, answer)
    monkeypatch.undo()

    _the_start_puts_the_catalog_on_the_original(db, master, track, tmp_path)


def test_a_track_whose_kept_row_matches_its_file_is_settled_on_demand(tmp_path: Path) -> None:
    from app.services.journal_recovery import finish_track_journal_rows

    db, master, track = _converted_columns_over_the_original(tmp_path, "the file's")

    finish_track_journal_rows(_owner_library(db, tmp_path), track.uuid_id, tmp_path, None, None)

    assert db.list_journal_entries() == []
    assert master.read_bytes() == b"the original aac master"


def test_the_idle_finisher_settles_a_conversion_row_whose_track_is_gone(
    tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    db, master, track = _converted_columns_over_the_original(tmp_path, 1)
    with db._connection(commit=True) as conn:
        db._delete_track_in(conn, track.uuid_id, owner_id=db.owner_id)

    finished, warnings = _finisher_passes(db, tmp_path, caplog, passes=1)

    assert finished == [1] and warnings == []
    assert db.list_journal_entries() == []
    assert master.read_bytes() == b"the original aac master"


def _counted_track_reads(
    db: OwnedTestDatabase, monkeypatch: pytest.MonkeyPatch
) -> list[tuple[object, ...]]:
    """Every read of a track's file row (``get_track_file_path`` reads through it)."""
    reads = []
    real = db.get_track_file
    monkeypatch.setattr(db, "get_track_file", lambda *a, **k: reads.append(a) or real(*a, **k))
    return reads


def test_the_idle_check_of_a_kept_conversion_row_is_one_lstat_and_one_track_read(
    tmp_path: Path, caplog: pytest.LogCaptureFixture, monkeypatch: pytest.MonkeyPatch
) -> None:
    import os
    import types

    from app.services import journal_recovery

    db, master, _track = _converted_columns_over_the_original(tmp_path, 1)
    lstats = []
    counting_os = types.SimpleNamespace(**vars(os))
    counting_os.lstat = lambda path, *a, **k: lstats.append(str(path)) or os.lstat(path, *a, **k)
    monkeypatch.setattr(journal_recovery, "os", counting_os)
    track_reads = _counted_track_reads(db, monkeypatch)

    finished, _ = _finisher_passes(db, tmp_path, caplog)

    assert finished == [0, 0, 0]
    assert lstats == [str(master)] * 3
    assert len(track_reads) == 3


def test_the_idle_check_of_a_conversion_row_whose_track_is_gone_is_one_track_read(
    tmp_path: Path, caplog: pytest.LogCaptureFixture, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, _master, track = _converted_columns_over_the_original(tmp_path, 1)
    with db._connection(commit=True) as conn:
        db._delete_track_in(conn, track.uuid_id, owner_id=db.owner_id)
    track_reads = _counted_track_reads(db, monkeypatch)

    finished, _ = _finisher_passes(db, tmp_path, caplog, passes=1)

    assert finished == [1]
    assert len(track_reads) == 1


def test_the_idle_finisher_settles_a_conversion_whose_recorded_size_is_the_files(
    tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    db, master, _track = _converted_columns_over_the_original(tmp_path, "the file's")

    finished, warnings = _finisher_passes(db, tmp_path, caplog, passes=1)

    assert finished == [1] and warnings == []
    assert db.list_journal_entries() == []
    assert master.read_bytes() == b"the original aac master"
