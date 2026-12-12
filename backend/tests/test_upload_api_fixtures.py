"""The shared upload API setup of ``upload_test_fixtures.py``: the pinned
clock, the client and the helpers every upload API test file would otherwise
write again."""

import hashlib

from tests.conftest import AppClient
from tests.sqlite_helpers import sql_rows
from tests.upload_test_fixtures import (
    NOW,
    UploadApi,
    Wakes,
    second_user,
)

BATCH = "abcdef00-0000-4000-8000-000000000001"
ITEM = "abcdef00-0000-4000-8000-000000000002"


def _one_item_request() -> dict:
    return {
        "batch_uuid": BATCH,
        "items": [
            {
                "item_uuid": ITEM,
                "filename": "Track 1.flac",
                "byte_length": 10,
                "sha256": hashlib.sha256(b"1").hexdigest(),
            }
        ],
    }


def test_an_allocation_stores_the_pinned_time_and_the_api_names_that_clients_owner_and_root(
    client: AppClient,
) -> None:
    api = UploadApi(client)

    response = client.post("/tracks/uploads", json=_one_item_request())

    assert response.status_code == 201, response.text
    assert sql_rows(client, "SELECT owner_id, created_at, updated_at FROM upload_items") == [
        (api.admin, NOW, NOW)
    ]
    assert api.admin == client.app.state.admin_user_id
    assert api.root == client.app.state.upload_receipt.uploads_root
    assert api.root.is_dir()


def test_a_staged_item_is_the_admins_and_can_be_read_back(client: AppClient) -> None:
    api = UploadApi(client)

    staged = api.stage()

    assert api.get(staged)["item_uuid"] == staged["item_uuid"]
    assert sql_rows(
        client, "SELECT owner_id FROM upload_items WHERE item_uuid = ?", (staged["item_uuid"],)
    ) == [(api.admin,)]


def test_the_second_user_is_not_the_admin_and_holds_a_session_of_their_own(
    client: AppClient,
) -> None:
    sam, headers = second_user(client)

    assert sam != client.app.state.admin_user_id
    assert client.get("/tracks/uploads", headers=headers).status_code == 200


def test_each_wakes_counts_its_own_wake_ups() -> None:
    first, second = Wakes(), Wakes()

    first.wake()
    first.wake()
    second.wake()

    assert (first.count, second.count) == (2, 1)
