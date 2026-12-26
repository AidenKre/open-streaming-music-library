"""The lookup of many tracks at once, for a client that takes the server's version."""

from uuid import uuid4

from tests.conftest import AppClient
from tests.test_api import add_tracks_to_client

LOOKUP = "/tracks/lookup"


def test_a_lookup_answers_the_tracks_it_has_as_the_single_route_does(
    app_client: AppClient,
) -> None:
    first, second = add_tracks_to_client(app_client, 2)
    unknown = str(uuid4())

    r = app_client.post(LOOKUP, json={"uuid_ids": [second.uuid_id, unknown, first.uuid_id]})

    assert r.status_code == 200, r.text
    found = {track["uuid_id"]: track for track in r.json()["tracks"]}
    assert found == {
        uuid: app_client.get(f"/tracks/{uuid}").json() for uuid in (first.uuid_id, second.uuid_id)
    }


def test_a_lookup_takes_50_tracks_and_not_one_more(app_client: AppClient) -> None:
    listed = [str(uuid4()) for _ in range(51)]

    taken = app_client.post(LOOKUP, json={"uuid_ids": listed[:50]})
    refused = app_client.post(LOOKUP, json={"uuid_ids": listed})

    assert taken.json() == {"tracks": []}
    assert refused.status_code == 422
