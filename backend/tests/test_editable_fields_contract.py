"""The tag fields that ``GET /app/info`` lists. The app has a list of its own for a
start without the server, and its tests read the same file.
"""

import json
from pathlib import Path

from tests.conftest import AppClient

_LISTED = Path(__file__).parent / "contracts" / "editable_fields.json"


def test_the_server_lists_the_fields_that_the_app_has_built_in(app_client: AppClient) -> None:
    fields = app_client.get("/app/info").json()["entities"]["track"]["fields"]

    listed = [{name: field[name] for name in ("key", "label", "valueType")} for field in fields]
    assert listed == json.loads(_LISTED.read_text(encoding="utf-8"))
