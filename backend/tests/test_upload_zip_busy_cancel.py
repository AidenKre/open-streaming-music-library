"""A ZIP cancelled while the write that publishes its unpacked files meets a busy
database: its run is not tried again, so nothing of it is kept."""

from collections.abc import Callable
from pathlib import Path
from typing import NoReturn

import pytest

from app.core.job_runtime import CancelTokens
from app.library import Library
from app.services import upload_zip
from app.services.uploads import cancel
from tests.database_fixtures import OwnedTestDatabase
from tests.sqlite_helpers import sqlite_error
from tests.upload_validation_fixtures import item_row
from tests.upload_zip_fixtures import (
    CallbackFiles,
    Entry,
    children_of,
    files_under,
    make_expander,
    stage_zip,
    zip_worker,
)

SONGS = [Entry(f"{n}.flac", bytes([n]) * 40) for n in (1, 2, 3)]


def test_a_zip_cancelled_at_a_busy_publish_leaves_no_file_and_the_others_keep_theirs(
    db: OwnedTestDatabase, uploads_root: Path, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(upload_zip, "kept_members", upload_zip.KeptMembers())
    tokens, files = CancelTokens(), CallbackFiles()
    expander = make_expander(db, uploads_root, tmp_path, files=files)
    worker = zip_worker(db, uploads_root, tmp_path, expander=expander, tokens=tokens)
    publish: Callable[..., object] = db.finish_upload_expansion
    cancelled: list[str] = []

    def busy(**kwargs: object) -> object:
        for item in cancelled:
            cancel(
                Library(db, db.owner_id), item, now=5000, tokens=tokens, uploads_root=uploads_root
            )
        raise sqlite_error("database is locked")

    monkeypatch.setattr(db, "finish_upload_expansion", busy)

    # The newest is claimed first, so each step unpacks the archive staged just before it.
    waiting = []
    for progress_at in (30, 20):
        waiting.append(stage_zip(db, uploads_root, tmp_path, SONGS, progress_at=progress_at))
        assert worker.process_one() == "busy"
    kept = files_under(uploads_root)
    assert len(kept) == 2 * (1 + 3)

    given_up = stage_zip(db, uploads_root, tmp_path, SONGS, progress_at=10)
    cancelled.append(given_up["item_uuid"])
    assert worker.process_one() == "busy"

    assert item_row(db, given_up)["state"] == "cancelled"
    assert files_under(uploads_root) == kept
    assert {key.item_uuid for key in upload_zip.kept_members._archives} == {
        staged["item_uuid"] for staged in waiting
    }

    monkeypatch.setattr(db, "finish_upload_expansion", publish)
    copied = files.opened
    assert [worker.process_one(), worker.process_one()] == ["expanded", "expanded"]
    assert files.opened == copied
    assert {
        Path(child["source_path"]) for staged in waiting for child in children_of(db, staged)
    } == files_under(uploads_root)


def test_a_cancel_that_comes_while_the_files_are_being_kept_leaves_none(
    db: OwnedTestDatabase, uploads_root: Path, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    tokens = CancelTokens()
    staged = stage_zip(db, uploads_root, tmp_path, SONGS)

    kept = upload_zip.KeptMembers()
    keep: Callable[..., None] = kept.keep

    def cancelled_first(*args: object, **kwargs: object) -> None:
        assert len(files_under(uploads_root)) == 1 + 3
        library = Library(db, db.owner_id)
        cancel(library, staged["item_uuid"], now=5000, tokens=tokens, uploads_root=uploads_root)
        keep(*args, **kwargs)

    def busy(**kwargs: object) -> NoReturn:
        raise sqlite_error("database is locked")

    monkeypatch.setattr(kept, "keep", cancelled_first)
    monkeypatch.setattr(upload_zip, "kept_members", kept)
    monkeypatch.setattr(db, "finish_upload_expansion", busy)

    assert zip_worker(db, uploads_root, tmp_path, tokens=tokens).process_one() == "busy"

    assert item_row(db, staged)["state"] == "cancelled"
    assert files_under(uploads_root) == set()
    assert kept._archives == {}
