"""What a large edit with file writing does for all its files at once: the swaps of
files that keep their path, and the notes of moved ones, are saved in groups, and
the new paths are asked for together."""

import errno
import os
import sqlite3
from collections.abc import Callable
from contextlib import nullcontext
from functools import partial
from pathlib import Path
from typing import cast

import pytest

from app.database.track_writes import JournalRow
from app.models.batch_edit import TrackBatchEditRequest
from app.models.track import Track
from app.services import file_ops, master_replace
from app.services.journal_recovery import finish_track_journal_rows, swap_waits_for_start
from app.services.journal_settle import reconcile_journal
from app.services.master_replace import MoveRefused, refuse_taken_paths
from tests.batch_edit_rig import FileRig, written
from tests.conftest import AppClient
from tests.crash import Crash
from tests.sqlite_helpers import sqlite_error, trace_connections

NAMES = ("Airbag", "Lucky", "Electioneering", "Karma", "Climbing", "Tourist", "Exit")


@pytest.fixture
def rig(app_client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> FileRig:
    return FileRig(app_client, tmp_path, monkeypatch)


def _album(rig: FileRig, count: int) -> list[Track]:
    """Tracks of one album, in the order a batch takes them."""
    return sorted((rig.add_file(name) for name in NAMES[:count]), key=lambda t: t.uuid_id)


def _groups_of(rig: FileRig, size: int) -> None:
    rig.patch.setattr(master_replace, "FILES_PER_GROUP", size)


def _journal(rig: FileRig) -> list[str]:
    return [row[0] for row in rig.sql("SELECT uuid_id FROM edit_journal ORDER BY id")]


def _traced(rig: FileRig, statements: list[str]) -> Callable[..., sqlite3.Connection]:
    connect = trace_connections(sqlite3.connect, statements)
    rig.patch.setattr("app.database.core.sqlite3.connect", connect)
    return connect


# --- files that keep their path ---------------------------------------------------


def test_an_edit_in_place_commits_and_flushes_once_per_group(rig: FileRig) -> None:
    album = _album(rig, 7)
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
    album = _album(rig, 3)
    _groups_of(rig, 2)
    sizes = [Path(t.file_path).stat().st_size for t in album]
    held: list[int] = []

    def look() -> None:
        [(nbytes,)] = rig.sql("SELECT bytes FROM storage_reservations")
        held.append(nbytes)

    writer, save = rig.writer, rig.db.apply_batch_metadata_edit

    def copy(source: Path, dest: Path, tags: dict[str, str | None], **kwargs: object) -> None:
        look()
        writer(source, dest, tags, **kwargs)

    def watched(*args: object, **kwargs: object) -> object:
        look()
        return cast("Callable[..., object]", save)(*args, **kwargs)

    rig.patch.setattr("app.services.track_editor.write_metadata_tags", copy)
    rig.patch.setattr(rig.db, "apply_batch_metadata_edit", watched)

    written(rig.write(album, genre="Rock"))

    start = held[0]
    assert [start - nbytes for nbytes in held] == [0, 0, sizes[0] + sizes[1], sum(sizes)]


def test_a_group_whose_save_is_refused_keeps_its_notes_and_the_next_goes_on(
    rig: FileRig,
) -> None:
    album = _album(rig, 3)
    _groups_of(rig, 2)
    finish = cast("Callable[..., None]", rig.db.finish_swaps)
    asked: list[int] = []

    def refused_once(*args: object, **kwargs: object) -> None:
        asked.append(1)
        if len(asked) == 1:
            raise sqlite_error("database is locked")
        finish(*args, **kwargs)

    rig.patch.setattr(rig.db, "finish_swaps", refused_once)

    response = rig.write(album, genre="Rock")

    assert written(response) == {t.uuid_id: t == album[2] for t in album}
    assert _journal(rig) == [album[0].uuid_id, album[1].uuid_id]
    rig.recover()
    assert _journal(rig) == []
    assert [rig.tags(t)["genre"] for t in album] == ["Rock"] * 3


# --- files that move --------------------------------------------------------------


def test_the_notes_of_settled_moves_go_in_groups_and_a_failed_steps_note_stays(
    rig: FileRig,
) -> None:
    album = _album(rig, 5)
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
    album = _album(rig, 3)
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


# --- killed between two steps -----------------------------------------------------


class _Turns:
    """A batch that needs no slot and no lock."""

    def planning(self, uuid_id: str) -> nullcontext[None]:
        return nullcontext()

    def copying(self, uuid_id: str) -> nullcontext[None]:
        return nullcontext()

    def saving(self) -> nullcontext[None]:
        return nullcontext()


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
    album = _album(rig, 3)
    _groups_of(rig, 2)
    editor = rig.client.app.state.track_editor
    library = rig.client.app.state.admin_library
    nth, killed = 0, True

    while killed:
        nth += 1
        now = [rig.track(t.uuid_id) for t in album]
        body = rig.body(now, write_mode="db_and_master", **{field: f"Take {nth}"})
        request = TrackBatchEditRequest.model_validate(body)
        old = [Path(t.file_path) for t in now] if field == "album" else []
        save = partial(editor.apply_batch_edit, library, request, turns=_Turns())
        killed = _killed_at(rig, nth, old, save)

        reconcile_journal(rig.db, rig.music)

        assert [rig.tags(t)[field] for t in album] == [f"Take {nth}"] * 3, nth
        assert len([data for data in rig.files().values() if data is not None]) == 4, nth
        assert rig.staged() == [], nth
        assert _journal(rig) == [], nth

    assert nth - 1 == kill_points


# --- one read ---------------------------------------------------------------------


def test_all_new_paths_are_asked_for_with_one_read(rig: FileRig) -> None:
    mine, theirs, third = _album(rig, 3)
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
    first, second, third = _album(rig, 3)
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
