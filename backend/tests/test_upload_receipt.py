"""A receipt that cannot write its file tells the operator once per step and
system error, never with a path (the person's answer is unchanged)."""

import errno
import logging
from pathlib import Path
from typing import NoReturn

import pytest

from tests.conftest import AppClient
from tests.sqlite_helpers import sqlite_error
from tests.test_upload_receipt_api import (
    DATA,
    FaultyFiles,
    _ledger_with_disk,
    allocate,
    assert_error,
    item_error,
    runtime,
)
from tests.upload_stream import put

OPERATOR = "uvicorn.error"


def _lines(caplog: pytest.LogCaptureFixture) -> list[str]:
    return [
        r.getMessage()
        for r in caplog.records
        if r.name == OPERATOR
        and r.levelno == logging.WARNING
        and "could not be written to the uploads folder" in r.getMessage()
    ]


def test_a_failed_write_step_logs_one_line_per_step_and_error_until_restart(
    client: AppClient, caplog: pytest.LogCaptureFixture
) -> None:
    _batch, [it] = allocate(client, DATA)
    runtime(client).files = FaultyFiles("open_part", OSError(errno.EROFS, "ro"))

    with caplog.at_level(logging.WARNING, logger=OPERATOR):
        first = put(client, it, [DATA])
        second = put(client, it, [DATA])

    assert_error(first, 500, "upload_write_failed", True)
    assert_error(second, 500, "upload_write_failed", True)
    assert item_error(client, it) == ("allocated", "upload_write_failed", 1)
    assert _lines(caplog) == [
        "An upload could not be written to the uploads folder (open the file: EROFS); "
        "the app will send it again."
    ]


def test_another_step_or_error_logs_its_own_line_and_no_line_has_a_path(
    client: AppClient, caplog: pytest.LogCaptureFixture
) -> None:
    _batch, [it] = allocate(client, DATA)

    with caplog.at_level(logging.WARNING, logger=OPERATOR):
        runtime(client).files = FaultyFiles("open_part", OSError(errno.EROFS, "ro"))
        put(client, it, [DATA])
        runtime(client).files = FaultyFiles("write_block", OSError(errno.EIO, "io"))
        put(client, it, [DATA])
        runtime(client).files = FaultyFiles("rename", OSError(errno.ENOSPC, "full"))
        put(client, it, [DATA])

    lines = _lines(caplog)
    assert lines == [
        f"An upload could not be written to the uploads folder ({step}: {name}); "
        "the app will send it again."
        for step, name in (("open the file", "EROFS"), ("write", "EIO"), ("rename", "ENOSPC"))
    ]
    assert all("/" not in line and ".uploads" not in line for line in lines)


def test_a_permission_error_logs_no_line(
    client: AppClient, caplog: pytest.LogCaptureFixture
) -> None:
    _batch, [it] = allocate(client, DATA)
    runtime(client).files = FaultyFiles("open_part", PermissionError(errno.EACCES, "denied"))

    with caplog.at_level(logging.WARNING, logger=OPERATOR):
        put(client, it, [DATA])

    assert _lines(caplog) == []


def test_a_permission_error_is_a_final_refusal_with_one_operator_line_naming_it(
    client: AppClient, caplog: pytest.LogCaptureFixture
) -> None:
    _batch, [it] = allocate(client, DATA)
    runtime(client).files = FaultyFiles(
        "open_part", PermissionError(errno.EACCES, "Permission denied")
    )

    with caplog.at_level(logging.WARNING, logger=OPERATOR):
        sent = put(client, it, [DATA])

    assert_error(sent, 500, "permission_refused", False)
    assert sent.json()["detail"]["message"] == (
        "The server doesn't have permission to store this music. "
        "The server's admin needs to fix it."
    )
    assert item_error(client, it) == ("allocated", "permission_refused", 0)
    lines = [
        r.getMessage()
        for r in caplog.records
        if r.name == OPERATOR and r.getMessage().startswith("Permission refused")
    ]
    assert len(lines) == 1
    assert "open the file for writing" in lines[0] and "Permission denied" in lines[0]


def _permission_lines(caplog: pytest.LogCaptureFixture) -> list[str]:
    return [
        r.getMessage()
        for r in caplog.records
        if r.name == OPERATOR and r.getMessage().startswith("Permission refused")
    ]


class _UserFolderRefusesFolders(FaultyFiles):
    """The user's uploads folder exists and refuses a folder made in it: the
    batch's folder, as the system's own mkdir names it."""

    def __init__(self) -> None:
        super().__init__("", OSError())
        self.made: list[Path] = []

    def make_dir(self, path: Path) -> NoReturn:
        self.made.append(path)
        raise PermissionError(errno.EACCES, "Permission denied", str(path.parent))


def test_a_user_folder_that_refuses_folders_is_named_once_for_every_file_sent(
    client: AppClient, caplog: pytest.LogCaptureFixture
) -> None:
    contents = (DATA, DATA + b" two", DATA + b" three")
    _batch, items = allocate(client, *contents)
    files = _UserFolderRefusesFolders()
    runtime(client).files = files

    with caplog.at_level(logging.WARNING, logger=OPERATOR):
        sent = [put(client, it, [content]) for it, content in zip(items, contents, strict=False)]

    for answer in sent:
        assert_error(answer, 500, "permission_refused", False)
    root = runtime(client).uploads_root
    user_folder = files.made[0].parent.parent.relative_to(root.parent).as_posix()
    assert _permission_lines(caplog) == [
        f'Permission refused for user {files.made[0].parent.parent.name} on "{user_folder}"'
        " in the music folder: the server tried to make a folder in it,"
        ' and the system answered "Permission denied".'
    ]


def test_a_refused_rename_names_the_item_folder_and_the_rename(
    client: AppClient, caplog: pytest.LogCaptureFixture
) -> None:
    _batch, [it] = allocate(client, DATA)
    runtime(client).files = FaultyFiles(
        "rename", PermissionError(errno.EACCES, "Permission denied")
    )

    with caplog.at_level(logging.WARNING, logger=OPERATOR):
        sent = put(client, it, [DATA])

    assert_error(sent, 500, "permission_refused", False)
    lines = _permission_lines(caplog)
    assert len(lines) == 1
    assert f'/{it}" in the music folder: the server tried to rename a file in it,' in lines[0]
    assert ".part" not in lines[0]


# ── a closing write refused by a database error that is neither full nor busy ──


def test_a_closing_write_refused_by_a_database_error_is_done_later(
    client: AppClient, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    from tests.test_upload_receipt_api import (
        _closing_write_refused,
        _next_look,
        _operator_warnings,
        item,
        reservations,
    )

    _batch, [it] = allocate(client, DATA)
    full, clock, waiting, calls = _closing_write_refused(
        client, monkeypatch, error="disk I/O error"
    )
    with caplog.at_level("WARNING", logger="uvicorn.error"):
        sent = put(client, it, [DATA[:-1]], content_length=len(DATA))
        assert_error(sent, 422, "upload_incomplete", True)
        assert item(client, it)["state"] == "receiving"
        full[0] = False
        _next_look(clock, waiting)

    assert calls == ["end", "end", "release"]
    assert item_error(client, it) == ("allocated", "upload_incomplete", 1)
    assert reservations(client) == []
    assert _operator_warnings(caplog) == [
        "An upload's transfer ended, but the database did not record its end (a database error);"
        " it is tried again later."
    ]


def test_a_release_refused_by_a_database_error_is_done_later(
    client: AppClient, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    import sqlite3

    from tests.test_upload_receipt_api import (
        _closing_write_refused,
        _next_look,
        _operator_warnings,
        reservations,
    )

    _batch, [it] = allocate(client, DATA)
    full, clock, waiting, calls = _closing_write_refused(client, monkeypatch)
    full[0] = False
    db = client.app.state.database
    real_release = db.release_storage
    broken = [True]

    def release(reservation_id: int) -> bool:
        calls.append("release")
        if broken[0]:
            raise sqlite3.OperationalError("disk I/O error")
        return real_release(reservation_id)

    monkeypatch.setattr(db, "release_storage", release)
    with caplog.at_level("WARNING", logger="uvicorn.error"):
        put(client, it, [DATA[:-1]], content_length=len(DATA))
        assert len(reservations(client)) == 1
        broken[0] = False
        _next_look(clock, waiting)

    assert reservations(client) == []
    assert _operator_warnings(caplog) == [
        "An upload's reserved space was not given back after its transfer ended (a database error);"
        " it is tried again later."
    ]


# ── the database's own disk is full during the transfer ──


def test_a_full_database_disk_during_progress_is_a_retryable_507_that_waits_for_space(
    client: AppClient, monkeypatch: pytest.MonkeyPatch
) -> None:

    from tests.test_upload_receipt_api import assert_ended_once, spy_slots

    _batch, [it] = allocate(client, DATA)
    slots = spy_slots(client)
    rt = runtime(client)
    ticks = iter(range(0, 10_000, 10))
    monkeypatch.setattr(rt, "monotonic", lambda: float(next(ticks)))

    def full(*args: object, **kwargs: object) -> NoReturn:
        raise sqlite_error("database or disk is full")

    monkeypatch.setattr(client.app.state.database, "record_upload_progress", full)

    sent = put(client, it, [DATA[:7], DATA[7:]])

    assert_error(sent, 507, "insufficient_storage", True)
    assert item_error(client, it) == ("allocated", "insufficient_storage", 1)
    assert_ended_once(client, it, slots)


@pytest.mark.parametrize(
    ("code", "free", "fault"),
    [
        ("insufficient_storage", len(DATA) - 1, None),
        ("free_space_unknown", None, None),
        ("insufficient_storage", None, errno.ENOSPC),
    ],
    ids=["too_little_before", "unknown_before", "full_while_writing"],
)
def test_a_refusal_for_lack_of_room_names_a_five_minute_wait(
    client: AppClient, code: str, free: int | None, fault: int | None
) -> None:
    _batch, [it] = allocate(client, DATA)
    if fault is None:
        error = OSError("no statvfs") if free is None else None
        runtime(client).ledger = _ledger_with_disk(client, free=free, error=error)
    else:
        runtime(client).files = FaultyFiles("write_block", OSError(fault, "No space left"))

    sent = put(client, it, [DATA])

    assert_error(sent, 507, code, True)
    assert sent.headers["retry-after"] == "300"
    assert sent.json()["detail"]["retry_after_s"] == 300
