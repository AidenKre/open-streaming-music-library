"""Every place that gives a staged source back goes through one function,
``upload_receipt.release_staged_source``. It checks that the recorded path
lies inside the owner's folder, removes the file, and only once the file is
proven gone clears the item's ``source_path`` and deletes its ``upload_source``
row in one transaction, guarded on the item's state and path.

The first group pins the function; the second checks that each of the seven
sites (cancel, janitor, publisher, recovery, validation failure, ZIP expansion,
ZIP start-up reconcile) calls it, with its own states, folder and removal."""

from collections.abc import Callable
from pathlib import Path
from types import ModuleType, SimpleNamespace
from typing import Literal, TypedDict, Unpack

import pytest

from app.library import Library
from app.services import (
    upload_janitor,
    upload_publish,
    upload_receipt,
    upload_recovery,
    upload_validation,
    upload_zip,
    uploads,
)
from app.services.upload_errors import upload_invalid_audio
from app.services.upload_receipt import ReceiptFiles, owner_dir
from app.services.upload_validation import ValidationFailed
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_worker_fixtures import sql
from tests.owned_database import add_test_user
from tests.upload_validation_fixtures import (
    FakeProbe,
    ReadyFields,
    item_row,
    make_worker,
    source_rows,
    stage_item,
)
from tests.upload_zip_fixtures import Entry, make_expander, stage_zip, zip_worker

NOW = 2_000_000_000

_REQUIRED = {
    "failed": ", error_code = 'x', error_retryable = 0",
    "imported": ", result_track_uuid = 't', result_revision = 1",
    "expanded": ", kind = 'zip'",
}


class _ReleaseOptions(TypedDict, total=False):
    owner_id: int | None
    remove: Callable[[ReceiptFiles, Path], bool] | None
    between: Callable[[], None] | None


class _ReleaseArgs(_ReleaseOptions):
    item_uuid: str
    path: Path | None
    files: ReceiptFiles
    within: Path
    now: int
    from_states: tuple[str, ...]


@pytest.fixture
def root(uploads_root: Path) -> Path:
    return uploads_root


def staged_in(db: OwnedTestDatabase, root: Path, state: str, **kwargs: Unpack[ReadyFields]) -> dict:
    """A staged item put into ``state`` with the columns that state requires."""
    staged = stage_item(db, root, state="review_ready", **kwargs)
    sql(
        db,
        f"UPDATE upload_items SET state = ?{_REQUIRED.get(state, '')} WHERE owner_id = "
        "? AND item_uuid = ?",
        (state, staged["owner_id"], staged["item_uuid"]),
    )
    return staged


def release_staged_source(
    database: OwnedTestDatabase | Library, **kwargs: Unpack[_ReleaseArgs]
) -> bool | None:
    function = getattr(upload_receipt, "release_staged_source", None)
    assert function is not None, "upload_receipt has no release_staged_source"
    return function(database, **kwargs)


def release(
    db: OwnedTestDatabase,
    root: Path,
    staged: dict,
    *,
    path: Path | Literal["recorded"] | None = "recorded",
    from_states: tuple[str, ...] = ("failed",),
    **kwargs: Unpack[_ReleaseOptions],
) -> bool | None:
    owner = staged["owner_id"]
    kwargs.setdefault("owner_id", owner)
    return release_staged_source(
        db,
        item_uuid=staged["item_uuid"],
        path=staged["source"] if path == "recorded" else path,
        files=ReceiptFiles(),
        within=owner_dir(root, owner),
        now=NOW,
        from_states=from_states,
        **kwargs,
    )


def assert_kept(db: OwnedTestDatabase, staged: dict, source_path: Path) -> None:
    row = item_row(db, staged)
    assert row["source_path"] == str(source_path)
    assert source_rows(db, staged) == [{"purpose": "upload_source", "bytes": len(b"audio-A")}]


# ── the function ──────────────────────────────────────────────────────────


def test_a_source_inside_the_owners_folder_is_removed_and_released(
    db: OwnedTestDatabase, root: Path
) -> None:
    staged = staged_in(db, root, "failed")

    assert release(db, root, staged) is True

    assert not staged["source"].exists()
    assert item_row(db, staged)["source_path"] is None
    assert source_rows(db, staged) == []


def test_no_recorded_source_removes_and_releases_nothing(db: OwnedTestDatabase, root: Path) -> None:
    staged = staged_in(db, root, "failed")

    assert release(db, root, staged, path=None) is False

    assert staged["source"].exists()
    assert_kept(db, staged, staged["source"])


def test_a_path_outside_the_owners_folder_is_refused_with_nothing_removed(
    db: OwnedTestDatabase, root: Path, tmp_path: Path
) -> None:
    staged = staged_in(db, root, "failed")
    outside = tmp_path / "elsewhere.flac"
    outside.write_bytes(b"not ours")
    sql(
        db,
        "UPDATE upload_items SET source_path = ? WHERE owner_id = ? AND item_uuid = ?",
        (str(outside), staged["owner_id"], staged["item_uuid"]),
    )

    with pytest.raises(ValueError):
        release(db, root, staged, path=outside)

    assert outside.read_bytes() == b"not ours"
    assert_kept(db, staged, outside)


def test_a_file_still_there_after_the_removal_is_not_released(
    db: OwnedTestDatabase, root: Path
) -> None:
    staged = staged_in(db, root, "failed")

    assert release(db, root, staged, remove=lambda files, path: False) is None

    assert staged["source"].exists()
    assert_kept(db, staged, staged["source"])


def test_a_source_is_not_released_while_the_uploads_folder_is_away(
    db: OwnedTestDatabase, root: Path
) -> None:
    staged = staged_in(db, root, "failed")
    away = root.rename(root.with_name("away"))

    assert release(db, root, staged) is None

    assert_kept(db, staged, staged["source"])
    away.rename(root)
    assert release(db, root, staged) is True
    assert not staged["source"].exists()
    assert source_rows(db, staged) == []


def test_an_item_no_longer_in_the_sites_states_keeps_its_row(
    db: OwnedTestDatabase, root: Path
) -> None:
    staged = staged_in(db, root, "review_ready")

    assert release(db, root, staged, from_states=("failed",)) is False

    assert_kept(db, staged, staged["source"])


def test_an_owners_library_releases_that_owners_row_without_an_owner_id(
    db: OwnedTestDatabase, root: Path
) -> None:
    other = add_test_user(db, "other")
    staged = staged_in(db, root, "cancelled", owner_id=other)
    library = Library(db, other)

    released = release_staged_source(
        library,
        item_uuid=staged["item_uuid"],
        path=staged["source"],
        files=ReceiptFiles(),
        within=owner_dir(root, other),
        now=NOW,
        from_states=("cancelled",),
    )

    assert released is True
    assert item_row(db, staged)["source_path"] is None
    assert source_rows(db, staged) == []


# ── the seven sites ───────────────────────────────────────────────────────


class Recorder:
    def __init__(self, answer: bool = True) -> None:
        self.calls: list[dict] = []
        self.answer = answer

    def __call__(self, database: OwnedTestDatabase | Library, **kwargs: object) -> bool:
        self.calls.append({"database": database, **kwargs})
        return self.answer


@pytest.fixture
def recorder(monkeypatch: pytest.MonkeyPatch) -> Callable[[ModuleType], Recorder]:
    def install(module: ModuleType) -> Recorder:
        fake = Recorder()
        monkeypatch.setattr(module, "release_staged_source", fake, raising=False)
        return fake

    return install


def assert_site_call(
    fake: Recorder,
    staged: dict,
    root: Path,
    *,
    from_states: tuple[str, ...],
    module: ModuleType,
    owner_id: Literal["given"] | None = "given",
) -> dict:
    assert len(fake.calls) == 1, (
        "the site did not give its source back through release_staged_source"
    )
    [call] = fake.calls
    owner = staged["owner_id"]
    assert call["item_uuid"] == staged["item_uuid"]
    assert Path(call["path"]) == staged["source"]
    assert Path(call["within"]) == owner_dir(root, owner)
    assert tuple(call["from_states"]) == from_states
    assert call["remove"] is module.remove_verified
    if owner_id == "given":
        assert call["owner_id"] == owner
    else:
        assert call.get("owner_id") is None
    return call


def test_the_cancel_gives_the_source_back_through_the_function(
    db: OwnedTestDatabase, root: Path, recorder: Callable[[ModuleType], Recorder]
) -> None:
    fake = recorder(uploads)
    staged = staged_in(db, root, "cancelled")
    library = Library(db, staged["owner_id"])

    uploads._release_cancelled_source(library, staged["item_uuid"], root, NOW)

    call = assert_site_call(
        fake, staged, root, from_states=("cancelled", "expanded"), module=uploads, owner_id=None
    )
    assert call["database"] is library


def test_the_janitor_gives_the_source_back_through_the_function(
    db: OwnedTestDatabase, root: Path, recorder: Callable[[ModuleType], Recorder]
) -> None:
    fake = recorder(upload_janitor)
    staged = staged_in(db, root, "cancelled", progress_at=NOW)
    janitor = upload_janitor.UploadJanitor(
        db, uploads_root=root, music_library_dir=root.parent, cover_art=None, clock=lambda: NOW
    )

    janitor.run_once()

    assert_site_call(fake, staged, root, from_states=("cancelled",), module=upload_janitor)


def test_the_publisher_gives_the_source_back_through_the_function(
    db: OwnedTestDatabase, root: Path, recorder: Callable[[ModuleType], Recorder]
) -> None:
    fake = recorder(upload_publish)
    staged = staged_in(db, root, "imported")
    seams = []
    publisher = SimpleNamespace(
        _database=db, _clock=lambda: NOW, _uploads_root=root, _at=seams.append
    )

    upload_publish.UploadPublisher._remove_source(
        publisher,
        {
            "owner_id": staged["owner_id"],
            "item_uuid": staged["item_uuid"],
            "source_path": str(staged["source"]),
        },
    )

    call = assert_site_call(fake, staged, root, from_states=("imported",), module=upload_publish)
    call["between"]()
    assert seams == ["after_source_removed"]


def test_recovery_gives_the_source_back_through_the_function(
    db: OwnedTestDatabase, root: Path, recorder: Callable[[ModuleType], Recorder]
) -> None:
    fake = recorder(upload_recovery)
    staged = staged_in(db, root, "imported")
    owner = staged["owner_id"]
    row = {
        "owner_id": owner,
        "item_uuid": staged["item_uuid"],
        "source_path": str(staged["source"]),
    }

    assert upload_recovery._release_source(
        db, row, owner_dir(root, owner), ReceiptFiles(), lambda: NOW
    )

    assert_site_call(fake, staged, root, from_states=("imported",), module=upload_recovery)


def test_a_failed_validation_gives_the_source_back_through_the_function(
    db: OwnedTestDatabase, root: Path, recorder: Callable[[ModuleType], Recorder]
) -> None:
    fake = recorder(upload_validation)
    staged = stage_item(db, root, content=b"abc")

    make_worker(db, root, probe=FakeProbe(ValidationFailed(upload_invalid_audio()))).process_one()

    assert item_row(db, staged)["state"] == "failed"
    assert_site_call(fake, staged, root, from_states=("failed",), module=upload_validation)


def test_an_expanded_archive_gives_its_source_back_through_the_function(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, recorder: Callable[[ModuleType], Recorder]
) -> None:
    fake = recorder(upload_zip)
    staged = stage_zip(db, root, tmp_path, [Entry("01.flac", b"A" * 30)])

    zip_worker(db, root, tmp_path, expander=make_expander(db, root, tmp_path)).process_one()

    assert item_row(db, staged)["state"] == "expanded"
    assert_site_call(fake, staged, root, from_states=("expanded",), module=upload_zip)


def test_the_archive_reconcile_gives_the_source_back_through_the_function(
    db: OwnedTestDatabase, root: Path, recorder: Callable[[ModuleType], Recorder]
) -> None:
    fake = recorder(upload_zip)
    staged = staged_in(db, root, "expanded")

    assert upload_zip.reconcile_expanded_archives(db, root) == 1

    assert_site_call(fake, staged, root, from_states=("expanded",), module=upload_zip)
