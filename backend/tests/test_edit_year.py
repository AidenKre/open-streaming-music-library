"""A year typed alone is saved as a date of four digits, which reads back as that
year however often the edit is normalized."""

from pathlib import Path

import pytest

from app.database.tracks import normalize_edit_fields, year_from_date
from tests.batch_edit_rig import Rig
from tests.conftest import AppClient


@pytest.mark.parametrize(
    ("typed", "year", "date"),
    [(850, 850, "0850"), (999, 999, "0999"), (5, 5, "0005"), (0, None, None)],
)
def test_a_year_typed_on_one_track_is_still_that_year_after_the_save(
    app_client: AppClient, tmp_path: Path, typed: int, year: int | None, date: str | None
) -> None:
    rig = Rig(app_client, tmp_path)
    track = rig.add("Airbag", year=1997)
    body = {"base_revision": track.revision, "write_mode": "db_only", "year": typed}

    assert rig.client.patch(f"/tracks/{track.uuid_id}", json=body).status_code == 200

    saved = rig.track(track.uuid_id).metadata
    assert (saved.year, saved.date) == (year, date)


@pytest.mark.parametrize("typed", [0, 5, 850])
def test_normalizing_a_short_year_again_changes_nothing(typed: int) -> None:
    once = normalize_edit_fields({"year": typed})

    assert normalize_edit_fields(once) == once


def test_a_date_in_digits_the_app_does_not_read_has_no_year() -> None:
    full_width = "\uff12\uff10\uff12\uff11"

    assert year_from_date(full_width) is None
