"""Startup unpacks import-folder archives on the music library's filesystem
(``MUSIC_LIBRARY_DIR/.import-unpack/``), so an archive imports when
``APP_DATA_DIR`` is on another disk than the music library."""

import errno
import pathlib
from pathlib import Path
from unittest.mock import patch

import pytest
from fastapi.testclient import TestClient

from app.library import Library
from app.services.user_delete import DeletePaths
from tests.conftest import ConfigureApp
from tests.import_startup_fixtures import (  # noqa: F401  (fixture)
    WATCH,
    _drain_imports,
    import_marker_media,
    zip_of_marker,
)
from tests.owned_database import add_test_user
from tests.rows import stored_tracks
from tests.tool_stand_ins import quick_check_passes  # noqa: F401  (autouse fixture)

pytestmark = pytest.mark.usefixtures("import_marker_media")


def test_an_archive_imports_when_the_data_folder_is_on_another_disk(
    configure_app: ConfigureApp, tmp_path: Path
) -> None:
    with TestClient(configure_app(encoders=()).app) as c:
        sam_id = add_test_user(c.app.state.database, "sam")
    zip_of_marker(tmp_path / "import-users" / "sam" / "album.zip", "Lucky")
    data, music = (tmp_path / "data").resolve(), (tmp_path / "music").resolve()
    real_replace = pathlib.Path.replace
    sources = []

    def two_disks(self: pathlib.Path, target: str | Path) -> Path:
        source, destination = pathlib.Path(self).resolve(), pathlib.Path(target).resolve()
        sources.append(source)
        if any(
            source.is_relative_to(disk) != destination.is_relative_to(disk)
            for disk in (data, music)
        ):
            raise OSError(errno.EXDEV, "Invalid cross-device link")
        return real_replace(self, target)

    with (
        patch.object(pathlib.Path, "replace", two_disks),
        TestClient(configure_app(env=WATCH, encoders=()).app) as c,
    ):
        _drain_imports(c)
        db = c.app.state.database

    assert [t.metadata.title for t in stored_tracks(Library(db, sam_id))] == ["Lucky"]
    unpack = music / ".import-unpack" / f"u{sam_id}"
    assert any(source.is_relative_to(unpack) for source in sources), sources


def test_a_user_delete_names_the_users_unpack_folder_in_the_music_library(
    configure_app: ConfigureApp, tmp_path: Path
) -> None:
    settings = configure_app().settings

    paths = DeletePaths.from_settings(settings)

    assert paths.workspace_root == settings.music_library_dir / ".import-unpack"
