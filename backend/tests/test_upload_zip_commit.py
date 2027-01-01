"""A ZIP parent is `expanded` and its children have independent review/import
statuses: a ZIP child that reached review_ready is committed through the same
route and the same commit worker as a single-file item, from its own staged
source inside its owner's folder."""

import uuid
from collections.abc import Iterator
from pathlib import Path

import pytest
from httpx import Response

from app.database.database import Database
from tests.conftest import AppClient
from tests.identity_worker_fixtures import sql
from tests.upload_commit_fixtures import make_commit_worker
from tests.upload_validation_fixtures import FakeProbe, item_row
from tests.upload_zip_fixtures import Entry, children_of, make_expander, stage_zip, zip_worker

A, B = bytes(range(40)), bytes(range(100, 130))


type _Env = tuple[AppClient, Database, Path, dict]


class _StubSource:
    """A stand-in for the registered ``upload_import`` source: records its refreshes."""

    def __init__(self) -> None:
        self.refreshes = 0

    def refresh(self) -> None:
        self.refreshes += 1


@pytest.fixture
def env(client: AppClient, tmp_path: Path) -> Iterator[_Env]:
    db = client.app.state.database
    root = client.app.state.upload_receipt.uploads_root
    root.mkdir(parents=True, exist_ok=True)
    client.app.state.upload_sources["upload_import"] = _StubSource()
    staged = stage_zip(
        db,
        root,
        tmp_path,
        [Entry("d/01.flac", A), Entry("d/02.flac", B)],
        owner_id=client.app.state.admin_user_id,
    )
    worker = zip_worker(
        db, root, tmp_path, expander=make_expander(db, root, tmp_path), probe=FakeProbe()
    )
    assert worker.process_one() == "expanded"
    while worker.process_one() != "idle":
        pass
    yield client, db, root, staged
    client.app.state.upload_sources.pop("upload_import", None)


def _commit(client: AppClient, item_uuid: object) -> Response:
    return client.post(
        f"/tracks/uploads/items/{item_uuid}/commit",
        json={
            "operation_uuid": str(uuid.uuid4()),
            "base_review_version": 0,
            "edits": {},
            "write_tags": False,
            "acknowledged_duplicates": {"library_tracks": [], "staged_items": []},
        },
    )


class _StubImporter:
    """A stand-in for a commit worker: records its wakes."""

    def __init__(self) -> None:
        self.wakes = 0

    def wake(self) -> None:
        self.wakes += 1


def test_a_review_ready_child_is_committed_like_a_single_file(
    env: _Env, monkeypatch: pytest.MonkeyPatch
) -> None:
    client, db, root, staged = env
    kids = children_of(db, staged)
    assert [k["state"] for k in kids] == ["review_ready", "review_ready"]
    child = kids[0]

    importer = _StubImporter()
    with monkeypatch.context() as m:
        m.setattr(client.app.state, "upload_commit_worker", [importer])
        response = _commit(client, child["item_uuid"])

    assert response.status_code == 202, response.text
    assert response.json()["state"] == "committing"
    assert client.app.state.upload_sources["upload_import"].refreshes == 1
    assert importer.wakes == 0  # waking the worker is the refreshed source's work
    [journal] = sql(
        db, "SELECT * FROM upload_commit_journal WHERE item_uuid = ?", (child["item_uuid"],)
    )
    assert journal["source_path"] == child["source_path"]
    assert journal["source_path"].startswith(
        str(root / str(staged["owner_id"]) / staged["batch_uuid"])
    )

    assert make_commit_worker(db, root.parent).process_one() == "prepared"
    [journal] = sql(
        db, "SELECT * FROM upload_commit_journal WHERE item_uuid = ?", (child["item_uuid"],)
    )
    assert journal["state"] == "prepared"
    work = journal["work_path"]
    assert work.startswith(
        str(root / str(staged["owner_id"]) / staged["batch_uuid"] / child["item_uuid"])
    )
    with open(work, "rb") as handle:
        assert handle.read() == A
    # The sibling and the parent are untouched.
    assert (
        item_row(db, {"owner_id": staged["owner_id"], "item_uuid": kids[1]["item_uuid"]})["state"]
        == "review_ready"
    )
    assert item_row(db, staged)["state"] == "expanded"


def test_an_expanded_parent_itself_is_not_committable(env: _Env) -> None:
    client, _, _, staged = env

    response = _commit(client, staged["item_uuid"])

    assert response.status_code == 409, response.text
    assert response.json()["detail"]["error"] == "upload_item_not_committable"
