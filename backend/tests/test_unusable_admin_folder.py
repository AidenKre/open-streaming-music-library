"""The master admin's library folder that leads outside the music folder, or
loops, closes the admin's library alone."""

from pathlib import Path

import pytest
from watchdog.events import FileCreatedEvent

from app.library import Library
from tests.auth_helpers import flac_track
from tests.conftest import AppClient, ConfigureApp, bearer, log_in
from tests.import_stand_ins import ImportProbes, write_import_mp3
from tests.import_startup_fixtures import WATCH, _drain_imports
from tests.observer_stand_in import InertObserver
from tests.rows import MARKER, stored_tracks

SAM = {"username": "sam", "password": "correct horse battery"}


def _break_admin_folder(music: Path, kind: str) -> Path:
    """``music/admin`` as a link out of the music folder, or as a link to itself."""
    folder = music / "admin"
    if folder.exists():
        folder.rmdir()
    if kind == "outside":
        outside = music.parent / "outside"
        outside.mkdir()
        folder.symlink_to(outside, target_is_directory=True)
    else:
        folder.symlink_to(folder, target_is_directory=True)
    return folder


def _titles(library: Library) -> list[str]:
    return sorted(t.metadata.title or "" for t in stored_tracks(library))


@pytest.mark.parametrize("kind", ["outside", "loop"])
def test_the_server_starts_and_only_the_admins_library_is_closed(
    configure_app: ConfigureApp, tmp_path: Path, kind: str
) -> None:
    with AppClient(configure_app(encoders=()).app) as client:
        sam = client.post("/auth/register", json=SAM).json()["user"]["id"]
        track = flac_track(tmp_path / "music" / "sam" / "Lucky.flac", "Lucky")
        assert Library(client.app.state.database, sam).add_track(track)
    _break_admin_folder(tmp_path / "music", kind)

    with AppClient(configure_app(encoders=()).app) as client:
        sams = bearer(log_in(client, **SAM)["token"])
        browsed = client.get("/changes", headers=sams)
        played = client.get(
            f"/tracks/{track.uuid_id}/stream", params={"quality": "original"}, headers=sams
        )
        refused = client.get("/changes", headers=bearer(log_in(client)["token"]))

    assert [c["uuid_id"] for c in browsed.json()["changes"]] == [track.uuid_id]
    assert (played.status_code, played.content) == (200, MARKER)
    assert (refused.status_code, refused.json()["detail"]["error"]) == (
        503,
        "library_folder_unusable",
    )


def _announce(client: AppClient, *paths: Path) -> None:
    """Each file through its watcher's created event, and waited for."""
    state = client.app.state
    for path in paths:
        watcher = state.file_watcher
        if path.is_relative_to(state.user_file_watcher.import_dir):
            watcher = state.user_file_watcher
        watcher.on_created(FileCreatedEvent(str(path)))
    _drain_imports(client)


@pytest.mark.parametrize("kind", ["outside", "loop"])
def test_a_file_for_the_admin_stays_until_the_folder_is_usable_again(
    configure_app: ConfigureApp,
    tmp_path: Path,
    caplog: pytest.LogCaptureFixture,
    inert_observer: type[InertObserver],
    mp3_import_probes: ImportProbes,
    mp3_import_exact: list[tuple[Path, str | None]],
    virtual_stability: object,
    kind: str,
) -> None:
    with AppClient(configure_app(encoders=()).app) as client:
        sam = client.post("/auth/register", json=SAM).json()["user"]["id"]
    folder = _break_admin_folder(tmp_path / "music", kind)

    with AppClient(configure_app(encoders=(), env=WATCH).app) as client:
        state = client.app.state
        _drain_imports(client)
        dropped = [
            write_import_mp3(tmp_path / "import" / "Airbag.mp3"),
            write_import_mp3(tmp_path / "import" / "Lucky.mp3"),
            write_import_mp3(tmp_path / "import-users" / "admin" / "Creep.mp3"),
        ]
        sams = write_import_mp3(tmp_path / "import-users" / "sam" / "Just.mp3")
        _announce(client, *dropped, sams)

        assert [path.is_file() for path in dropped] == [True, True, True]
        assert _titles(Library(state.database, sam)) == ["Just"]
        assert _titles(state.admin_library) == []
        for name in ("Airbag.mp3", "Lucky.mp3", "admin/Creep.mp3"):
            assert f"import of {name} raised Path" in caplog.text

        folder.unlink()
        _announce(client, write_import_mp3(tmp_path / "import" / "Karma Police.mp3"))

        assert _titles(state.admin_library) == ["Karma Police"]
        assert [path.is_file() for path in dropped] == [True, True, True]
