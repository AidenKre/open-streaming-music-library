"""A delete that fails part-way.

- Art a user's track gained after step 1's capture (for example from the
  startup backfill while the user was left ``deleting``) is still released by
  step 3, so neither its row nor its file leaks.
- An ``OSError`` in step 2 (a file that cannot be removed) is reported by the
  CLI as a clean error, not a traceback; the user stays ``deleting``.
- Step 2 reads the user's UUIDs with reads that raise: a failed read aborts
  the step (and a rerun redoes it) instead of silently skipping the staging
  and transcode-cache cleanup.
"""

import re
import shutil
import sqlite3
from collections.abc import Callable, Mapping
from pathlib import Path
from typing import TYPE_CHECKING, NoReturn

import pytest

from app.database import Database
from app.services import user_delete
from app.services.user_delete import DeletePaths, run_user_delete
from tests.cli_fixtures import run_cli, sql
from tests.crash import Crash
from tests.rows import must
from tests.sqlite_helpers import sqlite_error
from tests.user_delete_world import World

if TYPE_CHECKING:
    from _typeshed import SupportsLenAndGetItem


def _paths(world: World) -> DeletePaths:
    return DeletePaths.from_settings(world.settings)


def _crash_after_mark(world: World, monkeypatch: pytest.MonkeyPatch) -> None:
    original = list(user_delete.STEPS)

    def crashing(*args: *tuple[Database, dict, DeletePaths], **kwargs: object) -> NoReturn:
        original[0](*args, **kwargs)
        raise Crash()

    monkeypatch.setattr(user_delete, "STEPS", [crashing, *original[1:]])
    with pytest.raises(Crash):
        run_user_delete(world.db, world.sam, _paths(world))
    monkeypatch.setattr(user_delete, "STEPS", original)


def test_art_gained_after_the_capture_is_released(
    user_delete_world: World, monkeypatch: pytest.MonkeyPatch
) -> None:
    _crash_after_mark(user_delete_world, monkeypatch)
    late = user_delete_world.settings.app_data_dir / "cover_art" / ("f" * 64 + ".jpg")
    late.write_bytes(b"late art")
    late_id = user_delete_world.db.insert_cover_art(
        sha256="f" * 64, phash="1" * 16, phash_prefix="11", file_path=str(late)
    )
    sql(
        user_delete_world.db,
        "UPDATE trackmetadata SET cover_art_id = ? WHERE uuid_id = ?",
        (late_id, user_delete_world.sam_uuids[0]),
    )

    run_user_delete(user_delete_world.db, user_delete_world.sam, _paths(user_delete_world))

    assert sql(
        user_delete_world.db, "SELECT count(*) FROM cover_arts WHERE id = ?", (late_id,)
    ) == [(0,)]
    assert not late.exists()
    assert user_delete_world.art["a"][1].exists()  # still Alex's


def test_an_os_error_in_step_2_is_a_clean_cli_error(
    user_delete_world: World, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    real_rmtree: Callable[..., None] = shutil.rmtree

    def refuse(path: str | Path, *args: bool, **kwargs: bool) -> None:
        if str(path) == str(user_delete_world.files["sam_music"]):
            raise PermissionError(13, "Permission denied", str(path))
        return real_rmtree(path, *args, **kwargs)

    monkeypatch.setattr(user_delete.shutil, "rmtree", refuse)

    result = run_cli(
        user_delete_world.settings, tmp_path, "users", "delete", "Sam", confirm=lambda _: "Sam"
    )

    assert result.code == 1
    assert "Permission denied" in result.err
    assert "Traceback" not in result.err
    assert must(user_delete_world.db.get_user(user_delete_world.sam))["deleting_at"] is not None


_UUID_READ = re.compile(r"uuid_id\s+FROM\s+(tracks|track_tombstones)\b", re.IGNORECASE)


@pytest.mark.parametrize("table", ["tracks", "track_tombstones"])
def test_a_failed_uuid_read_aborts_step_2(
    user_delete_world: World, monkeypatch: pytest.MonkeyPatch, table: str
) -> None:
    """A transient ``database is locked`` on the UUID read must not be read
    as "the user has no tracks"."""
    real_connect = sqlite3.connect

    class Locked(sqlite3.Connection):
        def execute(
            self, statement: str, *args: "SupportsLenAndGetItem[object] | Mapping[str, object]"
        ) -> sqlite3.Cursor:
            match = _UUID_READ.search(statement)
            if match and match.group(1) == table:
                raise sqlite_error("database is locked")
            return super().execute(statement, *args)

    monkeypatch.setattr(
        "app.database.core.sqlite3.connect",
        lambda *a, **k: real_connect(*a, factory=Locked, **k),
    )

    with pytest.raises(sqlite3.OperationalError):
        run_user_delete(user_delete_world.db, user_delete_world.sam, _paths(user_delete_world))

    monkeypatch.undo()
    assert user_delete_world.files["sam_cache"].exists()  # untouched, so a rerun can find it
    assert must(user_delete_world.db.get_user(user_delete_world.sam))["deleting_at"] is not None
    assert sql(
        user_delete_world.db,
        "SELECT count(*) FROM tracks WHERE owner_id = ?",
        (user_delete_world.sam,),
    ) == [(2,)]
