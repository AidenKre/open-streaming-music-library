"""Stored detected metadata that is valid JSON but not an object."""

import pytest

from tests.conftest import AppClient
from tests.sqlite_helpers import sql_exec
from tests.test_uploads_api import allocate, batch, item, uid


@pytest.mark.parametrize("stored", ["[]", "5"])
def test_stored_detected_metadata_that_is_not_an_object_reads_as_none(
    client: AppClient, stored: str
) -> None:
    allocate(client, batch([item(1)]))
    sql_exec(
        client,
        "UPDATE upload_items SET detected_metadata = ? WHERE item_uuid = ?",
        (stored, uid(1)),
    )

    response = client.get(f"/tracks/uploads/{uid(0, space=2)}/items")

    assert response.status_code == 200, response.text
    [row] = response.json()["items"]
    assert row["detected_metadata"] is None
