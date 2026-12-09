"""``Library(db, owner_id)`` binds one owner over an explicit allow-list of
owned ``Database`` methods, and ``current_library`` refuses a request that has
no principal."""

import sqlite3
from pathlib import Path

import pytest

from app.database import ANY_OWNER, Database
from app.library import Library, current_library
from app.models import Track, TrackMetaData
from tests.conftest import AppClient
from tests.database_fixtures import OwnedTestDatabase
from tests.owned_database import add_test_user


def _track(title: str = "Airbag") -> Track:
    return Track(
        file_path=Path(f"/music/{title}.flac"),
        metadata=TrackMetaData(
            title=title,
            artist="Radiohead",
            album="OK Computer",
            codec="flac",
            duration=1.0,
            bitrate_kbps=900.0,
            sample_rate_hz=44100,
            channels=2,
        ),
    )


def _track_owner(db: OwnedTestDatabase, uuid_id: str) -> int:
    conn = sqlite3.connect(db.context.database_path)
    try:
        return conn.execute("SELECT owner_id FROM tracks WHERE uuid_id = ?", (uuid_id,)).fetchone()[
            0
        ]
    finally:
        conn.close()


def test_a_library_writes_under_its_own_owner(db: OwnedTestDatabase) -> None:
    sam = add_test_user(db, "sam")
    track = _track()

    assert Library(db, sam).add_track(track)

    assert _track_owner(db, track.uuid_id) == sam


def test_a_bound_method_refuses_a_caller_supplied_owner(db: OwnedTestDatabase) -> None:
    sam, alex = add_test_user(db, "sam"), add_test_user(db, "alex")

    with pytest.raises(TypeError):
        Library(db, sam).add_track(_track(), owner_id=alex)


@pytest.mark.parametrize(
    "name",
    [
        "get_setting",
        "set_setting",
        "get_server_instance_id",
        "create_master_admin",
        "initialize",
        "context",
        "_connection",
        "_upsert_artist",
        "no_such_method",
    ],
)
def test_a_library_exposes_nothing_outside_its_allow_list(db: OwnedTestDatabase, name: str) -> None:
    with pytest.raises(AttributeError):
        getattr(Library(db, 1), name)


def test_a_library_exposes_its_owner_and_root(db: OwnedTestDatabase, tmp_path: Path) -> None:
    library = Library(db, 7, root=tmp_path / "music" / "sam")

    assert library.owner_id == 7
    assert library.root == tmp_path / "music" / "sam"
    assert Library(db, 7).root is None


def test_a_library_is_a_binding_not_a_database(db: OwnedTestDatabase) -> None:
    assert not isinstance(Library(db, 1), Database)


@pytest.mark.parametrize("owner", [None, ANY_OWNER, True, "1", 1.0])
def test_a_library_needs_a_real_owner_id(db: OwnedTestDatabase, owner: object) -> None:
    with pytest.raises(TypeError):
        # Reason: an owner of the wrong type, on purpose.
        Library(db, owner)  # pyright: ignore[reportArgumentType]


def test_the_app_exposes_the_master_admins_library(app_client: AppClient) -> None:
    library = app_client.app.state.admin_library

    assert isinstance(library, Library)
    assert library.owner_id == app_client.app.state.admin_user_id


def test_current_library_without_a_principal_is_refused_not_the_admins(
    app_client: AppClient,
) -> None:
    # ``current_library`` binds the principal's (tests/test_current_library.py)
    # and fails closed here.
    from fastapi import HTTPException
    from starlette.requests import Request

    request = Request({"type": "http", "app": app_client.app})

    with pytest.raises(HTTPException) as caught:
        current_library(request)
    assert caught.value.status_code == 401
