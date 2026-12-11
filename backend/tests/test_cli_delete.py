"""``users delete <name>`` from the CLI.

Stopped server only: it takes the startup flock and refuses while it is held.
It prints the track count and folder size and requires the typed username.
"""

import os
from collections.abc import Callable
from pathlib import Path
from typing import NoReturn

import pytest

from app.core.instance_lock import acquire_instance_lock
from app.database.database import Database
from app.services import user_delete
from app.services.user_delete import DeletePaths
from tests.cli_fixtures import CliResult, cli_settings, run_cli
from tests.crash import Crash
from tests.user_delete_world import World, dump, exists


def _confirm(answer: str) -> Callable[[str], str]:
    asked: list[str] = []

    def confirm(text: str) -> str:
        asked.append(text)
        return answer

    confirm.asked = asked
    return confirm


def _delete(world: World, tmp_path: Path, answer: str = "Sam") -> CliResult:
    confirm = _confirm(answer)
    result = run_cli(world.settings, tmp_path, "users", "delete", "Sam", confirm=confirm)
    result.prompts = confirm.asked
    return result


def _lock_is_free(world: World) -> bool:
    lock = acquire_instance_lock(world.settings.app_data_dir)
    lock.release()
    return True


def _folder_bytes(root: str | os.PathLike[str]) -> int:
    total = 0
    for directory, _dirs, files in os.walk(root, followlinks=False):
        for name in files:
            path = os.path.join(directory, name)
            if not os.path.islink(path):
                total += os.path.getsize(path)
    return total


def test_delete_shows_the_size_asks_for_the_name_and_deletes(
    user_delete_world: World, tmp_path: Path
) -> None:
    size = _folder_bytes(user_delete_world.files["sam_music"])

    result = _delete(user_delete_world, tmp_path)

    assert result.code == 0, result.err
    assert "2 tracks" in result.out
    assert f"{size} bytes" in result.out
    assert len(result.prompts) == 1 and "Sam" in result.prompts[0]
    assert user_delete_world.db.get_user(user_delete_world.sam) is None
    assert user_delete_world.db.get_user(user_delete_world.alex) is not None
    assert not exists(user_delete_world.files["sam_music"])
    assert user_delete_world.files["alex_master"].exists()
    assert _lock_is_free(user_delete_world)


def test_a_file_gone_during_the_size_walk_is_skipped(
    user_delete_world: World, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    folder = user_delete_world.files["sam_music"]
    gone = next(
        os.path.join(directory, name)
        for directory, _dirs, files in os.walk(folder, followlinks=False)
        for name in files
        if not os.path.islink(os.path.join(directory, name))
    )
    rest = _folder_bytes(folder) - os.path.getsize(gone)
    real_getsize = os.path.getsize

    def getsize(path: str | os.PathLike[str]) -> int:
        if os.fspath(path) == gone:
            raise FileNotFoundError(2, "No such file or directory", path)
        return real_getsize(path)

    monkeypatch.setattr(os.path, "getsize", getsize)

    result = _delete(user_delete_world, tmp_path)

    assert "Could not finish deleting" not in result.err
    assert result.code == 0, result.err
    assert f"{rest} bytes" in result.out
    assert len(result.prompts) == 1 and "Sam" in result.prompts[0]
    assert user_delete_world.db.get_user(user_delete_world.sam) is None


def test_a_file_that_cannot_be_measured_during_the_size_walk_is_not_skipped(
    user_delete_world: World, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    # Only a file that vanished is skipped: another error would make the shown
    # size wrong, so the command ends as it does for any file error.
    folder = user_delete_world.files["sam_music"]
    unreadable = next(
        os.path.join(directory, name)
        for directory, _dirs, files in os.walk(folder, followlinks=False)
        for name in files
        if not os.path.islink(os.path.join(directory, name))
    )
    real_getsize = os.path.getsize

    def getsize(path: str | os.PathLike[str]) -> int:
        if os.fspath(path) == unreadable:
            raise PermissionError(13, "Permission denied", path)
        return real_getsize(path)

    monkeypatch.setattr(os.path, "getsize", getsize)

    result = _delete(user_delete_world, tmp_path)

    assert result.code == 1
    assert "Could not finish deleting Sam" in result.err
    assert result.prompts == []
    assert user_delete_world.db.get_user(user_delete_world.sam) is not None


@pytest.mark.parametrize("answer", ["sam", "", "Sam ", "Alex"])
def test_a_wrong_confirmation_changes_nothing(
    user_delete_world: World, tmp_path: Path, answer: str
) -> None:
    before = dump(user_delete_world.db)

    result = _delete(user_delete_world, tmp_path, answer)

    assert result.code == 1
    assert "did not match" in result.err
    assert dump(user_delete_world.db) == before
    assert all(exists(p) for p in user_delete_world.files.values())
    assert _lock_is_free(user_delete_world)


def test_delete_refuses_while_the_server_holds_the_flock(
    user_delete_world: World, tmp_path: Path
) -> None:
    before = dump(user_delete_world.db)
    lock = acquire_instance_lock(user_delete_world.settings.app_data_dir)
    try:
        result = _delete(user_delete_world, tmp_path)
    finally:
        lock.release()

    assert result.code == 1
    assert "server" in result.err and "osml.lock" in result.err
    assert result.prompts == []
    assert dump(user_delete_world.db) == before
    assert all(exists(p) for p in user_delete_world.files.values())


def test_delete_refuses_a_symlinked_root_before_asking(
    user_delete_world: World, tmp_path: Path
) -> None:
    import shutil

    shutil.rmtree(user_delete_world.files["sam_music"])
    user_delete_world.files["sam_music"].symlink_to(
        user_delete_world.files["alex_music"], target_is_directory=True
    )
    before = dump(user_delete_world.db)

    result = _delete(user_delete_world, tmp_path)

    assert result.code == 1
    assert result.prompts == []
    assert dump(user_delete_world.db) == before
    assert user_delete_world.files["alex_master"].exists()
    assert _lock_is_free(user_delete_world)


@pytest.mark.parametrize("step", [1, 2, 3, 4])
def test_a_crash_after_a_step_then_the_cli_again_converges(
    user_delete_world: World, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, step: int
) -> None:
    original = list(user_delete.STEPS)

    def crashing(db: Database, user: dict, paths: DeletePaths) -> NoReturn:
        original[step - 1](db, user, paths)
        raise Crash()

    patched = list(original)
    patched[step - 1] = crashing
    monkeypatch.setattr(user_delete, "STEPS", patched)
    with pytest.raises(Crash):
        _delete(user_delete_world, tmp_path)
    monkeypatch.setattr(user_delete, "STEPS", original)
    assert _lock_is_free(user_delete_world)  # a crashed process's flock dies with it

    result = _delete(user_delete_world, tmp_path)

    assert result.code == 0, result.err
    assert user_delete_world.db.get_user(user_delete_world.sam) is None
    assert not user_delete_world.art["b"][1].exists()
    assert user_delete_world.art["a"][1].exists()
    assert not exists(user_delete_world.files["sam_music"])
    assert user_delete_world.files["alex_master"].exists()


def test_after_a_crash_after_step_5_the_user_is_simply_gone(
    user_delete_world: World, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    original = list(user_delete.STEPS)

    def crashing(db: Database, user: dict, paths: DeletePaths) -> NoReturn:
        original[4](db, user, paths)
        raise Crash()

    monkeypatch.setattr(user_delete, "STEPS", [*original[:4], crashing])
    with pytest.raises(Crash):
        _delete(user_delete_world, tmp_path)

    result = _delete(user_delete_world, tmp_path)

    assert result.code == 1
    assert "No user named 'Sam'" in result.err


def test_delete_against_a_missing_data_dir_creates_nothing(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.chdir(tmp_path)
    settings = cli_settings(tmp_path)

    result = run_cli(settings, tmp_path, "users", "delete", "Sam", confirm=lambda _: "Sam")

    assert result.code == 1
    assert "No database" in result.err
    assert not settings.app_data_dir.exists()


def test_remove_matching_uses_a_set_and_keeps_names_that_only_start_like_a_uuid(
    user_delete_world: World, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    sam_cache = user_delete_world.files["sam_cache"]
    uuid = sam_cache.name.split("__q")[0]
    near_misses = [
        sam_cache.parent / f"{uuid}x__q128.m4a",  # starts with the uuid, no marker after it
        sam_cache.parent / f"{uuid[:-1]}__q128.m4a",  # a shorter name: another track's prefix
        user_delete_world.files["sam_edit_temp"].parent / f"{uuid}x.flac",
        user_delete_world.files["sam_edit_temp"].parent / "unrelated.flac",
    ]
    for path in near_misses:
        path.write_bytes(b"x")
    given = []
    real = user_delete._remove_matching

    def recording(
        directory: Path, keys: set[str] | frozenset[str], *args: *tuple[str], **kwargs: bool
    ) -> None:
        given.append(keys)
        return real(directory, keys, *args, **kwargs)

    monkeypatch.setattr(user_delete, "_remove_matching", recording)

    result = _delete(user_delete_world, tmp_path)

    assert result.code == 0, result.err
    assert given and all(isinstance(keys, (set, frozenset)) for keys in given)
    for gone in (
        "sam_cache",
        "sam_default_cache",
        "sam_edit_temp",
        "sam_convert_temp",
        "sam_bare_temp",
    ):
        assert not user_delete_world.files[gone].exists(), gone
    for kept in ("alex_cache", "alex_default_cache", "alex_edit_temp"):
        assert user_delete_world.files[kept].exists(), kept
    assert all(path.exists() for path in near_misses)
