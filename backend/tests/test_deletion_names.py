"""``Database.create_deletion_job`` copies each target's title, artist and album
from the caller's own catalog into the job's items, in the transaction that
creates them. A target that is not the caller's live track (another user's, an
unknown id, one deleted before the job) still gets its item row, with NULL
names: another person's track names are never copied."""

from collections.abc import Iterator
from typing import TypedDict, Unpack

import pytest

from app.library import Library
from app.models import Track, TrackMetaData
from app.models.deletions import DeletionJobRequest
from tests.conftest import AppClient, OpenAppClient
from tests.database_fixtures import OwnedTestDatabase
from tests.owned_database import add_test_user
from tests.rows import must
from tests.sqlite_helpers import sql_rows
from tests.track_removal import delete_track

OP = "11111111-1111-4111-8111-111111111111"
UNKNOWN = "00000000-0000-4000-8000-0000000000ee"


class _Names(TypedDict, total=False):
    title: str
    artist: str
    album: str


def _track(library: Library, name: str, **fields: Unpack[_Names]) -> Track:
    track = Track(
        file_path=f"/music/{name}.flac",
        metadata=TrackMetaData(codec="flac", duration=1.0, **fields),
    )
    assert library.add_track(track=track)
    return must(library.get_track_by_uuid(track.uuid_id))


def _request(*targets: tuple[str, int]) -> DeletionJobRequest:
    return DeletionJobRequest.model_validate(
        {
            "operation_uuid": OP,
            "targets": [{"uuid_id": u, "base_revision": r} for u, r in targets],
            "confirmed_count": len(targets),
        }
    )


def _names(db: OwnedTestDatabase) -> list[tuple]:
    return sql_rows(
        db,
        "SELECT uuid_id, title, artist, album FROM deletion_job_items ORDER BY position",
    )


def test_a_live_track_of_the_caller_keeps_its_names(db: OwnedTestDatabase, me: Library) -> None:
    track = _track(me, "Airbag", title="Airbag", artist="Radiohead", album="OK Computer")

    assert me.create_deletion_job(_request((track.uuid_id, track.revision)), now=500)

    assert _names(db) == [(track.uuid_id, "Airbag", "Radiohead", "OK Computer")]


def test_a_track_with_no_title_keeps_a_null_title(db: OwnedTestDatabase, me: Library) -> None:
    track = _track(me, "Untitled", artist="Radiohead", album="OK Computer")

    assert me.create_deletion_job(_request((track.uuid_id, track.revision)), now=500)

    assert _names(db) == [(track.uuid_id, None, "Radiohead", "OK Computer")]


def test_another_users_track_is_accepted_with_no_names(
    db: OwnedTestDatabase, me: Library, sam: Library
) -> None:
    theirs = _track(sam, "Lucky", title="Lucky", artist="Radiohead", album="OK Computer")

    assert me.create_deletion_job(_request((theirs.uuid_id, theirs.revision)), now=500)

    assert _names(db) == [(theirs.uuid_id, None, None, None)]


def test_an_unknown_target_is_accepted_with_no_names(db: OwnedTestDatabase, me: Library) -> None:
    assert me.create_deletion_job(_request((UNKNOWN, 1)), now=500)

    assert _names(db) == [(UNKNOWN, None, None, None)]


def test_a_track_deleted_before_the_job_is_accepted_with_no_names(
    db: OwnedTestDatabase, me: Library
) -> None:
    track = _track(me, "Gone", title="Gone", artist="Radiohead", album="OK Computer")
    delete_track(me, track.uuid_id)

    assert me.create_deletion_job(_request((track.uuid_id, track.revision)), now=500)

    assert _names(db) == [(track.uuid_id, None, None, None)]


def test_a_job_names_each_target_in_request_order(
    db: OwnedTestDatabase, me: Library, sam: Library
) -> None:
    mine = _track(me, "Airbag", title="Airbag", artist="Radiohead", album="OK Computer")
    theirs = _track(sam, "Lucky", title="Lucky", artist="Radiohead", album="OK Computer")

    assert me.create_deletion_job(
        _request((theirs.uuid_id, 1), (UNKNOWN, 1), (mine.uuid_id, mine.revision)), now=500
    )

    assert _names(db) == [
        (theirs.uuid_id, None, None, None),
        (UNKNOWN, None, None, None),
        (mine.uuid_id, "Airbag", "Radiohead", "OK Computer"),
    ]


def test_a_replay_stores_nothing_new(db: OwnedTestDatabase, me: Library) -> None:
    track = _track(me, "Airbag", title="Airbag", artist="Radiohead", album="OK Computer")
    request = _request((track.uuid_id, track.revision))
    assert me.create_deletion_job(request, now=500)
    before = _names(db)

    assert me.create_deletion_job(request, now=900) is False

    assert _names(db) == before


# ── the answers ─────────────────────────────────────────────────────────────

API = "/tracks/deletions"


@pytest.fixture
def client(open_app_client: OpenAppClient) -> Iterator[AppClient]:
    with open_app_client(env={"LIBRARY_DELETE_ENABLED": "true"}) as client:
        yield client


def _body(*targets: tuple[str, int]) -> dict[str, object]:
    return {
        "operation_uuid": OP,
        "targets": [{"uuid_id": u, "base_revision": r} for u, r in targets],
        "confirmed_count": len(targets),
    }


def _named(items: list[dict]) -> list[tuple]:
    return [(i["uuid_id"], i["title"], i["artist"], i["album"]) for i in items]


def test_the_202_answer_and_the_get_carry_each_items_names(client: AppClient) -> None:
    mine = Library(client.app.state.database, client.app.state.admin_user_id)
    track = _track(mine, "Airbag", title="Airbag", artist="Radiohead", album="OK Computer")
    bare = _track(mine, "Bare")
    expected = [
        (track.uuid_id, "Airbag", "Radiohead", "OK Computer"),
        (bare.uuid_id, None, None, None),
        (UNKNOWN, None, None, None),
    ]

    posted = client.post(
        API,
        json=_body((track.uuid_id, track.revision), (bare.uuid_id, bare.revision), (UNKNOWN, 1)),
    )
    fetched = client.get(f"{API}/{OP}")

    assert (posted.status_code, fetched.status_code) == (202, 200)
    assert _named(posted.json()["items"]) == expected
    assert _named(fetched.json()["items"]) == expected


def test_the_job_still_answers_the_names_after_the_track_is_deleted(client: AppClient) -> None:
    mine = Library(client.app.state.database, client.app.state.admin_user_id)
    track = _track(mine, "Airbag", title="Airbag", artist="Radiohead", album="OK Computer")
    assert client.post(API, json=_body((track.uuid_id, track.revision))).status_code == 202
    delete_track(mine, track.uuid_id)

    items = client.get(f"{API}/{OP}").json()["items"]

    assert _named(items) == [(track.uuid_id, "Airbag", "Radiohead", "OK Computer")]


def test_another_users_job_answers_404(client: AppClient) -> None:
    db = client.app.state.database
    sam = Library(db, add_test_user(db, "sam"))
    track = _track(sam, "Lucky", title="Lucky", artist="Radiohead", album="OK Computer")
    assert sam.create_deletion_job(_request((track.uuid_id, track.revision)), now=500)

    response = client.get(f"{API}/{OP}")

    assert response.status_code == 404
