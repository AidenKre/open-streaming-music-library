"""A moving edit or conversion deletes the old master only after a durable point.

After a tag edit that moves the file, or a conversion that changes its path,
the database commit that points the track at the new file is followed by the
deletion of the old master. A commit at ``synchronous=NORMAL`` in WAL mode is
on disk only after the next checkpoint, so a power cut could keep the deletion
and lose the commit. The writers call ``Database.make_durable()`` first, as the
deletion worker does, and delete the old master only when it answers True.
Every commit is flushed when it returns, so the durable point is a second line
of defence.

When the flush answers False (or raises), the operation has still succeeded and
answers success; the old master and the journal row stay, and the old file's
identity (lstat: device, inode, size, mtime, ctime) is remembered in the
process. A later edit or conversion of the track, or the idle finisher, flushes
again and deletes the old file only while it is still that same file object;
otherwise the row waits for startup. While the flush keeps failing the next
edit or conversion of that track is refused with the existing error. An
in-place conversion takes a best-effort durable point before its destructive
replace.
"""

import errno
import logging
import os
import sqlite3
from collections.abc import Callable, Sequence
from pathlib import Path

import pytest

import tests.conversion_fixtures as conv
from app.models import Track
from app.models.write_mode import WriteMode
from app.services import metadata, track_editor
from app.services.conversion import ConversionOrchestrator, PendingRecovery
from app.services.journal_finisher import JournalFinisher
from app.services.journal_recovery import finish_kept_journal_rows
from app.services.track_editor import (
    MasterWriteError,
    PendingOldMasters,
    TrackEditor,
)
from app.services.track_locks import TrackLocks
from tests.bare_file_errors import bare_file_errors
from tests.conversion_stand_ins import _write_tags, install_conversion_tools, write_master
from tests.identity_editor_fixtures import SpyWakeup, _settle
from tests.owned_database import OwnedTestDatabase
from tests.rows import must
from tests.sqlite_helpers import sqlite_error
from tests.tool_call_capture import bound_to
from tests.track_editor_fixtures import _add_track, _db, _lib

OPERATOR = "uvicorn.error"


def _operator_lines(caplog: pytest.LogCaptureFixture) -> list[str]:
    return [r.getMessage() for r in caplog.records if r.name == OPERATOR]


def _world(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, name: str = "song.m4a"
) -> tuple[Path, Path, OwnedTestDatabase, Track, dict | None]:
    """The edit world of the tag-editor tests on a marker master: the same path,
    catalog values and settled identity, with the tag writer stood in (the
    marker writer the conversion tests use, bound to the real signature)."""
    monkeypatch.setattr(
        track_editor, "write_metadata_tags", bound_to(metadata.write_metadata_tags)(_write_tags)
    )
    library = tmp_path / "music"
    audio = library / "owner" / "Art" / name
    write_master(audio, "aac_edit_source", title="Old", artist="Art")
    db = _db(tmp_path)
    track = _add_track(db, audio, "Old", "Art")
    before = _settle(db, track.uuid_id)
    return library, audio, db, track, before


def _durable(
    monkeypatch: pytest.MonkeyPatch, db: OwnedTestDatabase, answers: Sequence[bool | BaseException]
) -> list[int]:
    """``make_durable`` answers from ``answers`` (True/False or an exception to
    raise), the last one repeating; records each call."""
    calls: list[int] = []

    def fake(*args: object, **kwargs: object) -> bool:
        calls.append(len(calls))
        answer = answers[min(len(calls) - 1, len(answers) - 1)]
        if isinstance(answer, BaseException):
            raise answer
        return answer

    monkeypatch.setattr(db, "make_durable", fake)
    return calls


def _editor(library: Path, pending: PendingOldMasters) -> TrackEditor:
    return TrackEditor(library, library / ".staging", pending_old_masters=pending)


def _move_edit(
    editor: TrackEditor, db: OwnedTestDatabase, track: Track, artist: str = "New"
) -> tuple[int, bool]:
    return editor.apply_edit(
        _lib(db),
        track.uuid_id,
        {"artist": artist},
        must(db.get_track_by_uuid(track.uuid_id)).revision,
        WriteMode.db_and_master,
    )


def _flush_failed_edit(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture | None = None,
) -> tuple[
    Path,
    Path,
    bytes,
    Path,
    OwnedTestDatabase,
    Track,
    PendingOldMasters,
    TrackEditor,
    tuple[int, bool],
]:
    """A relocating edit whose durable point answered False."""
    library, audio, db, track, _ = _world(tmp_path, monkeypatch)
    original = audio.read_bytes()
    pending = PendingOldMasters()
    editor = _editor(library, pending)
    _durable(monkeypatch, db, [False])
    if caplog is not None:
        with caplog.at_level(logging.WARNING, logger=OPERATOR):
            result = _move_edit(editor, db, track)
    else:
        result = _move_edit(editor, db, track)
    dest = library / "owner" / "New" / audio.name
    return library, audio, original, dest, db, track, pending, editor, result


# --- the writers wait for the durable point -------------------------------------------------------


@pytest.mark.parametrize(
    "failure",
    [False, sqlite_error("database is locked")],
    ids=["answers-false", "raises"],
)
def test_a_failed_flush_keeps_the_old_master_and_the_row_and_the_edit_succeeds(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    failure: bool | sqlite3.OperationalError,
) -> None:
    library, audio, db, track, _ = _world(tmp_path, monkeypatch)
    original = audio.read_bytes()
    dest = library / "owner" / "New" / audio.name
    _durable(monkeypatch, db, [True, failure])  # the row's point before the move first

    with caplog.at_level(logging.WARNING, logger=OPERATOR):
        revision, written = _move_edit(_editor(library, PendingOldMasters()), db, track)

    assert written is True
    assert revision == must(db.get_track_by_uuid(track.uuid_id)).revision
    assert db.get_track_file_path(track.uuid_id) == str(dest)
    assert dest.exists()
    assert audio.read_bytes() == original
    assert [e["intent"] for e in db.list_journal_entries()] == ["relocate"]
    [line] = _operator_lines(caplog)
    assert track.uuid_id in line and "flush" in line
    assert str(tmp_path) not in line and audio.name not in line


# --- a later edit, conversion or regular pass settles it ------------------------------------------


def test_the_next_edit_of_the_track_deletes_the_old_master_once_a_flush_succeeds(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    library, audio, original, dest, db, track, _pending, editor, _ = _flush_failed_edit(
        tmp_path, monkeypatch
    )
    assert audio.read_bytes() == original and len(db.list_journal_entries()) == 1
    _durable(monkeypatch, db, [True])

    _move_edit(editor, db, track, artist="Newer")

    final = library / "owner" / "Newer" / audio.name
    assert db.get_track_file_path(track.uuid_id) == str(final)
    assert final.exists() and not dest.exists() and not audio.exists()
    assert db.list_journal_entries() == []


def test_the_running_finisher_deletes_the_old_master_once_a_flush_succeeds(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    library, audio, original, dest, db, track, pending, _, _ = _flush_failed_edit(
        tmp_path, monkeypatch
    )
    assert audio.read_bytes() == original
    _durable(monkeypatch, db, [True])

    JournalFinisher(
        db,
        library,
        TrackLocks(),
        identity_signal=SpyWakeup(db, track.uuid_id),
        pending_old_masters=pending,
    ).run_step()

    assert dest.exists() and not audio.exists()
    assert db.list_journal_entries() == []


def test_an_old_master_that_vanished_meanwhile_lets_the_row_go(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    library, audio, _original, dest, db, _track, pending, _, _ = _flush_failed_edit(
        tmp_path, monkeypatch
    )
    audio.unlink()
    _durable(monkeypatch, db, [True])

    finish_kept_journal_rows(db, library, TrackLocks(), pending_old_masters=pending)

    assert dest.exists()
    assert db.list_journal_entries() == []


def test_an_old_master_whose_deletion_is_then_refused_goes_once_the_rights_are_repaired(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    library, audio, _original, _dest, db, _track, pending, _, _ = _flush_failed_edit(
        tmp_path, monkeypatch
    )
    unlink = Path.unlink

    def refuse(path: Path, missing_ok: bool = False) -> None:
        if path == audio:
            raise PermissionError(errno.EACCES, "Permission denied")
        unlink(path, missing_ok)

    monkeypatch.setattr(Path, "unlink", refuse)
    _durable(monkeypatch, db, [True])
    finish_kept_journal_rows(db, library, TrackLocks(), pending_old_masters=pending)
    assert audio.exists()

    os.chmod(audio, 0o640)  # changes ctime, as the repair of the rights does
    monkeypatch.setattr(Path, "unlink", unlink)
    finish_kept_journal_rows(db, library, TrackLocks(), pending_old_masters=pending)

    assert not audio.exists()
    assert db.list_journal_entries() == []


# --- the identity proof --------------------------------------------------------------


def _recreated(path: Path, data: bytes) -> None:
    path.unlink()
    path.write_bytes(data)


def _replaced_by_rename(path: Path, data: bytes) -> None:
    other = path.with_name("other-" + path.name)
    other.write_bytes(data)
    os.replace(other, path)


def _rewritten_same_inode(path: Path, data: bytes) -> None:
    before = path.stat()
    with open(path, "r+b") as f:
        f.write(data)
    # A deliberate, later mtime of its own, not whatever the clock gave the write.
    os.utime(path, ns=(before.st_atime_ns, before.st_mtime_ns + 2_000_000_000))


@pytest.mark.parametrize(
    "change",
    [_recreated, _replaced_by_rename, _rewritten_same_inode],
    ids=["unlinked-and-recreated", "another-file-renamed-onto-it", "rewritten-in-place"],
)
@pytest.mark.parametrize("settle", ["finisher", "next-edit"])
def test_a_file_at_the_old_path_that_is_no_longer_the_same_file_is_never_deleted_at_runtime(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    change: Callable[[Path, bytes], None],
    settle: str,
) -> None:
    """Another file at the old path (another track moving in after an outside
    removal, or the file changed) is not the operation's old master: the running
    server leaves it and the row waits for startup."""
    library, audio, _original, _dest, db, track, pending, editor, _ = _flush_failed_edit(
        tmp_path, monkeypatch
    )
    change(audio, b"someone else's file")
    _durable(monkeypatch, db, [True])

    if settle == "finisher":
        finish_kept_journal_rows(db, library, TrackLocks(), pending_old_masters=pending)
    else:
        with pytest.raises(MasterWriteError), bare_file_errors():
            _move_edit(editor, db, track, artist="Newer")

    assert audio.read_bytes().startswith(b"someone else's file")
    assert [e["intent"] for e in db.list_journal_entries()] == ["relocate"]


def test_an_unregistered_row_of_the_same_shape_still_waits_for_startup(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Guard: only this process's own remembered rows are settled at runtime; a
    finisher that does not know the row (another process left it) defers it."""
    library, audio, original, _dest, db, _track, _pending, _, _ = _flush_failed_edit(
        tmp_path, monkeypatch
    )
    _durable(monkeypatch, db, [True])

    finish_kept_journal_rows(db, library, TrackLocks(), pending_old_masters=PendingOldMasters())

    assert audio.read_bytes() == original
    assert [e["intent"] for e in db.list_journal_entries()] == ["relocate"]


# --- conversions ----------------------------------------------------------------------------------


def _converting(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, answers: Sequence[bool | BaseException]
) -> tuple[
    OwnedTestDatabase,
    ConversionOrchestrator,
    conv._FakeCoordinator,
    PendingOldMasters,
    Path,
    Track,
    int,
    list[int],
]:
    db, orch, coordinator = conv._make_orchestrator(tmp_path)
    install_conversion_tools(monkeypatch, orch)
    pending = PendingOldMasters()
    orch.pending_old_masters = pending
    source = conv._root(tmp_path) / "song.flac"
    write_master(source, "flac")
    track = conv._add_track(db, source, codec="flac")
    calls = _durable(monkeypatch, db, answers)
    job_id = orch.enqueue(conv._lib(orch), track.uuid_id, "aac", 192, track.revision)
    return db, orch, coordinator, pending, source, track, job_id, calls


def test_the_next_conversion_is_refused_while_the_flush_still_fails(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, orch, coordinator, _pending, source, track, _job_id, _ = _converting(
        tmp_path, monkeypatch, [False]
    )
    conv._run_submitted(coordinator)
    current = must(db.get_track_by_uuid(track.uuid_id))

    with pytest.raises(PendingRecovery):
        orch.enqueue(conv._lib(orch), track.uuid_id, "mp3", 128, current.revision)

    assert source.exists()
    assert [e["intent"] for e in db.list_journal_entries()] == ["convert"]


# --- in-place conversion ------------------------------------------------------------


def _in_place(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> tuple[OwnedTestDatabase, ConversionOrchestrator, conv._FakeCoordinator, Path, Track]:
    db, orch, coordinator = conv._make_orchestrator(tmp_path)
    install_conversion_tools(monkeypatch, orch)
    source = conv._root(tmp_path) / "song.mp3"
    write_master(source, "mp3_192")
    track = conv._add_track(db, source, codec="mp3", bitrate_kbps=192.0)
    return db, orch, coordinator, source, track


def test_an_in_place_conversion_whose_flush_failed_still_replaces_and_logs_once(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    db, orch, coordinator, source, track = _in_place(tmp_path, monkeypatch)
    original = source.read_bytes()
    _durable(monkeypatch, db, [False])
    job_id = orch.enqueue(conv._lib(orch), track.uuid_id, "mp3", 128, track.revision)

    with caplog.at_level(logging.WARNING, logger=OPERATOR):
        conv._run_submitted(coordinator)

    assert must(db.get_conversion_job(job_id))["status"] == "done"
    assert source.read_bytes() != original
    assert db.list_journal_entries() == []
    [line] = _operator_lines(caplog)
    assert track.uuid_id in line and str(tmp_path) not in line
    assert IN_PLACE_LINE in line


# Said before the replace, which can still be refused: "about to be", never "is".
IN_PLACE_LINE = (
    "its file is about to be replaced although it could not be confirmed just now that "
    "database.db holds every saved change (the conversion itself is already on disk)"
)


def test_an_in_place_conversion_whose_flush_failed_and_whose_replace_is_refused_says_nothing_untrue(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    """The line is written before the replace. When the replace is then
    refused, the conversion fails and the original stays: the line must not
    have said the file was replaced."""
    import app.services.conversion as conversion_module

    db, orch, coordinator, source, track = _in_place(tmp_path, monkeypatch)
    original = source.read_bytes()
    _durable(monkeypatch, db, [False])
    real_replace = os.replace

    def replace(
        src: str | os.PathLike[str],
        dst: str | os.PathLike[str],
        **kwargs: int | None,
    ) -> None:
        if ".tagged." in str(src):
            raise OSError("simulated rename failure")
        return real_replace(src, dst, **kwargs)

    monkeypatch.setattr(conversion_module.os, "replace", replace)
    job_id = orch.enqueue(conv._lib(orch), track.uuid_id, "mp3", 128, track.revision)

    with caplog.at_level(logging.WARNING, logger=OPERATOR):
        conv._run_submitted(coordinator)

    assert must(db.get_conversion_job(job_id))["status"] == "failed"
    assert source.read_bytes() == original
    lines = [line for line in _operator_lines(caplog) if track.uuid_id in line]
    assert [IN_PLACE_LINE in line for line in lines] == [True]
    assert not any(
        "is replaced" in line or "was replaced" in line for line in _operator_lines(caplog)
    )


# --- durability ------------------------------------


def test_a_symlinked_old_master_is_remembered_and_its_link_removed_after_a_flush(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """A track whose master is a symbolic link (an imported link) is
    settled at runtime too: the link name goes, the file it pointed to stays."""
    library, audio, db, track, _ = _world(tmp_path, monkeypatch)
    real_file = library / "owner" / "real.m4a"
    audio.rename(real_file)
    audio.symlink_to(real_file)
    pending = PendingOldMasters()
    editor = _editor(library, pending)
    _durable(monkeypatch, db, [False])
    _move_edit(editor, db, track)
    assert audio.is_symlink() and len(db.list_journal_entries()) == 1

    _durable(monkeypatch, db, [True])
    finish_kept_journal_rows(db, library, TrackLocks(), pending_old_masters=pending)

    assert not audio.is_symlink() and not audio.exists()
    assert real_file.exists()
    assert db.list_journal_entries() == []
