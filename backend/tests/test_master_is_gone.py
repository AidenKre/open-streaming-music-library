"""When a track's file counts as gone, and what an edit and a conversion do while the
library folder is away in a running server."""

import errno
from collections.abc import Iterator
from contextlib import contextmanager
from pathlib import Path

import pytest

from app.models.write_mode import WriteMode
from app.services import conversion, track_editor
from app.services.conversion import TrackFileUnreadable
from app.services.master_paths import LibraryFolderAway, master_is_gone
from app.services.track_editor import MasterWriteError, TrackEditor
from tests.bare_file_errors import bare_file_errors
from tests.conversion_fixtures import (
    _add_track,
    _assert_track_untouched,
    _lib,
    _make_orchestrator,
    _root,
    _run_submitted,
)
from tests.path_faults import refuse_looks_at
from tests.rows import must


@contextmanager
def _away(folder: Path) -> Iterator[None]:
    aside = folder.with_name("aside")
    folder.rename(aside)
    yield
    assert not folder.exists()  # nothing was made in its place
    aside.rename(folder)


@pytest.fixture
def library(tmp_path: Path) -> Path:
    root = tmp_path / "library"
    root.mkdir()
    (root / "song.flac").write_bytes(b"audio")
    return root


def test_a_file_is_gone_only_when_nothing_is_at_its_path(library: Path) -> None:
    (library / "link.flac").symlink_to(library / "nothing.flac")

    assert not master_is_gone(library / "song.flac", library)
    assert not master_is_gone(library / "link.flac", library)
    assert master_is_gone(library / "other.flac", library)
    assert master_is_gone(library / "song.flac" / "below a file.flac", library)
    assert master_is_gone(library / f"{'a' * 300}.flac", library)


def test_no_file_is_gone_while_the_library_folder_is_not_a_folder(library: Path) -> None:
    song = library / "song.flac"
    with _away(library), pytest.raises(LibraryFolderAway):
        master_is_gone(song, library)

    song.unlink()
    library.rmdir()
    library.write_bytes(b"a file in its place")
    with pytest.raises(LibraryFolderAway):
        master_is_gone(song, library)


@pytest.mark.parametrize("error", [errno.EACCES, errno.EIO])
def test_a_file_that_cannot_be_examined_is_not_gone(
    library: Path, monkeypatch: pytest.MonkeyPatch, error: int
) -> None:
    refuse_looks_at(monkeypatch, library / "song.flac", error)

    with pytest.raises(OSError) as raised:
        master_is_gone(library / "song.flac", library)

    assert raised.value.errno == error


def test_an_edit_that_writes_the_file_is_refused_while_the_library_folder_is_away(
    tmp_path: Path,
) -> None:
    db, orch, _ = _make_orchestrator(tmp_path)
    source = _root(tmp_path) / "song.flac"
    source.write_bytes(b"audio")
    track = _add_track(db, source)
    editor = TrackEditor(tmp_path, tmp_path / ".staging")

    def edit() -> tuple[int, bool]:
        return editor.apply_edit(
            _lib(orch), track.uuid_id, {"title": "New"}, track.revision, WriteMode.db_and_master
        )

    with _away(_root(tmp_path)), pytest.raises(MasterWriteError), bare_file_errors():
        edit()
    _assert_track_untouched(db, track, source, b"audio")
    assert must(db.get_track_by_uuid(track.uuid_id)).metadata.title == "T"

    source.unlink()  # the file alone is gone: the library takes the edit
    revision, written = edit()
    assert (revision > track.revision, written) == (True, False)
    assert must(db.get_track_by_uuid(track.uuid_id)).metadata.title == "New"


def test_an_edit_is_refused_when_the_disk_goes_away_after_the_first_look(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, orch, _ = _make_orchestrator(tmp_path)
    source = _root(tmp_path) / "song.flac"
    source.write_bytes(b"audio")
    track = _add_track(db, source)
    aside = tmp_path / "aside"

    def disk_goes_away(path: Path) -> None:
        _root(tmp_path).rename(aside)

    monkeypatch.setattr(track_editor, "read_refusal", disk_goes_away)

    with pytest.raises(MasterWriteError), bare_file_errors():
        TrackEditor(tmp_path, tmp_path / ".staging").apply_edit(
            _lib(orch), track.uuid_id, {"title": "New"}, track.revision, WriteMode.db_and_master
        )

    aside.rename(_root(tmp_path))
    _assert_track_untouched(db, track, source, b"audio")
    assert must(db.get_track_by_uuid(track.uuid_id)).metadata.title == "T"


def test_no_conversion_is_taken_while_the_library_folder_is_away(tmp_path: Path) -> None:
    db, orch, coordinator = _make_orchestrator(tmp_path)
    source = _root(tmp_path) / "song.flac"
    source.write_bytes(b"audio")
    track = _add_track(db, source)

    with _away(_root(tmp_path)), pytest.raises(TrackFileUnreadable):
        orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision)

    assert coordinator.submitted == []
    _assert_track_untouched(db, track, source, b"audio")


def test_a_queued_conversion_can_be_tried_again_after_the_library_folder_was_away(
    tmp_path: Path,
) -> None:
    db, orch, coordinator = _make_orchestrator(tmp_path)
    source = _root(tmp_path) / "song.flac"
    source.write_bytes(b"audio")
    track = _add_track(db, source)

    def run(job_id: int) -> tuple[str, str, int]:
        _run_submitted(coordinator)
        job = must(db.get_conversion_job(job_id))
        return job["status"], job["error_text"], job["retryable"]

    first = orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision)
    with _away(_root(tmp_path)):
        assert run(first) == ("failed", conversion.CONVERSION_FAILED_ERROR, 1)
    _assert_track_untouched(db, track, source, b"audio")

    second = orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision)
    source.unlink()  # the file alone is gone
    assert run(second) == ("failed", conversion.MASTER_MISSING_ERROR, 0)
