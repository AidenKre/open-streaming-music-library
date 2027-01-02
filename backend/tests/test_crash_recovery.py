"""Crash recovery across a real restart.

A relocate commits in the DB, the process dies before the journal row is
deleted, and the next startup's ``reconcile_journal`` must keep the committed
master. The dirs are relative (as in a real deployment), so the paths stored
in the journal and the DB are resolved against the same absolute root.

The same holds for a second user's library (its root is ``music/<their
folder>``) and for a conversion's relocating commit.
"""

from pathlib import Path
from typing import TYPE_CHECKING, NoReturn

import pytest

from app.database.database import Database
from app.models.track import Track
from app.models.track_meta_data import TrackMetaData
from app.models.write_mode import WriteMode
from app.services import audio_identity, recovery_audio
from app.services import track_editor as track_editor_module
from app.services.work_pool import WorkLevel
from tests.conftest import AppClient, OpenAppClient
from tests.conversion_fixtures import _a_slot
from tests.crash import Crash
from tests.lossy_conversion_fixtures import install_lossy_conversion_tools
from tests.replace_matrix_rig import fake_read, fake_write_metadata_tags, master

if TYPE_CHECKING:
    from app.library import Library

ENV = {
    "MUSIC_LIBRARY_DIR": "music",
    "APP_DATA_DIR": "data",
    "IMPORT_DIR": "import",
    "USER_IMPORT_DIR": "import-users",
}


def _fixed_tools(monkeypatch: pytest.MonkeyPatch) -> None:
    """Start-up runs no tool: the tool versions are a fixed value and the
    journal settle reads a file from its bytes (``fake_read``), in both lifespans."""
    monkeypatch.setattr(audio_identity, "_tool_versions_cache", "fake-tools")
    monkeypatch.setattr(recovery_audio, "read_audio", fake_read)


def _owner_library(client: AppClient, owner: str, tmp_path: Path) -> "tuple[Library, str]":
    from app.library import Library
    from tests.owned_database import add_test_user

    db = client.app.state.database
    if owner == "admin":
        root = tmp_path / "music" / "admin"
        return Library(db, client.app.state.admin_user_id, root=root), "admin"
    sam_id = add_test_user(db, "sam")
    return Library(db, sam_id, root=tmp_path / "music" / "sam"), "sam"


def _restarted_library(client: AppClient, owner_id: int) -> "Library":
    from app.library import Library

    return Library(client.app.state.database, owner_id)


@pytest.mark.parametrize("owner", ["admin", "sam"])
def test_committed_relocate_survives_a_kill_before_the_journal_delete(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, open_app_client: OpenAppClient, owner: str
) -> None:
    monkeypatch.chdir(tmp_path)
    _fixed_tools(monkeypatch)

    with open_app_client(env=ENV, encoders={"aac"}) as client:
        monkeypatch.setattr(track_editor_module, "write_metadata_tags", fake_write_metadata_tags)
        library, folder = _owner_library(client, owner, tmp_path)
        old = tmp_path / "music" / folder / "Old" / "song.m4a"
        new = tmp_path / "music" / folder / "New" / "song.m4a"
        old.parent.mkdir(parents=True)
        old.write_bytes(master("A", "T", "Old"))
        track = Track(
            file_path=old,
            metadata=TrackMetaData(
                codec="aac",
                duration=0.3,
                bitrate_kbps=128.0,
                sample_rate_hz=44100,
                channels=2,
                title="T",
                artist="Old",
            ),
        )
        assert library.add_track(track)
        revision = library.get_track_by_uuid(track.uuid_id).revision

        def killed(*args: object, **kwargs: object) -> NoReturn:
            raise Crash()

        with monkeypatch.context() as m:
            m.setattr(Database, "delete_journal_entry", killed)
            # Driven through the app's own editor (what PATCH /tracks calls):
            # a BaseException escaping an HTTP handler tears down the
            # TestClient's event-loop portal, which would hide the restart.
            # With the slot that route takes for a file write, before any lock.
            slot = client.app.state.work_pool.acquire(
                WorkLevel.INTERACTIVE, source="tag_edit", should_stop=lambda: False
            )
            with slot, pytest.raises(Crash):
                client.app.state.track_editor.apply_edit(
                    library,
                    track.uuid_id,
                    {"artist": "New"},
                    revision,
                    WriteMode.db_and_master,
                    slot=slot,
                )

        # The relocate committed; only the journal delete never happened.
        assert len(library.list_journal_entries()) == 1
        staging = tmp_path / "music" / ".staging"
        assert not staging.exists() or [p for p in staging.iterdir() if p.is_dir()] == []
        assert Path(library.get_track_file_path(track.uuid_id)) == new

    # Restart: a fresh app on the same (relative) dirs runs reconcile_journal.
    with open_app_client(env=ENV, encoders={"aac"}) as client:
        library = _restarted_library(client, library.owner_id)
        assert library.get_track_file_path(track.uuid_id) == str(new)
        assert new.is_file()
        assert new.read_bytes() == master("A", "T", "New")
        assert not old.exists()
        assert not old.parent.exists()
        assert library.list_journal_entries() == []


def test_a_second_users_committed_conversion_survives_a_kill_before_the_journal_delete(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, open_app_client: OpenAppClient
) -> None:
    monkeypatch.chdir(tmp_path)
    _fixed_tools(monkeypatch)

    with open_app_client(env=ENV, encoders={"aac"}) as client:
        library, folder = _owner_library(client, "sam", tmp_path)
        source = tmp_path / "music" / folder / "Art" / "song.flac"
        dest = source.with_suffix(".m4a")
        source.parent.mkdir(parents=True)
        source.write_bytes(master("F", "T", "Art"))
        track = Track(
            file_path=source,
            metadata=TrackMetaData(
                codec="flac",
                duration=0.3,
                bitrate_kbps=900.0,
                sample_rate_hz=44100,
                channels=2,
                title="T",
                artist="Art",
            ),
        )
        assert library.add_track(track)
        revision = library.get_track_by_uuid(track.uuid_id).revision
        orchestrator = client.app.state.conversion_orchestrator
        install_lossy_conversion_tools(monkeypatch, orchestrator)
        submitted = []
        monkeypatch.setattr(
            orchestrator.encoder_coordinator,
            "submit_conversion",
            submitted.append,
        )
        orchestrator.enqueue(library, track.uuid_id, "aac", 192, revision)
        assert submitted == [orchestrator._claim_and_run]

        def killed(*args: object, **kwargs: object) -> NoReturn:
            raise Crash()

        with monkeypatch.context() as m:
            m.setattr(Database, "delete_journal_entry", killed)
            with pytest.raises(Crash):
                orchestrator._claim_and_run(_a_slot())

        (entry,) = library.list_journal_entries()
        assert Path(library.get_track_file_path(track.uuid_id)) == dest
        # .staging stays flat for every owner (no per-owner subdirs).
        staging = tmp_path / "music" / ".staging"
        assert Path(entry["temp_path"]).parent == staging
        assert [p for p in staging.iterdir() if p.is_dir()] == []

    with open_app_client(env=ENV, encoders={"aac"}) as client:
        library = _restarted_library(client, library.owner_id)
        assert library.get_track_file_path(track.uuid_id) == str(dest)
        assert dest.is_file()
        assert library.get_track_by_uuid(track.uuid_id).metadata.codec == "aac"
        assert not source.exists()
        assert library.list_journal_entries() == []
        assert list((tmp_path / "music" / ".staging").iterdir()) == []
