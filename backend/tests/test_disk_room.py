"""The one question whether a disk has room: enough, not enough, or unknown,
to the byte, with the free bytes only when they were read."""

import errno
import os
from collections import namedtuple
from collections.abc import Callable
from pathlib import Path
from typing import NoReturn

import pytest

from app.core.disk_room import Room, room_for
from tests.rows import must

_Usage = namedtuple("_Usage", "total used free")


def _reader(free: int) -> Callable[[Path], _Usage]:
    asked: list[Path] = []

    def read(path: Path) -> _Usage:
        asked.append(path)
        return _Usage(10**12, 0, free)

    read.asked = asked
    return read


@pytest.mark.parametrize(
    "free, answer",
    [
        (1000 + 500 - 1, Room.NOT_ENOUGH),  # one byte under the floor after the bytes
        (1000 + 500, Room.ENOUGH),  # exactly at the floor
        (1000 + 500 + 1, Room.ENOUGH),  # one byte over
    ],
)
def test_the_boundary_to_the_byte(tmp_path: Path, free: int, answer: Room) -> None:
    result = room_for(tmp_path, 500, 1000, reader=_reader(free))

    assert result.answer is answer
    assert result.free == free


def test_a_disk_already_below_the_floor_has_no_room_even_for_nothing(tmp_path: Path) -> None:
    result = room_for(tmp_path, 0, 1000, reader=_reader(999))

    assert result.answer is Room.NOT_ENOUGH
    assert result.free == 999


def test_a_reader_that_raises_is_unknown_with_no_bytes(tmp_path: Path) -> None:
    failure = OSError(errno.EIO, "I/O error")

    def read(_path: Path) -> NoReturn:
        raise failure

    result = room_for(tmp_path, 1, 0, reader=read)

    assert result.answer is Room.UNKNOWN
    assert result.answer is not Room.ENOUGH
    assert result.free is None
    assert result.error is failure


def test_a_missing_directory_is_unknown_and_the_reader_is_not_asked(tmp_path: Path) -> None:
    read = _reader(10**12)

    result = room_for(tmp_path / "gone", 1, 0, reader=read)

    assert result.answer is Room.UNKNOWN
    assert result.free is None
    assert isinstance(result.error, FileNotFoundError)
    assert result.error.errno == errno.ENOENT
    assert read.asked == []


def test_the_directory_is_what_is_asked(tmp_path: Path) -> None:
    read = _reader(10**12)

    room_for(tmp_path, 1, 0, reader=read)

    assert read.asked == [tmp_path]


def test_the_answers_have_their_names() -> None:
    assert [a.value for a in Room] == ["enough", "not_enough", "unknown"]


def test_a_path_that_is_a_file_is_unknown_with_no_error_made_up(tmp_path: Path) -> None:
    read = _reader(10**12)
    a_file = tmp_path / "a-file"
    a_file.write_bytes(b"x")

    result = room_for(a_file, 1, 0, reader=read)

    assert result.answer is Room.UNKNOWN
    assert result.free is None
    assert result.error is None
    assert read.asked == []


def test_a_missing_directory_carries_its_own_error(tmp_path: Path) -> None:
    gone = tmp_path / "gone"
    with pytest.raises(FileNotFoundError) as real:
        os.stat(gone)

    result = room_for(gone, 1, 0, reader=_reader(10**12))

    assert (type(result.error), must(result.error).errno, must(result.error).filename) == (
        type(real.value),
        real.value.errno,
        real.value.filename,
    )


@pytest.mark.requires_chmod_denial
def test_a_directory_that_cannot_be_reached_carries_the_real_error(tmp_path: Path) -> None:
    locked = tmp_path / "locked"
    inner = locked / "inner"
    inner.mkdir(parents=True)
    locked.chmod(0)
    try:
        result = room_for(inner, 1, 0, reader=_reader(10**12))
    finally:
        locked.chmod(0o755)

    assert result.answer is Room.UNKNOWN
    assert isinstance(result.error, PermissionError)
