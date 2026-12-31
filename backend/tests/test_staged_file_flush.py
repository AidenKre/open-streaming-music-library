"""A staged file's contents reach the disk before they can replace a master.

Recovery accepts a regular file at the database's path as proof that a move
landed, and redoes a pending in-place replace from the staged copy. Both trust
the staged file's *contents*. So every writer that produces a staged copy (tag
edit, conversion) forces its data to stable storage
(``durable_fs.fsync_file``: ``F_FULLFSYNC`` on macOS, ``fsync`` elsewhere)
before the first step that can later make the old copy deletable: the database
commit or the journal row, whichever comes first. A flush that fails fails the
operation: nothing is replaced, the original stays. Recovery's redo flushes the
staged copy before the replace, and only replays a staged copy that is a
regular file.
"""

import errno
import fcntl
import os
import sys
from collections.abc import Callable
from pathlib import Path
from typing import NoReturn

import pytest

import tests.conversion_fixtures as conv
from app.core import durable_fs
from app.models.track import Track
from app.models.write_mode import WriteMode
from app.services.track_editor import MasterWriteError, reconcile_journal
from tests import test_journal_settle as settling
from tests.conversion_fixtures import _FakeCoordinator
from tests.identity_editor_fixtures import _editor, _world
from tests.owned_database import OwnedTestDatabase
from tests.rows import must
from tests.track_editor_fixtures import _add_track, _db, _lib
from tests.upload_commit_fixtures import accept, journal, make_commit_worker, ready_item
from tests.upload_validation_fixtures import FakeProbe
from tests.upload_zip_fixtures import Entry, stage_zip, zip_worker

# The modules that flush a staged copy: the two writers, and the recovery that
# replays one (``journal_recovery.replay_staged_copy``).
_WRITERS = (
    "app.services.track_editor",
    "app.services.conversion",
    "app.services.journal_recovery",
)


def _spy(
    monkeypatch: pytest.MonkeyPatch, probe: Callable[[], object], fail: bool = False
) -> list[tuple[Path, object]]:
    calls = []

    def fake(path: Path) -> None:
        calls.append((Path(path), probe()))
        if fail:
            raise OSError(errno.EIO, "flush failed")

    patched = 0
    for name in _WRITERS:
        module = sys.modules[name]
        if hasattr(module, "fsync_file"):
            monkeypatch.setattr(module, "fsync_file", fake)
            patched += 1
    assert patched == len(_WRITERS), "a writer does not use durable_fs.fsync_file"
    return calls


def _staged(library: Path) -> list[Path]:
    staging = library / ".staging"
    return sorted(staging.iterdir()) if staging.is_dir() else []


# --- the helper ----------------------------------------------------------------------------------


def test_the_helper_issues_a_full_flush_on_macos_and_fsync_elsewhere(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    f = tmp_path / "staged.m4a"
    f.write_bytes(b"data")
    seen = []
    monkeypatch.setattr(durable_fs.os, "fsync", lambda fd: seen.append("fsync"))
    if sys.platform == "darwin":
        real = fcntl.fcntl
        monkeypatch.setattr(
            durable_fs.fcntl,
            "fcntl",
            lambda fd, op, *a: seen.append("full") if op == fcntl.F_FULLFSYNC else real(fd, op, *a),
        )
        durable_fs.fsync_file(f)
        assert seen == ["full"]
    else:
        durable_fs.fsync_file(f)
        assert seen == ["fsync"]


@pytest.mark.skipif(sys.platform != "darwin", reason="F_FULLFSYNC exists on macOS only")
def test_a_file_system_without_a_full_flush_falls_back_to_fsync(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    f = tmp_path / "staged.m4a"
    f.write_bytes(b"data")
    seen = []
    monkeypatch.setattr(durable_fs.os, "fsync", lambda fd: seen.append("fsync"))

    def refuse(fd: int, op: int, *a: object) -> NoReturn:
        raise OSError(errno.ENOTSUP, "not supported")

    monkeypatch.setattr(durable_fs.fcntl, "fcntl", refuse)
    durable_fs.fsync_file(f)
    assert seen == ["fsync"]


def test_the_helper_reports_a_file_it_cannot_flush(tmp_path: Path) -> None:
    with pytest.raises(OSError):
        durable_fs.fsync_file(tmp_path / "missing.m4a")


# --- tag edits -----------------------------------------------------------------------------------


@pytest.mark.requires_ffmpeg
@pytest.mark.parametrize(
    "fields", [{"artist": "New"}, {"title": "New"}], ids=["relocate", "in-place"]
)
def test_an_edit_flushes_its_staged_copy_before_the_journal_or_the_commit(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, fields: dict[str, str]
) -> None:
    library, _audio, db, track, _before = _world(tmp_path)
    calls = _spy(
        monkeypatch,
        lambda: (
            len(db.list_journal_entries()),
            must(db.get_track_by_uuid(track.uuid_id)).revision,
        ),
    )

    _editor(library).apply_edit(
        _lib(db), track.uuid_id, fields, track.revision, WriteMode.db_and_master
    )

    [(path, state)] = calls
    assert path.parent == library / ".staging"
    assert state == (0, track.revision)  # nothing journaled, nothing committed yet


@pytest.mark.requires_ffmpeg
@pytest.mark.parametrize(
    "fields", [{"artist": "New"}, {"title": "New"}], ids=["relocate", "in-place"]
)
def test_an_edit_whose_staged_copy_cannot_be_flushed_fails_and_changes_nothing(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, fields: dict[str, str]
) -> None:
    library, audio, db, track, _before = _world(tmp_path)
    original = audio.read_bytes()
    _spy(monkeypatch, lambda: None, fail=True)

    with pytest.raises(MasterWriteError):
        _editor(library).apply_edit(
            _lib(db), track.uuid_id, fields, track.revision, WriteMode.db_and_master
        )

    after = must(db.get_track_by_uuid(track.uuid_id))
    assert after.revision == track.revision and after.metadata.title == "Old"
    assert str(after.file_path) == str(audio) and audio.read_bytes() == original
    assert db.list_journal_entries() == []
    assert _staged(library) == []


# --- conversions ---------------------------------------------------------------------------------


def _conversion(
    tmp_path: Path, codec: str, target: str, bitrate: int
) -> tuple[OwnedTestDatabase, _FakeCoordinator, Track, Path, int]:
    db, orch, coordinator = conv._make_orchestrator(tmp_path)
    source = conv._root(tmp_path) / f"song.{'flac' if codec == 'flac' else 'mp3'}"
    conv._make_audio(source, codec=codec)
    track = conv._add_track(db, source, codec=codec, bitrate_kbps=192.0)
    job_id = orch.enqueue(conv._lib(orch), track.uuid_id, target, bitrate, track.revision)
    return db, coordinator, track, source, job_id


CONVERSIONS = [("flac", "aac", 192), ("mp3", "mp3", 128)]


@pytest.mark.requires_ffmpeg
@pytest.mark.parametrize("codec,target,bitrate", CONVERSIONS, ids=["relocate", "in-place"])
def test_a_conversion_flushes_its_staged_copy_before_the_journal_or_the_commit(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, codec: str, target: str, bitrate: int
) -> None:
    db, coordinator, track, _source, job_id = _conversion(tmp_path, codec, target, bitrate)
    calls = _spy(
        monkeypatch,
        lambda: (
            len(db.list_journal_entries()),
            must(db.get_track_by_uuid(track.uuid_id)).revision,
        ),
    )

    conv._run_submitted(coordinator)

    assert must(db.get_conversion_job(job_id))["status"] == "done"
    [(path, state)] = calls
    assert path.parent == tmp_path / ".staging" and ".tagged." in path.name
    assert state == (0, track.revision)


@pytest.mark.requires_ffmpeg
@pytest.mark.parametrize("codec,target,bitrate", CONVERSIONS, ids=["relocate", "in-place"])
def test_a_conversion_whose_staged_copy_cannot_be_flushed_fails_and_changes_nothing(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, codec: str, target: str, bitrate: int
) -> None:
    db, coordinator, track, source, job_id = _conversion(tmp_path, codec, target, bitrate)
    original = source.read_bytes()
    _spy(monkeypatch, lambda: None, fail=True)

    conv._run_submitted(coordinator)

    assert must(db.get_conversion_job(job_id))["status"] == "failed"
    after = must(db.get_track_by_uuid(track.uuid_id))
    assert after.revision == track.revision and str(after.file_path) == str(source)
    assert source.read_bytes() == original
    assert db.list_journal_entries() == []
    assert conv._staging_files(tmp_path) == []


# --- recovery's redo of an in-place replace -------------------------------------------------------


def _inplace_row(tmp_path: Path, intent: str) -> tuple[OwnedTestDatabase, Path, Path]:
    db = _db(tmp_path)
    (tmp_path / "owner").mkdir()
    target = tmp_path / "owner" / "song.m4a"
    target.write_bytes(b"stale")
    temp = tmp_path / ".staging" / "temp.m4a"
    temp.parent.mkdir()
    temp.write_bytes(b"fresh")
    track = _add_track(db, target, "T", "Art")
    db.insert_journal_entry(intent, track.uuid_id, str(target), None, str(temp))
    return db, target, temp


@pytest.mark.parametrize("intent", ["inplace", "convert"])
def test_recovery_flushes_the_staged_copy_before_replaying_it(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, intent: str
) -> None:
    db, target, temp = _inplace_row(tmp_path, intent)
    calls = _spy(monkeypatch, target.read_bytes)

    reconcile_journal(db, tmp_path)

    assert calls == [(temp, b"stale")]
    assert target.read_bytes() == b"fresh" and db.list_journal_entries() == []


@pytest.mark.parametrize("intent", ["inplace", "convert"])
def test_recovery_never_replays_a_staged_copy_it_cannot_flush(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, intent: str
) -> None:
    db, target, temp = _inplace_row(tmp_path, intent)
    _spy(monkeypatch, lambda: None, fail=True)

    reconcile_journal(db, tmp_path)

    assert target.read_bytes() == b"stale"
    assert temp.read_bytes() == b"fresh"
    assert [e["intent"] for e in db.list_journal_entries()] == [intent]


@pytest.mark.parametrize("intent", ["inplace", "convert"])
def test_recovery_never_replays_a_staged_copy_that_is_not_a_regular_file(
    tmp_path: Path, intent: str
) -> None:
    """A symlink at the staged path would put another file in place (one
    pointing outside staging is already refused by the containment check; this one
    points at another staged file)."""
    db, target, temp = _inplace_row(tmp_path, intent)
    elsewhere = tmp_path / ".staging" / "other.m4a"
    elsewhere.write_bytes(b"another file")
    temp.unlink()
    temp.symlink_to(elsewhere)

    reconcile_journal(db, tmp_path)

    assert target.read_bytes() == b"stale"
    assert elsewhere.read_bytes() == b"another file"
    # The link is never followed or replayed; startup removes the link name
    # itself and the row goes.
    assert not temp.is_symlink() and not temp.exists()
    assert db.list_journal_entries() == []


# --- on disk before the database says so ---------------------------------------------------------

type _Inode = tuple[int, int]
# What had to be flushed, and what already was, both taken as the database was told.
type _Seen = list[tuple[set[_Inode], set[_Inode]]]


def _inode(path: Path | str) -> _Inode:
    found = os.stat(path)
    return found.st_dev, found.st_ino


def _flushes(monkeypatch: pytest.MonkeyPatch) -> set[_Inode]:
    """Every file and folder flushed from here on, by either flush call."""
    flushed: set[_Inode] = set()

    def record(fd: int) -> None:
        found = os.fstat(fd)
        flushed.add((found.st_dev, found.st_ino))

    real_fsync, real_fcntl = os.fsync, fcntl.fcntl

    def fsync(fd: int) -> None:
        record(fd)
        real_fsync(fd)

    def full_flush(fd: int, op: int, *args: int) -> object:
        if op == getattr(fcntl, "F_FULLFSYNC", None):
            record(fd)
        return real_fcntl(fd, op, *args)

    monkeypatch.setattr(os, "fsync", fsync)
    monkeypatch.setattr(fcntl, "fcntl", full_flush)
    return flushed


def _when_told(
    monkeypatch: pytest.MonkeyPatch,
    db: OwnedTestDatabase,
    method: str,
    needed: Callable[[dict], list[Path]],
) -> _Seen:
    flushed = _flushes(monkeypatch)
    seen: _Seen = []
    real = getattr(db, method)

    def told(*args: object, **kwargs: object) -> object:
        seen.append(({_inode(p) for p in needed(kwargs)}, set(flushed)))
        return real(*args, **kwargs)

    monkeypatch.setattr(db, method, told)
    return seen


def _an_uploads_staged_file(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, db: OwnedTestDatabase
) -> _Seen:
    music = tmp_path / "music"
    commit = accept(db, ready_item(db, music / ".uploads"))

    def needed(_told: dict) -> list[Path]:
        work = Path(journal(db, commit)["work_path"])
        return [work, work.parent]

    seen = _when_told(monkeypatch, db, "prepare_upload_commit", needed)
    make_commit_worker(db, music).process_one()
    return seen


def _an_unpacked_file(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, db: OwnedTestDatabase
) -> _Seen:
    root = tmp_path / "music" / ".uploads"
    stage_zip(db, root, tmp_path, [Entry("a.flac", b"A" * 40)])

    def needed(told: dict) -> list[Path]:
        [(_item, source, _size, _digest)] = told["staged"]
        return [Path(source), Path(source).parent]

    seen = _when_told(monkeypatch, db, "finish_upload_expansion", needed)
    zip_worker(db, root, tmp_path, probe=FakeProbe()).process_one()
    return seen


def _a_file_moved_by_an_interrupted_change(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, db: OwnedTestDatabase
) -> _Seen:
    # A relocating edit cut off with only its staged copy on disk: recovery moves it into place.
    folder = tmp_path / "world"  # its own database, beside the fixture's
    folder.mkdir()
    world = settling.world(folder, intent="relocate", db_at="O", t=1)
    seen = _when_told(
        monkeypatch, world.db, "refresh_track_audio_properties", lambda _: [world.paths["O"].parent]
    )
    settling.run(world)
    return seen


@pytest.mark.parametrize(
    "act",
    [_an_uploads_staged_file, _an_unpacked_file, _a_file_moved_by_an_interrupted_change],
)
def test_what_was_written_or_moved_is_flushed_before_the_database_names_it(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    db: OwnedTestDatabase,
    act: Callable[[Path, pytest.MonkeyPatch, OwnedTestDatabase], _Seen],
) -> None:
    [(needed, flushed)] = act(tmp_path, monkeypatch, db)

    assert needed <= flushed
