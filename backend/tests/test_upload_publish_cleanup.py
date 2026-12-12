"""Cleanup after the import commits: source, work copy and journal are removed
only once the receipt is durable and each removal is verified. The staged
source is removed and, only once it is verifiably gone, the item's
``source_path`` is cleared and its ``upload_source`` row released in one
transaction. The journal row stays as
the operation's durable record (its receipt replays 200). Crash seam:
``after_source_removed``."""

import os
from pathlib import Path

import pytest

from app.services.upload_publish import SimulatedCrash
from app.services.upload_receipt import ReceiptFiles
from tests.database_fixtures import OwnedTestDatabase
from tests.upload_commit_fixtures import (
    accept,
    journal,
    make_commit_worker,
    ready_item,
    reservations,
)
from tests.upload_publish_fixtures import RecordingSeam, make_publisher
from tests.upload_validation_fixtures import item_row


def _source_rows(db: OwnedTestDatabase, commit: dict) -> list[dict]:
    return [
        r
        for r in reservations(db, commit["owner_id"])
        if r["purpose"] == "upload_source" and r["subject_ref"] == commit["item_uuid"]
    ]


def _run(db: OwnedTestDatabase, music: Path, **kwargs: object) -> object:
    return make_commit_worker(
        db, music, after_prepared=make_publisher(db, music, **kwargs)
    ).process_one()


def test_an_import_gives_the_staged_source_back(db: OwnedTestDatabase, music: Path) -> None:
    commit = accept(db, ready_item(db, music / ".uploads"))

    assert _run(db, music) == "imported"

    assert not commit["source"].exists()
    item = item_row(db, commit)
    assert item["state"] == "imported"
    assert item["source_path"] is None
    assert _source_rows(db, commit) == []
    assert reservations(db, commit["owner_id"]) == []  # nothing staged is counted any more
    assert journal(db, commit)["state"] == "imported"
    assert os.path.isfile(journal(db, commit)["final_path"])


def test_a_source_that_cannot_be_removed_stays_counted(
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    commit = accept(db, ready_item(db, music / ".uploads"))
    from app.services import upload_publish

    real = upload_publish.remove_verified

    def keep_source(files: ReceiptFiles, path: Path) -> bool:
        if str(path) == str(commit["source"]):
            return False
        return real(files, path)

    monkeypatch.setattr(upload_publish, "remove_verified", keep_source)

    assert _run(db, music) == "imported"

    assert commit["source"].exists()
    assert item_row(db, commit)["source_path"] == str(commit["source"])
    assert len(_source_rows(db, commit)) == 1


def test_a_source_path_outside_the_owners_stage_is_never_removed(
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    """A prepared journal whose source path is not in the owner's stage: the
    import still lands, the file there is never removed, nothing is released."""
    from app.services.upload_publish import UploadPublisher

    commit = accept(db, ready_item(db, music / ".uploads"))
    foreign = tmp_path / "elsewhere.flac"
    foreign.write_bytes(b"not ours")
    real = UploadPublisher._remove_source

    def tampered(self: UploadPublisher, prepared: dict) -> None:
        return real(self, {**dict(prepared), "source_path": str(foreign)})

    monkeypatch.setattr(UploadPublisher, "_remove_source", tampered)

    assert _run(db, music) == "imported"

    assert foreign.read_bytes() == b"not ours"
    assert item_row(db, commit)["source_path"] == str(commit["source"])
    assert len(_source_rows(db, commit)) == 1


def test_a_crash_after_the_source_removal_leaves_the_row_for_recovery(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit = accept(db, ready_item(db, music / ".uploads"))
    seam = RecordingSeam(crash_at="after_source_removed")

    with pytest.raises(SimulatedCrash):
        _run(db, music, seam=seam)

    assert not commit["source"].exists()
    assert item_row(db, commit)["state"] == "imported"
    assert item_row(db, commit)["source_path"] == str(commit["source"])
    assert len(_source_rows(db, commit)) == 1
    assert seam.points[-2:] == ["after_insert_commit", "after_source_removed"]


def test_a_conflict_keeps_the_source(db: OwnedTestDatabase, music: Path) -> None:
    from tests.upload_publish_fixtures import library_track

    commit = accept(db, ready_item(db, music / ".uploads"))
    library_track(db, music)

    assert _run(db, music) == "duplicate_conflict"

    assert commit["source"].exists()
    assert item_row(db, commit)["source_path"] == str(commit["source"])
    assert len(_source_rows(db, commit)) == 1
