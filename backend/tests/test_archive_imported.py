"""An imported archive is set aside.

An archive whose every audio file was imported is deleted; ``.imported/``
keeps an archive with a refused track. These live-server tests use one-track
archives, so they see the deletion; the restart test still proves nothing is
extracted twice.

After an archive dropped in ``IMPORT_DIR`` or ``USER_IMPORT_DIR/<folder>/`` has
been extracted and handled, it moves to that import folder's ``.imported/``
and its extraction directory leaves the workspace. ``.imported/`` (like any
dot-folder) is never scanned, watched or dispatched, so a restart neither
re-extracts the archive nor imports a duplicate once the original track's
path has been vacated (by a relocation, a conversion or a hand move).
"""

import contextlib
import errno
import logging
import pathlib
import sqlite3
from collections.abc import Callable, Iterator
from pathlib import Path
from typing import TypedDict, Unpack
from unittest.mock import patch

import pytest
from fastapi.testclient import TestClient

from app.database.database import Database
from app.library import Library
from app.models import Track
from app.services.disk_marks import MARK_FILE
from tests.conftest import ConfigureApp
from tests.import_startup_fixtures import (  # noqa: F401  (fixture)
    WATCH,
    _drain_imports,
    import_marker_media,
    zip_of_marker,
)
from tests.owned_database import add_test_user
from tests.rows import stored_tracks
from tests.sqlite_helpers import sqlite_error
from tests.tool_stand_ins import quick_check_passes  # noqa: F401  (autouse fixture)

pytestmark = pytest.mark.usefixtures("import_marker_media")


class _ConnectionOptions(TypedDict, total=False):
    commit: bool
    timeout: float
    immediate: bool


def _workspace_files(tmp_path: Path) -> list[str]:
    root = tmp_path / "music" / ".import-unpack"
    return sorted(str(p.relative_to(root)) for p in root.rglob("*")) if root.exists() else []


def _boot_and_drain(configure_app: ConfigureApp) -> tuple[Database, int]:
    with TestClient(configure_app(env=WATCH, encoders=()).app) as c:
        _drain_imports(c)
        db = c.app.state.database
        return db, c.app.state.admin_user_id


def test_imported_archives_are_deleted_and_the_workspace_is_left_empty(
    configure_app: ConfigureApp, tmp_path: Path
) -> None:
    with TestClient(configure_app(encoders=()).app) as c:
        sam_id = add_test_user(c.app.state.database, "sam")
    admin_zip = zip_of_marker(tmp_path / "import" / "admin-album.zip", "Airbag")
    sam_zip = zip_of_marker(tmp_path / "import-users" / "sam" / "Albums" / "album.zip", "Lucky")

    db, admin_id = _boot_and_drain(configure_app)

    assert [t.metadata.title for t in stored_tracks(Library(db, sam_id))] == ["Lucky"]
    assert [t.metadata.title for t in stored_tracks(Library(db, admin_id))] == ["Airbag"]
    assert not sam_zip.exists() and not admin_zip.exists()
    assert not (tmp_path / "import-users" / "sam" / ".imported").exists()
    assert not (tmp_path / "import" / ".imported").exists()
    # Only the per-user workspace roots (``u<id>``) remain, and they are empty.
    assert [f for f in _workspace_files(tmp_path) if "/" in f] == []


def test_a_restart_neither_re_extracts_nor_duplicates_a_vacated_track(
    configure_app: ConfigureApp, tmp_path: Path
) -> None:
    """Import a zip, vacate the track's original
    path (what a conversion or a relocating edit does), restart."""
    with TestClient(configure_app(encoders=()).app) as c:
        sam_id = add_test_user(c.app.state.database, "sam")
    zip_of_marker(tmp_path / "import-users" / "sam" / "album.zip", "Lucky")
    db, _ = _boot_and_drain(configure_app)
    (track,) = stored_tracks(Library(db, sam_id))
    track.file_path.rename(track.file_path.with_suffix(".m4a"))

    for _ in range(2):
        db, _ = _boot_and_drain(configure_app)

        assert len(stored_tracks(Library(db, sam_id))) == 1
        assert [p for p in (tmp_path / "import-users" / "sam").rglob("*") if p.is_file()] == []
        assert [f for f in _workspace_files(tmp_path) if "/" in f] == []


def _sam_zip_kept_then_imported(
    configure_app: ConfigureApp,
    tmp_path: Path,
    caplog: pytest.LogCaptureFixture,
    inject: Callable[[], contextlib.AbstractContextManager[object]],
) -> None:
    """Boot once with ``inject`` active: the zip must stay in sam's folder
    with nothing imported and nothing left in the workspace, logged once.
    Boot again without it: the next scan imports it and sets it aside."""
    with TestClient(configure_app(encoders=()).app) as c:
        sam_id = add_test_user(c.app.state.database, "sam")
    sam_zip = zip_of_marker(tmp_path / "import-users" / "sam" / "album.zip", "Lucky")
    before = sam_zip.read_bytes()

    with inject(), caplog.at_level(logging.INFO):
        db, _ = _boot_and_drain(configure_app)

    assert stored_tracks(Library(db, sam_id)) == []
    assert sam_zip.read_bytes() == before
    assert not (tmp_path / "import-users" / "sam" / ".imported").exists()
    assert [f for f in _workspace_files(tmp_path) if "/" in f] == []
    assert [p.name for p in (tmp_path / "music").rglob("*") if p.is_file()] == [MARK_FILE]
    warnings = [
        r for r in caplog.records if r.levelno >= logging.WARNING and "album.zip" in r.getMessage()
    ]
    assert len(warnings) == 1, [r.getMessage() for r in warnings]

    db, _ = _boot_and_drain(configure_app)

    assert [t.metadata.title for t in stored_tracks(Library(db, sam_id))] == ["Lucky"]
    assert not sam_zip.exists()
    assert not (tmp_path / "import-users" / "sam" / ".imported").exists()  # all imported: deleted


def test_an_archive_whose_track_hits_a_locked_database_stays_for_the_next_scan(
    configure_app: ConfigureApp, tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    """``add_track`` gives up on ``database is locked``."""
    real_add_track = Database.add_track

    def add_track_on_a_locked_database(
        self: Database, track: Track, timeout: float = 5, *, owner_id: int, **kwargs: bool
    ) -> bool:
        real_connection = self._connection

        @contextlib.contextmanager
        def locked(
            *args: object, **kwargs: Unpack[_ConnectionOptions]
        ) -> Iterator[sqlite3.Connection]:
            if kwargs.get("commit"):
                raise sqlite_error("database is locked")
            with real_connection(*args, **kwargs) as conn:
                yield conn

        with patch.object(self, "_connection", side_effect=locked):
            return real_add_track(self, track, timeout, owner_id=owner_id, **kwargs)

    _sam_zip_kept_then_imported(
        configure_app,
        tmp_path,
        caplog,
        lambda: patch.object(Database, "add_track", add_track_on_a_locked_database),
    )


def test_an_archive_whose_tracks_cannot_be_renamed_across_mounts_stays_for_the_next_scan(
    configure_app: ConfigureApp, tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    """A rename out of the extraction workspace that the
    filesystem refuses with EXDEV keeps the archive."""
    workspace = (tmp_path / "music" / ".import-unpack").resolve()
    real_replace = pathlib.Path.replace

    def cross_device(self: Path, target: Path) -> Path:
        if pathlib.Path(self).resolve().is_relative_to(workspace):
            raise OSError(errno.EXDEV, "Invalid cross-device link")
        return real_replace(self, target)

    _sam_zip_kept_then_imported(
        configure_app,
        tmp_path,
        caplog,
        lambda: patch.object(pathlib.Path, "replace", cross_device),
    )
