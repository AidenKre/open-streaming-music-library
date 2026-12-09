"""The publisher records a failure
for an unexpected error anywhere in steps 3-5 (never leaves the item stuck in
``committing``); a ``moved`` journal handed back to it resumes at step 5 (the
in-transaction lookup still decides); a journal ``prepared`` whose final name is
already a second link of its own work file (crash after the link) continues
instead of reading its own link as a collision."""

import os
import sqlite3
from collections.abc import Callable
from pathlib import Path
from typing import NoReturn

import pytest

from app.services.upload_publish import SimulatedCrash
from tests.database_fixtures import OwnedTestDatabase
from tests.rows import must
from tests.upload_commit_fixtures import accept, journal, make_commit_worker, ready_item
from tests.upload_publish_fixtures import RecordingSeam, make_publisher, track_row
from tests.upload_validation_fixtures import item_row


def _crash_at(db: OwnedTestDatabase, music: Path, point: str) -> dict:
    commit = accept(db, ready_item(db, music / ".uploads"))
    worker = make_commit_worker(
        db, music, after_prepared=make_publisher(db, music, seam=RecordingSeam(crash_at=point))
    )
    with pytest.raises(SimulatedCrash):
        worker.process_one()
    return commit


@pytest.mark.parametrize("point", ["after_link", "after_moved_journal", "after_work_unlink"])
def test_a_journal_handed_back_after_a_crash_is_published_once(
    db: OwnedTestDatabase, music: Path, point: str
) -> None:
    commit = _crash_at(db, music, point)
    final = journal(db, commit)["final_path"]

    assert make_publisher(db, music)(journal(db, commit)) == "imported"

    assert item_row(db, commit)["state"] == "imported"
    assert must(track_row(db, commit["track"]))["file_path"] == final
    assert os.path.isfile(final)
    assert not commit["work"].exists()
    assert journal(db, commit)["state"] == "imported"


def test_an_unrelated_file_at_the_final_path_is_still_a_collision_after_a_crash(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit = _crash_at(db, music, "after_link")
    final = journal(db, commit)["final_path"]
    os.unlink(final)
    with open(final, "wb") as f:
        f.write(b"someone else's file")

    assert make_publisher(db, music)(journal(db, commit)) == "failed"

    assert Path(final).read_bytes() == b"someone else's file"
    assert track_row(db, commit["track"]) is None


@pytest.mark.parametrize("method", ["upload_commit_preflight", "mark_upload_commit_moved"])
def test_an_unexpected_error_before_the_insert_is_recorded_as_a_failure(
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch, method: str
) -> None:
    commit = accept(db, ready_item(db, music / ".uploads"))
    version = item_row(db, commit)["review_version"]
    real = getattr(db, method)
    calls = []

    def flaky(**kwargs: object) -> object:
        if not calls:
            calls.append(1)
            raise sqlite3.OperationalError("disk I/O error")
        return real(**kwargs)

    monkeypatch.setattr(db, method, flaky)

    assert (
        make_commit_worker(db, music, after_prepared=make_publisher(db, music)).process_one()
        == "failed"
    )

    item = item_row(db, commit)
    assert (item["state"], item["review_version"], item["error_code"]) == (
        "review_ready",
        version + 1,
        "upload_commit_failed",
    )
    assert journal(db, commit)["state"] == "failed"
    assert track_row(db, commit["track"]) is None
    assert not commit["work"].exists()


def test_a_failure_after_the_link_keeps_the_final_path_in_the_journal(
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The journal invariant startup recovery relies on: a failed journal names
    a final path exactly when this operation placed a file there (here: the
    link happened, the moved journal write failed, then the process died before
    the clean-up)."""
    commit = accept(db, ready_item(db, music / ".uploads"))

    def broken(**kwargs: object) -> NoReturn:
        raise sqlite3.OperationalError("disk I/O error")

    monkeypatch.setattr(db, "mark_upload_commit_moved", broken)
    seam = RecordingSeam(crash_at="after_failure_journal")
    worker = make_commit_worker(db, music, after_prepared=make_publisher(db, music, seam=seam))

    with pytest.raises(SimulatedCrash):
        worker.process_one()

    row = journal(db, commit)
    assert row["state"] == "failed"
    assert row["final_path"] is not None
    assert os.path.isfile(row["final_path"])


def test_a_resumed_publish_syncs_the_folders_an_earlier_attempt_made(
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """A crash after the link, before any sync: the next attempt finds its own link
    and made no folder itself, yet the folders above the final name must be durable
    before the journal says moved."""
    from pathlib import Path

    from app.services.upload_receipt import ReceiptFiles

    commit = _crash_at(db, music, "after_link")
    final = Path(journal(db, commit)["final_path"])
    events = []
    real_sync = ReceiptFiles.sync_dir
    real_moved: Callable[..., bool] = db.mark_upload_commit_moved

    def sync_dir(self: ReceiptFiles, path: Path) -> None:
        events.append(("sync", Path(path).resolve()))
        return real_sync(self, path)

    def moved(**kwargs: object) -> bool:
        events.append(("moved",))
        return real_moved(**kwargs)

    monkeypatch.setattr(ReceiptFiles, "sync_dir", sync_dir)
    monkeypatch.setattr(db, "mark_upload_commit_moved", moved)

    assert make_publisher(db, music)(journal(db, commit)) == "imported"

    synced = {e[1] for e in events[: events.index(("moved",))] if e[0] == "sync"}
    assert {
        final.parent.resolve(),
        final.parent.parent.resolve(),
        final.parent.parent.parent.resolve(),
    } <= synced
