"""Back to review on a file of an Import without review upload: a person confirmed it, its
import met a copy, and the file comes back to the person. The server neither skips nor
imports it, whatever became of the copy."""

from pathlib import Path
from typing import NoReturn

import pytest

from app.services.upload_janitor import UploadJanitor
from app.services.upload_validation import reconcile_upload_validation
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_worker_fixtures import sql
from tests.pending_deletion import mark_pending_deletion
from tests.rows import must
from tests.upload_commit_fixtures import (
    FakeProbe,
    accept,
    detected,
    import_without_review,
    make_commit_worker,
    ready_item,
)
from tests.upload_publish_fixtures import library_copy, make_publisher
from tests.upload_validation_fixtures import BOOT, item_row, make_worker, report_of

NEXT_BOOT = "boot-next"


def _met_a_copy(
    db: OwnedTestDatabase,
    music: Path,
    *,
    content: bytes,
    title: str | None = "Airbag",
    typed: dict[str, str] | None = None,
) -> tuple[dict, str]:
    """A file the person confirmed with the ``typed`` tags (another title) and whose import
    then met a library copy with the file's own tags: the staged item and the copy."""
    meta = detected(title=title)
    staged = import_without_review(
        db, ready_item(db, music / ".uploads", meta=meta, content=content)
    )
    accept(db, staged, edits=typed or {"title": "My title"})
    copy = library_copy(db, music, content)
    sql(db, "UPDATE trackmetadata SET title = ? WHERE uuid_id = ?", (title, copy))
    importer = make_commit_worker(
        db, music, probe=FakeProbe(meta), after_prepared=make_publisher(db, music)
    )
    assert importer.process_one() == "duplicate_conflict"
    return staged, copy


def _back_to_review(db: OwnedTestDatabase, staged: dict) -> None:
    outcome, _ = db.retry_upload_item(
        staged["item_uuid"],
        owner_id=staged["owner_id"],
        expected_review_version=item_row(db, staged)["review_version"],
        source_checked=(str(staged["source"]), True),
        now=3000,
    )
    assert outcome == "validating"


def _waits_for_the_person(db: OwnedTestDatabase, staged: dict, *, reason: str | None) -> None:
    row = item_row(db, staged)
    assert (row["state"], row["hold_reason"]) == ("review_ready", reason)
    assert row["source_path"] == str(staged["source"])
    assert staged["source"].read_bytes() == staged["content"]


@pytest.mark.parametrize("copy_deleted", [False, True])
def test_a_confirmed_file_that_met_a_copy_goes_back_to_review_with_its_file(
    db: OwnedTestDatabase, music: Path, copy_deleted: bool
) -> None:
    staged, copy = _met_a_copy(db, music, content=b"tagged")
    if copy_deleted:
        mark_pending_deletion(db.context.database_path, copy)
    _back_to_review(db, staged)

    assert make_worker(db, music / ".uploads").process_one() == "review_ready"

    # The typed title counts now, and the copy has another one.
    _waits_for_the_person(db, staged, reason=None if copy_deleted else "same_audio_other_tags")
    report = must(report_of(db, staged))
    assert [m["id"] for m in report["matches"]] == ([] if copy_deleted else [copy])
    # As at the first check, the fingerprint is left to the identity worker.
    assert report["fingerprint"]["subject_state"] == "not_run"


def test_a_file_without_a_title_goes_back_to_review_as_missing_its_tags(
    db: OwnedTestDatabase, music: Path
) -> None:
    typed = {"genre": "Rock"}
    beside_its_copy, _ = _met_a_copy(db, music, content=b"untitled 1", title=None, typed=typed)
    copy_gone, copy = _met_a_copy(db, music, content=b"untitled 2", title=None, typed=typed)
    mark_pending_deletion(db.context.database_path, copy)

    for staged in (beside_its_copy, copy_gone):
        _back_to_review(db, staged)
        worker = make_worker(db, music / ".uploads", probe=FakeProbe(detected(title=None)))
        assert worker.process_one() == "review_ready"
        _waits_for_the_person(db, staged, reason="needs_tags")


def test_a_failed_check_and_a_restart_on_the_way_back_still_end_in_the_review(
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    root = music / ".uploads"
    staged, _ = _met_a_copy(db, music, content=b"tagged")
    _back_to_review(db, staged)
    UploadJanitor(
        db, uploads_root=root, music_library_dir=music, cover_art=None, clock=lambda: 9e9
    ).run_once()
    assert sql(db, "SELECT * FROM upload_commit_journal") == []

    def unreadable(**kwargs: object) -> NoReturn:
        raise RuntimeError("the report could not be made")

    with monkeypatch.context() as patched:
        patched.setattr(db, "upload_report_read", unreadable)
        assert make_worker(db, root).process_one() == "failed"
    _back_to_review(db, staged)
    assert must(db.claim_upload_validation(boot_id=BOOT))["item_uuid"] == staged["item_uuid"]
    assert reconcile_upload_validation(db, boot_id=NEXT_BOOT) == 1

    assert make_worker(db, root, boot_id=NEXT_BOOT).process_one() == "review_ready"

    _waits_for_the_person(db, staged, reason=None)
