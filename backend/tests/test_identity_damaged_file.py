"""A tag write must leave the sound as it was: a changed sound is reported."""

import logging
from pathlib import Path

import pytest

from tests.database_fixtures import make_db
from tests.identity_worker_fakes import make_worker
from tests.identity_worker_fixtures import DIGEST_A, add_track
from tests.owned_database import OwnedTestDatabase


@pytest.fixture
def db(tmp_path: Path) -> OwnedTestDatabase:
    return make_db(tmp_path)


@pytest.mark.parametrize("fp_state", ["current", "pending", "unavailable"])
def test_a_sound_changed_by_a_tag_edit_is_told_to_the_operator(
    db: OwnedTestDatabase, tmp_path: Path, caplog: pytest.LogCaptureFixture, fp_state: str
) -> None:
    path = tmp_path / "Private Song.flac"
    path.write_bytes(b"not the sound that was there")
    uuid_id = add_track(
        db,
        path,
        identity={"exact_kind": "pcm_sha256", "exact_digest": DIGEST_A, "fp_state": fp_state},
    )

    with caplog.at_level(logging.INFO):
        make_worker(db).process_one()

    assert [(r.name, r.getMessage()) for r in caplog.records if r.levelno >= logging.WARNING] == [
        (
            "uvicorn.error",
            f"audio identity: the sound of track {uuid_id} is no longer what it was before "
            "the last edit of its tags; the file may be damaged",
        )
    ]
