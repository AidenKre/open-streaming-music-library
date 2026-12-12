"""Catalog routes answer an integer SQLite cannot hold with 422, not a 500.

The change cursor and the cover id go straight into a query; a value above
SQLite's largest INTEGER is bad input, as it already is for the history route.
"""

from fastapi.testclient import TestClient

from tests.conftest import AppClient

LARGEST_INTEGER = 2**63 - 1


def _quiet(client: AppClient) -> TestClient:
    """The same started app, answering an unhandled error with a 500."""
    quiet = TestClient(client.app, raise_server_exceptions=False)
    quiet.headers.update({"Authorization": client.headers["Authorization"]})
    return quiet


def test_a_change_cursor_above_the_largest_integer_is_422(app_client: AppClient) -> None:
    response = _quiet(app_client).get("/changes", params={"after_revision": LARGEST_INTEGER + 1})

    assert response.status_code == 422, response.text


def test_the_largest_change_cursor_is_still_answered(app_client: AppClient) -> None:
    response = _quiet(app_client).get("/changes", params={"after_revision": LARGEST_INTEGER})

    assert response.status_code == 200, response.text


def test_a_cover_id_above_the_largest_integer_is_422(app_client: AppClient) -> None:
    response = _quiet(app_client).get(f"/cover_art/{LARGEST_INTEGER + 1}")

    assert response.status_code == 422, response.text


def test_a_negative_cover_id_is_still_not_found(app_client: AppClient) -> None:
    response = _quiet(app_client).get("/cover_art/-1")

    assert response.status_code == 404, response.text
