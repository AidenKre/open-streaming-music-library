"""``file_ops.move_back``: a file was moved, what should have followed failed, and the
move is undone. The steps are those of the move itself, by the path and through the
file's opened folder."""

import errno
import logging
import os
from collections.abc import Iterator
from contextlib import contextmanager
from pathlib import Path
from typing import NoReturn

import pytest

from app.services import file_ops
from app.services.file_ops import MoveResult, OpenedSource
from tests.opened_import_folder import opened_import_folder


def _files(root: Path) -> dict[str, bytes]:
    return {
        str(p.relative_to(root)): p.read_bytes() for p in sorted(root.rglob("*")) if p.is_file()
    }


def _moved(tmp_path: Path) -> tuple[Path, Path]:
    """The state after the import's move: the file is at the library path, the
    import path's folder exists and is empty."""
    original = tmp_path / "import" / "inbox" / "song.flac"
    destination = tmp_path / "music" / "Artist" / "Album" / "song.flac"
    original.parent.mkdir(parents=True)
    destination.parent.mkdir(parents=True)
    destination.write_bytes(b"moved bytes")
    return original, destination


def test_the_moved_file_goes_back_to_its_original_path(tmp_path: Path) -> None:
    original, destination = _moved(tmp_path)
    original.parent.rmdir()  # the folder went too: it is made again

    assert file_ops.move_back(destination, original) is True

    assert _files(tmp_path) == {"import/inbox/song.flac": b"moved bytes"}


def test_without_a_file_at_the_destination_nothing_changes(tmp_path: Path) -> None:
    original, destination = _moved(tmp_path)
    destination.unlink()

    assert file_ops.move_back(destination, original) is False

    assert _files(tmp_path) == {}
    assert not original.exists()


def test_a_file_already_at_the_original_path_is_kept_and_so_is_the_moved_one(
    tmp_path: Path,
) -> None:
    """Today: both files keep their bytes, and the moved one stays at the library
    path. After a failed catalog write no track names it."""
    original, destination = _moved(tmp_path)
    original.write_bytes(b"copied again")

    assert file_ops.move_back(destination, original) is False

    assert _files(tmp_path) == {
        "import/inbox/song.flac": b"copied again",
        "music/Artist/Album/song.flac": b"moved bytes",
    }


def test_a_broken_link_at_the_original_path_is_kept_and_so_is_the_moved_file(
    tmp_path: Path,
) -> None:
    original, destination = _moved(tmp_path)
    original.symlink_to("nowhere.flac")

    assert file_ops.move_back(destination, original) is False

    assert os.readlink(original) == "nowhere.flac"
    assert destination.read_bytes() == b"moved bytes"


def test_a_move_back_that_the_disk_refuses_leaves_the_file_at_the_destination(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    original, destination = _moved(tmp_path)
    tried = []

    def refuse(source: Path, target: Path, **_folders: int | None) -> NoReturn:
        tried.append((source, target))
        raise PermissionError(errno.EACCES, "Permission denied")

    monkeypatch.setattr(os, "replace", refuse)

    assert file_ops.move_back(destination, original) is False

    monkeypatch.undo()
    assert tried == [(destination, original)]
    assert _files(tmp_path) == {"music/Artist/Album/song.flac": b"moved bytes"}


def test_a_move_through_an_opened_folder_goes_back_into_that_folder(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The file's folder was swapped for a link to another place after the move:
    the entry that is not a regular file goes back into the opened folder, never
    where the link now leads."""
    folder = tmp_path / "import"
    song = folder / "a" / "x" / "song.flac"
    song.parent.mkdir(parents=True)
    song.write_bytes(b"mine!")
    other = tmp_path / "other" / "x"
    other.mkdir(parents=True)
    destination = tmp_path / "music" / "Artist" / "song.flac"

    def swapped(path: Path) -> bool:
        (folder / "a" / "x").rename(folder / "a" / "y")
        (folder / "a" / "x").symlink_to(other, target_is_directory=True)
        return False

    monkeypatch.setattr(file_ops, "_is_regular_file", swapped)
    opened = os.open(song.parent, os.O_RDONLY | os.O_DIRECTORY)
    try:
        source = file_ops.OpenedSource(song, opened, song.name, ())
        assert file_ops.move_file(song, destination, source=source) == file_ops.MoveResult(
            moved=False
        )
    finally:
        os.close(opened)

    assert list(other.iterdir()) == []
    assert (folder / "a" / "y" / "song.flac").read_bytes() == b"mine!"
    assert not destination.exists()


LOGGER = "app.services.organizer"
by_path_and_opened = pytest.mark.parametrize("opened", [False, True], ids=["path", "opened"])


@contextmanager
def _song(tmp_path: Path, opened: bool) -> Iterator[tuple[Path, Path, OpenedSource | None]]:
    """A file in its import folder, its library name (no folder there yet), and its
    opened folder when it is to be moved through one."""
    original = tmp_path / "import" / "song.flac"
    original.parent.mkdir()
    original.write_bytes(b"the song")
    destination = tmp_path / "music" / "Artist" / "song.flac"
    if not opened:
        yield original, destination, None
        return
    with opened_import_folder(original) as source:
        yield original, destination, source


def _lines(caplog: pytest.LogCaptureFixture) -> list[str]:
    return [r.getMessage() for r in caplog.records if r.levelno >= logging.WARNING]


@by_path_and_opened
def test_a_broken_link_at_the_other_name_stays_on_the_way_there_and_back(
    tmp_path: Path, caplog: pytest.LogCaptureFixture, opened: bool
) -> None:
    with _song(tmp_path, opened) as (original, destination, source):
        destination.parent.mkdir(parents=True)
        destination.symlink_to("nowhere.flac")

        assert file_ops.move_file(original, destination, source=source) == MoveResult(moved=False)

        assert os.readlink(destination) == "nowhere.flac"
        assert original.read_bytes() == b"the song"
        destination.unlink()
        assert file_ops.move_file(original, destination, source=source).moved
        original.symlink_to("nowhere.flac")

        assert file_ops.move_back(destination, original, source=source) is False

        assert os.readlink(original) == "nowhere.flac"
        assert destination.read_bytes() == b"the song"
    assert _lines(caplog) == [
        "could not move a file: the destination already exists",
        "could not move a file back: the destination already exists",
    ]


@by_path_and_opened
@pytest.mark.parametrize(
    "error, by_permission, told_there",
    [
        (PermissionError(errno.EACCES, "Permission denied"), True, []),
        (
            OSError(errno.EXDEV, "Cross-device link"),
            False,
            ["could not move a file: Cross-device link"],
        ),
    ],
    ids=["permission", "another disk"],
)
def test_a_refused_rename_leaves_the_file_where_it_is_on_the_way_there_and_back(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    opened: bool,
    error: OSError,
    by_permission: bool,
    told_there: list[str],
) -> None:
    def refuse(_source: str | Path, _target: str | Path, **_folders: int | None) -> NoReturn:
        raise error

    with _song(tmp_path, opened) as (original, destination, source):
        with monkeypatch.context() as patched:
            patched.setattr(os, "replace", refuse)
            there = file_ops.move_file(original, destination, source=source)

        assert not there.moved
        assert there.refusal is (error if by_permission else None)
        assert original.read_bytes() == b"the song"
        assert not os.path.lexists(destination)
        assert file_ops.move_file(original, destination, source=source).moved

        with monkeypatch.context() as patched:
            patched.setattr(os, "replace", refuse)
            assert file_ops.move_back(destination, original, source=source) is False

        assert destination.read_bytes() == b"the song"
        assert not os.path.lexists(original)
        assert file_ops.move_back(destination, original, source=source) is True
        assert original.read_bytes() == b"the song"
    assert _lines(caplog) == [*told_there, f"could not move a file back: {error.strerror}"]


@by_path_and_opened
def test_a_file_that_came_to_the_old_name_meanwhile_is_kept_when_a_link_was_moved(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, opened: bool
) -> None:
    """What was moved turns out to be a link, and a new file lies at the old name
    by the time the link should go back there."""
    rename = os.replace

    with _song(tmp_path, opened) as (original, destination, source):

        def swapped_while_moving(name: str | Path, target: Path, **folders: int | None) -> None:
            rename(name, target, **folders)
            monkeypatch.undo()
            destination.unlink()
            destination.symlink_to("nowhere.flac")
            original.write_bytes(b"a new song")

        monkeypatch.setattr(os, "replace", swapped_while_moving)

        assert file_ops.move_file(original, destination, source=source) == MoveResult(moved=False)

        assert original.read_bytes() == b"a new song"


@by_path_and_opened
def test_no_other_move_can_take_the_old_name_while_a_file_goes_back(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, opened: bool
) -> None:
    rename = os.replace
    held: list[bool] = []

    with _song(tmp_path, opened) as (original, destination, source):
        assert file_ops.move_file(original, destination, source=source).moved
        folder = file_ops._directory_locks.lock_for(file_ops.directory_lock_key(original.parent))

        def looking(name: str | Path, target: str | Path, **folders: int | None) -> None:
            held.append(folder.locked())
            rename(name, target, **folders)

        monkeypatch.setattr(os, "replace", looking)

        assert file_ops.move_back(destination, original, source=source) is True

    assert held == [True]
