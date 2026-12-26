"""An upload of music whose library file is gone is imported, not skipped as a copy."""

from pathlib import Path

from app.services.upload_validation import UploadValidationWorker
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_worker_fixtures import sql
from tests.rows import must
from tests.upload_commit_fixtures import import_without_review, library_root, make_commit_worker
from tests.upload_publish_fixtures import library_copy, make_publisher, track_row
from tests.upload_validation_fixtures import item_row, make_worker, stage_item


def _checker(db: OwnedTestDatabase, music: Path) -> UploadValidationWorker:
    return make_worker(db, music / ".uploads")


def test_music_whose_library_file_is_gone_is_imported_again(
    db: OwnedTestDatabase, music: Path
) -> None:
    library_root(db, music, db.owner_id).mkdir(exist_ok=True)
    lost = library_copy(db, music)
    Path(must(track_row(db, lost))["file_path"]).unlink()
    staged = import_without_review(db, stage_item(db, music / ".uploads"))
    before = item_row(db, staged)
    sql(
        db,
        "INSERT INTO uploaded_files (owner_id, sha256, byte_length, track_uuid, recorded_at)"
        " VALUES (?, ?, ?, ?, 1)",
        (db.owner_id, before["expected_sha256"], before["expected_bytes"], lost),
    )

    assert _checker(db, music).process_one() == "committing"
    importer = make_commit_worker(db, music, after_prepared=make_publisher(db, music))
    assert importer.process_one() == "imported"

    item = item_row(db, staged)
    assert item["state"] == "imported"
    assert item["result_track_uuid"] not in (None, lost)
    remembered = sql(db, "SELECT track_uuid FROM uploaded_files")
    assert [row["track_uuid"] for row in remembered] == [item["result_track_uuid"]]
