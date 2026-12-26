"""An album is taken by its name without the white space around it: when a track is
added, imported or edited."""

from pathlib import Path

import pytest

from tests.batch_edit_rig import Rig
from tests.conftest import AppClient
from tests.owned_database import OwnedTestDatabase
from tests.upload_commit_fixtures import accept, make_commit_worker, ready_item
from tests.upload_publish_fixtures import make_publisher, meta_row
from tests.upload_validation_fixtures import FakeProbe, detected


@pytest.fixture
def rig(app_client: AppClient, tmp_path: Path) -> Rig:
    return Rig(app_client, tmp_path)


def _albums(rig: Rig) -> list[tuple[str | None, int]]:
    """The name of every album, with its number of tracks."""
    return rig.sql(
        "SELECT a.name, COUNT(m.track_id) FROM albums a "
        "LEFT JOIN trackmetadata m ON m.album_id = a.id GROUP BY a.id ORDER BY a.name"
    )


@pytest.mark.parametrize("tags", [("Album", "Album "), ("\tAlbum ", "Album")])
def test_tracks_whose_album_tags_differ_by_white_space_are_on_one_album(
    rig: Rig, tags: tuple[str, str]
) -> None:
    first, second = (rig.add(f"Track {i}", album=tag) for i, tag in enumerate(tags))
    rig.add("Other", album="Al bum")

    assert first.metadata.album_id == second.metadata.album_id
    assert _albums(rig) == [("Al bum", 1), ("Album", 2)]
    # The track keeps its own tag.
    assert (first.metadata.album, second.metadata.album) == tags


def test_an_edit_that_adds_white_space_to_the_album_name_leaves_the_track_on_the_album(
    rig: Rig,
) -> None:
    edited, other = rig.add("Airbag", album="Album"), rig.add("Lucky", album="Album ")

    response = rig.client.patch(
        f"/tracks/{edited.uuid_id}",
        json={"base_revision": edited.revision, "write_mode": "db_only", "album": " Album "},
    )

    assert response.status_code == 200, response.text
    album_ids = [rig.track(t.uuid_id).metadata.album_id for t in (edited, other)]
    assert album_ids == [edited.metadata.album_id] * 2
    assert _albums(rig) == [("Album", 2)]


def test_an_album_renamed_as_a_whole_gets_the_name_without_white_space(rig: Rig) -> None:
    tracks = [rig.add("Airbag", album="Album"), rig.add("Lucky", album="Album")]

    response = rig.post(rig.body(tracks, album=" New "))

    assert response.status_code == 200, response.text
    assert [album["new_name"] for album in response.json()["renamed_albums"]] == ["New"]
    assert _albums(rig) == [("New", 2)]


def test_imported_files_whose_album_tags_differ_by_white_space_are_on_one_album(
    db: OwnedTestDatabase, music: Path
) -> None:
    album_ids = []
    for title, album in (("Airbag", "Album"), ("Lucky", "Album ")):
        probed = detected(title=title)
        probed["tags"]["album"] = album
        staged = ready_item(db, music / ".uploads", meta=probed, content=title.encode())
        commit = accept(db, staged)
        worker = make_commit_worker(
            db, music, probe=FakeProbe(probed), after_prepared=make_publisher(db, music)
        )
        assert worker.process_one() == "imported"
        album_ids.append(meta_row(db, commit["track"])["album_id"])

    assert album_ids[0] == album_ids[1]
