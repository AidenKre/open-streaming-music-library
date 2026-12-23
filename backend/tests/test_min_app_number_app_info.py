"""``/app/info`` states the lowest app number the server works with."""

from app.version import MIN_APP_NUMBER
from tests.conftest import OpenAppClient


def test_app_info_states_the_minimum_app_number_beside_the_instance_id(
    open_app_client: OpenAppClient,
) -> None:
    with open_app_client() as client:
        info = client.get("/app/info").json()
    assert set(info["server"]) == {"instance_id", "min_app_number"}
    assert info["server"]["min_app_number"] == MIN_APP_NUMBER == 1
    assert set(info) == {
        "entities",
        "conversion",
        "server",
        "history",
        "auth",
        "uploads",
        "library_tools",
        "integrations",
    }
