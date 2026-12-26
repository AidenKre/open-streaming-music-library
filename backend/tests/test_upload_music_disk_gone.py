"""The music disk leaves while the server runs: a waiting upload is not refused,
and it goes on once the disk is back."""

import errno
from collections.abc import Callable
from pathlib import Path
from typing import Any, NoReturn

import pytest

from app.services.disk_marks import MARK_FILE, MARK_KEY
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_worker_fixtures import sql
from tests.upload_commit_fixtures import NOW, accept, journal, make_commit_worker, ready_item
from tests.upload_publish_fixtures import library_copy, make_publisher, upload_rows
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


def _count_releases(db: OwnedTestDatabase, monkeypatch: pytest.MonkeyPatch) -> list[str]:
    released = []
    real = db.release_upload_validation_lease

    # Reason: the real write's keywords are passed through untyped
    def release(**kwargs: Any) -> None:  # noqa: ANN401
        released.append(kwargs["item_uuid"])
        real(**kwargs)

    monkeypatch.setattr(db, "release_upload_validation_lease", release)
    return released


def test_a_check_that_loses_the_music_disk_gives_the_file_back(
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    disk = Disk(db, music)
    staged = stage_item(db, disk.uploads, state="validating")

    worker = make_worker(db, disk.uploads, probe=_leaving(disk))
    released = _count_releases(db, monkeypatch)

    assert worker.process_one() == "interrupted"
    assert _state(db, staged) == ("validating", None, None)
    assert released == [staged["item_uuid"]]


def test_a_check_that_fails_outside_its_run_gives_the_file_back_once(
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    disk = Disk(db, music)
    staged = stage_item(db, disk.uploads, state="validating")
    worker = make_worker(db, disk.uploads)
    claimed = worker.claim(None)
    assert claimed is not None
    released = _count_releases(db, monkeypatch)
    disk.leave()

    assert worker.fail(claimed, RuntimeError("outside the run")) == "interrupted"

    assert released == [staged["item_uuid"]]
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


@pytest.mark.parametrize(
    ("decided_by", "answer"), [("user", "duplicate_conflict"), ("server", "duplicate")]
)
def test_an_import_of_audio_the_library_has_waits_for_the_music_disk(
    db: OwnedTestDatabase, music: Path, decided_by: str, answer: str
) -> None:
    disk = Disk(db, music)
    commit = accept(db, ready_item(db, disk.uploads, meta=detected()))
    sql(db, "UPDATE upload_commit_journal SET decided_by = ?", (decided_by,))
    library_copy(db, music)
    publisher = make_publisher(db, music)
    now = [NOW + 5]

    def publish(prepared: dict) -> str:
        if now[0] == NOW + 5:
            disk.leave()
        return publisher(prepared)

    worker = make_commit_worker(db, music, after_prepared=publish, clock=lambda: now[0])

    assert worker.process_one() == "error"
    assert _state(db, commit)[0::2] == ("committing", None)
    assert journal(db, commit)["state"] == "prepared"
    assert upload_rows(db, commit, "upload_work")
    assert item_row(db, commit)["source_path"] == str(commit["source"])

    disk.come_back()
    now[0] += 60
    assert worker.process_one() == answer
    assert journal(db, commit)["state"] == "duplicate_conflict"
