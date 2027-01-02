"""Giving a storage reservation back never fails the work it was held for: a
release the database refuses is one log line, and the outcome stays."""

import logging
from pathlib import Path
from typing import NoReturn

import pytest

import app.services.conversion as conv_mod
import tests.conversion_fixtures as conv
from app.core.storage_purposes import CONVERSION
from app.services.metadata import TagWriteError
from tests.database_fixtures import OwnedTestDatabase
from tests.rows import must
from tests.sqlite_helpers import sqlite_error
from tests.test_conversion_reservation import _real_world
from tests.upload_commit_fixtures import (
    FakeTagWriter,
    accept,
    journal,
    make_commit_worker,
    make_ledger,
    ready_item,
    reservations,
)
from tests.upload_validation_fixtures import FakeProbe, item_row
from tests.upload_zip_fixtures import Entry, make_expander, stage_zip, zip_worker

LINE = "storage reservation not released (OperationalError)"


def _busy_release(db: OwnedTestDatabase, monkeypatch: pytest.MonkeyPatch) -> None:
    def release(reservation_id: int) -> NoReturn:
        raise sqlite_error("database is locked")

    monkeypatch.setattr(db, "release_storage", release)


def _release_lines(caplog: pytest.LogCaptureFixture) -> list[str]:
    return [r.getMessage() for r in caplog.records if "reservation" in r.getMessage()]


def test_a_release_answers_whether_the_reservation_is_gone(
    db: OwnedTestDatabase,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
) -> None:
    ledger = make_ledger(db, tmp_path)
    first = ledger.reserve(owner_id=db.owner_id, purpose=CONVERSION, nbytes=5, subject_ref="1")
    ledger.reserve(owner_id=db.owner_id, purpose=CONVERSION, nbytes=7, subject_ref="2")

    with caplog.at_level(logging.INFO):
        assert ledger.release_or_leave(first) is True
        assert ledger.release_or_leave(first) is True  # gone already: nothing is still held
        assert _release_lines(caplog) == []
        [held] = reservations(db, db.owner_id)
        _busy_release(db, monkeypatch)
        assert ledger.release_or_leave(first + 1) is False

    assert _release_lines(caplog) == [LINE]
    assert reservations(db, db.owner_id) == [held]


def test_a_finished_conversion_stays_done(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    db, _orch, coordinator, _spy, _track, _source, dest, job_id = _real_world(
        tmp_path, "flac_to_aac", monkeypatch
    )
    _busy_release(db, monkeypatch)

    with caplog.at_level(logging.INFO):
        conv._run_submitted(coordinator)

    assert must(db.get_conversion_job(job_id))["status"] == "done"
    assert dest.exists()
    assert _release_lines(caplog) == [LINE]
    assert conv_mod.CONVERSION in [r["purpose"] for r in reservations(db, db.owner_id)]


def test_an_expanded_archive_stays_expanded(
    db: OwnedTestDatabase,
    tmp_path: Path,
    uploads_root: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
) -> None:
    staged = stage_zip(db, uploads_root, tmp_path, [Entry("a.flac", b"a" * 9)])
    worker = zip_worker(
        db,
        uploads_root,
        tmp_path,
        expander=make_expander(db, uploads_root, tmp_path),
        probe=FakeProbe(),
    )
    _busy_release(db, monkeypatch)

    with caplog.at_level(logging.INFO):
        assert worker.process_one() == "expanded"

    assert item_row(db, staged)["state"] == "expanded"
    assert set(_release_lines(caplog)) == {LINE}


def test_an_import_whose_failure_is_not_recorded_still_gives_its_lease_back(
    db: OwnedTestDatabase,
    music: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
) -> None:
    staged = ready_item(db, music / ".uploads")
    commit = accept(db, staged, write_tags=True, edits={"title": "T"})
    writer = FakeTagWriter()
    writer.raises = TagWriteError("ffmpeg exited 1")
    worker = make_commit_worker(db, music, tag_writer=writer)
    _busy_release(db, monkeypatch)
    monkeypatch.setattr(db, "fail_upload_commit", lambda **kwargs: False)

    with caplog.at_level(logging.INFO):
        assert worker.process_one() == "error"

    assert journal(db, commit)["lease_boot_id"] is None
    assert _release_lines(caplog) == [LINE]


def test_a_given_back_import_keeps_its_reservation_until_the_release_lands(
    db: OwnedTestDatabase,
    music: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
) -> None:
    accept(db, ready_item(db, music / ".uploads"))
    ledger = make_ledger(db, music)
    worker = make_commit_worker(db, music, ledger=ledger)
    state = must(worker.claim(None))
    held = ledger.reserve(owner_id=db.owner_id, purpose=CONVERSION, nbytes=5, subject_ref="1")
    state.reservation_id = held

    with monkeypatch.context() as busy, caplog.at_level(logging.INFO):
        _busy_release(db, busy)
        worker.give_back(state)

    assert state.reservation_id == held
    assert _release_lines(caplog) == [LINE]
    worker.give_back(state)
    assert state.reservation_id is None
    assert "conversion" not in [r["purpose"] for r in reservations(db, db.owner_id)]
