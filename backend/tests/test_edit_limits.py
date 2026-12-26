"""An edit holds no more than a tag read from a file may: a longer text or a number
outside the range is refused as not valid and changes nothing."""

from pathlib import Path

import pytest

from tests.batch_edit_rig import Rig
from tests.conftest import AppClient

LARGEST = 2_147_483_647


@pytest.fixture
def rig(app_client: AppClient, tmp_path: Path) -> Rig:
    return Rig(app_client, tmp_path)


def _patch(rig: Rig, uuid_id: str, revision: int, **fields: object) -> int:
    body = {"base_revision": revision, "write_mode": "db_only", **fields}
    return rig.client.patch(f"/tracks/{uuid_id}", json=body).status_code


@pytest.mark.parametrize("field", ["track_number", "disc_number"])
def test_a_number_above_the_range_is_refused_and_the_largest_one_is_saved(
    rig: Rig, field: str
) -> None:
    track = rig.add("Airbag")
    before = rig.snapshot()

    for refused in (LARGEST + 1, 99999999999999999999, -1):
        assert _patch(rig, track.uuid_id, track.revision, **{field: refused}) == 422
    assert rig.snapshot() == before

    assert _patch(rig, track.uuid_id, track.revision, **{field: LARGEST}) == 200
    assert getattr(rig.track(track.uuid_id).metadata, field) == LARGEST


@pytest.mark.parametrize("field", ["title", "artist", "album", "album_artist", "date", "genre"])
def test_a_text_of_1001_characters_is_refused_and_one_of_1000_is_saved(
    rig: Rig, field: str
) -> None:
    track = rig.add("Airbag")
    before = rig.snapshot()

    assert _patch(rig, track.uuid_id, track.revision, **{field: "x" * 1001}) == 422
    assert rig.snapshot() == before

    assert _patch(rig, track.uuid_id, track.revision, **{field: "x" * 1000}) == 200
    assert getattr(rig.track(track.uuid_id).metadata, field) == "x" * 1000


def test_an_artists_new_name_is_measured_as_it_is_saved(rig: Rig) -> None:
    track = rig.add("Airbag")
    before = rig.snapshot()

    assert rig.post(rig.rename([track], "x" * 1001)).status_code == 422
    assert rig.snapshot() == before

    # Two characters each as sent, one each as saved; the spaces are not saved.
    assert rig.post(rig.rename([track], "  " + "e\u0301" * 1000 + " ")).status_code == 200
    assert rig.track(track.uuid_id).metadata.artist == "\u00e9" * 1000
