"""DELETE cancels an unpublished item and repeated cancellation succeeds.
Cancelling a ZIP parent cancels only uncommitted children and reports the
imported children as retained. Only unpublished owned data is removed, an
imported track is retained, parent and child end in exact terminal outcomes,
repeat cancellation is safe, and temporary work is cleaned up."""

import sqlite3
import uuid
from collections.abc import Iterator
from contextlib import AbstractContextManager
from pathlib import Path
from typing import TypedDict, Unpack

import pytest
from httpx import Response

import app.database.core as database_core
from app.core.job_runtime import CancelTokens
from app.core.upload_states import CANCELLABLE
from app.library import Library
from app.services.upload_janitor import UploadJanitor
from app.services.upload_zip import reconcile_expanded_archives
from app.services.uploads import cancel
from tests.conftest import AppClient
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_worker_fixtures import make_db, sql
from tests.sqlite_helpers import sqlite_error
from tests.upload_test_fixtures import ApiClient, UploadApi, second_user
from tests.upload_validation_fixtures import item_row
from tests.upload_zip_fixtures import (
    CallbackFiles,
    Entry,
    children_of,
    files_under,
    make_expander,
    stage_zip,
    zip_worker,
)

NOW = 1_700_000_000
NAMES = ["a.flac", "b.flac", "c.flac", "d.flac"]


class _ConnectionOptions(TypedDict, total=False):
    commit: bool
    timeout: float
    immediate: bool


def entries(n: int = 4) -> list[Entry]:
    return [Entry(NAMES[i], bytes([i + 1]) * (20 + i)) for i in range(n)]


def all_rows(db: OwnedTestDatabase, owner: object) -> list[dict]:
    return sql(db, "SELECT * FROM upload_items WHERE owner_id = ? ORDER BY item_uuid", (owner,))


def rows_of(db: OwnedTestDatabase, uuids: list[str]) -> list[dict]:
    marks = ",".join("?" * len(uuids))
    return sql(
        db, f"SELECT * FROM storage_reservations WHERE subject_ref IN ({marks})", tuple(uuids)
    )


# ── worker level ────────────────────────────────────────────────────────────


@pytest.fixture
def plain(tmp_path: Path) -> tuple[OwnedTestDatabase, Path]:
    db = make_db(tmp_path)
    root = tmp_path / "music" / ".uploads"
    root.mkdir(parents=True)
    return db, root


def test_cancel_during_expansion(plain: tuple[OwnedTestDatabase, Path], tmp_path: Path) -> None:
    db, root = plain
    staged = stage_zip(db, root, tmp_path, entries(3))
    tokens, seam = CancelTokens(), CallbackFiles()
    worker = zip_worker(
        db, root, tmp_path, tokens=tokens, expander=make_expander(db, root, tmp_path, files=seam)
    )
    seam.callback = lambda: cancel(
        Library(db, staged["owner_id"]),
        staged["item_uuid"],
        now=NOW,
        tokens=tokens,
        uploads_root=root,
    )
    assert worker.process_one() == "cancelled"
    assert item_row(db, staged)["state"] == "cancelled"
    kids = children_of(db, staged)
    assert kids and all(k["state"] == "cancelled" and k["source_path"] is None for k in kids)
    assert files_under(root) == set()
    ids = [staged["item_uuid"]] + [k["item_uuid"] for k in kids]
    assert rows_of(db, ids) == []
    assert sql(db, "SELECT * FROM storage_reservations WHERE purpose = 'upload_expand'") == []


def test_cancel_after_a_stop_before_any_restart(
    plain: tuple[OwnedTestDatabase, Path], tmp_path: Path
) -> None:
    db, root = plain
    staged = stage_zip(db, root, tmp_path, entries(3))
    seam = CallbackFiles()
    worker = zip_worker(db, root, tmp_path, expander=make_expander(db, root, tmp_path, files=seam))
    seam.callback = worker.request_stop
    assert worker.process_one() == "interrupted"
    assert len(files_under(root)) >= 2  # the archive and the first staged member
    out = cancel(Library(db, staged["owner_id"]), staged["item_uuid"], now=NOW, uploads_root=root)
    assert out.state == "cancelled"
    assert item_row(db, staged)["state"] == "cancelled"
    assert all(k["state"] == "cancelled" for k in children_of(db, staged))
    assert children_of(db, staged)
    reconcile_expanded_archives(db, root)  # the next start removes the unpublished children's files
    assert files_under(root) == set()


def test_a_cancel_cut_short_between_chunks_is_finished_by_the_next_janitor_pass(
    plain: tuple[OwnedTestDatabase, Path], tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, root = plain
    staged = stage_zip(db, root, tmp_path, entries(2))
    zip_worker(db, root, tmp_path).process_one()
    sql(
        db,
        "UPDATE upload_items SET state = 'validating' WHERE item_uuid = ?",
        (staged["item_uuid"],),
    )
    kids = sorted(children_of(db, staged), key=lambda k: k["item_uuid"])
    assert [k["state"] for k in kids] == ["validating", "validating"]
    assert all(k["source_path"] for k in kids)
    last = kids[1]
    monkeypatch.setattr(database_core, "ROWS_PER_TRANSACTION", 1)
    real, writes = db._connection, []

    def connection(**kw: Unpack[_ConnectionOptions]) -> AbstractContextManager[sqlite3.Connection]:
        if kw.get("immediate"):
            writes.append(kw)
            if len(writes) == 2:
                raise sqlite_error("database is locked")
        return real(**kw)

    with monkeypatch.context() as m:
        m.setattr(db, "_connection", connection)
        with pytest.raises(sqlite3.OperationalError):
            db.cancel_upload_item(
                staged["item_uuid"],
                owner_id=staged["owner_id"],
                from_states=sorted(CANCELLABLE),
                now=NOW,
            )
    assert item_row(db, staged)["state"] == "cancelled"
    assert item_row(db, last)["state"] == "validating"

    UploadJanitor(
        db, uploads_root=root, music_library_dir=root.parent, cover_art=None, clock=lambda: NOW + 60
    ).run_once()

    row = item_row(db, last)
    assert (row["state"], row["source_path"]) == ("cancelled", None)
    assert not Path(last["source_path"]).exists()
    assert rows_of(db, [last["item_uuid"]]) == []


def test_a_cancel_of_an_expanded_archive_cut_short_between_chunks_is_finished_by_the_janitor(
    plain: tuple[OwnedTestDatabase, Path], tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, root = plain
    staged = stage_zip(db, root, tmp_path, entries(2))
    zip_worker(db, root, tmp_path).process_one()
    assert item_row(db, staged)["state"] == "expanded"
    kids = sorted(children_of(db, staged), key=lambda k: k["item_uuid"])
    assert [k["state"] for k in kids] == ["validating", "validating"]
    assert all(k["source_path"] for k in kids)
    last = kids[1]
    monkeypatch.setattr(database_core, "ROWS_PER_TRANSACTION", 1)
    real, writes = db._connection, []

    def connection(**kw: Unpack[_ConnectionOptions]) -> AbstractContextManager[sqlite3.Connection]:
        if kw.get("immediate"):
            writes.append(kw)
            if len(writes) == 2:
                raise sqlite_error("database is locked")
        return real(**kw)

    with monkeypatch.context() as m:
        m.setattr(db, "_connection", connection)
        with pytest.raises(sqlite3.OperationalError):
            db.cancel_upload_item(
                staged["item_uuid"],
                owner_id=staged["owner_id"],
                from_states=sorted(CANCELLABLE),
                now=NOW,
            )
    parent = item_row(db, staged)
    assert (parent["state"], parent["cancel_requested"]) == ("expanded", 1)
    assert item_row(db, last)["state"] == "validating"
    assert db.claim_upload_validation(boot_id="other", level=None) is None

    UploadJanitor(
        db, uploads_root=root, music_library_dir=root.parent, cover_art=None, clock=lambda: NOW + 60
    ).run_once()

    row = item_row(db, last)
    assert (row["state"], row["source_path"]) == ("cancelled", None)
    assert not Path(last["source_path"]).exists()


def janitor(db: OwnedTestDatabase, root: Path, now: int = NOW + 60) -> UploadJanitor:
    return UploadJanitor(
        db, uploads_root=root, music_library_dir=root.parent, cover_art=None, clock=lambda: now
    )


def cancelled_archive(db: OwnedTestDatabase, root: Path, tmp_path: Path, n: int = 1) -> dict:
    """An expanded archive whose parent is cancelled while its children are left behind."""
    staged = stage_zip(db, root, tmp_path, entries(n))
    zip_worker(db, root, tmp_path).process_one()
    sql(
        db,
        "UPDATE upload_items SET state = 'cancelled' WHERE item_uuid = ?",
        (staged["item_uuid"],),
    )
    return staged


def test_the_search_for_left_over_children_takes_no_write_lock_when_there_are_none(
    plain: tuple[OwnedTestDatabase, Path], tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, root = plain
    staged = stage_zip(db, root, tmp_path, entries(1))
    assert item_row(db, staged)["state"] == "validating"
    real, writes = db._connection, []

    def connection(**kw: Unpack[_ConnectionOptions]) -> AbstractContextManager[sqlite3.Connection]:
        if kw.get("immediate"):
            writes.append(kw)
        return real(**kw)

    monkeypatch.setattr(db, "_connection", connection)
    janitor(db, root)._cancel_orphaned_children(NOW)
    assert writes == []


def test_one_failing_chunk_of_left_over_children_does_not_stop_the_others(
    plain: tuple[OwnedTestDatabase, Path],
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
) -> None:
    db, root = plain
    parents = sorted(
        (cancelled_archive(db, root, tmp_path) for _ in range(2)),
        key=lambda s: (s["owner_id"], s["batch_uuid"], s["item_uuid"]),
    )
    kids = [children_of(db, p) for p in parents]
    assert [[k["state"] for k in ks] for ks in kids] == [["validating"], ["validating"]]
    assert all(
        Path(ks[0]["source_path"]).exists() and rows_of(db, [ks[0]["item_uuid"]]) for ks in kids
    )
    failed, done = kids[0][0], kids[1][0]
    real, writes = db._connection, []

    def connection(**kw: Unpack[_ConnectionOptions]) -> AbstractContextManager[sqlite3.Connection]:
        if kw.get("immediate"):
            writes.append(kw)
            if len(writes) == 1:
                raise sqlite_error("database is locked")
        return real(**kw)

    monkeypatch.setattr(db, "_connection", connection)
    with caplog.at_level("WARNING", logger="app.services.upload_janitor"):
        janitor(db, root).run_once()

    row = item_row(db, done)
    assert (row["state"], row["source_path"]) == ("cancelled", None)
    assert not Path(done["source_path"]).exists()
    assert item_row(db, failed)["state"] == "validating"
    assert "upload janitor row failed: OperationalError" in caplog.messages


def test_a_left_over_child_is_cancelled_before_the_expiry_would_end_it(
    plain: tuple[OwnedTestDatabase, Path], tmp_path: Path
) -> None:
    db, root = plain
    staged = cancelled_archive(db, root, tmp_path)
    (kid,) = children_of(db, staged)
    sql(
        db,
        "UPDATE upload_items SET state = 'review_ready', progress_at = ? WHERE item_uuid = ?",
        (NOW - 8 * 86_400, kid["item_uuid"]),
    )

    janitor(db, root, now=NOW).run_once()

    assert item_row(db, kid)["state"] == "cancelled"


# ── API level, real expansion ───────────────────────────────────────────────


class Env(UploadApi):
    def __init__(self, client: ApiClient, tmp_path: Path) -> None:
        super().__init__(client)
        self.tmp = tmp_path
        self.owner = self.admin
        self.staged = stage_zip(self.db, self.root, tmp_path, entries(4), owner_id=self.owner)
        zip_worker(self.db, self.root, tmp_path).process_one()
        self.kids = {k["member_order_key"]: k for k in children_of(self.db, self.staged)}
        assert len(self.kids) == 4
        self.parent = self.staged["item_uuid"]

    def delete(self, uid: str, headers: dict[str, str] | None = None) -> Response:
        return self.client.delete(f"/tracks/uploads/items/{uid}", headers=headers)

    def set_state(self, name: str, state: str, **cols: object) -> None:
        sets = ", ".join(f"{k} = ?" for k in {"state": 0, **cols})
        sql(
            self.db,
            f"UPDATE upload_items SET {sets} WHERE item_uuid = ?",
            (state, *cols.values(), self.kids[name]["item_uuid"]),
        )

    def source(self, name: str) -> Path:
        return Path(self.kids[name]["source_path"])

    def row(self, name: str) -> dict:
        return item_row(
            self.db, {"owner_id": self.owner, "item_uuid": self.kids[name]["item_uuid"]}
        )


@pytest.fixture
def env(client: AppClient, tmp_path: Path) -> Iterator[Env]:
    yield Env(client, tmp_path)


def mixed(env: Env) -> None:
    env.set_state("a.flac", "review_ready", kind="audio")
    # b.flac stays validating (published, with its source)
    env.set_state(
        "c.flac", "imported", kind="audio", result_track_uuid=str(uuid.uuid4()), result_revision=1
    )
    env.set_state("d.flac", "committing", kind="audio")


def test_cancelling_an_expanded_parent_cancels_only_uncommitted_children(env: Env) -> None:
    mixed(env)
    before = {n: env.row(n) for n in env.kids}
    response = env.delete(env.parent)
    assert response.status_code == 200, response.text
    assert (response.json()["item_uuid"], response.json()["state"]) == (env.parent, "expanded")
    for name in ("a.flac", "b.flac"):
        row = env.row(name)
        # The janitor gives the source back, not the request.
        assert row["state"] == "cancelled" and row["source_path"] == str(env.source(name))
        assert env.source(name).exists()
        assert len(rows_of(env.db, [row["item_uuid"]])) == 1
    for name in ("c.flac", "d.flac"):
        assert env.row(name) == before[name]
        assert env.source(name).exists()
    assert env.row("b.flac")["cancel_requested"] == 1
    after = all_rows(env.db, env.owner)
    files = files_under(env.root)
    again = env.delete(env.parent)
    assert again.status_code == 200 and again.json()["state"] == "expanded"
    assert all_rows(env.db, env.owner) == after and files_under(env.root) == files


def test_cancelling_one_child_leaves_parent_and_siblings(env: Env) -> None:
    parent_before = item_row(env.db, env.staged)
    siblings = {n: env.row(n) for n in env.kids if n != "a.flac"}
    response = env.delete(env.kids["a.flac"]["item_uuid"])
    assert response.status_code == 200, response.text
    assert env.row("a.flac")["state"] == "cancelled"
    assert item_row(env.db, env.staged) == parent_before
    for name, row in siblings.items():
        assert env.row(name) == row and env.source(name).exists()


def test_another_users_delete_of_my_parent_is_not_found(env: Env) -> None:
    mixed(env)
    _, headers = second_user(env.client)
    before, files = all_rows(env.db, env.owner), files_under(env.root)
    response = env.delete(env.parent, headers=headers)
    assert response.status_code == 404
    assert response.json()["detail"]["error"] == "upload_item_not_found"
    assert all_rows(env.db, env.owner) == before and files_under(env.root) == files
