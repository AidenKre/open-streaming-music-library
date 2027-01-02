"""The imports an importer keeps to continue, on the list of waiting work: what
it needs for that, and the one journal it reads to continue one."""

import sqlite3
from collections.abc import Callable
from pathlib import Path
from typing import cast

import pytest

from app.database import core
from app.services.upload_commit import UploadCommitWorker
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_worker_fixtures import sql
from tests.upload_commit_fixtures import (
    BOOT,
    FakeCoverArt,
    FakeRegistry,
    accept,
    hand_back,
    make_commit_worker,
    make_ledger,
    ready_item,
)
from tests.upload_publish_fixtures import prepared_commit


@pytest.fixture
def music(tmp_path: Path) -> Path:
    path = tmp_path / "music"
    (path / ".uploads").mkdir(parents=True)
    return path


def test_an_importer_without_a_list_of_waiting_work_cannot_be_built(
    db: OwnedTestDatabase, music: Path
) -> None:
    build = cast(Callable[..., object], UploadCommitWorker)

    with pytest.raises(TypeError, match="waiting_work"):
        build(
            db,
            uploads_root=music / ".uploads",
            music_library_dir=music,
            boot_id=BOOT,
            ledger=make_ledger(db, music),
            cover_art=FakeCoverArt(),
            registry=FakeRegistry(),
        )


def journal_rows_read(monkeypatch: pytest.MonkeyPatch) -> list[str]:
    """The operation of every whole commit journal row the server reads from now on."""
    read: list[str] = []
    real = core.open_connection

    def row(cursor: sqlite3.Cursor, values: tuple) -> sqlite3.Row:
        made = sqlite3.Row(cursor, values)
        if {"reserved_track_uuid", "operation_uuid"} <= set(made.keys()):
            read.append(made["operation_uuid"])
        return made

    def counting(conn: sqlite3.Connection) -> sqlite3.Connection:
        conn.row_factory = row
        return conn

    monkeypatch.setattr(
        core, "open_connection", lambda path, **kwargs: counting(real(path, **kwargs))
    )
    return read


def test_continuing_one_of_three_kept_imports_reads_one_journal_row(
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    ops = [f"{digit * 8}-0000-4000-8000-000000000000" for digit in "321"]
    for op in ops:
        accept(db, ready_item(db, music / ".uploads", content=op.encode()), op=op)
    handed: list = []

    def publisher(prepared: dict) -> str:  # the first run of each cannot record its outcome
        handed.append(prepared["operation_uuid"])
        return "error" if len(handed) <= 3 else "imported"

    worker = make_commit_worker(db, music, after_prepared=publisher)
    assert [worker.process_one() for _ in ops] == ["error"] * 3
    assert sorted(handed) == sorted(ops)
    hand_back(worker)
    assert worker.held_work_level() == "interactive"
    read = journal_rows_read(monkeypatch)

    assert worker.process_one() == "imported"

    assert read == [min(ops)] == handed[3:]
    assert [worker.process_one() for _ in range(2)] == ["imported"] * 2
    hand_back(worker)
    assert worker.process_one() == "idle"
    assert sorted(handed[3:]) == sorted(ops)  # each ends once
    assert worker.held_work_level() is None


def test_one_journal_is_read_by_its_key_only_while_it_can_still_be_resumed(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit = prepared_commit(db, music)

    def read(owner_id: int = commit["owner_id"]) -> str | None:
        row = db.get_upload_commit_journal_to_resume(owner_id=owner_id, operation_uuid=commit["op"])
        return None if row is None else row["state"]

    states = {}
    for state in ("committing", "prepared", "moved", "imported", "duplicate_conflict", "failed"):
        sql(
            db,
            "UPDATE upload_commit_journal SET state = ? WHERE operation_uuid = ?",
            (state, commit["op"]),
        )
        states[state] = read()
    sql(db, "UPDATE upload_commit_journal SET state = 'moved'")

    assert states == {
        "committing": None,
        "prepared": "prepared",
        "moved": "moved",
        "imported": None,
        "duplicate_conflict": None,
        "failed": None,
    }
    assert read(commit["owner_id"] + 1) is None
