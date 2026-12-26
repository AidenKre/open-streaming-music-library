"""The music disk leaves while the server runs: a waiting upload is not refused,
and it goes on once the disk is back."""

import errno
from collections.abc import Callable
from pathlib import Path
from typing import NoReturn

from app.services.disk_marks import MARK_FILE, MARK_KEY
from tests.database_fixtures import OwnedTestDatabase
from tests.upload_commit_fixtures import accept, journal, make_commit_worker, ready_item
from tests.upload_publish_fixtures import make_publisher
from tests.upload_validation_fixtures import detected, item_row, make_worker, stage_item

MARK = "m" * 32


class Disk:
    """The music folder of a marked library; ``leave`` takes its files away."""

    def __init__(self, db: OwnedTestDatabase, music: Path) -> None:
        self.mark = music / MARK_FILE
        self.uploads = music / ".uploads"
        self.away = music / ".away"
        db.set_setting(MARK_KEY, MARK)
        self.mark.write_text(MARK)

    def leave(self) -> None:
        self.mark.unlink()
        self.uploads.rename(self.away)

    def come_back(self) -> None:
        self.away.rename(self.uploads)
        self.mark.write_text(MARK)


def _leaving(disk: Disk) -> Callable[..., NoReturn]:
    def step(*args: object, **kwargs: object) -> NoReturn:
        disk.leave()
        raise OSError(errno.EIO, "Input/output error")

    return step


def _state(db: OwnedTestDatabase, staged: dict) -> tuple:
    row = item_row(db, staged)
    return row["state"], row["lease_boot_id"], row["error_code"]


def test_a_file_waiting_to_be_checked_waits_for_the_music_disk(
    db: OwnedTestDatabase, music: Path
) -> None:
    disk = Disk(db, music)
    staged = stage_item(db, disk.uploads, state="validating")
    worker = make_worker(db, disk.uploads)
    disk.leave()

    assert worker.process_one() == "idle"
    assert _state(db, staged) == ("validating", None, None)

    disk.come_back()
    assert worker.process_one() == "review_ready"


def test_a_check_that_loses_the_music_disk_gives_the_file_back(
    db: OwnedTestDatabase, music: Path
) -> None:
    disk = Disk(db, music)
    staged = stage_item(db, disk.uploads, state="validating")

    worker = make_worker(db, disk.uploads, probe=_leaving(disk))

    assert worker.process_one() == "interrupted"
    assert _state(db, staged) == ("validating", None, None)


def test_a_confirmed_import_waits_for_the_music_disk(db: OwnedTestDatabase, music: Path) -> None:
    disk = Disk(db, music)
    commit = accept(db, ready_item(db, disk.uploads))
    worker = make_commit_worker(db, music)
    disk.leave()

    assert worker.process_one() == "idle"
    assert _state(db, commit) == ("committing", None, None)

    disk.come_back()
    assert worker.process_one() == "prepared"


def test_an_import_that_loses_the_music_disk_is_given_back(
    db: OwnedTestDatabase, music: Path
) -> None:
    disk = Disk(db, music)
    commit = accept(db, ready_item(db, disk.uploads, meta=detected()))

    worker = make_commit_worker(db, music, probe=_leaving(disk))

    assert worker.process_one() == "error"
    assert _state(db, commit) == ("committing", None, None)
    assert journal(db, commit)["state"] == "committing"


def test_a_prepared_import_that_loses_the_music_disk_is_not_recorded_as_failed(
    db: OwnedTestDatabase, music: Path
) -> None:
    disk = Disk(db, music)
    commit = accept(db, ready_item(db, disk.uploads))
    publisher = make_publisher(db, music)

    def publish(prepared: dict) -> str:
        disk.leave()
        return publisher(prepared)

    assert make_commit_worker(db, music, after_prepared=publish).process_one() == "error"

    assert _state(db, commit)[0::2] == ("committing", None)
    assert journal(db, commit)["state"] == "prepared"
