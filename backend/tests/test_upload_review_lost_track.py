"""A review never offers, or accepts, a track whose library file is gone."""

import uuid
from pathlib import Path

import pytest

from app.library import Library, library_root
from app.models.uploads import ResolveDuplicateRequest
from app.services import uploads
from app.services.upload_errors import UploadError
from tests.database_fixtures import OwnedTestDatabase
from tests.rows import must
from tests.upload_publish_fixtures import library_copy, track_row
from tests.upload_validation_fixtures import item_row, make_worker, stage_item


def test_a_reviewed_match_without_its_file_is_unavailable_and_cannot_be_used(
    db: OwnedTestDatabase, music: Path
) -> None:
    root = library_root(music, db.get_user(db.owner_id))
    root.mkdir(parents=True, exist_ok=True)
    lost = library_copy(db, music)
    library = Library(db, db.owner_id, root)
    staged = stage_item(db, music / ".uploads")
    make_worker(db, music / ".uploads").process_one()
    Path(must(track_row(db, lost))["file_path"]).unlink()

    shown = uploads.item_out(item_row(db, staged), library)
    check = must(shown.duplicate_check)
    assert [(m.track_uuid, m.available) for m in check.matches] == [(lost, False)]
    request = ResolveDuplicateRequest(
        operation_uuid=uuid.uuid4(),
        expected_review_version=shown.review_version,
        existing_track_uuid=uuid.UUID(lost),
    )
    with pytest.raises(UploadError) as refused:
        uploads.resolve_duplicate(
            library, request, staged["item_uuid"], now=10, uploads_root=music / ".uploads"
        )

    assert refused.value.code == "upload_duplicate_match_unavailable"
    assert item_row(db, staged)["state"] == "review_ready"
    assert staged["source"].exists()
