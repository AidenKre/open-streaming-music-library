"""A rename whose answer a network drive lost: the system reports an error after
the file arrived. The move counts as done."""

import errno
import os
from collections.abc import Callable, Iterator
from contextlib import contextmanager
from pathlib import Path
from typing import NoReturn
from unittest.mock import patch

import pytest

from app.models.track import Track
from app.models.track_meta_data import TrackMetaData
from app.services import file_ops, ingestion, organizer
from app.services.file_ops import MoveResult, OpenedSource
from app.services.import_outcome import ImportOutcome, file_identity
from tests.rows import must

LOST = OSError(errno.ESTALE, "Stale file handle")


def _lose_the_answer(
    monkeypatch: pytest.MonkeyPatch, owner: object, name: str, error: OSError = LOST
) -> None:
    """``owner.name`` moves as before and then reports ``error``."""
    real: Callable[..., object] = getattr(owner, name)

    def move(*args: object, **kwargs: object) -> NoReturn:
        real(*args, **kwargs)
        raise error

    monkeypatch.setattr(owner, name, move)


def _source(tmp_path: Path) -> Path:
    source = tmp_path / "import" / "song.flac"
    source.parent.mkdir()
    source.write_bytes(b"audio")
    return source


@contextmanager
def _opened(path: Path) -> Iterator[OpenedSource]:
    folder = os.open(path.parent, os.O_RDONLY)
    try:
        found = os.stat(path)
        yield OpenedSource(path, folder, path.name, (found.st_dev, found.st_ino))
    finally:
        os.close(folder)


@pytest.mark.parametrize(
    "error", [LOST, PermissionError(errno.EACCES, "Permission denied")], ids=["stale", "refused"]
)
def test_a_file_that_arrived_counts_as_moved(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, error: OSError
) -> None:
    source = _source(tmp_path)
    destination = tmp_path / "music" / "song.flac"

    def another_file_arrives(self: Path, target: Path) -> NoReturn:
        target.write_bytes(b"another")
        raise error

    with monkeypatch.context() as patched:
        patched.setattr(Path, "replace", another_file_arrives)
        assert not file_ops.move_file(source, destination).moved
    destination.unlink()
    _lose_the_answer(monkeypatch, Path, "replace", error)

    assert file_ops.move_file(source, destination) == MoveResult(moved=True)
    assert destination.read_bytes() == b"audio"
    assert not source.exists()


def test_a_file_taken_from_its_opened_folder_counts_as_moved_there_and_back(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    source = _source(tmp_path)
    destination = tmp_path / "music" / "song.flac"
    with _opened(source) as opened:
        _lose_the_answer(monkeypatch, os, "rename")

        assert file_ops.move_file(source, destination, source=opened).moved
        assert file_ops.rollback_move(destination, source, source=opened)

    assert source.read_bytes() == b"audio"


@pytest.mark.parametrize("undo", [file_ops.move_back, file_ops.rollback_move])
def test_a_file_that_arrived_back_counts_as_moved_back(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, undo: Callable[[Path, Path], bool]
) -> None:
    original = _source(tmp_path)
    destination = tmp_path / "song.flac"
    original.rename(destination)
    _lose_the_answer(monkeypatch, Path, "replace")

    assert undo(destination, original) is True
    assert original.read_bytes() == b"audio"


@pytest.mark.parametrize(
    "link_errors, placed",
    [([errno.EPERM], "moved"), ([errno.EXDEV, errno.EPERM], "copied")],
    ids=["source", "copy"],
)
def test_a_file_placed_by_a_rename_where_links_are_refused_counts_as_placed(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, link_errors: list[int], placed: str
) -> None:
    source = _source(tmp_path)
    destination = tmp_path / "music" / "song.flac"
    refusals = iter(link_errors)

    def refused_link(*args: object) -> NoReturn:
        raise OSError(next(refusals), "no links here")

    monkeypatch.setattr(os, "link", refused_link)
    _lose_the_answer(monkeypatch, os, "rename")

    assert file_ops.place_no_replace(source, destination, in_use=lambda _path: False) == placed
    assert destination.read_bytes() == b"audio"
    assert [p.name for p in destination.parent.iterdir()] == ["song.flac"]


def test_an_import_whose_move_arrived_gets_its_track(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    source = _source(tmp_path)
    added: list[Track] = []

    def add(track: Track) -> bool:
        added.append(track)
        return True

    importer = organizer.Organizer(
        organizer.OrganizerContext(
            music_library_dir=tmp_path / "music",
            should_organize_files=True,
            should_copy_files=False,
            add_to_database=add,
        )
    )
    _lose_the_answer(monkeypatch, Path, "replace")
    meta = TrackMetaData(title="Song", artist="Artist", album="Album", codec="flac", duration=1.0)

    with patch("app.services.organizer.get_track_metadata", return_value=meta):
        assert importer.organize(source) is ImportOutcome.IMPORTED

    assert [track.file_path for track in added] == [
        tmp_path / "music" / "Artist" / "Album" / "song.flac"
    ]


def test_an_archive_that_arrived_where_it_is_set_aside_counts_as_set_aside(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    source = _source(tmp_path)
    imported = source.parent / ".imported"
    _lose_the_answer(monkeypatch, os, "rename")

    target = ingestion.move_to_imported(source, imported, must(file_identity(source)))

    assert target.read_bytes() == b"audio"
    assert not source.exists()
