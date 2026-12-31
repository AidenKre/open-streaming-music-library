"""Nested archives are rejected explicitly; children are ordinary audio items
once expanded but cannot be re-sent: a ZIP-shaped child fails as nested, a
child never receives content, and a child without its source is not
retryable."""

import sqlite3
from collections.abc import Callable, Iterator
from pathlib import Path
from typing import TYPE_CHECKING, Literal, NoReturn

import pytest

import app.database.core as database_core
from tests.conftest import AppClient
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_worker_fixtures import make_db, sql
from tests.sqlite_helpers import sqlite_error
from tests.upload_commit_fixtures import import_without_review
from tests.upload_publish_fixtures import library_copy
from tests.upload_stream import put
from tests.upload_test_fixtures import UploadApi, Wakes
from tests.upload_validation_fixtures import FakeProbe, item_row, new_uuid, source_rows, stage_item
from tests.upload_zip_fixtures import (
    CallbackFiles,
    Entry,
    build_zip,
    children_of,
    files_under,
    make_expander,
    make_ledger,
    stage_zip,
    zip_worker,
)

if TYPE_CHECKING:
    from app.services.upload_zip import _KeptKey

NOW = 1_700_000_000


def test_a_zip_shaped_child_fails_as_nested_and_its_sibling_is_unaffected(tmp_path: Path) -> None:
    db = make_db(tmp_path)
    root = tmp_path / "music" / ".uploads"
    root.mkdir(parents=True)
    inner = build_zip(tmp_path / "inner.zip", [Entry("x.flac", b"x" * 10)]).read_bytes()
    staged = stage_zip(
        db, root, tmp_path, [Entry("inner.flac", inner), Entry("ok.flac", bytes(range(50)))]
    )
    worker = zip_worker(db, root, tmp_path, probe=FakeProbe())
    assert worker.process_one() == "expanded"
    kids = {c["member_order_key"]: c for c in children_of(db, staged)}
    assert set(kids) == {"inner.flac", "ok.flac"}
    worker.process_one()
    worker.process_one()
    bad = item_row(
        db, {"owner_id": staged["owner_id"], "item_uuid": kids["inner.flac"]["item_uuid"]}
    )
    good = item_row(db, {"owner_id": staged["owner_id"], "item_uuid": kids["ok.flac"]["item_uuid"]})
    assert (bad["state"], bad["error_code"], bad["error_retryable"]) == (
        "failed",
        "upload_archive_nested",
        0,
    )
    assert bad["source_path"] is None and not Path(kids["inner.flac"]["source_path"]).exists()
    assert source_rows(db, {"owner_id": staged["owner_id"], "item_uuid": bad["item_uuid"]}) == []
    assert (good["state"], good["kind"]) == ("review_ready", "audio")
    assert item_row(db, staged)["state"] == "expanded"
    child_ids = tuple(c["item_uuid"] for c in kids.values())
    marks = ",".join("?" * len(child_ids))
    assert (
        sql(db, f"SELECT * FROM upload_items WHERE parent_item_uuid IN ({marks})", child_ids) == []
    )
    assert files_under(root) == {Path(kids["ok.flac"]["source_path"])}


@pytest.mark.parametrize("flag", [0, 1])
def test_a_zip_s_children_carry_the_flag_of_the_archive(tmp_path: Path, flag: int) -> None:
    db = make_db(tmp_path)
    root = tmp_path / "music" / ".uploads"
    root.mkdir(parents=True)
    staged = stage_zip(
        db, root, tmp_path, [Entry("a.flac", bytes(range(40))), Entry("b.flac", bytes(range(50)))]
    )
    sql(
        db,
        "UPDATE upload_items SET auto_import = ? WHERE owner_id = ? AND item_uuid = ?",
        (flag, staged["owner_id"], staged["item_uuid"]),
    )
    worker = zip_worker(db, root, tmp_path, probe=FakeProbe())

    assert worker.process_one() == "expanded"

    kids = children_of(db, staged)
    assert len(kids) == 2
    assert [kid["auto_import"] for kid in kids] == [flag, flag]


@pytest.mark.parametrize("wanted", [False, True])
def test_a_zip_s_files_are_imported_beside_their_copies_when_their_batch_asks_for_it(
    tmp_path: Path, wanted: bool
) -> None:
    db = make_db(tmp_path)
    root = tmp_path / "music" / ".uploads"
    root.mkdir(parents=True)
    songs = [bytes(range(40)), bytes(range(50))]
    for song in songs:
        library_copy(db, tmp_path / "music", song)
    staged = stage_zip(db, root, tmp_path, [Entry("a.flac", songs[0]), Entry("b.flac", songs[1])])
    import_without_review(db, staged, import_duplicates=wanted)
    worker = zip_worker(db, root, tmp_path, probe=FakeProbe())
    assert worker.process_one() == "expanded"

    outcomes = [worker.process_one(), worker.process_one()]

    assert outcomes == (["committing"] * 2 if wanted else ["duplicate"] * 2)
    assert [kid["import_duplicates"] for kid in children_of(db, staged)] == [wanted, wanted]


def test_a_child_whose_file_is_gone_is_stored_not_retryable_and_names_the_archive(
    tmp_path: Path,
) -> None:
    """A child cannot be sent again: its missing file is not a retryable failure."""
    db = make_db(tmp_path)
    root = tmp_path / "music" / ".uploads"
    root.mkdir(parents=True)
    staged = stage_zip(db, root, tmp_path, [Entry("a.flac", bytes(range(40)))])
    worker = zip_worker(db, root, tmp_path, probe=FakeProbe())
    assert worker.process_one() == "expanded"
    [kid] = children_of(db, staged)
    Path(kid["source_path"]).unlink()

    worker.process_one()

    row = item_row(db, {"owner_id": staged["owner_id"], "item_uuid": kid["item_uuid"]})
    assert (row["state"], row["error_code"], row["error_retryable"]) == (
        "failed",
        "upload_source_missing",
        0,
    )
    assert "archive" in row["error_message"] and "Send it again" not in row["error_message"]
    assert row["source_path"] is None
    assert (
        sql(
            db,
            "SELECT * FROM storage_reservations WHERE owner_id = ? AND subject_ref = ?"
            " AND purpose = 'upload_source'",
            (staged["owner_id"], kid["item_uuid"]),
        )
        == []
    )


def test_a_busy_database_at_the_first_publish_keeps_the_staged_members_for_the_retry(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """One busy moment while publishing must not cost a second copy of the whole archive."""

    db = make_db(tmp_path)
    root = tmp_path / "music" / ".uploads"
    root.mkdir(parents=True)
    staged = stage_zip(
        db, root, tmp_path, [Entry("a.flac", bytes(range(40))), Entry("b.flac", bytes(range(50)))]
    )
    files = CallbackFiles()
    worker = zip_worker(db, root, tmp_path, expander=make_expander(db, root, tmp_path, files=files))
    publish: Callable[..., set[str] | Literal[False]] = db.finish_upload_expansion
    calls: list[dict] = []

    def busy_once(**kw: object) -> set[str] | Literal[False]:
        calls.append(kw)
        if len(calls) == 1:
            raise sqlite_error("database is locked")
        return publish(**kw)

    monkeypatch.setattr(db, "finish_upload_expansion", busy_once)

    assert worker.process_one() == "busy"
    kept = files_under(root) - {staged["source"]}
    assert len(kept) == 2 and files.opened == 2

    assert worker.process_one() == "expanded"
    assert files.opened == 2
    assert {Path(c["source_path"]) for c in children_of(db, staged)} == kept


def _locked() -> sqlite3.OperationalError:

    return sqlite_error("database is locked")


def _busy_at_first_publish(db: OwnedTestDatabase, monkeypatch: pytest.MonkeyPatch) -> list[dict]:
    publish: Callable[..., set[str] | Literal[False]] = db.finish_upload_expansion
    calls: list[dict] = []

    def busy_once(**kw: object) -> set[str] | Literal[False]:
        calls.append(kw)
        if len(calls) == 1:
            raise _locked()
        return publish(**kw)

    monkeypatch.setattr(db, "finish_upload_expansion", busy_once)
    return calls


def _kept_for(staged: dict) -> list["_KeptKey"]:
    from app.services import upload_zip

    return [
        key
        for key in upload_zip.kept_members._archives
        if (key.owner_id, key.item_uuid) == (staged["owner_id"], staged["item_uuid"])
    ]


def test_a_retry_after_busy_is_admitted_with_headroom_one_and_a_half_times_and_copies_nothing_again(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The kept members already took their disk space: the retry does not ask
    for it a second time."""
    from app.core.disk_blocks import block_size, disk_cost
    from app.services import upload_zip
    from app.services.upload_receipt import owner_dir

    monkeypatch.setattr(upload_zip, "kept_members", upload_zip.KeptMembers())
    db = make_db(tmp_path)
    root = tmp_path / "music" / ".uploads"
    root.mkdir(parents=True)
    members = [Entry("a.flac", bytes(range(40))), Entry("b.flac", bytes(range(50)))]
    staged = stage_zip(db, root, tmp_path, members)
    block = block_size(owner_dir(root, staged["owner_id"]))
    cost = sum(disk_cost(len(m.data), block) for m in members)

    def free() -> int:  # the files staged under the root take their space from the disk
        taken = sum(
            disk_cost(p.stat().st_size, block) for p in files_under(root) - {staged["source"]}
        )
        return cost + cost // 2 - taken

    files = CallbackFiles()
    expander = make_expander(
        db, root, tmp_path, files=files, ledger=make_ledger(db, tmp_path, free=free)
    )
    worker = zip_worker(db, root, tmp_path, expander=expander)
    _busy_at_first_publish(db, monkeypatch)

    assert worker.process_one() == "busy"
    assert files.opened == 2

    assert worker.process_one() == "expanded"
    assert files.opened == 2
    assert item_row(db, staged)["state"] == "expanded"
    assert all(c["source_path"] is not None for c in children_of(db, staged))


def test_busy_then_cancel_leaves_no_file_under_the_root_except_the_source(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """A cancelled archive's kept members are removed at the cancel, not at the next start."""
    from app.library import Library
    from app.services import upload_zip
    from app.services.uploads import cancel

    monkeypatch.setattr(upload_zip, "kept_members", upload_zip.KeptMembers())
    db = make_db(tmp_path)
    root = tmp_path / "music" / ".uploads"
    root.mkdir(parents=True)
    staged = stage_zip(
        db, root, tmp_path, [Entry("a.flac", bytes(range(40))), Entry("b.flac", bytes(range(50)))]
    )
    worker = zip_worker(db, root, tmp_path)
    _busy_at_first_publish(db, monkeypatch)
    assert worker.process_one() == "busy"
    assert len(files_under(root) - {staged["source"]}) == 2

    cancel(Library(db, staged["owner_id"]), staged["item_uuid"], now=NOW, uploads_root=root)

    assert files_under(root) - {staged["source"]} == set()
    assert _kept_for(staged) == []


def test_a_retry_ending_stale_at_the_manifest_removes_the_kept_files(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """A run that gives the archive up takes the kept members with it."""
    from app.services import upload_zip
    from app.services.upload_validation import CheckOutcome

    monkeypatch.setattr(upload_zip, "kept_members", upload_zip.KeptMembers())
    db = make_db(tmp_path)
    root = tmp_path / "music" / ".uploads"
    root.mkdir(parents=True)
    staged = stage_zip(
        db, root, tmp_path, [Entry("a.flac", bytes(range(40))), Entry("b.flac", bytes(range(50)))]
    )
    worker = zip_worker(db, root, tmp_path)
    _busy_at_first_publish(db, monkeypatch)
    assert worker.process_one() == "busy"
    assert len(files_under(root) - {staged["source"]}) == 2
    monkeypatch.setattr(db, "ensure_upload_manifest", lambda **kw: None)

    assert worker.process_one() == CheckOutcome.STALE

    assert files_under(root) - {staged["source"]} == set()
    assert _kept_for(staged) == []


def test_an_empty_keep_entry_evicts_nothing(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """An archive that met busy before staging anything must not push out another
    archive's kept members."""
    from app.core.job_runtime import CancelToken
    from app.services import upload_zip
    from tests.upload_validation_fixtures import BOOT

    monkeypatch.setattr(upload_zip, "kept_members", upload_zip.KeptMembers())
    db = make_db(tmp_path)
    root = tmp_path / "music" / ".uploads"
    root.mkdir(parents=True)
    first, second, third = (
        stage_zip(db, root, tmp_path, [Entry("a.flac", bytes(range(40)))], lease=BOOT)
        for _ in range(3)
    )
    manifest: Callable[..., list[dict] | None] = db.ensure_upload_manifest

    def busy_for_the_third(**kw: object) -> list[dict] | None:
        if kw["item_uuid"] == third["item_uuid"]:
            raise _locked()
        return manifest(**kw)

    def always_busy(**kw: object) -> NoReturn:
        raise _locked()

    monkeypatch.setattr(db, "ensure_upload_manifest", busy_for_the_third)
    monkeypatch.setattr(db, "finish_upload_expansion", always_busy)
    expander = make_expander(db, root, tmp_path)
    token = CancelToken()
    for archive in (first, second, third):
        with pytest.raises(sqlite3.OperationalError, match="database is locked"):
            expander(item_row(db, archive), token=token, stopping=lambda: False)

    assert {key.item_uuid for key in upload_zip.kept_members._archives} == {
        first["item_uuid"],
        second["item_uuid"],
    }


def test_busy_at_the_second_chunk_keeps_and_republishes_only_the_second_member(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """With one row per transaction the first member is published before the busy moment;
    only the second waits."""
    from app.services import upload_zip

    monkeypatch.setattr(upload_zip, "kept_members", upload_zip.KeptMembers())
    monkeypatch.setattr(database_core, "ROWS_PER_TRANSACTION", 1)
    db = make_db(tmp_path)
    root = tmp_path / "music" / ".uploads"
    root.mkdir(parents=True)
    staged = stage_zip(
        db, root, tmp_path, [Entry("a.flac", bytes(range(40))), Entry("b.flac", bytes(range(50)))]
    )
    files = CallbackFiles()
    worker = zip_worker(db, root, tmp_path, expander=make_expander(db, root, tmp_path, files=files))
    publish: Callable[..., set[str] | Literal[False]] = db.finish_upload_expansion
    calls: list[dict] = []

    def busy_at_the_second(**kw: object) -> set[str] | Literal[False]:
        calls.append(kw)
        if len(calls) == 2:
            raise _locked()
        return publish(**kw)

    monkeypatch.setattr(db, "finish_upload_expansion", busy_at_the_second)

    assert worker.process_one() == "busy"
    first, second = children_of(db, staged)
    assert first["source_path"] is not None and second["source_path"] is None
    [key] = _kept_for(staged)
    assert set(upload_zip.kept_members._archives[key].members) == {second["item_uuid"]}
    assert files.opened == 2

    assert worker.process_one() == "expanded"
    assert files.opened == 2
    assert [member.item_uuid for member in calls[2]["staged"]] == [second["item_uuid"]] and calls[
        2
    ]["last"] is True
    assert len(calls) == 3
    assert next(c["source_path"] for c in children_of(db, staged)) == first["source_path"]
    assert item_row(db, staged)["state"] == "expanded"


# ── API: a child never receives content and is retryable only with its source ──


class Env(UploadApi):
    client: AppClient

    def __init__(self, client: AppClient) -> None:
        super().__init__(client)
        self.owner = self.admin
        client.app.state.upload_validation_worker = [Wakes()]
        self.parent = stage_item(self.db, self.root, owner_id=self.owner)
        sql(
            self.db,
            "UPDATE upload_items SET state='expanded', kind='zip', "
            "source_path=NULL WHERE item_uuid=?",
            (self.parent["item_uuid"],),
        )

    def child(
        self,
        state: str,
        *,
        source: bool = False,
        error: str | None = None,
        retryable: int | None = None,
    ) -> str:
        uid = new_uuid()
        path = None
        if source:
            folder = self.root / str(self.owner) / self.parent["batch_uuid"] / uid
            folder.mkdir(parents=True)
            (folder / "source").write_bytes(b"child-bytes")
            path = str(folder / "source")
        sql(
            self.db,
            "INSERT INTO upload_items (owner_id, item_uuid, batch_uuid, "
            "parent_item_uuid, filename, selection_index, member_order_key, expected_bytes, "
            "state, error_code, error_retryable, source_path, created_at, "
            "updated_at, progress_at) VALUES (?, ?, ?, ?, 'm.flac', 0, 'm.flac', 11, ?, ?, "
            "?, ?, 100, 100, 100)",
            (
                self.owner,
                uid,
                self.parent["batch_uuid"],
                self.parent["item_uuid"],
                state,
                error,
                retryable,
                path,
            ),
        )
        if source:
            sql(
                self.db,
                "INSERT INTO storage_reservations (owner_id, purpose, subject_ref, "
                "bytes, lease_boot_id, created_at) VALUES (?, 'upload_source', ?, 11, NULL, 0)",
                (self.owner, uid),
            )
        return uid

    def row(self, uid: str) -> dict:
        return item_row(self.db, {"owner_id": self.owner, "item_uuid": uid})


@pytest.fixture
def env(client: AppClient) -> Iterator[Env]:
    yield Env(client)
    client.app.state.upload_validation_worker = None


@pytest.mark.parametrize("state", ["validating", "review_ready", "allocated"])
def test_a_child_is_never_receivable(env: Env, state: str) -> None:
    uid = env.child(state)
    before = env.row(uid)
    sent = put(env.client, uid, [b"x" * 11])
    assert sent.status == 409, sent.body
    assert sent.json()["detail"]["error"] == "upload_item_not_receivable"
    assert env.row(uid) == before
    assert sql(env.db, "SELECT * FROM storage_reservations WHERE purpose = 'upload_receive'") == []


def test_a_failed_child_without_its_source_is_not_retryable(env: Env) -> None:
    uid = env.child("failed", error="upload_source_missing", retryable=1)
    before = env.row(uid)
    response = env.client.post(
        f"/tracks/uploads/items/{uid}/retry", json={"expected_review_version": 0}
    )
    assert response.status_code == 409, response.text
    assert response.json()["detail"]["error"] == "upload_item_not_retryable"
    assert env.row(uid) == before and before["state"] == "failed" and before["review_version"] == 0


def test_a_failed_child_with_its_source_is_retryable(env: Env) -> None:
    uid = env.child("failed", source=True, error="upload_validation_failed", retryable=1)
    response = env.client.post(
        f"/tracks/uploads/items/{uid}/retry", json={"expected_review_version": 0}
    )
    assert response.status_code == 200, response.text
    assert env.row(uid)["state"] == "validating"


HELD_CHILDREN_TEXT = (
    "Some files from this archive are still held on the server. Cancel the archive, "
    "then add it again."
)


def _fail_parent(env: Env) -> None:
    sql(
        env.db,
        "UPDATE upload_items SET state='failed', error_code='upload_validation_failed',"
        " error_retryable=1, source_path=? WHERE item_uuid=?",
        (str(env.parent["source"]), env.parent["item_uuid"]),
    )


@pytest.mark.parametrize("state", ["validating", "review_ready", "duplicate_conflict"])
def test_retry_of_a_failed_archive_with_a_held_child_is_refused_in_words(
    env: Env, state: str
) -> None:
    """Retrying would only fail again while a live child holds a file; the
    person is told what works."""
    _fail_parent(env)
    env.child("failed", source=True, error="upload_validation_failed", retryable=0)
    env.child(state, source=True)
    before = env.row(env.parent["item_uuid"])
    response = env.client.post(
        f"/tracks/uploads/items/{env.parent['item_uuid']}/retry",
        json={"expected_review_version": 0},
    )
    assert response.status_code == 409, response.text
    detail = response.json()["detail"]
    assert detail["error"] == "upload_archive_children_held" and detail["retryable"] is False
    assert detail["message"] == HELD_CHILDREN_TEXT and "Try again" not in detail["message"]
    assert env.row(env.parent["item_uuid"]) == before and before["state"] == "failed"


def test_retry_of_a_failed_archive_whose_failed_children_hold_files_checks_it_again(
    env: Env,
) -> None:
    """The Retry gives a failed child's file back before the new run, so it is accepted."""
    _fail_parent(env)
    env.child("failed", source=True, error="upload_validation_failed", retryable=0)
    env.child("failed", error="upload_source_missing", retryable=0)
    env.child("review_ready")
    response = env.client.post(
        f"/tracks/uploads/items/{env.parent['item_uuid']}/retry",
        json={"expected_review_version": 0},
    )
    assert response.status_code == 200, response.text
    assert env.row(env.parent["item_uuid"])["state"] == "validating"


def test_a_busy_database_while_a_retry_gives_a_child_s_file_back_answers_503(
    env: Env, monkeypatch: pytest.MonkeyPatch
) -> None:
    """A busy write is a moment to wait, not a held file that refuses the Retry."""
    from app.services import uploads as upload_service

    def busy(*args: object, **kwargs: object) -> NoReturn:
        raise sqlite_error("database is locked")

    monkeypatch.setattr(upload_service, "release_staged_source", busy)
    _fail_parent(env)
    uid = env.child("failed", source=True, error="upload_validation_failed", retryable=0)
    before, child = env.row(env.parent["item_uuid"]), env.row(uid)
    response = env.client.post(
        f"/tracks/uploads/items/{env.parent['item_uuid']}/retry",
        json={"expected_review_version": 0},
    )
    assert response.status_code == 503, response.text
    assert "Retry-After" in response.headers
    assert env.row(env.parent["item_uuid"]) == before and env.row(uid) == child


def _manifest_again(env: Env) -> list[dict] | None:
    """The new run's first manifest write for the retried archive (its lease taken by hand)."""
    sql(
        env.db,
        "UPDATE upload_items SET lease_boot_id='boot-retry' WHERE item_uuid=?",
        (env.parent["item_uuid"],),
    )
    return env.db.ensure_upload_manifest(
        owner_id=env.owner,
        item_uuid=env.parent["item_uuid"],
        boot_id="boot-retry",
        review_version=env.row(env.parent["item_uuid"])["review_version"],
        members=[],
        skipped=0,
        now=200,
        start=0,
    )


def test_retry_of_a_failed_archive_gives_a_failed_child_s_file_back_so_the_new_run_can_unpack(
    env: Env,
) -> None:
    """A failed child whose file the failure could not remove would make every new run fail."""
    _fail_parent(env)
    uid = env.child("failed", source=True, error="upload_validation_failed", retryable=0)
    held = Path(env.row(uid)["source_path"])
    response = env.client.post(
        f"/tracks/uploads/items/{env.parent['item_uuid']}/retry",
        json={"expected_review_version": 0},
    )
    assert response.status_code == 200, response.text
    assert env.row(uid)["source_path"] is None and not held.exists()
    assert sql(env.db, "SELECT * FROM storage_reservations WHERE subject_ref = ?", (uid,)) == []
    _manifest_again(env)


def _leave_the_file(files: object, path: object) -> bool:
    return False


def _refuse_the_removal(files: object, path: object) -> NoReturn:
    raise PermissionError("not allowed")


@pytest.mark.parametrize("removal", [_leave_the_file, _refuse_the_removal])
def test_retry_of_a_failed_archive_whose_failed_child_s_file_cannot_be_removed_is_refused_in_words(
    env: Env, monkeypatch: pytest.MonkeyPatch, removal: Callable[[object, object], bool]
) -> None:
    """A Retry that could only fail again is refused with the sentence that says what works."""
    from app.services import uploads as upload_service

    monkeypatch.setattr(upload_service, "remove_verified", removal)
    _fail_parent(env)
    uid = env.child("failed", source=True, error="upload_validation_failed", retryable=0)
    held = Path(env.row(uid)["source_path"])
    before = env.row(env.parent["item_uuid"])
    response = env.client.post(
        f"/tracks/uploads/items/{env.parent['item_uuid']}/retry",
        json={"expected_review_version": 0},
    )
    assert response.status_code == 409, response.text
    detail = response.json()["detail"]
    assert detail["error"] == "upload_archive_children_held" and detail["retryable"] is False
    assert detail["message"] == HELD_CHILDREN_TEXT
    assert env.row(env.parent["item_uuid"]) == before and before["state"] == "failed"
    assert env.row(uid)["source_path"] == str(held) and held.exists()


def test_retry_of_a_failed_archive_keeps_a_failed_child_s_file_while_the_uploads_folder_is_away(
    env: Env,
) -> None:
    """A file on a disk that is away only looks gone: it stays recorded and counted."""
    _fail_parent(env)
    uid = env.child("failed", source=True, error="upload_validation_failed", retryable=0)
    child = {"owner_id": env.owner, "item_uuid": uid}
    before = env.row(uid)
    held = Path(before["source_path"])
    url = f"/tracks/uploads/items/{env.parent['item_uuid']}/retry"
    away = env.root.rename(env.root.with_name("away"))

    refused = env.client.post(url, json={"expected_review_version": 0})

    assert refused.status_code == 409, refused.text
    assert refused.json()["detail"]["error"] == "upload_archive_children_held"
    assert env.row(uid) == before
    assert source_rows(env.db, child) == [{"purpose": "upload_source", "bytes": 11}]

    away.rename(env.root)
    accepted = env.client.post(url, json={"expected_review_version": 0})

    assert accepted.status_code == 200, accepted.text
    assert env.row(uid)["source_path"] is None and not held.exists()
    assert source_rows(env.db, child) == []


def _refuse_to_list_every_child(monkeypatch: pytest.MonkeyPatch) -> None:
    from app.database import Database

    def every_child(self: Database, *, owner_id: object, item_uuid: object) -> NoReturn:
        raise AssertionError("a Retry must not read every child of the archive")

    monkeypatch.setattr(Database, "list_upload_children", every_child)


def test_retry_of_a_failed_archive_reads_only_the_children_still_holding_a_file(
    env: Env, monkeypatch: pytest.MonkeyPatch
) -> None:
    """A failed archive keeps its published children as rows; a Retry looks only at
    those holding a file."""
    _fail_parent(env)
    failed = env.child("failed", source=True, error="upload_validation_failed", retryable=0)
    env.child("failed", error="upload_source_missing", retryable=0)
    live = env.child("validating", source=True)
    held = Path(env.row(failed)["source_path"])
    rows = env.db.list_upload_children_holding_sources(
        owner_id=env.owner, item_uuid=env.parent["item_uuid"]
    )
    assert rows == [{"item_uuid": failed, "state": "failed", "source_path": str(held)}]
    _refuse_to_list_every_child(monkeypatch)
    response = env.client.post(
        f"/tracks/uploads/items/{env.parent['item_uuid']}/retry",
        json={"expected_review_version": 0},
    )
    assert response.status_code == 409, response.text
    assert response.json()["detail"]["error"] == "upload_archive_children_held"
    sql(env.db, "DELETE FROM upload_items WHERE item_uuid=?", (live,))
    response = env.client.post(
        f"/tracks/uploads/items/{env.parent['item_uuid']}/retry",
        json={"expected_review_version": 0},
    )
    assert response.status_code == 200, response.text
    assert env.row(failed)["source_path"] is None and not held.exists()
