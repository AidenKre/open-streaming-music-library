"""``users delete`` and ``library write-marks`` against the disk marks."""

from collections.abc import Callable
from pathlib import Path

import pytest

from app.core.instance_lock import acquire_instance_lock
from app.database.database import Database
from app.services import user_delete
from app.services.disk_marks import MARK_FILE, MARK_KEY, disk_mark_problem
from app.services.user_delete import DeletePaths, DiskNotProven, run_user_delete
from tests.cli_fixtures import CliResult, run_cli, sql
from tests.rows import must
from tests.user_delete_world import World, dump, exists


def _delete(world: World, tmp_path: Path, confirm: Callable[[str], str]) -> CliResult:
    return run_cli(world.settings, tmp_path, "users", "delete", "Sam", confirm=confirm)


def _write_marks(world: World, tmp_path: Path) -> CliResult:
    return run_cli(world.settings, tmp_path, "library", "write-marks")


def _marks(world: World) -> tuple[Path, Path]:
    return (
        world.settings.music_library_dir / MARK_FILE,
        world.settings.user_import_dir / MARK_FILE,
    )


def _sam_untouched(world: World, before: dict) -> None:
    assert dump(world.db) == before
    assert exists(world.files["sam_music"]) and world.files["sam_import"].exists()


@pytest.mark.parametrize(
    "which,folder",
    [(0, "music folder (MUSIC_LIBRARY_DIR)"), (1, "user import folder (USER_IMPORT_DIR)")],
)
@pytest.mark.parametrize("content,reason", [(None, "is missing"), ("other", "is different")])
def test_users_delete_refuses_with_a_missing_or_different_mark(
    user_delete_world: World,
    tmp_path: Path,
    which: int,
    folder: str,
    content: str | None,
    reason: str,
) -> None:
    mark = _marks(user_delete_world)[which]
    if content is None:
        mark.unlink()
    else:
        mark.write_text(content)
    before = dump(user_delete_world.db)
    asked = []

    def confirm(text: str) -> str:
        asked.append(text)
        return "Sam"

    result = _delete(user_delete_world, tmp_path, confirm)

    assert result.code == 1
    assert f"in the {folder} {reason}" in result.err
    assert result.err.count("Account deletion is stopped") == 1
    assert asked == []
    _sam_untouched(user_delete_world, before)


def test_a_disk_gone_while_the_name_is_typed_deletes_nothing(
    user_delete_world: World, tmp_path: Path
) -> None:
    before = dump(user_delete_world.db)

    def confirm(text: str) -> str:
        _marks(user_delete_world)[0].unlink()
        return "Sam"

    result = _delete(user_delete_world, tmp_path, confirm)

    assert result.code == 1
    assert "Account deletion is stopped" in result.err
    _sam_untouched(user_delete_world, before)


def test_the_delete_itself_refuses_before_it_marks_the_user(user_delete_world: World) -> None:
    _marks(user_delete_world)[0].unlink()
    before = dump(user_delete_world.db)

    with pytest.raises(DiskNotProven):
        run_user_delete(
            user_delete_world.db,
            user_delete_world.sam,
            DeletePaths.from_settings(user_delete_world.settings),
        )

    _sam_untouched(user_delete_world, before)


def test_a_disk_gone_during_a_delete_keeps_the_rows_and_a_rerun_finishes(
    user_delete_world: World, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    world = user_delete_world
    paths = DeletePaths.from_settings(world.settings)
    music, away = paths.music_library_dir, tmp_path / "away"
    count = "SELECT count(*) FROM tracks WHERE owner_id = ?"
    steps = list(user_delete.STEPS)

    def lose_the_disk_first(*args: *tuple[Database, dict, DeletePaths]) -> None:
        music.rename(away)
        user_delete.remove_files(*args)

    patched = [lose_the_disk_first if s is user_delete.remove_files else s for s in steps]
    monkeypatch.setattr(user_delete, "STEPS", patched)

    with pytest.raises(DiskNotProven):
        run_user_delete(world.db, world.sam, paths)

    assert must(world.db.get_user(world.sam))["deleting_at"] is not None
    assert sql(world.db, count, (world.sam,)) == [(2,)]

    away.rename(music)
    monkeypatch.setattr(user_delete, "STEPS", steps)
    run_user_delete(world.db, world.sam, paths)

    assert world.db.get_user(world.sam) is None
    assert sql(world.db, count, (world.sam,)) == [(0,)]
    assert not exists(world.files["sam_music"])
    assert world.files["alex_master"].exists()


def test_write_marks_stores_a_new_value_and_users_delete_works_again(
    user_delete_world: World, tmp_path: Path
) -> None:
    old = user_delete_world.db.read_setting(MARK_KEY)
    for mark in _marks(user_delete_world):
        mark.unlink()

    result = _write_marks(user_delete_world, tmp_path)

    assert result.code == 0, result.err
    value = user_delete_world.db.read_setting(MARK_KEY)
    assert value and value != old
    assert [mark.read_text() for mark in _marks(user_delete_world)] == [value, value]
    deleted = _delete(user_delete_world, tmp_path, lambda _: "Sam")
    assert deleted.code == 0, deleted.err


def test_write_marks_refuses_beside_a_running_server(
    user_delete_world: World, tmp_path: Path
) -> None:
    _marks(user_delete_world)[0].unlink()
    before = dump(user_delete_world.db)
    lock = acquire_instance_lock(user_delete_world.settings.app_data_dir)
    try:
        result = _write_marks(user_delete_world, tmp_path)
    finally:
        lock.release()

    assert result.code == 1
    assert "Another OSML process" in result.err and "nothing was written" in result.err
    assert not _marks(user_delete_world)[0].exists()
    assert dump(user_delete_world.db) == before


def test_write_marks_refuses_folders_other_than_the_servers(
    user_delete_world: World, tmp_path: Path
) -> None:
    user_delete_world.db.set_setting("music_library_dir", str(tmp_path / "srv"))
    _marks(user_delete_world)[0].unlink()
    before = dump(user_delete_world.db)

    result = _write_marks(user_delete_world, tmp_path)

    assert result.code == 1
    assert "differs from the server's" in result.err
    assert not _marks(user_delete_world)[0].exists()
    assert dump(user_delete_world.db) == before


def test_write_marks_creates_no_folder_and_keeps_deletion_refused_when_one_is_missing(
    user_delete_world: World, tmp_path: Path
) -> None:
    imports = user_delete_world.settings.user_import_dir
    moved = imports.rename(tmp_path / "elsewhere")
    old = user_delete_world.db.read_setting(MARK_KEY)

    result = _write_marks(user_delete_world, tmp_path)

    assert result.code == 1
    assert "The marks could not be written" in result.err
    assert not imports.exists() and moved.is_dir()
    assert user_delete_world.db.read_setting(MARK_KEY) == old
    paths = DeletePaths.from_settings(user_delete_world.settings)
    assert disk_mark_problem(user_delete_world.db, paths.music_library_dir, imports)


def test_library_check_does_not_list_the_mark_file(
    user_delete_world: World, tmp_path: Path
) -> None:
    result = run_cli(user_delete_world.settings, tmp_path, "library", "check")

    assert MARK_FILE not in result.out + result.err
    assert "Alex: files no track uses:" in result.out
