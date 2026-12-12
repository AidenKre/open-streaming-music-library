"""``users delete`` acts only on the server's own tree.

The server records its resolved ``music_library_dir``, ``import_dir`` and
``user_import_dir`` in ``app_settings`` at startup. ``users delete`` refuses,
naming both paths, when its own resolved roots differ (a split environment:
systemd/docker gives the server one tree, the admin's shell another). When
nothing is recorded yet (the server never started) it proceeds as before.
Other CLI commands are unaffected.
"""

import sqlite3
from pathlib import Path

import pytest
from fastapi.testclient import TestClient

from tests.cli_fixtures import CliResult, run_cli
from tests.conftest import ConfigureApp
from tests.rows import must
from tests.user_delete_world import World, dump, exists

ROOTS = ("music_library_dir", "import_dir", "user_import_dir")


def _record(world: World, **paths: Path | str) -> None:
    for key in ROOTS:
        world.db.set_setting(key, str(paths.get(key, getattr(world.settings, key).resolve())))


def _delete(world: World, tmp_path: Path) -> CliResult:
    return run_cli(world.settings, tmp_path, "users", "delete", "Sam", confirm=lambda _: "Sam")


def test_the_server_records_its_resolved_roots_at_startup(
    configure_app: ConfigureApp, tmp_path: Path
) -> None:
    main = configure_app()
    with TestClient(main.app) as client:
        db = client.app.state.database

    assert db.get_setting("music_library_dir") == str((tmp_path / "music").resolve())
    assert db.get_setting("import_dir") == str((tmp_path / "import").resolve())
    assert db.get_setting("user_import_dir") == str((tmp_path / "import-users").resolve())


@pytest.mark.parametrize("root", ROOTS)
def test_delete_refuses_when_a_root_differs_from_the_servers(
    user_delete_world: World, tmp_path: Path, root: str
) -> None:
    server_side = tmp_path / "srv" / root
    _record(user_delete_world, **{root: server_side})
    before = dump(user_delete_world.db)

    result = _delete(user_delete_world, tmp_path)

    assert result.code == 1
    assert str(server_side) in result.err
    assert str(getattr(user_delete_world.settings, root).resolve()) in result.err
    assert dump(user_delete_world.db) == before
    assert (
        exists(user_delete_world.files["sam_music"])
        and user_delete_world.files["sam_import"].exists()
    )


def test_delete_proceeds_when_the_roots_match(user_delete_world: World, tmp_path: Path) -> None:
    _record(user_delete_world)

    result = _delete(user_delete_world, tmp_path)

    assert result.code == 0, result.err
    assert user_delete_world.db.get_user(user_delete_world.sam) is None


def test_delete_proceeds_when_the_server_never_recorded_its_roots(
    user_delete_world: World, tmp_path: Path
) -> None:
    result = _delete(user_delete_world, tmp_path)

    assert result.code == 0, result.err
    assert user_delete_world.db.get_user(user_delete_world.sam) is None


def test_other_commands_ignore_a_root_mismatch(user_delete_world: World, tmp_path: Path) -> None:
    _record(user_delete_world, music_library_dir=tmp_path / "srv" / "music")

    result = run_cli(user_delete_world.settings, tmp_path, "users", "disable", "Sam")

    assert result.code == 0, result.err
    assert must(user_delete_world.db.get_user(user_delete_world.sam))["disabled_at"] is not None


# The guard fails closed, and both sides of the comparison are normalized
# with resolve().


def _sam_untouched(world: World) -> None:
    assert world.db.get_user(world.sam) is not None
    assert exists(world.files["sam_music"]) and world.files["sam_import"].exists()


def test_delete_refuses_when_the_recorded_roots_cannot_be_read(
    user_delete_world: World, tmp_path: Path
) -> None:
    _record(user_delete_world)
    conn = sqlite3.connect(user_delete_world.db.context.database_path)
    conn.execute("DROP TABLE app_settings")
    conn.commit()
    conn.close()

    result = _delete(user_delete_world, tmp_path)

    assert result.code == 1
    assert "could not read the server's recorded folders" in result.err
    _sam_untouched(user_delete_world)


@pytest.mark.parametrize("value", ["", "relative/music", "\x00"])
def test_delete_refuses_when_a_recorded_root_cannot_be_parsed(
    user_delete_world: World, tmp_path: Path, value: str
) -> None:
    _record(user_delete_world, music_library_dir=value)

    result = _delete(user_delete_world, tmp_path)

    assert result.code == 1
    assert "could not read the server's recorded folders" in result.err
    _sam_untouched(user_delete_world)


def _alias(world: World, tmp_path: Path, key: str, how: str) -> Path:
    real = getattr(world.settings, key).resolve()
    if how == "symlink":
        link = tmp_path / f"link-to-{key}"
        link.symlink_to(real, target_is_directory=True)
        return link
    return real.parent / "." / ".." / real.parent.name / real.name  # a "..": same directory


@pytest.mark.parametrize("how", ["symlink", "dotdot"])
@pytest.mark.parametrize("root", ROOTS)
def test_a_recorded_root_spelled_differently_but_naming_the_same_folder_matches(
    user_delete_world: World, tmp_path: Path, root: str, how: str
) -> None:
    alias = _alias(user_delete_world, tmp_path, root, how)
    assert str(alias) != str(getattr(user_delete_world.settings, root).resolve())
    _record(user_delete_world, **{root: alias})

    result = _delete(user_delete_world, tmp_path)

    assert result.code == 0, result.err
    assert user_delete_world.db.get_user(user_delete_world.sam) is None
