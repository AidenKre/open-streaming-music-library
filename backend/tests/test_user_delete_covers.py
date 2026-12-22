"""The covers ``users delete`` removes: the files of exactly the cover art rows it
deletes, thumbnails included, and nothing else in the cover art folder."""

from pathlib import Path
from typing import NoReturn

import pytest

from app.services import user_delete
from app.services.cover_art_thumbnails import THUMBNAIL_SIZES, thumbnail_path
from app.services.user_delete import DeletePaths, run_user_delete
from tests.cli_fixtures import sql
from tests.crash import Crash
from tests.user_delete_world import World, dump

NOT_REMOVED = "was not removed: it is not a file directly inside the cover art folder"


def _with_thumbnails(original: Path) -> list[Path]:
    """The cover and its thumbnails, the thumbnails written here."""
    thumbnails = [thumbnail_path(original, size) for size in THUMBNAIL_SIZES]
    for path in thumbnails:
        path.write_bytes(b"thumbnail")
    return [original, *thumbnails]


def _store_path(world: World, name: str, path: Path) -> None:
    sql(
        world.db,
        "UPDATE cover_arts SET file_path = ? WHERE id = ?",
        (str(path), world.art[name][0]),
    )


def _is_stored(world: World, name: str) -> bool:
    return bool(sql(world.db, "SELECT 1 FROM cover_arts WHERE id = ?", (world.art[name][0],)))


def test_the_users_covers_go_with_their_thumbnails_and_a_shared_cover_keeps_its_own(
    user_delete_world: World, paths: DeletePaths
) -> None:
    """``a`` is shared with the user who stays, ``b`` is only the deleted user's."""
    shared = _with_thumbnails(user_delete_world.art["a"][1])
    only_sams = _with_thumbnails(user_delete_world.art["b"][1])

    run_user_delete(user_delete_world.db, user_delete_world.sam, paths)

    assert all(path.is_file() for path in shared)
    assert not any(path.exists() for path in only_sams)


def test_every_other_file_in_the_folder_is_left(
    user_delete_world: World, paths: DeletePaths
) -> None:
    files = user_delete_world.files
    foreign = [files["not_art_photo"], files["not_art_notes"], files["cover_without_a_row"]]

    run_user_delete(user_delete_world.db, user_delete_world.sam, paths)

    assert [path.read_bytes() for path in foreign] == [b"x"] * 3


def test_a_crash_before_the_commit_keeps_the_rows_and_a_rerun_finishes(
    user_delete_world: World, paths: DeletePaths, monkeypatch: pytest.MonkeyPatch
) -> None:
    world = user_delete_world
    only_sams = _with_thumbnails(world.art["b"][1])
    before = dump(world.db)
    real = user_delete.remove_with_thumbnails

    def crash_after_the_files(original: Path) -> NoReturn:
        real(original)
        raise Crash()

    monkeypatch.setattr(user_delete, "remove_with_thumbnails", crash_after_the_files)
    with pytest.raises(Crash):
        run_user_delete(world.db, world.sam, paths)

    assert not any(path.exists() for path in only_sams)
    after = dump(world.db)
    assert after["cover_arts"] == before["cover_arts"]
    assert after["tracks"] == before["tracks"]

    monkeypatch.setattr(user_delete, "remove_with_thumbnails", real)
    run_user_delete(world.db, world.sam, paths)

    assert world.db.get_user(world.sam) is None
    assert not _is_stored(world, "b")


def test_a_cover_that_cannot_be_removed_keeps_every_row_and_a_rerun_removes_the_rest(
    user_delete_world: World, paths: DeletePaths, monkeypatch: pytest.MonkeyPatch
) -> None:
    """``a`` is made Sam's alone, so two covers go; the second one's removal fails."""
    world = user_delete_world
    sql(
        world.db,
        "UPDATE trackmetadata SET cover_art_id = NULL WHERE cover_art_id = ? "
        "AND track_id IN (SELECT id FROM tracks WHERE owner_id = ?)",
        (world.art["a"][0], world.alex),
    )
    before = dump(world.db)
    real = user_delete.remove_with_thumbnails
    given: list[Path] = []

    def refuse_the_second(original: Path) -> None:
        given.append(original)
        if len(given) == 2:
            raise PermissionError(13, "Permission denied")
        real(original)

    monkeypatch.setattr(user_delete, "remove_with_thumbnails", refuse_the_second)
    with pytest.raises(PermissionError):
        run_user_delete(world.db, world.sam, paths)

    assert [path.exists() for path in given] == [False, True]
    assert dump(world.db)["cover_arts"] == before["cover_arts"]

    monkeypatch.setattr(user_delete, "remove_with_thumbnails", real)
    run_user_delete(world.db, world.sam, paths)

    assert not any(path.exists() for path in given)
    assert not _is_stored(world, "a") and not _is_stored(world, "b")


@pytest.mark.parametrize("place", ["another folder", "a folder inside", "a missing folder"])
def test_a_stored_path_not_directly_inside_the_folder_is_left_alone(
    user_delete_world: World,
    paths: DeletePaths,
    tmp_path: Path,
    caplog: pytest.LogCaptureFixture,
    place: str,
) -> None:
    folder = {
        "another folder": tmp_path / "pictures",
        "a folder inside": paths.cover_art_dir / "kept",
        "a missing folder": tmp_path / "gone",
    }[place]
    path = folder / "photo.jpg"
    family = []
    if place != "a missing folder":
        folder.mkdir()
        path.write_bytes(b"photo")
        family = _with_thumbnails(path)
    _store_path(user_delete_world, "b", path)

    run_user_delete(user_delete_world.db, user_delete_world.sam, paths)

    assert all(kept.exists() for kept in family)
    assert not _is_stored(user_delete_world, "b")
    assert [r.getMessage() for r in caplog.records if NOT_REMOVED in r.getMessage()] == [
        f"Cover art photo.jpg {NOT_REMOVED}"
    ]


def test_a_symlink_at_the_stored_path_is_left_alone(
    user_delete_world: World, paths: DeletePaths, tmp_path: Path
) -> None:
    photo = tmp_path / "photo.jpg"
    photo.write_bytes(b"photo")
    link = user_delete_world.art["b"][1]
    link.unlink()
    link.symlink_to(photo)

    run_user_delete(user_delete_world.db, user_delete_world.sam, paths)

    assert link.is_symlink()
    assert photo.read_bytes() == b"photo"


def test_the_folder_reached_by_another_spelling_is_still_the_folder(
    user_delete_world: World, paths: DeletePaths, tmp_path: Path
) -> None:
    """The stored paths name the data folder as it was spelled when they were written."""
    alias = tmp_path / "alias"
    alias.symlink_to(paths.cover_art_dir, target_is_directory=True)
    cover = user_delete_world.art["b"][1]
    only_sams = _with_thumbnails(cover)
    _store_path(user_delete_world, "b", alias / cover.name)

    run_user_delete(user_delete_world.db, user_delete_world.sam, paths)

    assert not any(path.exists() for path in only_sams)
