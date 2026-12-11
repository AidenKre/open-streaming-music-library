"""Cancelling an unpublished item succeeds, repeatedly, and never deletes a
published track: a ``duplicate_conflict`` item becomes cancellable (source
released, journal untouched); ``committing``, ``imported`` and ``duplicate``
answer 409 ``upload_item_not_cancellable`` and change nothing."""

import pytest
from fastapi.testclient import TestClient
from httpx import Response

from tests.identity_worker_fixtures import add_track, sql
from tests.upload_commit_fixtures import accept, ready_item, reservations
from tests.upload_test_fixtures import UploadApi


class Env(UploadApi):
    def accepted(
        self,
        journal_state: str = "committing",
        item_state: object | None = None,
        **item_columns: object,
    ) -> dict:
        """A ready item with an accepted commit, its journal and item put in the given states."""
        staged = ready_item(self.db, self.root, owner_id=self.admin)
        commit = accept(self.db, staged)
        sql(
            self.db,
            "UPDATE upload_commit_journal SET state = ? WHERE operation_uuid = ?",
            (journal_state, commit["op"]),
        )
        if item_state:
            names = ["state", *item_columns]
            sql(
                self.db,
                "UPDATE upload_items SET "
                + ", ".join(f"{n} = ?" for n in names)
                + " WHERE item_uuid = ?",
                (item_state, *item_columns.values(), commit["item_uuid"]),
            )
        return commit

    def delete(self, commit: dict) -> Response:
        return self.client.delete(f"/tracks/uploads/items/{commit['item_uuid']}")

    def snapshot(self, commit: dict) -> dict[str, list[dict]]:
        return {
            "item": sql(
                self.db, "SELECT * FROM upload_items WHERE item_uuid = ?", (commit["item_uuid"],)
            ),
            "journal": sql(
                self.db,
                "SELECT * FROM upload_commit_journal WHERE operation_uuid = ?",
                (commit["op"],),
            ),
            "reservations": reservations(self.db, self.admin),
            "tracks": sql(self.db, "SELECT * FROM tracks ORDER BY id"),
        }

    def upload_source_rows(self, commit: dict) -> list[dict]:
        return [
            r
            for r in reservations(self.db, self.admin)
            if r["purpose"] == "upload_source" and r["subject_ref"] == commit["item_uuid"]
        ]


@pytest.fixture
def env(client: TestClient) -> Env:
    return Env(client)


def _error(response: Response) -> object:
    return response.json()["detail"]["error"]


def test_a_duplicate_conflict_item_can_be_cancelled_and_gives_back_its_source(env: Env) -> None:
    commit = env.accepted("duplicate_conflict", "duplicate_conflict")
    journal_before = env.snapshot(commit)["journal"]
    assert commit["source"].exists() and len(env.upload_source_rows(commit)) == 1

    r = env.delete(commit)

    assert r.status_code == 200, r.text
    assert r.json()["state"] == "cancelled"
    assert not commit["source"].exists()
    assert env.upload_source_rows(commit) == []
    assert env.snapshot(commit)["journal"] == journal_before


def test_repeating_the_cancel_of_a_cancelled_conflict_succeeds(env: Env) -> None:
    commit = env.accepted("duplicate_conflict", "duplicate_conflict")
    assert env.delete(commit).status_code == 200

    r = env.delete(commit)

    assert r.status_code == 200, r.text
    assert r.json()["state"] == "cancelled"


@pytest.mark.parametrize("journal_state", ["committing", "prepared", "moved"])
def test_an_item_with_an_active_commit_is_never_cancelled(env: Env, journal_state: str) -> None:
    commit = env.accepted(journal_state)
    before = env.snapshot(commit)

    r = env.delete(commit)

    assert (r.status_code, _error(r)) == (409, "upload_item_not_cancellable"), r.text
    assert r.json()["detail"]["state"] == "committing"
    assert env.snapshot(commit) == before
    assert commit["source"].exists()


def test_an_imported_item_is_not_cancelled_and_its_track_survives(env: Env) -> None:
    master = env.root.parent / "master.flac"
    master.write_bytes(b"the published master")
    track = add_track(env.db, master, owner_id=env.admin)
    commit = env.accepted("imported", "imported", result_track_uuid=track, result_revision=3)
    before = env.snapshot(commit)

    r = env.delete(commit)

    assert (r.status_code, _error(r)) == (409, "upload_item_not_cancellable"), r.text
    assert r.json()["detail"]["state"] == "imported"
    assert env.snapshot(commit) == before
    assert master.read_bytes() == b"the published master"


def test_a_duplicate_item_is_not_cancelled(env: Env) -> None:
    track = add_track(env.db, env.root.parent / "other.flac", owner_id=env.admin)
    commit = env.accepted("failed", "duplicate", result_track_uuid=track, duplicate_kind="exact")
    before = env.snapshot(commit)

    r = env.delete(commit)

    assert (r.status_code, _error(r)) == (409, "upload_item_not_cancellable"), r.text
    assert r.json()["detail"]["state"] == "duplicate"
    assert env.snapshot(commit) == before
