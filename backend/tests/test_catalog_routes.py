"""The catalog is read through ``GET /changes`` and one track at a time; the server
has no list and no search of its own."""

import uuid
from pathlib import Path

import pytest

from app.models import Track
from tests.conftest import AppClient
from tests.rows import library_track
from tests.track_removal import delete_track

# A page marker that names a column no table has.
UNKNOWN_COLUMN = (
    '{"order_parameters": [{"column": "nope"}], "row_filter_parameters": [],'
    ' "search_parameters": [], "artist_id": null, "album_id": null}'
)


def _add(client: AppClient, folder: Path, *titles: str) -> list[Track]:
    library = client.app.state.admin_library
    return [library_track(library, folder / f"{title}.flac", title=title) for title in titles]


@pytest.mark.parametrize(
    ("path", "params"),
    [
        ("/tracks", {}),
        ("/tracks", {"cursor": UNKNOWN_COLUMN}),
        ("/artists", {}),
        ("/albums", {}),
        ("/search", {"q": "a"}),
    ],
    ids=["tracks", "tracks-page-marker", "artists", "albums", "search"],
)
def test_the_server_has_no_list_or_search_route(
    app_client: AppClient, tmp_path: Path, path: str, params: dict[str, str]
) -> None:
    _add(app_client, tmp_path, "Airbag")

    response = app_client.get(path, params=params)

    assert (response.status_code, response.json()) == (404, {"detail": "Not Found"})
    described = app_client.get("/openapi.json").json()["paths"]
    assert path not in described
    assert {"/changes", "/cover_art/{cover_art_id}"} <= set(described)


def test_one_track_is_read_and_edited_and_many_are_edited_without_a_list(
    app_client: AppClient, tmp_path: Path
) -> None:
    first, second = _add(app_client, tmp_path, "Airbag", "Lucky")

    edited = app_client.patch(
        f"/tracks/{first.uuid_id}", json={"base_revision": first.revision, "title": "Creep"}
    )
    assert edited.status_code == 200, edited.text
    batch = app_client.post(
        "/tracks/batch-edit",
        json={
            "batch_id": str(uuid.uuid4()),
            "album_id": first.metadata.album_id,
            "genre": "Rock",
            "tracks": [
                {"uuid_id": first.uuid_id, "base_revision": edited.json()["revision"]},
                {"uuid_id": second.uuid_id, "base_revision": second.revision},
            ],
        },
    )
    assert batch.status_code == 200, batch.text

    read = [app_client.get(f"/tracks/{t.uuid_id}").json()["metadata"] for t in (first, second)]
    assert [(m["title"], m["genre"]) for m in read] == [("Creep", "Rock"), ("Lucky", "Rock")]
    assert app_client.get("/tracks").status_code == 404


def test_the_change_stream_alone_gives_the_whole_library_page_by_page(
    app_client: AppClient, tmp_path: Path
) -> None:
    first, gone, third, fourth = _add(app_client, tmp_path, "Airbag", "Lucky", "Creep", "Nude")
    assert delete_track(app_client.app.state.admin_library, gone.uuid_id)
    edited = app_client.patch(
        f"/tracks/{first.uuid_id}",
        json={"base_revision": first.revision, "title": "Electioneering"},
    ).json()

    # A deletion and an edit each take the next number, so both follow the untouched tracks.
    pages = []
    after = 0
    for _ in range(3):
        page = app_client.get("/changes", params={"after_revision": after, "limit": 2}).json()
        titles = [c["track"] and c["track"]["metadata"]["title"] for c in page["changes"]]
        entries = [(c["type"], c["uuid_id"], c["revision"]) for c in page["changes"]]
        pages.append((entries, titles, page["nextCursor"], page["latestRevision"]))
        after = page["nextCursor"] or after

    start, latest = fourth.revision, edited["revision"]
    assert latest == start + 2
    assert pages == [
        (
            [("upsert", third.uuid_id, start - 1), ("upsert", fourth.uuid_id, start)],
            ["Creep", "Nude"],
            start,
            latest,
        ),
        (
            [("delete", gone.uuid_id, start + 1), ("upsert", first.uuid_id, latest)],
            [None, "Electioneering"],
            latest,
            latest,
        ),
        ([], [], None, latest),
    ]
    assert app_client.get("/tracks").status_code == 404
