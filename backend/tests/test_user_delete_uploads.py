"""``users delete`` removes the deleted user's .uploads stages (DeletePaths)
before the rows are purged: the staged upload tree of a user is
``MUSIC_LIBRARY_DIR/.uploads/<user id>/``. ``users delete`` removes all of it
in its file step, before the rows go, follows no symlink and never touches
another user's stage or ``.uploads`` itself."""

from collections.abc import Callable
from pathlib import Path
from typing import NoReturn

import pytest

from app.database import Database
from app.services import user_delete
from app.services.user_delete import DeletePaths, DeleteRefused, run_user_delete
from tests.cli_fixtures import sql
from tests.crash import Crash
from tests.user_delete_world import World


def stage(world: World, uid: int, name: str) -> dict[str, Path]:
    root = world.settings.music_library_dir / ".uploads" / str(uid)
    item = root / "batch" / "item"
    item.mkdir(parents=True, exist_ok=True)
    files = {
        "source": item / "source",
        "part": item / "x.part",
        "work": item / "work-op.flac",
        "child": root / "batch" / "child" / "source",
    }
    files["child"].parent.mkdir(parents=True, exist_ok=True)
    for path in files.values():
        path.write_bytes(name.encode())
    return {"root": root, **files}


def test_the_delete_paths_name_the_uploads_tree(
    user_delete_world: World, paths: DeletePaths
) -> None:
    assert paths.uploads_dir == user_delete_world.settings.music_library_dir / ".uploads"


def test_users_delete_removes_the_users_whole_stage_and_only_it(
    user_delete_world: World, paths: DeletePaths
) -> None:
    sam = stage(user_delete_world, user_delete_world.sam, "sam")
    alex = stage(user_delete_world, user_delete_world.alex, "alex")

    run_user_delete(user_delete_world.db, user_delete_world.sam, paths)

    assert not sam["root"].exists()
    for key in ("source", "part", "work", "child"):
        assert alex[key].read_bytes() == b"alex"
    assert (user_delete_world.settings.music_library_dir / ".uploads").is_dir()


def test_the_stage_goes_in_the_file_step_before_the_rows(
    user_delete_world: World, paths: DeletePaths, monkeypatch: pytest.MonkeyPatch
) -> None:
    sam = stage(user_delete_world, user_delete_world.sam, "sam")
    original: list[Callable[..., None]] = list(user_delete.STEPS)

    def crash_after_files(*args: *tuple[Database, dict, DeletePaths], **kwargs: object) -> NoReturn:
        original[1](*args, **kwargs)
        raise Crash()

    monkeypatch.setattr(user_delete, "STEPS", [original[0], crash_after_files, *original[2:]])
    with pytest.raises(Crash):
        run_user_delete(user_delete_world.db, user_delete_world.sam, paths)

    assert not sam["root"].exists()
    assert (
        sql(
            user_delete_world.db,
            "SELECT count(*) AS n FROM upload_items WHERE owner_id = ?",
            (user_delete_world.sam,),
        )[0][0]
        > 0
    )  # rows still there: step 3 not run yet

    monkeypatch.setattr(user_delete, "STEPS", original)
    run_user_delete(user_delete_world.db, user_delete_world.sam, paths)  # the rerun finishes

    assert (
        sql(
            user_delete_world.db,
            "SELECT count(*) AS n FROM upload_items WHERE owner_id = ?",
            (user_delete_world.sam,),
        )[0][0]
        == 0
    )


def test_a_user_without_a_stage_is_deleted(user_delete_world: World, paths: DeletePaths) -> None:
    run_user_delete(user_delete_world.db, user_delete_world.sam, paths)

    assert user_delete_world.db.get_user(user_delete_world.sam) is None


def test_a_symlinked_stage_is_refused_and_followed_nowhere(
    user_delete_world: World, paths: DeletePaths
) -> None:
    alex = stage(user_delete_world, user_delete_world.alex, "alex")
    sam_root = (
        user_delete_world.settings.music_library_dir / ".uploads" / str(user_delete_world.sam)
    )
    sam_root.symlink_to(alex["root"], target_is_directory=True)

    with pytest.raises(DeleteRefused):
        run_user_delete(user_delete_world.db, user_delete_world.sam, paths)

    assert alex["source"].read_bytes() == b"alex"
    assert user_delete_world.db.get_user(user_delete_world.sam) is not None
