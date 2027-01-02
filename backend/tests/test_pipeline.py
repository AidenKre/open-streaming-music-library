"""``make_pipeline(owner)`` builds today's Organizer and Ingestor for one owner:
the owner's library root, ``Library(db, owner).add_track`` and a workspace
``workspace/u<user_id>/``.
"""

from pathlib import Path
from typing import TypedDict, Unpack
from unittest.mock import patch

import pytest

from app.database import DatabaseContext
from app.models import TrackMetaData
from app.services.cover_art_manager import CoverArtContext, CoverArtManager
from app.services.import_outcome import ImportOutcome
from app.services.ingestion import Ingestor
from app.services.organizer import Organizer
from app.services.pipeline import make_pipeline
from app.services.work_pool import WorkPool
from tests.conftest import ConfigureApp
from tests.import_startup_fixtures import admin_pipeline
from tests.owned_database import OwnedTestDatabase, add_test_user
from tests.rows import stored_tracks, track_of
from tests.schema_fixtures import INIT_SQL


@pytest.fixture
def env(tmp_path: Path) -> tuple[OwnedTestDatabase, CoverArtManager, Path]:
    db = OwnedTestDatabase(
        DatabaseContext(database_path=tmp_path / "db.sqlite", init_sql_path=INIT_SQL)
    )
    assert db.initialize()
    manager = CoverArtManager(CoverArtContext(cover_art_dir=tmp_path / "art", database=db))
    return db, manager, tmp_path


class _PipelineOptions(TypedDict, total=False):
    pool: WorkPool | None


def _pipeline(
    env: tuple[OwnedTestDatabase, CoverArtManager, Path],
    user_id: int,
    **more: Unpack[_PipelineOptions],
) -> tuple[Organizer, Ingestor]:
    db, manager, tmp = env
    return make_pipeline(
        db.get_user(user_id),
        database=db,
        cover_art_manager=manager,
        music_library_dir=tmp / "music",
        workspace_root=tmp / "data" / "workspace",
        **more,
    )


def test_the_pipeline_uses_the_owners_root_and_numeric_workspace(
    env: tuple[OwnedTestDatabase, CoverArtManager, Path],
) -> None:
    db, _, tmp = env
    sam = add_test_user(db, "Sam")

    organizer, ingestor = _pipeline(env, sam)

    assert organizer.ctx.music_library_dir == tmp / "music" / "sam"
    assert ingestor.ctx.workspace_dir == tmp / "data" / "workspace" / f"u{sam}"


def test_a_pipeline_made_with_a_pool_gives_it_to_the_ingestor_only(
    env: tuple[OwnedTestDatabase, CoverArtManager, Path],
) -> None:
    sam = add_test_user(env[0], "Sam")
    pool = WorkPool(hard_maximum=12, base_budget=1)

    organizer, ingestor = _pipeline(env, sam, pool=pool)

    assert ingestor.ctx.pool is pool
    assert not hasattr(organizer.ctx, "pool")
    assert organizer.ctx.name_attempts == 24


def test_a_pipeline_made_without_a_pool_gives_its_ingestor_none(
    env: tuple[OwnedTestDatabase, CoverArtManager, Path],
) -> None:
    sam = add_test_user(env[0], "Sam")

    organizer, ingestor = _pipeline(env, sam)

    assert ingestor.ctx.pool is None
    assert organizer.ctx.name_attempts == 16


def _organize(organizer: Organizer, tmp: Path, name: str) -> bool:
    source = tmp / "import" / name
    source.parent.mkdir(parents=True, exist_ok=True)
    source.write_bytes(b"audio")
    with (
        patch("app.services.organizer.get_track_metadata") as get_track_metadata,
        patch("app.services.organizer.extract_cover_art_bytes", return_value=None),
    ):
        get_track_metadata.return_value = TrackMetaData(
            title=name,
            artist="Radiohead",
            duration=1.0,
        )
        return organizer.organize(file_path=source) is ImportOutcome.IMPORTED


def test_an_ingested_file_lands_in_the_owners_library_and_root(
    env: tuple[OwnedTestDatabase, CoverArtManager, Path],
) -> None:
    db, _, tmp = env
    sam = add_test_user(db, "Sam")
    organizer, _ = _pipeline(env, sam)

    assert _organize(organizer, tmp, "song.mp3") is True

    [track] = stored_tracks(db, owner_id=sam)
    assert track.file_path == tmp / "music" / "sam" / "Radiohead" / "song.mp3"
    assert track.file_path.is_file()
    assert stored_tracks(db) == []


def test_two_owners_pipelines_stay_apart(
    env: tuple[OwnedTestDatabase, CoverArtManager, Path],
) -> None:
    db, _, tmp = env
    sam = add_test_user(db, "Sam")
    sam_organizer, _ = _pipeline(env, sam)
    own_organizer, _ = _pipeline(env, db.owner_id)

    assert _organize(sam_organizer, tmp, "a.mp3")
    assert _organize(own_organizer, tmp, "b.mp3")

    assert [t.file_path.name for t in stored_tracks(db, owner_id=sam)] == ["a.mp3"]
    assert [t.file_path.name for t in stored_tracks(db)] == ["b.mp3"]
    assert (tmp / "music" / "owner" / "Radiohead" / "b.mp3").is_file()


def test_the_server_builds_the_admins_pipeline_for_the_import_dir(
    configure_app: ConfigureApp, tmp_path: Path
) -> None:
    from fastapi.testclient import TestClient

    main = configure_app(env={"ENABLE_FILE_WATCHER": "true"})
    with TestClient(main.app) as client:
        state = client.app.state
        admin = state.database.get_user(state.admin_user_id)

        organizer, ingestor = admin_pipeline(client)

        assert organizer.ctx.music_library_dir == tmp_path / "music" / admin["library_folder"]
        assert ingestor.ctx.workspace_dir == (
            tmp_path / "music" / ".import-unpack" / f"u{state.admin_user_id}"
        )
        assert state.file_watcher.import_dir == tmp_path / "import"
        assert state.admin_user_id is not None
        track = track_of(tmp_path / "music" / admin["library_folder"] / "Airbag.flac")
        assert organizer.ctx.add_to_database(track)
        assert state.admin_library.get_track_by_uuid(track.uuid_id).owner_id == state.admin_user_id
