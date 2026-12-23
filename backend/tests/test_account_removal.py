"""The removal of closed accounts while the server runs.

One pass is driven by calling ``run_pass``; a held step uses an event.
"""

import logging
import shutil
import threading
from collections.abc import Callable
from pathlib import Path
from typing import Self, cast

import pytest

from app.library import Library
from app.services import account_removal
from app.services.account_removal import QUIET_PASSES, AccountRemovalWorker
from app.services.disk_marks import MARK_FILE
from app.services.user_delete import RECORDED_ROOT_KEYS, DeletePaths, resume_user_deletes
from tests.account_removal_world import (
    Removal,
    assert_only_sam_went,
    before,
    picture,
    removal,
)
from tests.cli_fixtures import add_track, run_cli, sql
from tests.crash import Crash
from tests.manual_clock import ManualClock
from tests.rows import must
from tests.track_removal import delete_track
from tests.user_delete_world import _deletion_rows, dump

__all__ = ["removal"]


def _passes(worker: AccountRemovalWorker, count: int) -> None:
    for _ in range(count):
        worker.run_pass()


def _raise_once(
    monkeypatch: pytest.MonkeyPatch, name: str, error: BaseException, *, after: bool
) -> None:
    """The worker's step ``name`` raises ``error`` at its first call, before or
    after doing its work."""
    real: Callable[..., object] = getattr(account_removal, name)

    def failing(*args: object, **kwargs: object) -> object:
        monkeypatch.setattr(account_removal, name, real)
        if after:
            real(*args, **kwargs)
        raise error

    monkeypatch.setattr(account_removal, name, failing)


# ── nothing that is not the account's own ──────────────────────────────────


class _WatchedLock:
    """Says when somebody has to wait for the lock."""

    def __init__(self, lock: threading.Lock, waits: threading.Event) -> None:
        self.lock, self.waits = lock, waits
        self.waited = False

    def __enter__(self) -> Self:
        if not self.lock.acquire(blocking=False):
            self.waited = True
            self.waits.set()
            assert self.lock.acquire(timeout=30)
        return self

    def __exit__(self, *exc: object) -> None:
        self.lock.release()


def test_removing_an_account_beside_a_cover_being_saved_touches_nothing_else(
    removal: Removal, monkeypatch: pytest.MonkeyPatch
) -> None:
    removal.close_sam()
    was = before(removal)
    moved = threading.Event()  # the pass waits for the lock, or has ended without it
    written, release = threading.Event(), threading.Event()
    lock = _WatchedLock(removal.covers._lock, moved)
    monkeypatch.setattr(removal.covers, "_lock", lock)
    insert = cast("Callable[..., object]", removal.world.db.insert_cover_art)

    def held_insert(*args: object, **kwargs: object) -> object:
        written.set()  # the new file is on the disk, its row not yet
        assert release.wait(30)
        return insert(*args, **kwargs)

    monkeypatch.setattr(removal.world.db, "insert_cover_art", held_insert)
    saved: list[int] = []
    save = threading.Thread(
        target=lambda: saved.append(
            removal.covers.add_album_art(picture(200), owner_id=removal.world.alex)
        )
    )

    def one_pass() -> None:
        try:
            removal.worker().run_pass()
        finally:
            moved.set()

    removing = threading.Thread(target=one_pass)
    save.start()
    assert written.wait(30)
    removing.start()
    assert moved.wait(30)
    release.set()
    save.join(30)
    removing.join(30)

    assert lock.waited, "the pass cleaned covers while one was being saved"
    new = must(removal.world.db.get_cover_art_by_id(saved[0])).file_path
    assert_only_sam_went(removal, was, new=(new,))


def test_rows_and_covers_are_both_removed_under_the_cover_lock(
    removal: Removal, monkeypatch: pytest.MonkeyPatch
) -> None:
    held: list[bool] = []
    for name in ("delete_rows", "sweep_art_files"):
        step = cast("Callable[..., object]", getattr(account_removal, name))

        def watched(*args: object, step: Callable[..., object] = step) -> object:
            held.append(removal.covers._lock.locked())
            return step(*args)

        monkeypatch.setattr(account_removal, name, watched)
    removal.close_sam()

    removal.worker().run_pass()

    assert held == [True, True]


def test_a_cover_only_an_unfinished_upload_import_names_is_kept(removal: Removal) -> None:
    world = removal.world
    named = removal.covers.add_album_art(picture(150), owner_id=world.sam)
    path = must(world.db.get_cover_art_by_id(named)).file_path
    add_track(world.db, world.settings, world.sam, title="Third", cover_art_id=named)
    sql(
        world.db,
        "UPDATE upload_commit_journal SET cover_art_id = ? WHERE owner_id = ?",
        (named, world.alex),
    )
    removal.close_sam()

    removal.worker().run_pass()

    assert world.db.get_cover_art_by_id(named) is not None
    assert path.exists()
    assert not removal.sam_has_rows()


def test_a_cover_only_the_accounts_own_upload_import_named_goes_with_it(
    removal: Removal,
) -> None:
    world = removal.world
    named = removal.covers.add_album_art(picture(150), owner_id=world.sam)
    path = must(world.db.get_cover_art_by_id(named)).file_path
    sql(
        world.db,
        "UPDATE upload_commit_journal SET cover_art_id = ? WHERE owner_id = ?",
        (named, world.sam),
    )
    removal.close_sam()

    removal.worker().run_pass()

    assert world.db.get_cover_art_by_id(named) is None
    assert not path.exists()


@pytest.mark.parametrize("also_used", [False, True])
def test_a_cover_only_a_track_deletion_still_to_clean_up_names_goes_with_the_account(
    removal: Removal, also_used: bool
) -> None:
    world = removal.world
    named = removal.covers.add_album_art(picture(150), owner_id=world.sam)
    path = must(world.db.get_cover_art_by_id(named)).file_path
    # Committed, its clean-up failed: the track row is gone, the journal is left.
    gone = add_track(world.db, world.settings, world.sam, title="Gone", track_number=3)
    _deletion_rows(world, world.sam, gone.uuid_id)
    sql(world.db, "UPDATE deletion_journal SET cover_art_id = ?", (named,))
    assert delete_track(Library(world.db, world.sam), gone.uuid_id)
    gone.file_path.unlink()
    if also_used:
        add_track(world.db, world.settings, world.alex, title="Third", cover_art_id=named)
    removal.close_sam()

    removal.worker().run_pass()

    assert (world.db.get_cover_art_by_id(named) is not None) is also_used
    assert path.exists() is also_used


def test_an_account_that_is_not_closed_is_never_touched(removal: Removal) -> None:
    files, rows = removal.files(), dump(removal.world.db)
    worker = removal.worker(clock=ManualClock())

    tickets = [worker.request(uid) for uid in (removal.world.sam, removal.world.alex)]
    worker.run_step()
    worker.run_pass()

    assert [t.result(0) for t in tickets] == [True, True]
    assert removal.files() == files
    assert dump(removal.world.db) == rows


def test_the_cache_is_cleared_through_its_own_evict_function(removal: Removal) -> None:
    uuid_id = sql(
        removal.world.db, "SELECT uuid_id FROM tracks WHERE owner_id = ?", (removal.world.sam,)
    )[0][0]
    generations = [cache.generation(uuid_id) for cache in removal.caches]
    removal.close_sam()

    removal.worker().run_pass()

    # An encode still running is dropped when it ends, which removing by name would not do.
    assert [cache.generation(uuid_id) for cache in removal.caches] == [g + 1 for g in generations]


# ── crashes and failures ───────────────────────────────────────────────────


@pytest.mark.parametrize(
    "step", ["remove_files", "delete_rows", "sweep_art_files", "delete_user_row"]
)
def test_a_crash_after_any_step_then_a_rerun_ends_in_the_same_state(
    removal: Removal, monkeypatch: pytest.MonkeyPatch, step: str
) -> None:
    removal.close_sam()
    was = before(removal)
    _raise_once(monkeypatch, step, Crash(step), after=True)
    worker = removal.worker()
    with pytest.raises(Crash):
        _passes(worker, QUIET_PASSES + 1)

    _passes(removal.worker(), QUIET_PASSES + 1)  # a new process: the count starts again

    assert removal.sam_row() is None
    assert_only_sam_went(removal, was)
    assert dump(removal.world.db)["app_settings"] == was.every_row["app_settings"]


def test_a_crash_after_the_import_folder_is_noted_does_not_empty_it_again(
    removal: Removal, monkeypatch: pytest.MonkeyPatch
) -> None:
    removal.close_sam()
    note = removal.world.db.record_import_folder_removed

    def noted_then_dies(user_id: int) -> None:
        note(user_id)
        raise Crash("after the note")

    monkeypatch.setattr(removal.world.db, "record_import_folder_removed", noted_then_dies)
    with pytest.raises(Crash):
        removal.worker().run_pass()
    monkeypatch.setattr(removal.world.db, "record_import_folder_removed", note)
    refilled = removal.world.settings.user_import_dir / "sam" / "new.flac"
    refilled.parent.mkdir()
    refilled.write_bytes(b"a new friend's")

    removal.worker().run_pass()

    assert refilled.read_bytes() == b"a new friend's"
    assert not removal.sam_has_rows()


def test_a_failed_pass_is_tried_again_and_does_not_stop_another_accounts(
    removal: Removal, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    world = removal.world
    removal.close_sam()
    world.db.mark_user_deleting(world.alex, 1)
    real = cast("Callable[..., object]", account_removal.remove_files)
    broken = True

    def refuse_sam(*args: object, **kwargs: object) -> object:
        if broken and cast(dict, args[1])["id"] == world.sam:
            raise OSError("cannot remove")
        return real(*args, **kwargs)

    monkeypatch.setattr(account_removal, "remove_files", refuse_sam)
    worker = removal.worker()
    with caplog.at_level(logging.ERROR):
        _passes(worker, 3)

    assert removal.sam_has_rows()
    assert not (world.settings.music_library_dir / "sam-2").exists()
    assert caplog.text.count("cannot remove") == 1

    broken = False
    worker.run_pass()

    assert not removal.sam_has_rows()


def test_a_database_that_cannot_be_read_does_not_end_the_worker(
    removal: Removal, monkeypatch: pytest.MonkeyPatch
) -> None:
    removal.close_sam()
    real = removal.world.db.get_deleting_user_ids

    def locked() -> set[int]:
        raise OSError("locked")

    monkeypatch.setattr(removal.world.db, "get_deleting_user_ids", locked)
    worker = removal.worker()
    worker.run_pass()
    monkeypatch.setattr(removal.world.db, "get_deleting_user_ids", real)
    worker.run_pass()

    assert not removal.sam_has_rows()


# ── the disk marks ─────────────────────────────────────────────────────────


def _missing(paths: DeletePaths) -> None:
    (paths.music_library_dir / MARK_FILE).unlink()


def _different(paths: DeletePaths) -> None:
    (paths.user_import_dir / MARK_FILE).write_text("another disk")


@pytest.mark.parametrize("break_disk", [_missing, _different])
def test_an_unproven_disk_deletes_nothing_and_says_so_once(
    removal: Removal,
    caplog: pytest.LogCaptureFixture,
    break_disk: Callable[[DeletePaths], None],
) -> None:
    removal.close_sam()
    break_disk(removal.paths)
    files, rows = removal.files(), dump(removal.world.db)

    with caplog.at_level(logging.ERROR):
        _passes(removal.worker(), QUIET_PASSES + 2)

    assert removal.files() == files
    assert dump(removal.world.db) == rows
    assert caplog.text.count("Account deletion is stopped") == 1


def test_a_changed_disk_problem_is_said_again(
    removal: Removal, caplog: pytest.LogCaptureFixture
) -> None:
    removal.close_sam()
    worker = removal.worker()
    _missing(removal.paths)
    with caplog.at_level(logging.ERROR):
        _passes(worker, 2)
        _different(removal.paths)
        _passes(worker, 2)

    assert caplog.text.count("Account deletion is stopped") == 2


def test_an_unproven_disk_starts_the_quiet_count_again(removal: Removal) -> None:
    removal.close_sam()
    worker = removal.worker()
    _passes(worker, QUIET_PASSES)  # one that removes, then one short of enough
    mark = removal.paths.music_library_dir / MARK_FILE
    value = mark.read_bytes()
    mark.unlink()
    worker.run_pass()
    mark.write_bytes(value)

    _passes(worker, QUIET_PASSES - 1)
    assert removal.sam_row() is not None
    worker.run_pass()
    assert removal.sam_row() is None


def test_a_disk_that_goes_after_the_files_keeps_the_rows(
    removal: Removal, monkeypatch: pytest.MonkeyPatch
) -> None:
    removal.close_sam()
    real = cast("Callable[..., object]", account_removal.remove_files)

    def then_unmount(*args: object, **kwargs: object) -> object:
        removed = real(*args, **kwargs)
        _missing(removal.paths)
        return removed

    monkeypatch.setattr(account_removal, "remove_files", then_unmount)
    rows = dump(removal.world.db)

    removal.worker().run_pass()

    assert removal.sam_has_rows()
    assert dump(removal.world.db)["tracks"] == rows["tracks"]
    assert removal.world.files["sam_art"].exists()


def test_a_disk_that_goes_while_the_import_folder_is_emptied_leaves_it_to_do(
    removal: Removal, monkeypatch: pytest.MonkeyPatch
) -> None:
    removal.close_sam()
    real = cast("Callable[..., object]", shutil.rmtree)

    def unmounts(path: str, *args: object, **kwargs: object) -> None:
        real(path, *args, **kwargs)
        _missing(removal.paths)

    monkeypatch.setattr(shutil, "rmtree", unmounts)

    removal.worker().run_pass()

    assert not removal.world.db.import_folder_removed(removal.world.sam)


def test_a_disk_that_goes_during_a_quiet_pass_does_not_count_it(
    removal: Removal, monkeypatch: pytest.MonkeyPatch
) -> None:
    removal.close_sam()
    worker = removal.worker()
    _passes(worker, QUIET_PASSES)
    real = cast("Callable[..., object]", account_removal.sweep_art_files)
    mark = removal.paths.music_library_dir / MARK_FILE

    def then_unmount(*args: object) -> object:
        removed = real(*args)
        mark.unlink()
        return removed

    monkeypatch.setattr(account_removal, "sweep_art_files", then_unmount)

    worker.run_pass()

    assert removal.sam_row() is not None


# ── the import folder, once ────────────────────────────────────────────────


def test_the_import_folder_is_emptied_once(removal: Removal) -> None:
    removal.close_sam()
    worker = removal.worker()
    worker.run_pass()
    folder = removal.world.settings.user_import_dir / "sam"
    assert not folder.exists()
    folder.mkdir()
    (folder / "new.flac").write_bytes(b"a new friend's")

    worker.run_pass()
    removal.worker().run_pass()  # after a restart
    resume_user_deletes(removal.world.db, removal.paths)  # which finishes the deletion

    assert removal.sam_row() is None
    assert (folder / "new.flac").read_bytes() == b"a new friend's"


# ── the folder guards, before and after the import folder was emptied ──────


def _link_over(folder: Path, target: Path) -> None:
    if folder.exists():
        shutil.rmtree(folder)
    folder.symlink_to(target, target_is_directory=True)


def _linked(removal: Removal, base: Path) -> Path:
    """The closed account's folder under ``base`` becomes a link; answers the
    file behind it."""
    target = removal.world.settings.music_library_dir.parent / "elsewhere"
    target.mkdir()
    (target / "song.flac").write_bytes(b"behind the link")
    _link_over(base / "sam", target)
    return target / "song.flac"


def _holds_alexs(removal: Removal, base: Path) -> Path:
    """Alex's folder under ``base`` is a link into the closed account's; answers
    the file in it. Only the guards see this."""
    inside = base / "sam" / "inside"
    inside.mkdir(parents=True)
    (inside / "song.flac").write_bytes(b"Alex's")
    _link_over(base / "sam-2", inside)
    return inside / "song.flac"


_Arrange = Callable[[Removal, Path], Path]


@pytest.mark.parametrize("arrange", [_linked, _holds_alexs])
def test_an_import_folder_still_to_be_emptied_is_guarded(
    removal: Removal, arrange: _Arrange
) -> None:
    removal.close_sam()
    song = arrange(removal, removal.world.settings.user_import_dir)
    content, files = song.read_bytes(), removal.files()
    rows = dump(removal.world.db)

    _passes(removal.worker(), 2)

    assert song.read_bytes() == content
    assert removal.files() == files
    assert dump(removal.world.db) == rows


@pytest.mark.parametrize("arrange", [_linked, _holds_alexs])
def test_the_music_folder_stays_guarded_after_the_import_folder_was_emptied(
    removal: Removal, arrange: _Arrange
) -> None:
    removal.close_sam()
    worker = removal.worker()
    worker.run_pass()
    late = removal.world.settings.music_library_dir / ".uploads" / str(removal.world.sam) / "late"
    late.parent.mkdir(parents=True)
    late.write_bytes(b"late")
    song = arrange(removal, removal.world.settings.music_library_dir)
    content = song.read_bytes()

    _passes(worker, QUIET_PASSES + 1)

    assert song.read_bytes() == content
    assert late.exists()
    assert removal.sam_row() is not None


def _close_and_link_a_new_import_folder(removal: Removal) -> tuple[Path, Path]:
    """The account is removed, then a new person's linked import folder stands
    where its own was."""
    removal.close_sam()
    removal.worker().run_pass()
    imports = removal.world.settings.user_import_dir
    song = _linked(removal, imports)
    return imports / "sam", song


def test_a_link_put_where_the_import_folder_was_does_not_hold_the_row(removal: Removal) -> None:
    link, song = _close_and_link_a_new_import_folder(removal)
    worker = removal.worker()

    _passes(worker, QUIET_PASSES)

    assert removal.sam_row() is None
    assert link.is_symlink()
    assert song.read_bytes() == b"behind the link"


def test_a_link_put_where_the_import_folder_was_does_not_stop_a_restart(
    removal: Removal,
) -> None:
    link, song = _close_and_link_a_new_import_folder(removal)

    resume_user_deletes(removal.world.db, removal.paths)

    assert removal.sam_row() is None
    assert link.is_symlink()
    assert song.read_bytes() == b"behind the link"


def test_a_link_put_where_the_import_folder_was_does_not_stop_users_delete(
    removal: Removal, tmp_path: Path
) -> None:
    link, song = _close_and_link_a_new_import_folder(removal)
    settings = removal.world.settings
    for key in RECORDED_ROOT_KEYS:
        removal.world.db.set_setting(key, str(Path(getattr(settings, key)).resolve()))

    done = run_cli(settings, tmp_path, "users", "delete", "sam", confirm=lambda _: "sam")

    assert done.code == 0, done.err
    assert removal.sam_row() is None
    assert link.is_symlink()
    assert song.read_bytes() == b"behind the link"


# ── the empty row ──────────────────────────────────────────────────────────


def test_the_empty_row_goes_after_fifteen_quiet_passes_in_a_row(removal: Removal) -> None:
    removal.close_sam()
    was = before(removal)
    worker = removal.worker()
    worker.run_pass()  # removes
    _passes(worker, QUIET_PASSES - 1)
    late = removal.world.settings.music_library_dir / "sam" / "late.flac"
    late.parent.mkdir()
    late.write_bytes(b"late")

    worker.run_pass()  # finds something
    _passes(worker, QUIET_PASSES - 1)
    assert removal.sam_row() is not None
    worker.run_pass()

    assert removal.sam_row() is None
    assert_only_sam_went(removal, was)


def test_a_pass_that_fails_starts_the_quiet_count_again(
    removal: Removal, monkeypatch: pytest.MonkeyPatch
) -> None:
    removal.close_sam()
    worker = removal.worker()
    _passes(worker, QUIET_PASSES)
    _raise_once(monkeypatch, "remove_files", OSError("busy"), after=False)

    worker.run_pass()
    _passes(worker, QUIET_PASSES - 1)

    assert removal.sam_row() is not None


def test_a_folder_that_cannot_be_looked_at_is_not_a_quiet_pass(
    removal: Removal, monkeypatch: pytest.MonkeyPatch
) -> None:
    removal.close_sam()
    worker = removal.worker()
    _passes(worker, QUIET_PASSES)
    real = cast("Callable[..., object]", account_removal.check_delete_guards)

    def hidden_after_the_guards(*args: object, **kwargs: object) -> None:
        real(*args, **kwargs)
        shutil.rmtree(removal.paths.music_library_dir / ".uploads")
        (removal.paths.music_library_dir / ".uploads").symlink_to(".uploads")

    monkeypatch.setattr(account_removal, "check_delete_guards", hidden_after_the_guards)

    worker.run_pass()

    assert removal.sam_row() is not None


def test_a_restart_removes_the_empty_row_at_once(removal: Removal) -> None:
    removal.close_sam()
    removal.worker().run_pass()

    resume_user_deletes(removal.world.db, removal.paths)

    assert removal.sam_row() is None


# ── what an idle server pays ───────────────────────────────────────────────


@pytest.mark.parametrize("closed", [False, True])
def test_a_pass_with_nothing_to_remove_opens_no_write_transaction(
    removal: Removal, monkeypatch: pytest.MonkeyPatch, closed: bool
) -> None:
    worker = removal.worker()
    if closed:
        removal.close_sam()
        worker.run_pass()
    connect = removal.world.db._connection
    writes: list[dict] = []

    def watched(**options: bool) -> object:
        if any(options.values()):
            writes.append(options)
        return connect(**options)

    monkeypatch.setattr(removal.world.db, "_connection", watched)

    _passes(worker, 3)

    assert writes == []


# ── work already past its sign-in check ────────────────────────────────────


def test_what_an_upload_being_received_leaves_is_removed(removal: Removal) -> None:
    world = removal.world
    removal.close_sam()
    was = before(removal)
    worker = removal.worker()
    worker.run_pass()

    staged = world.settings.music_library_dir / ".uploads" / str(world.sam) / "late"
    staged.parent.mkdir(parents=True)
    staged.write_bytes(b"the last bytes")
    sql(
        world.db,
        "INSERT INTO storage_reservations (owner_id, purpose, subject_ref, bytes, created_at) "
        "VALUES (?, 'upload_receive', 'late', 5, 0)",
        (world.sam,),
    )
    _passes(worker, QUIET_PASSES + 1)

    assert removal.sam_row() is None
    assert_only_sam_went(removal, was)


def test_what_an_import_of_one_file_leaves_is_removed(removal: Removal) -> None:
    world = removal.world
    removal.close_sam()
    was = before(removal)
    worker = removal.worker()
    worker.run_pass()

    art = removal.covers.add_album_art(picture(90), owner_id=world.sam)
    path = must(world.db.get_cover_art_by_id(art)).file_path
    add_track(world.db, world.settings, world.sam, title="Late", cover_art_id=art)
    _passes(worker, QUIET_PASSES + 1)

    assert removal.sam_row() is None
    assert not path.exists()
    assert_only_sam_went(removal, was)


# ── requests, the schedule and the stop ────────────────────────────────────


def test_a_requested_pass_never_counts_as_quiet(removal: Removal) -> None:
    removal.close_sam()
    worker = removal.worker(clock=ManualClock())
    worker.run_pass()

    for _ in range(QUIET_PASSES * 2):
        ticket = worker.request(removal.world.sam)
        worker.run_step()
        assert ticket.result(0) is True

    assert removal.sam_row() is not None


def test_a_requested_pass_that_finds_something_starts_the_quiet_count_again(
    removal: Removal,
) -> None:
    removal.close_sam()
    worker = removal.worker(clock=ManualClock())
    _passes(worker, QUIET_PASSES)
    late = removal.world.settings.music_library_dir / "sam" / "late.flac"
    late.parent.mkdir()
    late.write_bytes(b"late")

    worker.request(removal.world.sam)
    worker.run_step()
    _passes(worker, QUIET_PASSES - 1)

    assert removal.sam_row() is not None


def test_an_unproven_disk_seen_by_a_requested_pass_starts_every_count_again(
    removal: Removal,
) -> None:
    removal.close_sam()
    worker = removal.worker(clock=ManualClock())
    _passes(worker, QUIET_PASSES)
    removal.world.db.mark_user_deleting(removal.world.alex, 1)
    mark = removal.paths.music_library_dir / MARK_FILE
    value = mark.read_bytes()
    mark.unlink()
    worker.request(removal.world.alex)
    worker.run_step()
    mark.write_bytes(value)

    worker.run_pass()

    assert removal.sam_row() is not None


def test_passes_are_a_minute_apart_however_often_the_worker_is_woken(
    removal: Removal,
) -> None:
    removal.close_sam()
    clock = ManualClock()
    worker = removal.worker(clock=clock)

    worker.request(removal.world.alex)
    assert worker.run_step() == 60
    clock.advance(59)
    assert worker.run_step() == 1
    assert removal.sam_has_rows()
    clock.advance(1)
    assert worker.run_step() == 60
    assert not removal.sam_has_rows()


def test_a_failed_requested_pass_answers_false(
    removal: Removal, monkeypatch: pytest.MonkeyPatch
) -> None:
    removal.close_sam()
    _raise_once(monkeypatch, "remove_files", OSError("busy"), after=False)
    worker = removal.worker(clock=ManualClock())

    ticket = worker.request(removal.world.sam)
    worker.run_step()

    assert ticket.result(0) is False


def test_a_stop_answers_whoever_is_waiting(removal: Removal) -> None:
    worker = removal.worker()
    queued = worker.request(removal.world.sam)

    worker.request_stop()

    assert queued.result(0) is False
    assert worker.request(removal.world.sam).result(0) is False
