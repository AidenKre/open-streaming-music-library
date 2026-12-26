"""What a large edit with file writing does for all its files at once: the swaps of
files that keep their path, and the notes of moved ones, are saved in groups, and
the new paths are asked for together."""

import contextlib
import errno
import os
import sqlite3
from collections.abc import Callable
from functools import partial
from pathlib import Path
from typing import cast

import pytest

from app.database.track_writes import JournalRow
from app.models.batch_edit import TrackBatchEditRequest
from app.models.track import Track
from app.services import file_ops, master_replace, track_editor
from app.services.batch_edit_worker import run_batch_edit
from app.services.journal_recovery import finish_track_journal_rows, swap_waits_for_start
from app.services.journal_settle import reconcile_journal
from app.services.master_replace import MoveRefused, refuse_taken_paths
from tests.batch_edit_rig import FileRig, written
from tests.conftest import AppClient
from tests.crash import Crash
from tests.sqlite_helpers import sqlite_error, trace_connections
from tests.test_batch_edit_jobs import JobRig


@pytest.fixture
def rig(app_client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> FileRig:
    # The editor's clock stands still: no swap is late unless a test moves it.
    monkeypatch.setattr(track_editor, "monotonic", lambda: 100.0)
    return FileRig(app_client, tmp_path, monkeypatch)


def _groups_of(rig: FileRig, size: int) -> None:
    rig.patch.setattr(master_replace, "FILES_PER_GROUP", size)


def _journal(rig: FileRig) -> list[str]:
    return [row[0] for row in rig.sql("SELECT uuid_id FROM edit_journal ORDER BY id")]


def _refuse(rig: FileRig, name: str, refused: Callable[[list[int]], bool]) -> None:
    """The database's ``name`` raises for the journal ids that ``refused`` picks."""
    end = cast("Callable[..., None]", getattr(rig.db, name))

    def ending(entry_ids: list[int], **kwargs: object) -> None:
        if refused(entry_ids):
            raise sqlite_error("database is locked")
        end(entry_ids, **kwargs)

    rig.patch.setattr(rig.db, name, ending)


def _first_time() -> Callable[[list[int]], bool]:
    asked: list[int] = []
    return lambda _ids: not asked and not asked.append(1)


def _slow_swaps(rig: FileRig, seconds: dict[Path, float], during: Callable[[Path], None]) -> None:
    """The swap of a file of ``seconds`` takes that long on the editor's clock;
    ``during`` runs before the file is in place."""
    now = [100.0]
    swap = os.replace

    def slow(source: str | Path, dest: str | Path) -> None:
        during(Path(dest))
        now[0] += seconds.get(Path(dest), 0)
        swap(source, dest)

    rig.patch.setattr(os, "replace", slow)
    rig.patch.setattr(track_editor, "monotonic", lambda: now[0])


def _versions(rig: FileRig, tracks: list[Track]) -> list[int]:
    return [rig.track(t.uuid_id).file_version for t in tracks]


def _traced(rig: FileRig, statements: list[str]) -> Callable[..., sqlite3.Connection]:
    connect = trace_connections(sqlite3.connect, statements)
    rig.patch.setattr("app.database.core.sqlite3.connect", connect)
    return connect


# --- files that keep their path ---------------------------------------------------


def test_an_edit_in_place_commits_and_flushes_once_per_group(rig: FileRig) -> None:
    album = rig.add_album(7)
    _groups_of(rig, 3)
    statements: list[str] = []
    flushed: list[Path] = []
    flush = file_ops.fsync_dir
    rig.patch.setattr(file_ops, "fsync_dir", lambda path: (flushed.append(path), flush(path)))
    _traced(rig, statements)

    assert written(rig.write(album, genre="Rock")) == {t.uuid_id: True for t in album}

    # The reservation and its release, the save, and for each of the three
    # groups the room given back and the finished swaps.
    assert statements.count("COMMIT") == 9
    # The album's folder and the staging folder, for each group.
    assert len(flushed) == 6
    assert _journal(rig) == []
    assert [rig.tags(t)["genre"] for t in album] == ["Rock"] * 7


def test_the_room_of_the_copies_is_given_back_for_a_group_at_a_time(rig: FileRig) -> None:
    album = rig.add_album()
    _groups_of(rig, 2)
    sizes = [Path(t.file_path).stat().st_size for t in album]
    held = rig.held_at_each_copy()
    rig.note_held_at_the_save(held)

    written(rig.write(album, genre="Rock"))

    room = [nbytes for [(_, nbytes)] in cast("list[list[tuple[str, int]]]", held)]
    assert [room[0] - nbytes for nbytes in room] == [0, 0, sizes[0] + sizes[1], sum(sizes)]


@pytest.mark.parametrize(
    ("field", "ending"),
    [("genre", "finish_swaps"), ("album", "delete_journal_entries")],
    ids=["stay", "move"],
)
def test_only_the_row_whose_own_commit_is_refused_stays(
    rig: FileRig, field: str, ending: str
) -> None:
    album = rig.add_album()
    _groups_of(rig, 2)
    stuck: list[int] = []

    def with_the_first(entry_ids: list[int]) -> bool:
        stuck[:] = stuck or entry_ids[:1]
        return stuck[0] in entry_ids

    _refuse(rig, ending, with_the_first)

    written(rig.write(album, **{field: "Rock"}))

    assert _journal(rig) == [album[0].uuid_id]
    rig.recover()
    assert _journal(rig) == []
    assert [rig.tags(t)[field] for t in album] == ["Rock"] * 3


def test_one_refused_commit_of_swapped_files_leaves_nothing_pending(rig: FileRig) -> None:
    album = rig.add_album()
    _refuse(rig, "finish_swaps", _first_time())

    response = rig.write(album, genre="Rock")

    assert response.json()["files_pending"] == 0
    assert _journal(rig) == []
    assert _versions(rig, album) == [2, 2, 2]


# --- files swapped in late --------------------------------------------------------


def test_a_late_file_is_counted_again_before_the_next_swap(rig: FileRig) -> None:
    """A request may have got the old file under the version the save gave."""
    album = rig.add_album()
    first, second, third = (rig.path(t) for t in album)
    asked: list[tuple[int, str]] = []

    def ask(dest: Path) -> None:
        earlier = {second: album[0], third: album[1]}.get(dest)
        if earlier is not None:
            url = f"/tracks/{earlier.uuid_id}/stream"
            answer = rig.client.get(url, params={"v": 2}, headers={"Range": "bytes=0-"})
            code = answer.json()["detail"]["error"] if answer.status_code == 409 else ""
            asked.append((answer.status_code, code))

    _slow_swaps(rig, {first: 2.0}, ask)

    written(rig.write(album, genre="Rock"))

    assert asked == [(409, "track_file_changed")] * 2


def test_a_swap_that_ends_just_before_the_wait_does_counts_as_late(rig: FileRig) -> None:
    """A request can start its wait before the save has returned to the editor."""
    [track] = rig.add_album(1)
    _slow_swaps(rig, {rig.path(track): 1.6}, lambda _dest: None)

    written(rig.write([track], genre="Rock"))

    assert _versions(rig, [track]) == [3]


def test_a_late_file_is_counted_again_after_one_refused_commit(rig: FileRig) -> None:
    [track] = rig.add_album(1)
    _slow_swaps(rig, {rig.path(track): 2.0}, lambda _dest: None)
    _refuse(rig, "finish_swaps", _first_time())

    written(rig.write([track], genre="Rock"))

    assert _versions(rig, [track]) == [3]
    assert _journal(rig) == []


# --- files that move --------------------------------------------------------------


def test_the_notes_of_settled_moves_go_in_groups_and_a_failed_steps_note_stays(
    rig: FileRig,
) -> None:
    album = rig.add_album(5)
    _groups_of(rig, 2)
    kept, unlink = album[1], Path.unlink

    def refuse(path: Path, missing_ok: bool = False) -> None:
        if path == kept.file_path:
            raise OSError(errno.EBUSY, "busy")
        unlink(path, missing_ok)

    delete = cast("Callable[..., None]", rig.db.delete_journal_entries)
    sizes: list[int] = []

    def counted(entry_ids: list[int], **kwargs: object) -> None:
        sizes.append(len(entry_ids))
        delete(entry_ids, **kwargs)

    rig.patch.setattr(Path, "unlink", refuse)
    rig.patch.setattr(rig.db, "delete_journal_entries", counted)

    written(rig.write(album, album="OKNOTOK"))

    assert sizes == [1, 2, 1]
    assert _journal(rig) == [kept.uuid_id]


def test_after_a_failed_save_and_a_refused_delete_the_running_server_removes_the_copies(
    rig: FileRig,
) -> None:
    album = rig.add_album()
    before = rig.files()

    def full(*args: object, **kwargs: object) -> None:
        raise sqlite_error("database or disk is full")

    delete = cast("Callable[..., None]", rig.db.delete_journal_entries)
    asked: list[int] = []

    def refused_once(*args: object, **kwargs: object) -> None:
        asked.append(1)
        if len(asked) == 1:
            raise sqlite_error("database is locked")
        delete(*args, **kwargs)

    rig.patch.setattr(type(rig.db), "_set_operation_result_in", staticmethod(full))
    rig.patch.setattr(rig.db, "delete_journal_entries", refused_once)

    assert rig.write(album, album="OKNOTOK").status_code == 503

    # A note that stays keeps its copy: without it the move would count as made.
    temps = [row[0] for row in rig.sql("SELECT temp_path FROM edit_journal")]
    assert [Path(temp).exists() for temp in temps] == [True] * 3
    rig.recover()
    assert _journal(rig) == []
    assert rig.files() == before


def test_a_file_a_person_puts_at_an_old_path_survives_one_refused_commit(
    rig: FileRig,
) -> None:
    album = rig.add_album()
    old = [rig.path(t) for t in album]
    _refuse(rig, "delete_journal_entries", _first_time())

    written(rig.write(album, album="OKNOTOK"))
    for path in old:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(b"a person's other file|{}")
    reconcile_journal(rig.db, rig.music)

    assert [path.exists() for path in old] == [True] * 3


# --- a failed edit ----------------------------------------------------------------


@pytest.mark.parametrize("step", ["refuse_taken_paths", "_journal_moves"])
def test_a_database_that_cannot_be_opened_leaves_no_copy(rig: FileRig, step: str) -> None:
    album = rig.add_album()
    down: list[int] = []
    connect = sqlite3.connect

    def refusing(*args: object, **kwargs: object) -> sqlite3.Connection:
        if down:
            raise sqlite_error("unable to open database file")
        return cast("Callable[..., sqlite3.Connection]", connect)(*args, **kwargs)

    rig.patch.setattr("app.database.core.sqlite3.connect", refusing)
    real = cast("Callable[..., object]", getattr(master_replace, step))

    def from_here_on(*args: object) -> object:
        down.append(1)
        return real(*args)

    rig.patch.setattr(master_replace, step, from_here_on)
    move = cast("Callable[..., object]", track_editor.move_all_to_new_paths)

    def back_after(*args: object, **kwargs: object) -> object:
        try:
            return move(*args, **kwargs)
        finally:
            down.clear()

    rig.patch.setattr(track_editor, "move_all_to_new_paths", back_after)

    with pytest.raises(sqlite3.OperationalError):
        rig.write(album, album="OKNOTOK")

    assert rig.staged() == []


def _refuse_one_copy(rig: FileRig) -> list[Path]:
    """The first staged copy to be deleted cannot be; filled with it."""
    unlink = Path.unlink
    refused: list[Path] = []

    def refuse(path: Path, missing_ok: bool = False) -> None:
        if ".staging" in path.parts and not refused:
            refused.append(path)
            raise OSError(errno.EIO, "io")
        unlink(path, missing_ok)

    rig.patch.setattr(Path, "unlink", refuse)
    return refused


@pytest.mark.parametrize(
    ("field", "fails_at"),
    [("album", "save"), ("genre", "save"), ("genre", "copy")],
    ids=["moved", "swapped", "copying"],
)
def test_a_copy_that_cannot_be_deleted_does_not_keep_the_others(
    rig: FileRig, field: str, fails_at: str
) -> None:
    album = rig.add_album()

    def full(*args: object, **kwargs: object) -> None:
        raise sqlite_error("database or disk is full")

    if fails_at == "save":
        rig.patch.setattr(type(rig.db), "_set_operation_result_in", staticmethod(full))
    else:
        rig.writer.fails[rig.path(album[2])] = OSError(errno.EIO, "io")
    refused = _refuse_one_copy(rig)

    with contextlib.suppress(OSError):
        assert rig.write(album, **{field: "OKNOTOK"}).status_code >= 500

    assert rig.staged() == [refused[0].relative_to(rig.music).as_posix()]


def test_the_room_is_given_back_once_enough_copies_are_finished(rig: FileRig) -> None:
    album = rig.add_album()
    sizes = [Path(t.file_path).stat().st_size for t in album]
    rig.patch.setattr(track_editor, "ROOM_GIVEN_BACK_AT_BYTES", 1, raising=False)
    held = rig.held_at_each_copy()
    rig.note_held_at_the_save(held)

    written(rig.write(album, genre="Rock"))

    room = [nbytes for [(_, nbytes)] in cast("list[list[tuple[str, int]]]", held)]
    assert [room[0] - nbytes for nbytes in room] == [0, sizes[0], sum(sizes[:2]), sum(sizes)]


# --- the background edit ----------------------------------------------------------


def test_a_background_edit_commits_per_group_besides_its_progress(
    app_client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(track_editor, "monotonic", lambda: 100.0)
    jobs = JobRig(app_client, tmp_path, monkeypatch)
    album = jobs.add_album(7)
    _groups_of(jobs, 3)
    jobs.accept(jobs.file_body(album, genre="Rock"))
    statements: list[str] = []
    _traced(jobs, statements)

    jobs.worker.process_one()

    progress = sum("SET tracks_prepared" in statement for statement in statements)
    assert progress == 7
    # The job's own, the reservation, the save and the release, and for each of
    # the three groups the room given back and the finished swaps.
    assert statements.count("COMMIT") - progress == 10


# --- killed between two steps -----------------------------------------------------


def _killed_at(rig: FileRig, nth: int, old: list[Path], run: Callable[[], object]) -> bool:
    """``run`` with the process dying before its ``nth`` step on a saved group."""
    steps: list[int] = []

    def step() -> None:
        steps.append(1)
        if len(steps) == nth:
            raise Crash

    def stepped(real: Callable[..., None]) -> Callable[..., None]:
        def call(*args: object, **kwargs: object) -> None:
            step()
            real(*args, **kwargs)

        return call

    unlink = Path.unlink

    def unlinked(path: Path, missing_ok: bool = False) -> None:
        if path in old:
            step()
        unlink(path, missing_ok)

    with rig.patch.context() as patch:
        # A move's own renames come before the save, where no group is saved yet.
        if not old:
            patch.setattr(os, "replace", stepped(os.replace))
        patch.setattr(Path, "unlink", unlinked)
        for name in ("finish_swaps", "delete_journal_entries"):
            patch.setattr(rig.db, name, stepped(getattr(rig.db, name)))
        try:
            run()
        except Crash:
            return True
    return False


@pytest.mark.parametrize(
    ("field", "kill_points"), [("genre", 5), ("album", 5)], ids=["stay", "move"]
)
def test_a_server_killed_between_any_two_steps_of_a_group_leaves_every_file_whole(
    rig: FileRig, field: str, kill_points: int
) -> None:
    album = rig.add_album()
    _groups_of(rig, 2)
    state = rig.client.app.state
    library = state.admin_library
    nth, killed = 0, True

    while killed:
        nth += 1
        now = [rig.track(t.uuid_id) for t in album]
        body = rig.body(now, write_mode="db_and_master", **{field: f"Take {nth}"})
        request = TrackBatchEditRequest.model_validate(body)
        old = [Path(t.file_path) for t in now] if field == "album" else []
        versions = _versions(rig, now)
        save = partial(
            run_batch_edit,
            library,
            request,
            track_editor=state.track_editor,
            track_locks=state.track_locks,
            lock_wait_s=0.0,
            slot=None,
        )
        killed = _killed_at(rig, nth, old, save)

        reconcile_journal(rig.db, rig.music)

        assert [rig.tags(t)[field] for t in album] == [f"Take {nth}"] * 3, nth
        assert all(new > old for new, old in zip(_versions(rig, now), versions, strict=True)), nth
        assert len([data for data in rig.files().values() if data is not None]) == 4, nth
        assert rig.staged() == [], nth
        assert _journal(rig) == [], nth

    assert nth - 1 == kill_points


# --- one read ---------------------------------------------------------------------


def test_all_new_paths_are_asked_for_with_one_read(rig: FileRig) -> None:
    mine, theirs, third = rig.add_album()
    library = rig.client.app.state.admin_library
    free = rig.folder / "New"
    statements: list[str] = []
    opened: list[int] = []
    connect = _traced(rig, statements)

    def counted(*args: object, **kwargs: object) -> sqlite3.Connection:
        opened.append(1)
        return connect(*args, **kwargs)

    rig.patch.setattr("app.database.core.sqlite3.connect", counted)

    # A track's own path, in another spelling, is not taken from it.
    own = Path(str(mine.file_path).upper())
    refuse_taken_paths(
        library, [(mine.uuid_id, own), (theirs.uuid_id, free / "b"), (third.uuid_id, free / "c")]
    )
    assert len(opened) == 1

    taken = Path(str(theirs.file_path).upper())
    with pytest.raises(MoveRefused) as refused:
        refuse_taken_paths(
            library,
            [(mine.uuid_id, free / "a"), (third.uuid_id, taken), (theirs.uuid_id, free / "a")],
        )
    assert refused.value.uuid_id == third.uuid_id
    assert len(opened) == 2


def test_finishing_one_track_reads_only_its_own_notes(rig: FileRig) -> None:
    first, second, third = rig.add_album()
    library = rig.client.app.state.admin_library
    rows = [JournalRow("convert", t.uuid_id) for t in (first, second, third)]
    rig.db.insert_journal_entries(rows, owner_id=rig.owner)
    read = rig.db.list_journal_entries
    seen: list[list[str]] = []

    def watched(**kwargs: object) -> list[dict]:
        found = cast("Callable[..., list[dict]]", read)(**kwargs)
        seen.append([row["uuid_id"] for row in found])
        return found

    rig.patch.setattr(rig.db, "list_journal_entries", watched)

    swap_waits_for_start(library, second.uuid_id)
    finish_track_journal_rows(library, second.uuid_id, rig.music, None, None)

    assert seen == [[second.uuid_id], [second.uuid_id]]
