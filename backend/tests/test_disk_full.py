"""The one rule that says a disk is full (core/disk_full.py) and the places
that read it: the staging error of a ZIP upload."""

import errno
import sqlite3
from pathlib import Path

from app.core import disk_full
from app.core.disk_full import (
    DISK_FULL_CATEGORY,
    NO_SPACE_TEXT,
    is_disk_full,
    output_says_disk_full,
)
from app.services.ffmpeg_runner import FfmpegError
from app.services.metadata import TagWriteError
from app.services.upload_validation import ValidationFailed
from app.services.upload_zip import _staging_error
from tests.sqlite_helpers import sqlite_error


def test_constants_have_the_agreed_text() -> None:
    assert DISK_FULL_CATEGORY == "disk full"
    assert NO_SPACE_TEXT == "No space left on device"


def test_oserror_with_enospc_or_edquot_is_full() -> None:
    assert is_disk_full(OSError(errno.ENOSPC, "No space left on device"))
    assert is_disk_full(OSError(errno.EDQUOT, "Disc quota exceeded"))


def test_oserror_with_another_errno_is_not_full() -> None:
    assert not is_disk_full(OSError(errno.EACCES, "Permission denied"))


def test_sqlite_full_is_full_and_locked_is_not() -> None:
    assert is_disk_full(sqlite_error("database or disk is full"))
    assert not is_disk_full(sqlite_error("database is locked"))


def test_sqlites_result_code_says_a_full_disk_whatever_the_sentence() -> None:
    assert is_disk_full(sqlite_error("another sentence", code=sqlite3.SQLITE_FULL))
    assert not is_disk_full(sqlite_error("no such column: database or disk is full"))


def test_ffmpeg_error_of_the_category_is_full() -> None:
    assert is_disk_full(FfmpegError("ffmpeg exited 1: x", category=DISK_FULL_CATEGORY))
    assert not is_disk_full(FfmpegError("ffmpeg exited 1: x", category="exit 1"))


def test_wrapper_is_full_through_its_cause() -> None:
    try:
        try:
            raise FfmpegError("ffmpeg exited 1: x", category=DISK_FULL_CATEGORY)
        except FfmpegError as error:
            raise TagWriteError("tag write failed") from error
    except TagWriteError as wrapped:
        assert is_disk_full(wrapped)
    try:
        raise TagWriteError("tag write failed")
    except TagWriteError as plain:
        assert not is_disk_full(plain)


def test_cause_is_followed_once_only() -> None:
    inner = OSError(errno.ENOSPC, "full")
    middle = RuntimeError("middle")
    middle.__cause__ = inner
    outer = RuntimeError("outer")
    outer.__cause__ = middle
    assert is_disk_full(middle)
    assert not is_disk_full(outer)


def test_output_says_disk_full_on_text_and_bytes() -> None:
    assert output_says_disk_full("av_interleaved_write_frame(): No space left on device")
    assert output_says_disk_full(b"Error writing: No space left on device\n")
    assert not output_says_disk_full("Invalid data found")
    assert not output_says_disk_full(b"")
    assert not output_says_disk_full("")


def test_module_imports_nothing_from_the_app() -> None:
    source = Path(disk_full.__file__).read_text(encoding="utf-8")
    assert "from app" not in source and "import app" not in source


def test_staging_error_maps_a_full_disk_to_the_upload_answer() -> None:
    mapped = _staging_error(OSError(errno.ENOSPC, "No space left on device"))
    assert isinstance(mapped, ValidationFailed)
    assert mapped.error.code == "insufficient_storage"
    assert mapped.error.message == "The server ran out of disk space while receiving the upload."


def test_staging_error_maps_another_oserror_to_a_write_failure() -> None:
    mapped = _staging_error(OSError(errno.EACCES, "Permission denied"))
    assert isinstance(mapped, ValidationFailed)
    assert mapped.error.code == "upload_write_failed"
