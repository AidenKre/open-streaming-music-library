"""What an import from the review checks and tells: the year and the date of a
reviewed file agree, a staged file that is no longer the received one is refused on
every path, and a full disk is told as that."""

from pathlib import Path

import pytest

from app.core.disk_full import DISK_FULL_CATEGORY
from app.services.audio_identity import AudioIdentity, ExactUnavailable
from app.services.metadata import TagWriteError
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_worker_fixtures import sql
from tests.upload_commit_fixtures import (
    FakeProbe,
    FakeTagWriter,
    accept,
    journal,
    make_commit_worker,
    ready_item,
)
from tests.upload_publish_fixtures import make_publisher, track_row
from tests.upload_validation_fixtures import detected, exact_for, item_row


def _file_of_may_1999() -> dict:
    meta = detected()
    meta["tags"].update(year=1999, date="1999-05-01")
    return meta


@pytest.mark.parametrize(
    "edits, year, date",
    [
        ({"date": "1975-04-01"}, 1975, "1975-04-01"),
        ({"year": 1975}, 1975, "1975"),
        ({"year": 1975, "date": None}, 1975, "1975"),
        ({"date": None}, None, None),
    ],
    ids=["date", "year", "year with the date emptied", "date emptied"],
)
def test_a_year_or_date_corrected_in_the_review_brings_the_other_along(
    db: OwnedTestDatabase, music: Path, edits: dict, year: int | None, date: str | None
) -> None:
    meta = _file_of_may_1999()
    commit = accept(db, ready_item(db, music / ".uploads", meta=meta), edits=edits)
    worker = make_commit_worker(
        db, music, probe=FakeProbe(meta), after_prepared=make_publisher(db, music)
    )

    assert worker.process_one() == "imported"

    rows = sql(
        db,
        "SELECT m.year AS year, m.date AS date, a.name AS album, a.year AS album_year"
        " FROM trackmetadata m JOIN albums a ON a.id = m.album_id WHERE m.uuid_id = ?",
        (commit["track"],),
    )
    assert rows == [{"year": year, "date": date, "album": "OK Computer", "album_year": year}]


def test_a_year_typed_beside_an_emptied_date_is_written_into_the_file(
    db: OwnedTestDatabase, music: Path
) -> None:
    accept(
        db,
        ready_item(db, music / ".uploads", meta=_file_of_may_1999()),
        edits={"year": 1975, "date": None},
        write_tags=True,
    )
    writer = FakeTagWriter()

    assert make_commit_worker(db, music, tag_writer=writer).process_one() == "prepared"

    assert [call["tags"] for call in writer.calls] == [{"date": "1975"}]


GOOD, DAMAGED = b"audio-A", b"audio-B"


def _damaged_commit(
    db: OwnedTestDatabase, music: Path, identity: AudioIdentity | None, edits: dict | None
) -> dict:
    """An accepted import whose staged file changed by one byte after it was received."""
    staged = ready_item(db, music / ".uploads", content=GOOD, identity=identity)
    commit = accept(db, staged, edits=edits, write_tags=edits is not None)
    commit["source"].write_bytes(DAMAGED)
    return commit


def test_a_staged_file_damaged_after_it_was_received_is_refused_on_every_path(
    db: OwnedTestDatabase, music: Path
) -> None:
    no_hash = AudioIdentity(
        exact=ExactUnavailable("failed", "timeout"), tool_versions="ffmpeg 8.1", computed_at=1700
    )
    damaged_before_the_check = AudioIdentity(
        exact=exact_for(DAMAGED), tool_versions="ffmpeg 8.1", computed_at=1700
    )
    tags = {"title": "New"}
    worker = make_commit_worker(db, music, after_prepared=make_publisher(db, music))

    for identity, edits in (
        (None, None),
        (None, tags),
        (no_hash, None),
        (no_hash, tags),
        (damaged_before_the_check, tags),
    ):
        case = (identity, edits)
        commit = _damaged_commit(db, music, identity, edits)

        assert worker.process_one() == "failed", case

        item = item_row(db, commit)
        assert (item["state"], item["error_code"]) == ("failed", "upload_stored_file_changed"), case
        assert commit["source"].read_bytes() == DAMAGED, case
        assert not commit["work"].exists(), case
        assert track_row(db, commit["track"]) is None, case


def test_a_damaged_file_that_the_tag_tool_cannot_read_is_told_as_damaged(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit = _damaged_commit(db, music, None, {"title": "New"})
    writer = FakeTagWriter()
    writer.raises = TagWriteError("tag write failed")

    assert make_commit_worker(db, music, tag_writer=writer).process_one() == "failed"

    item = item_row(db, commit)
    assert (item["state"], item["error_code"]) == ("failed", "upload_stored_file_changed")
    assert writer.calls == []


def test_a_disk_that_runs_full_while_the_tags_are_written_is_told_as_no_room(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit = accept(db, ready_item(db, music / ".uploads"), edits={"title": "New"}, write_tags=True)
    writer = FakeTagWriter()
    writer.raises = TagWriteError("tag write failed", category=DISK_FULL_CATEGORY)

    assert make_commit_worker(db, music, tag_writer=writer).process_one() == "failed"

    item = item_row(db, commit)
    assert (item["state"], item["error_code"], item["error_message"]) == (
        "review_ready",
        "insufficient_storage",
        "The server ran out of disk space while preparing the import.",
    )
    assert journal(db, commit)["error_code"] == "insufficient_storage"
