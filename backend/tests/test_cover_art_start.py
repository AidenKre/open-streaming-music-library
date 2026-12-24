"""The start empties the folder of partial cover art files and touches nothing else."""

from pathlib import Path

from tests.cover_art_manager_fixtures import create_manager


def test_the_start_leaves_every_file_that_is_not_being_written(tmp_path: Path) -> None:
    manager = create_manager(tmp_path)
    folder = manager.ctx.cover_art_dir
    foreign = [folder / name for name in (".notes.partial", "holiday.png", "a/.partial/b.png")]
    for path in foreign:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(b"kept")

    create_manager(tmp_path, database=manager.ctx.database)

    assert [path.read_bytes() for path in foreign] == [b"kept"] * 3


def test_the_start_follows_no_link_in_place_of_the_folder_of_partial_files(tmp_path: Path) -> None:
    manager = create_manager(tmp_path)
    elsewhere = tmp_path / "elsewhere"
    elsewhere.mkdir()
    (elsewhere / "photo.png").write_bytes(b"kept")
    (manager.ctx.cover_art_dir / ".partial").symlink_to(elsewhere, target_is_directory=True)

    create_manager(tmp_path, database=manager.ctx.database)

    assert (elsewhere / "photo.png").read_bytes() == b"kept"
