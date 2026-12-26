"""The organizer says why a file was not imported.

``Organizer.organize(path)`` returns an ``ImportOutcome``. A duplicate, a file
without usable metadata or with an unusable name is refused for a reason of
its own. ``add_track`` giving up (``database is locked``) and a rename that the
filesystem refuses (a library on another mount: ``EXDEV``) are environmental:
the same bytes may import on a later attempt, so an archive holding such a
member must not be set aside.
"""

import contextlib
import errno
import pathlib
import sqlite3
from collections.abc import Callable, Iterator
from contextlib import AbstractContextManager
from pathlib import Path
from typing import TYPE_CHECKING
from unittest.mock import patch

import pytest

from app.database import DatabaseContext
from app.models import TrackMetaData
from app.services.cover_art_manager import CoverArtContext, CoverArtManager
from app.services.import_outcome import ImportOutcome
from app.services.organizer import Organizer
from app.services.pipeline import make_pipeline
from tests.owned_database import OwnedTestDatabase, add_test_user
from tests.rows import stored_tracks
from tests.schema_fixtures import INIT_SQL
from tests.sqlite_helpers import sqlite_error

if TYPE_CHECKING:
    from _typeshed import StrPath

FILES_OWN = {
    ImportOutcome.DUPLICATE,
    ImportOutcome.ALREADY_IN,
    ImportOutcome.NOT_AUDIO,
    ImportOutcome.FAILS_CHECK,
}
ENVIRONMENTAL = {
    ImportOutcome.TOOL_UNAVAILABLE,
    ImportOutcome.DATABASE_ERROR,
    ImportOutcome.MOVE_FAILED,
    # An archive not unpacked for lack of space or a failed write is
    # retried later.
    ImportOutcome.NO_SPACE,
    ImportOutcome.UNPACK_FAILED,
}


@pytest.fixture
def env(tmp_path: Path) -> tuple[OwnedTestDatabase, int, Organizer, Path]:
    db = OwnedTestDatabase(
        DatabaseContext(database_path=tmp_path / "db.sqlite", init_sql_path=INIT_SQL)
    )
    assert db.initialize()
    manager = CoverArtManager(CoverArtContext(cover_art_dir=tmp_path / "art", database=db))
    sam = add_test_user(db, "Sam")
    organizer, _ = make_pipeline(
        db.get_user(sam),
        database=db,
        cover_art_manager=manager,
        music_library_dir=tmp_path / "music",
        workspace_root=tmp_path / "data" / "workspace",
    )
    return db, sam, organizer, tmp_path


def _source(tmp: Path, name: str = "song.mp3", data: bytes = b"audio") -> Path:
    source = tmp / "import" / name
    source.parent.mkdir(parents=True, exist_ok=True)
    source.write_bytes(data)
    return source


@contextlib.contextmanager
def _tags(title: str | None = "Song", artist: str = "Radiohead") -> Iterator[None]:
    with (
        patch("app.services.organizer.get_track_metadata") as get_track_metadata,
        patch("app.services.organizer.extract_cover_art_bytes", return_value=None),
    ):
        get_track_metadata.return_value = (
            None if title is None else TrackMetaData(title=title, artist=artist, duration=1.0)
        )
        yield


def _library_files(tmp: Path) -> list[Path]:
    root = tmp / "music"
    return sorted(p for p in root.rglob("*") if p.is_file()) if root.exists() else []


def test_only_the_files_own_reasons_belong_to_the_file() -> None:
    """An archive is set aside only for a member refused for its own reasons;
    an environmental failure keeps it for a retry."""
    assert {o for o in ImportOutcome if o.belongs_to_file} == FILES_OWN
    for outcome in ENVIRONMENTAL:
        assert not outcome.belongs_to_file, outcome
    assert not ImportOutcome.IMPORTED.belongs_to_file
    # REFUSED is an archive's outcome, never a member's: the archive stays in
    # place (not set aside like a member's own refusal, not retried like an
    # environmental one).
    for abandoned in (ImportOutcome.CHANGED, ImportOutcome.STOPPED, ImportOutcome.REFUSED):
        assert not abandoned.belongs_to_file


def test_an_imported_file_says_so(env: tuple[OwnedTestDatabase, int, Organizer, Path]) -> None:
    db, sam, organizer, tmp = env
    with _tags():
        assert organizer.organize(_source(tmp)) is ImportOutcome.IMPORTED
    assert len(stored_tracks(db, owner_id=sam)) == 1


def test_a_duplicate_destination_is_the_files_own_refusal(
    env: tuple[OwnedTestDatabase, int, Organizer, Path],
) -> None:
    db, sam, organizer, tmp = env
    with _tags():
        assert organizer.organize(_source(tmp)) is ImportOutcome.IMPORTED
        again = _source(tmp)
        assert organizer.organize(again) is ImportOutcome.ALREADY_IN
    assert again.read_bytes() == b"audio"
    assert len(stored_tracks(db, owner_id=sam)) == 1


def test_a_file_without_metadata_is_the_files_own_refusal(
    env: tuple[OwnedTestDatabase, int, Organizer, Path],
) -> None:
    db, sam, organizer, tmp = env
    with _tags(title=None):
        assert organizer.organize(_source(tmp)) is ImportOutcome.FAILS_CHECK
    assert stored_tracks(db, owner_id=sam) == []


def test_add_track_giving_up_on_a_locked_database_is_environmental(
    env: tuple[OwnedTestDatabase, int, Organizer, Path],
) -> None:
    db, sam, organizer, tmp = env
    source = _source(tmp)
    real_connection: Callable[..., AbstractContextManager[sqlite3.Connection]] = db._connection

    @contextlib.contextmanager
    def locked(*args: object, **kwargs: object) -> Iterator[sqlite3.Connection]:
        if kwargs.get("commit"):
            raise sqlite_error("database is locked")
        with real_connection(*args, **kwargs) as conn:
            yield conn

    with _tags(), patch.object(db, "_connection", side_effect=locked):
        outcome = organizer.organize(source)

    assert outcome is ImportOutcome.DATABASE_ERROR
    assert not outcome.belongs_to_file
    # Rolled back: the file is where it was and nothing is left in the library.
    assert source.read_bytes() == b"audio"
    assert _library_files(tmp) == []
    assert stored_tracks(db, owner_id=sam) == []


def test_a_rename_refused_across_mounts_is_environmental(
    env: tuple[OwnedTestDatabase, int, Organizer, Path], monkeypatch: pytest.MonkeyPatch
) -> None:
    db, sam, organizer, tmp = env
    source = _source(tmp)
    real_replace = pathlib.Path.replace

    def cross_device(self: Path, target: "StrPath") -> Path:
        if pathlib.Path(self) == source:
            raise OSError(errno.EXDEV, "Invalid cross-device link")
        return real_replace(self, target)

    monkeypatch.setattr(pathlib.Path, "replace", cross_device)
    with _tags():
        outcome = organizer.organize(source)

    assert outcome is ImportOutcome.MOVE_FAILED
    assert not outcome.belongs_to_file
    assert source.read_bytes() == b"audio"
    assert _library_files(tmp) == []
    assert stored_tracks(db, owner_id=sam) == []


def test_a_file_that_changes_after_it_was_read_is_left_untouched(tmp_path: Path) -> None:
    """Size and modification time are re-checked right before the move. A file a
    writer is still appending to is abandoned without being touched: no row, no
    pre-warm, or anything in the library."""
    db = OwnedTestDatabase(
        DatabaseContext(database_path=tmp_path / "db.sqlite", init_sql_path=INIT_SQL)
    )
    assert db.initialize()
    manager = CoverArtManager(CoverArtContext(cover_art_dir=tmp_path / "art", database=db))
    sam = add_test_user(db, "Sam")
    warmed = []
    organizer, _ = make_pipeline(
        db.get_user(sam),
        database=db,
        cover_art_manager=manager,
        music_library_dir=tmp_path / "music",
        workspace_root=tmp_path / "data" / "workspace",
        on_track_added=lambda uuid, owner: warmed.append(uuid),
    )
    source = _source(tmp_path)

    def read_while_the_copy_goes_on(file_path: Path) -> TrackMetaData:
        with open(source, "ab") as f:
            f.write(b" more audio")
        return TrackMetaData(title="Song", artist="Radiohead", duration=1.0)

    with (
        patch("app.services.organizer.get_track_metadata", side_effect=read_while_the_copy_goes_on),
        patch("app.services.organizer.extract_cover_art_bytes", return_value=None),
    ):
        outcome = organizer.organize(source)

    assert outcome is ImportOutcome.CHANGED
    assert source.read_bytes() == b"audio more audio"
    assert _library_files(tmp_path) == []
    assert stored_tracks(db, owner_id=sam) == []
    assert warmed == []
