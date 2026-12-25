"""A ZIP's central directory is parsed once per run of the expander, for the
inspection and for the unpacking together."""

import sqlite3
import zipfile
from collections.abc import Callable
from pathlib import Path
from typing import NoReturn

import pytest

from tests.database_fixtures import OwnedTestDatabase
from tests.sqlite_helpers import sqlite_error
from tests.upload_zip_fixtures import Entry, children_of, make_expander, stage_zip, zip_worker


@pytest.fixture
def root(uploads_root: Path) -> Path:
    return uploads_root


def test_one_run_builds_one_zipfile_for_inspection_and_unpacking(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    staged = stage_zip(
        db, root, tmp_path, [Entry("disc1/01.flac", b"A" * 30), Entry("disc1/02.flac", b"B" * 30)]
    )
    worker = zip_worker(db, root, tmp_path, expander=make_expander(db, root, tmp_path))
    constructed = []
    real_init: Callable[..., None] = zipfile.ZipFile.__init__

    def counting_init(self: zipfile.ZipFile, *args: object, **kwargs: object) -> None:
        constructed.append(args[0])
        real_init(self, *args, **kwargs)

    monkeypatch.setattr(zipfile.ZipFile, "__init__", counting_init)

    assert worker.process_one() == "expanded"

    assert len(constructed) == 1
    assert len(children_of(db, staged)) == 2


def test_an_archive_pushed_out_of_the_busy_cache_has_its_kept_files_removed(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Three archives meet a busy database: the oldest kept entry gives way, and its
    files go with it, since a cancel would no longer find them."""
    import pytest

    from app.core.job_runtime import CancelToken
    from app.services import upload_zip
    from tests.identity_worker_fixtures import make_db
    from tests.upload_validation_fixtures import BOOT, item_row
    from tests.upload_zip_fixtures import files_under

    monkeypatch.setattr(upload_zip, "kept_members", upload_zip.KeptMembers())
    db = make_db(tmp_path)
    root = tmp_path / "music" / ".uploads"
    root.mkdir(parents=True)
    archives = [
        stage_zip(db, root, tmp_path, [Entry("a.flac", bytes(range(40)))], lease=BOOT)
        for _ in range(3)
    ]

    def always_busy(**kw: object) -> NoReturn:
        raise sqlite_error("database is locked")

    monkeypatch.setattr(db, "finish_upload_expansion", always_busy)
    expander = make_expander(db, root, tmp_path)
    token = CancelToken()
    staged_by_archive = []
    for archive in archives:
        before = files_under(root)
        with pytest.raises(sqlite3.OperationalError, match="database is locked"):
            expander(item_row(db, archive), token=token, stopping=lambda: False)
        staged_by_archive.append(files_under(root) - before)
    first, second, third = staged_by_archive

    assert all(len(files) == 1 for files in staged_by_archive)
    assert {key.item_uuid for key in upload_zip.kept_members._archives} == {
        archives[1]["item_uuid"],
        archives[2]["item_uuid"],
    }
    assert not any(path.exists() for path in first)
    assert all(path.exists() for path in second | third)
