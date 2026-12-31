"""The one rule that says a disk is full (core/disk_full.py) and the places
that read it: the staging error of a ZIP upload."""

import errno
import sqlite3
import sys
from pathlib import Path

from app.core import disk_full
from app.core.disk_full import (
    DISK_FULL_CATEGORY,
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


def test_a_failed_tag_write_is_full_when_its_tool_met_a_full_disk() -> None:
    assert is_disk_full(TagWriteError("tag write failed", category=DISK_FULL_CATEGORY))
    assert not is_disk_full(TagWriteError("tag write failed", category="exit 1"))
    assert not is_disk_full(TagWriteError("tag write failed"))


def test_an_error_is_judged_by_itself_and_not_by_its_cause() -> None:
    wrapper = RuntimeError("wrapper")
    wrapper.__cause__ = OSError(errno.ENOSPC, "full")
    assert not is_disk_full(wrapper)


def test_output_says_disk_full_on_text_and_bytes() -> None:
    assert output_says_disk_full("av_interleaved_write_frame(): No space left on device")
    assert output_says_disk_full(b"Error writing: No space left on device\n")
    assert not output_says_disk_full("Invalid data found")
    assert not output_says_disk_full(b"")
    assert not output_says_disk_full("")


def test_the_tools_sentence_for_a_used_up_quota_says_a_full_disk() -> None:
    sentence = "Disc quota exceeded" if sys.platform == "darwin" else "Disk quota exceeded"

    assert output_says_disk_full(f"av_interleaved_write_frame(): {sentence}")
    assert output_says_disk_full(f"Error writing: {sentence}\n".encode())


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
