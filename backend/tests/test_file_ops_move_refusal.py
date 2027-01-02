"""A move the system refuses by permission is told apart from every other failed
move: ``move_file``'s answer carries the system's error as its ``refusal``, so a
caller can tell a person the permission sentence. Every other failure carries
none, and nothing is moved either way."""

import errno
import logging
import os
import pathlib
from pathlib import Path
from typing import NoReturn

import pytest

from app.services import file_ops
from app.services.file_ops import MoveResult
from app.services.master_replace import _refused_path

LOGGER = "app.services.organizer"


@pytest.fixture
def paths(tmp_path: Path) -> tuple[Path, Path]:
    source = tmp_path / "staging" / "Hidden Song.flac"
    source.parent.mkdir()
    source.write_bytes(b"audio bytes")
    destination = tmp_path / "music" / "admin" / "Secret Artist" / "Hidden Song.flac"
    (tmp_path / "music" / "admin").mkdir(parents=True)
    return source, destination


def _refused(*names: str | None) -> PermissionError:
    return PermissionError(errno.EACCES, "Permission denied", *names)


def _move_lines(caplog: pytest.LogCaptureFixture) -> list[str]:
    return [r.getMessage() for r in caplog.records if r.name == LOGGER]


def _assert_refusal(
    result: MoveResult,
    error: PermissionError,
    source: Path,
    destination: Path,
    caplog: pytest.LogCaptureFixture,
    tmp_path: Path,
) -> None:
    assert not result.moved
    assert result.refusal is error
    assert source.read_bytes() == b"audio bytes"
    assert not destination.exists()
    # The caller names the refused path once; the helper adds no generic line of its own.
    assert [r.getMessage() for r in caplog.records if r.levelno >= logging.WARNING] == []


def test_a_parent_that_cannot_be_looked_at_is_a_refusal_carrying_the_error(
    paths: tuple[Path, Path],
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
) -> None:
    source, destination = paths
    error = _refused(str(destination.parent))
    real_exists = pathlib.Path.exists

    def exists(self: Path, *a: bool, **k: bool) -> bool:
        if self == destination.parent:
            raise error
        return real_exists(self, *a, **k)

    monkeypatch.setattr(pathlib.Path, "exists", exists)

    with caplog.at_level(logging.WARNING, logger=LOGGER):
        result = file_ops.move_file(file_path=source, destination_path=destination)

    monkeypatch.undo()
    _assert_refusal(result, error, source, destination, caplog, tmp_path)


def test_a_folder_the_system_refuses_to_make_is_a_refusal_carrying_the_error(
    paths: tuple[Path, Path],
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
) -> None:
    source, destination = paths
    error = _refused(str(destination.parent))

    def mkdir(self: Path, *a: object, **k: object) -> NoReturn:
        raise error

    monkeypatch.setattr(pathlib.Path, "mkdir", mkdir)

    with caplog.at_level(logging.WARNING, logger=LOGGER):
        result = file_ops.move_file(file_path=source, destination_path=destination)

    monkeypatch.undo()
    _assert_refusal(result, error, source, destination, caplog, tmp_path)


def test_a_rename_the_system_refuses_is_a_refusal_carrying_the_error(
    paths: tuple[Path, Path],
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
) -> None:
    source, destination = paths
    error = _refused(str(source), None, str(destination))

    def replace(_source: Path, _target: Path, **_folders: int | None) -> NoReturn:
        raise error

    monkeypatch.setattr(os, "replace", replace)

    with caplog.at_level(logging.WARNING, logger=LOGGER):
        result = file_ops.move_file(file_path=source, destination_path=destination)

    monkeypatch.undo()
    _assert_refusal(result, error, source, destination, caplog, tmp_path)


def test_a_rename_that_fails_for_another_reason_is_still_false(
    paths: tuple[Path, Path],
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
) -> None:
    source, destination = paths

    def replace(source: Path, target: Path, **_folders: int | None) -> NoReturn:
        raise OSError(errno.EXDEV, "Invalid cross-device link", str(source), None, str(target))

    monkeypatch.setattr(os, "replace", replace)

    with caplog.at_level(logging.WARNING, logger=LOGGER):
        result = file_ops.move_file(file_path=source, destination_path=destination)

    monkeypatch.undo()
    assert result == MoveResult(moved=False)
    assert source.read_bytes() == b"audio bytes"
    assert _move_lines(caplog) == ["could not move a file: Invalid cross-device link"]


def test_a_successful_move_is_still_true(paths: tuple[Path, Path]) -> None:
    source, destination = paths

    assert file_ops.move_file(file_path=source, destination_path=destination) == MoveResult(
        moved=True
    )

    assert destination.read_bytes() == b"audio bytes"
    assert not source.exists()


def test_a_refusal_shown_in_a_log_names_no_path(tmp_path: Path) -> None:
    refusal = MoveResult(
        moved=False, refusal=_refused(str(tmp_path / "music" / "Hidden Song.flac"))
    )

    assert "Hidden Song" not in repr(refusal)
    assert str(tmp_path) not in repr(refusal)


def test_a_source_the_system_refuses_to_look_at_is_a_refusal_carrying_the_error(
    paths: tuple[Path, Path], monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    source, destination = paths
    error = _refused(str(source))
    real_lstat = os.lstat

    def lstat(path: str | os.PathLike[str], *, dir_fd: int | None = None) -> os.stat_result:
        if pathlib.Path(path) == source:
            raise error
        return real_lstat(path, dir_fd=dir_fd)

    monkeypatch.setattr(os, "lstat", lstat)

    with caplog.at_level(logging.WARNING):
        result = file_ops.move_file(file_path=source, destination_path=destination)

    monkeypatch.undo()
    assert not result.moved
    assert result.refusal is error
    assert source.read_bytes() == b"audio bytes"
    assert not destination.exists()
    assert [r for r in caplog.records if r.levelno >= logging.WARNING] == []


def test_a_source_that_cannot_be_looked_at_for_another_reason_is_still_false(
    paths: tuple[Path, Path], monkeypatch: pytest.MonkeyPatch
) -> None:
    source, destination = paths
    real_lstat = os.lstat

    def lstat(path: str | os.PathLike[str], *, dir_fd: int | None = None) -> os.stat_result:
        if pathlib.Path(path) == source:
            raise OSError(errno.EIO, "Input/output error", str(source))
        return real_lstat(path, dir_fd=dir_fd)

    monkeypatch.setattr(os, "lstat", lstat)

    result = file_ops.move_file(file_path=source, destination_path=destination)

    monkeypatch.undo()
    assert result == MoveResult(moved=False)
    assert source.read_bytes() == b"audio bytes"


def _library(tmp_path: Path) -> Path:
    return tmp_path / "music" / "admin"


def test_a_refusal_naming_the_staged_copy_is_told_with_the_library_destination(
    tmp_path: Path,
) -> None:
    dest = _library(tmp_path) / "Album" / "song.m4a"
    staged = tmp_path / "music" / ".staging" / "a.1.tagged.m4a"

    error = _refused(str(staged), None, str(dest))

    assert _refused_path(error, _library(tmp_path), dest) == dest


def test_a_refusal_naming_the_destination_second_is_told_with_it(tmp_path: Path) -> None:
    dest = _library(tmp_path) / "Album" / "song.m4a"
    staged = tmp_path / "music" / ".staging" / "a.1.tagged.m4a"

    error = _refused(str(staged), None, str(dest))

    assert _refused_path(error, _library(tmp_path), tmp_path / "elsewhere") == dest


def test_a_refusal_naming_a_library_path_first_is_told_with_it(tmp_path: Path) -> None:
    dest = _library(tmp_path) / "Album" / "song.m4a"
    named = _library(tmp_path) / "Album"

    assert _refused_path(_refused(str(named)), _library(tmp_path), dest) == named


def test_a_refusal_naming_only_paths_outside_the_library_falls_back(tmp_path: Path) -> None:
    dest = _library(tmp_path) / "Album" / "song.m4a"
    staged = tmp_path / "music" / ".staging" / "a.1.tagged.m4a"

    assert _refused_path(_refused(str(staged)), _library(tmp_path), dest) == dest
    assert _refused_path(_refused(), _library(tmp_path), dest) == dest
