"""An import that met a busy database and that the full disk then does not let the server
give back: it waits on the list of waiting work, not for the next start."""

from collections.abc import Callable, Iterator
from pathlib import Path
from typing import NoReturn

import pytest

from app.services.waiting_work import LOOK_INTERVAL_S, WaitingWork
from app.services.work_pool import BUSY_RETRY_S
from tests.database_fixtures import OwnedTestDatabase
from tests.sqlite_helpers import sqlite_error
from tests.upload_commit_fixtures import (
    BOOT,
    CommitPool,
    accept,
    detected,
    journal,
    ready_item,
)
from tests.upload_publish_fixtures import make_publisher
from tests.upload_validation_fixtures import item_row


@pytest.fixture
def pool(db: OwnedTestDatabase) -> Iterator[CommitPool]:
    setup = CommitPool(db)
    yield setup
    setup.close()


def _no_room_question(path: Path) -> NoReturn:
    raise AssertionError("this wait asks no room question")


def _leases(db: OwnedTestDatabase, commit: dict) -> tuple[object, object]:
    return item_row(db, commit)["lease_boot_id"], journal(db, commit)["lease_boot_id"]


def test_an_import_the_full_disk_kept_from_being_given_back_is_imported_once_there_is_room(
    db: OwnedTestDatabase, music: Path, pool: CommitPool, monkeypatch: pytest.MonkeyPatch
) -> None:
    meta = detected("mp3", mime="audio/mpeg", container="mp3")
    commit = accept(db, ready_item(db, music / ".uploads", meta=meta))
    waiting = WaitingWork(clock=lambda: 0.0, reader=_no_room_question)
    worker = pool.worker(db, music, after_prepared=make_publisher(db, music), waiting_work=waiting)
    waited: list[float | None] = []
    monkeypatch.setattr(worker, "_wait", waited.append)
    prepare: Callable[..., dict | None] = db.prepare_upload_commit
    release: Callable[..., None] = db.release_upload_commit_lease
    full, releases = [True], []

    def busy_prepare(**kwargs: object) -> NoReturn:
        monkeypatch.setattr(db, "prepare_upload_commit", prepare)
        raise sqlite_error("database is locked")

    def release_with_room(**kwargs: object) -> None:
        releases.append(full[0])
        if full[0]:
            raise sqlite_error("database or disk is full")
        release(**kwargs)

    monkeypatch.setattr(db, "prepare_upload_commit", busy_prepare)
    monkeypatch.setattr(db, "release_upload_commit_lease", release_with_room)
    pool.level.refresh()

    worker.run_step()

    assert releases == [True] * 24
    assert waited == [BUSY_RETRY_S] * 24  # between the tries, then once for the busy step
    assert _leases(db, commit) == (BOOT, BOOT)

    waiting.pass_due(LOOK_INTERVAL_S)
    worker.run_step()
    assert (len(releases), _leases(db, commit)) == (25, (BOOT, BOOT))  # still full: waits again

    full[0] = False
    waiting.pass_due(2 * LOOK_INTERVAL_S)
    worker.run_step()
    assert (len(releases), _leases(db, commit)) == (26, (None, None))

    pool.level.refresh()
    worker.run_step()
    assert item_row(db, commit)["state"] == "imported"

    waiting.pass_due(3 * LOOK_INTERVAL_S)
    worker.run_step()
    assert len(releases) == 26  # nothing waits any more
