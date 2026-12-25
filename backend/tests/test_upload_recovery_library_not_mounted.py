"""Upload commit recovery with the library not mounted: a file that is missing
together with the folder that holds it is unknown, never gone. The journal stays
as it is, and the next start with the library back finishes it."""

import os
from collections.abc import Iterator
from contextlib import contextmanager
from pathlib import Path

import pytest

from app.services.upload_janitor import UploadJanitor
from tests.identity_worker_fixtures import sql
from tests.test_upload_recovery import assert_imported_once
from tests.test_upload_recovery_validate import assert_safe_failure
from tests.upload_commit_fixtures import NOW, journal, library_root, reservations
from tests.upload_recovery_fixtures import World
from tests.upload_validation_fixtures import item_row


@pytest.fixture
def world(recovery_world: World) -> World:
    return recovery_world


@contextmanager
def _away(folder: Path) -> Iterator[None]:
    aside = folder.parent / f"{folder.name}-aside"
    folder.rename(aside)
    yield
    aside.rename(folder)


@contextmanager
def _music_away(music: Path) -> Iterator[None]:
    """An empty mount point, in which the start makes its own empty folder."""
    with _away(music):
        (music / ".uploads").mkdir(parents=True)
        yield
        (music / ".uploads").rmdir()
        music.rmdir()


def _start(world: World) -> None:
    """The two start-up steps that read commit journals."""
    world.recover()
    UploadJanitor(
        world.db,
        uploads_root=world.music / ".uploads",
        music_library_dir=world.music,
        cover_art=world.cover_art,
        clock=lambda: NOW,
        journal_grace_s=0,
        expire=False,
    ).run_once()


def _link_library(world: World, commit: dict) -> Path:
    """The owner's library folder becomes a link; the folder it leads to."""
    root = library_root(world.db, world.music, commit["owner_id"])
    real = world.music / "real-library"
    root.rename(real)
    root.symlink_to(real, target_is_directory=True)
    return real


def _state(world: World, commit: dict) -> tuple[dict, dict, list[dict]]:
    return (
        journal(world.db, commit),
        item_row(world.db, commit),
        reservations(world.db, commit["owner_id"]),
    )


@pytest.mark.parametrize("point", ["before_link", "after_link", "after_work_unlink"])
def test_an_import_waits_for_the_library_and_is_finished_once_it_is_back(
    world: World, point: str
) -> None:
    commit = world.crash_at(point)
    before = _state(world, commit)

    with _music_away(world.music):
        _start(world)
        assert _state(world, commit) == before

    _start(world)

    assert_imported_once(world, commit, before[0]["final_path"])


@pytest.mark.parametrize("linked", [False, True])
def test_a_placed_file_is_gone_only_when_its_library_folder_is_there(
    world: World, linked: bool
) -> None:
    commit = world.crash_at("after_work_unlink")
    before = _state(world, commit)
    folder = library_root(world.db, world.music, commit["owner_id"])
    if linked:
        folder = _link_library(world, commit)

    with _away(folder):
        _start(world)
        assert _state(world, commit) == before

    os.unlink(before[0]["final_path"])
    world.recover()

    assert_safe_failure(world, commit, version_before=before[1]["review_version"], final_kept=True)


def _failed_with_its_file_placed(world: World) -> dict:
    """The server died after it recorded the failure and before it removed the file."""
    commit = world.crash_at("after_work_unlink")
    owned = (commit["owner_id"], commit["op"])
    sql(
        world.db,
        "UPDATE upload_commit_journal SET state = 'failed'"
        " WHERE owner_id = ? AND operation_uuid = ?",
        owned,
    )
    sql(
        world.db,
        "UPDATE upload_items SET state = 'review_ready' WHERE owner_id = ? AND item_uuid = ?",
        (commit["owner_id"], commit["item_uuid"]),
    )
    return commit


def _journals(world: World) -> list[dict]:
    return sql(world.db, "SELECT operation_uuid FROM upload_commit_journal")


@pytest.mark.parametrize("away", ["music folder", "library folder"])
def test_the_file_of_a_failed_import_is_removed_once_the_library_is_back(
    world: World, away: str
) -> None:
    commit = _failed_with_its_file_placed(world)
    before = journal(world.db, commit)
    final = before["final_path"]
    root = library_root(world.db, world.music, commit["owner_id"])

    with _music_away(world.music) if away == "music folder" else _away(root):
        _start(world)
        assert journal(world.db, commit) == before

    assert os.path.isfile(final)
    _start(world)

    assert not os.path.lexists(final)
    assert _journals(world) == []


def test_the_upload_of_a_finished_import_counts_until_it_is_removed(world: World) -> None:
    commit = world.crash_at("after_insert_commit")
    before = _state(world, commit)
    assert [row["purpose"] for row in before[2]] == ["upload_source"]

    with _music_away(world.music):
        _start(world)
        assert _state(world, commit) == before

    _start(world)

    assert not commit["source"].exists()
    assert reservations(world.db, commit["owner_id"]) == []
    assert _journals(world) == []
