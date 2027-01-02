"""A failed import keeps the tags typed for it: the review offers them on any device."""

import errno
import json
import uuid
from pathlib import Path

from app.library import Library
from app.models.uploads import AcknowledgedDuplicates, CommitRequest, StagedEdits
from app.services.upload_commit import accept as accept_request
from tests.database_fixtures import OwnedTestDatabase
from tests.rows import must
from tests.upload_commit_fixtures import (
    NOW,
    accept,
    import_without_review,
    journal,
    make_commit_worker,
    make_ledger,
    ready_item,
)


def _confirm(
    db: OwnedTestDatabase,
    music: Path,
    staged: dict,
    *,
    edits: dict | None = None,
    use_file_tags: bool = False,
) -> dict:
    """A device that has no draft of its own confirms the item as the server shows it."""
    item = must(db.get_upload_item(staged["item_uuid"], owner_id=db.owner_id))
    operation = uuid.uuid4()
    request = CommitRequest(
        operation_uuid=operation,
        base_review_version=item["review_version"],
        edits=StagedEdits(**(edits or {})),
        write_tags=False,
        acknowledged_duplicates=AcknowledgedDuplicates(
            library_tracks=frozenset(), staged_items=frozenset()
        ),
        use_file_tags=use_file_tags,
    )
    accept_request(
        Library(db, db.owner_id),
        request,
        staged["item_uuid"],
        uploads_root=music / ".uploads",
        now=NOW + 10,
    )
    return {**staged, "op": str(operation)}


def _shown(db: OwnedTestDatabase, staged: dict) -> tuple[str | None, dict]:
    item = must(db.get_upload_item(staged["item_uuid"], owner_id=db.owner_id))
    return item["hold_reason"], json.loads(item["detected_metadata"])["tags"]


def _fail_for_no_room(db: OwnedTestDatabase, music: Path) -> None:
    full = make_ledger(db, music, free=0)
    assert make_commit_worker(db, music, ledger=full).process_one() == "failed"


def test_a_failed_import_with_typed_tags_is_reviewed_with_them_until_imported(
    db: OwnedTestDatabase, music: Path
) -> None:
    staged = import_without_review(db, ready_item(db, music / ".uploads"))
    accept(db, staged, edits={"title": "Typed", "album": "Mine"})
    _fail_for_no_room(db, music)

    reason, tags = _shown(db, staged)
    assert reason is None
    assert (tags["title"], tags["album"], tags["artist"]) == ("Typed", "Mine", "Radiohead")

    _confirm(db, music, staged)
    _fail_for_no_room(db, music)
    assert _shown(db, staged)[0] is None

    last = _confirm(db, music, staged, edits={"title": "Retyped"})
    assert make_commit_worker(db, music).process_one() == "prepared"
    final = json.loads(journal(db, last)["final_metadata"])
    assert (final["title"], final["album"], final["artist"]) == ("Retyped", "Mine", "Radiohead")


def test_a_failed_publish_hands_the_typed_tags_back_to_review(
    db: OwnedTestDatabase, music: Path
) -> None:
    staged = import_without_review(db, ready_item(db, music / ".uploads"))
    accept(db, staged, edits={"title": "Typed"})

    def refuse(prepared: dict) -> str:
        db.fail_upload_publish(
            owner_id=db.owner_id,
            operation_uuid=prepared["operation_uuid"],
            error_code="upload_commit_failed",
            error_message=errno.errorcode[errno.EIO],
            now=NOW + 6,
        )
        return "failed"

    assert make_commit_worker(db, music, after_prepared=refuse).process_one() == "failed"

    reason, tags = _shown(db, staged)
    assert (reason, tags["title"]) == (None, "Typed")


def test_a_duplicate_conflict_keeps_the_latest_typed_tags(
    db: OwnedTestDatabase, music: Path
) -> None:
    staged = import_without_review(db, ready_item(db, music / ".uploads"))
    accept(db, staged, edits={"title": "Typed"})
    _fail_for_no_room(db, music)
    _confirm(db, music, staged, edits={"title": "Retyped"})

    def conflict(prepared: dict) -> str:
        db.record_upload_commit_conflict(
            owner_id=db.owner_id,
            operation_uuid=prepared["operation_uuid"],
            track_uuids=[str(uuid.uuid4())],
            now=NOW + 6,
        )
        return "duplicate_conflict"

    importer = make_commit_worker(db, music, after_prepared=conflict)
    assert importer.process_one() == "duplicate_conflict"

    assert _shown(db, staged)[1]["title"] == "Retyped"


def test_a_year_typed_after_a_failed_import_replaces_the_typed_date(
    db: OwnedTestDatabase, music: Path
) -> None:
    staged = import_without_review(db, ready_item(db, music / ".uploads"))
    accept(db, staged, edits={"date": "1990-05-05"})
    _fail_for_no_room(db, music)
    assert (_shown(db, staged)[1]["date"], _shown(db, staged)[1]["year"]) == ("1990-05-05", 1990)

    last = _confirm(db, music, staged, edits={"year": 2001})
    assert make_commit_worker(db, music).process_one() == "prepared"
    final = json.loads(journal(db, last)["final_metadata"])
    assert (final["year"], final["date"]) == (2001, "2001")


def test_a_skip_imports_the_files_own_tags_and_keeps_the_typed_ones_for_the_review(
    db: OwnedTestDatabase, music: Path
) -> None:
    staged = import_without_review(db, ready_item(db, music / ".uploads"))
    accept(db, staged, edits={"title": "Typed"})
    _fail_for_no_room(db, music)

    skipped = _confirm(db, music, staged, use_file_tags=True)
    _fail_for_no_room(db, music)
    reason, tags = _shown(db, staged)
    assert (reason, tags["title"]) == (None, "Typed")

    skipped = _confirm(db, music, staged, use_file_tags=True)
    assert make_commit_worker(db, music).process_one() == "prepared"
    own = staged["meta"]["tags"]["title"]
    assert json.loads(journal(db, skipped)["final_metadata"])["title"] == own
