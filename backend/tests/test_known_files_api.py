"""``POST /tracks/uploads/known-files``: which of up to 500 files the server already
knows, within the caller's own rows."""

import json
from pathlib import Path

import httpx
import pytest

from app.database.database import Database
from tests.conftest import AppClient
from tests.identity_worker_fixtures import add_track, sql
from tests.owned_database import add_test_user

URL = "/tracks/uploads/known-files"
SHA_A, SHA_B, SHA_C = "a" * 64, "b" * 64, "c" * 64
ANSWER_KEYS = Path(__file__).parent / "contracts" / "answer_keys.json"


def _entry(sha: str = SHA_A, length: int = 10) -> dict[str, object]:
    return {"sha256": sha, "byte_length": length}


def _remember(db: Database, owner_id: int, sha: str, length: int, track_uuid: str) -> None:
    sql(
        db,
        "INSERT INTO uploaded_files (owner_id, sha256, byte_length, track_uuid, recorded_at)"
        " VALUES (?, ?, ?, ?, 1)",
        (owner_id, sha, length, track_uuid),
    )


def _post(client: AppClient, files: list[dict[str, object]]) -> httpx.Response:
    return client.post(URL, json={"files": files})


def test_unknown_pairs_are_left_out(app_client: AppClient) -> None:
    response = _post(app_client, [_entry(SHA_A, 10), _entry(SHA_B, 20)])

    assert response.status_code == 200
    assert response.json() == {"known": []}


def test_a_remembered_file_answers_in_library_with_its_track(
    app_client: AppClient, tmp_path: Path
) -> None:
    db = app_client.app.state.database
    track = add_track(db, tmp_path / "t.flac", owner_id=app_client.app.state.admin_user_id)
    _remember(db, app_client.app.state.admin_user_id, SHA_A, 10, track)

    response = _post(app_client, [_entry(SHA_A, 10), _entry(SHA_B, 20)])

    assert response.status_code == 200
    assert response.json() == {
        "known": [
            {
                "sha256": SHA_A,
                "byte_length": 10,
                "status": "in_library",
                "track_uuid": track,
                "item_uuid": None,
                "state": None,
                "error_code": None,
            }
        ]
    }


def test_another_users_file_answers_unknown(app_client: AppClient, tmp_path: Path) -> None:
    db = app_client.app.state.database
    other = add_test_user(db, "other")
    track = add_track(db, tmp_path / "o.flac", owner_id=other)
    _remember(db, other, SHA_A, 10, track)

    assert _post(app_client, [_entry(SHA_A, 10)]).json() == {"known": []}


def test_the_answers_keys_equal_the_key_file(app_client: AppClient, tmp_path: Path) -> None:
    db = app_client.app.state.database
    track = add_track(db, tmp_path / "t.flac", owner_id=app_client.app.state.admin_user_id)
    _remember(db, app_client.app.state.admin_user_id, SHA_A, 10, track)
    keys = json.loads(ANSWER_KEYS.read_text(encoding="utf-8"))

    body = _post(app_client, [_entry(SHA_A, 10)]).json()

    assert sorted(body) == keys["KnownFilesOut"]
    assert sorted(body["known"][0]) == keys["KnownFileOut"]


def test_500_entries_answer_200_and_501_answer_422(app_client: AppClient) -> None:
    entries = [_entry(f"{n:064x}", n + 1) for n in range(501)]

    assert _post(app_client, entries[:500]).status_code == 200
    assert _post(app_client, entries).status_code == 422


@pytest.mark.parametrize(
    "entry",
    [
        {"sha256": "a" * 63, "byte_length": 10},
        {"sha256": "a" * 65, "byte_length": 10},
        {"sha256": "g" * 64, "byte_length": 10},
        {"sha256": SHA_A, "byte_length": 0},
        {"sha256": SHA_A, "byte_length": -1},
        {"sha256": SHA_A, "byte_length": 2**63},
        {"sha256": SHA_A, "byte_length": 2**70},
        {"sha256": SHA_A, "byte_length": 10, "extra": 1},
        {"sha256": SHA_A},
    ],
)
def test_a_malformed_entry_answers_422(app_client: AppClient, entry: dict[str, object]) -> None:
    response = _post(app_client, [entry])

    assert response.status_code == 422
    assert isinstance(response.json()["detail"], list)


def test_an_upper_case_digest_finds_the_file_the_lower_case_one_names(
    app_client: AppClient, tmp_path: Path
) -> None:
    db = app_client.app.state.database
    track = add_track(db, tmp_path / "t.flac", owner_id=app_client.app.state.admin_user_id)
    _remember(db, app_client.app.state.admin_user_id, SHA_A, 10, track)

    response = _post(app_client, [_entry(SHA_A.upper(), 10)])

    assert response.status_code == 200
    assert response.json() == {
        "known": [
            {
                "sha256": SHA_A,
                "byte_length": 10,
                "status": "in_library",
                "track_uuid": track,
                "item_uuid": None,
                "state": None,
                "error_code": None,
            }
        ]
    }


def test_an_unknown_top_level_key_answers_422(app_client: AppClient) -> None:
    assert app_client.post(URL, json={"files": [], "other": 1}).status_code == 422


def test_a_body_over_256_kib_is_refused_by_the_body_bound(app_client: AppClient) -> None:
    response = app_client.post(
        URL, content=b" " * (256 * 1024 + 1), headers={"Content-Type": "application/json"}
    )

    assert response.status_code == 413
