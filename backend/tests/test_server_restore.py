"""How a device learns that the server was restored from a backup.

Each start of the server writes a new random mark into its database. An answer
about changes carries the newest one, and a device sends it back with the place
it has read up to. A copy of the database put back later does not hold the marks
of the runs after it.
"""

import json
import shutil
import uuid
from pathlib import Path
from typing import Any

import pytest

from tests.conftest import AppClient, OpenAppClient
from tests.rows import track_of

# The route, and the name of its parameter for the place read so far.
CATALOG = ("/changes", "after_revision")
HISTORY = ("/history/changes", "after")
STREAMS = pytest.mark.parametrize("stream", [CATALOG, HISTORY], ids=["library", "history"])


def _write(client: AppClient, stream: tuple[str, str], revision: int) -> None:
    """One change of ``stream``, which takes the number ``revision``."""
    with client.app.state.database._connection(commit=True) as conn:
        conn.execute("UPDATE revision_counter SET value = ?", (revision - 1,))
    if stream == CATALOG:
        track = track_of(f"/music/{revision}.flac", f"Track {revision}")
        assert client.app.state.admin_library.add_track(track)
        return
    event = {
        "event_uuid": str(uuid.uuid4()),
        "kind": "play",
        "entity_type": "track",
        "entity_ref": "t-1",
        "occurred_at": 1_800_000_000_000,
        "seconds_played": 30.0,
        "track_length": 200.0,
    }
    assert client.post("/history", content=json.dumps({"events": [event]})).status_code == 200


def _ask(
    client: AppClient, stream: tuple[str, str], after: int, mark: str | None = None
) -> dict[str, Any]:
    route, place = stream
    params = {place: after} | ({} if mark is None else {"start_mark": mark})
    response = client.get(route, params=params)
    assert response.status_code == 200, response.text
    return response.json()


def _revisions(page: dict[str, Any]) -> list[int]:
    return [entry["revision"] for entry in page["changes" if "changes" in page else "events"]]


def _copy_database(source: Path, target: Path) -> None:
    """Puts the database of a stopped server at ``source`` in the place of
    ``target``."""
    shutil.rmtree(target, ignore_errors=True)
    shutil.copytree(source, target)
    assert (target / "database.db").exists()


@STREAMS
def test_a_restored_server_says_so_however_much_it_has_written_since(
    open_app_client: OpenAppClient, tmp_path: Path, stream: tuple[str, str]
) -> None:
    data, backup = tmp_path / "data" / "database", tmp_path / "backup"
    with open_app_client() as client:
        _write(client, stream, 1000)
        early = _ask(client, stream, 0)["startMark"]
    _copy_database(data, backup)
    with open_app_client() as client:
        _write(client, stream, 1300)
        read = _ask(client, stream, 1000, early)
    assert _revisions(read) == [1300]
    _copy_database(backup, data)

    with open_app_client() as client:
        _write(client, stream, 1350)
        page = _ask(client, stream, 1300, read["startMark"])
        # A device that has read nothing since the copy was made goes on.
        behind = _ask(client, stream, 1000, early)

    assert (page["restored"], _revisions(page), page["nextCursor"]) == (True, [], None)
    assert page["latestRevision"] == 1350
    assert (behind["restored"], _revisions(behind)) == (False, [1350])


@STREAMS
def test_the_mark_of_an_earlier_run_is_still_known_after_three_restarts(
    open_app_client: OpenAppClient, stream: tuple[str, str]
) -> None:
    with open_app_client() as client:
        _write(client, stream, 1)
        marks = [_ask(client, stream, 0)["startMark"]]
    for revision in (2, 3, 4):
        with open_app_client() as client:
            _write(client, stream, revision)
            page = _ask(client, stream, revision - 1, marks[0])
        assert (page["restored"], _revisions(page)) == (False, [revision])
        marks.append(page["startMark"])

    assert len(set(marks)) == 4


@STREAMS
def test_a_question_without_a_mark_is_answered_with_the_one_of_this_run(
    app_client: AppClient, stream: tuple[str, str]
) -> None:
    _write(app_client, stream, 7)

    first = _ask(app_client, stream, 0)
    again = _ask(app_client, stream, 7, first["startMark"])

    assert (first["restored"], _revisions(first)) == (False, [7])
    assert (again["restored"], again["startMark"]) == (False, first["startMark"])
