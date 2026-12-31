"""How a caught error is named in the server's log."""

import errno

import pytest

from app.core import log_text


@pytest.mark.parametrize(
    ("error", "name"),
    [
        (OSError(errno.EROFS, "Read-only file system", "/music/sam/a.flac"), "EROFS"),
        (PermissionError(errno.EACCES, "Permission denied", "/music"), "EACCES"),
        (OSError("/music is not there"), "OSError"),
        (OSError(99999, "a number no system error has"), "OSError"),
        (ValueError("/music/sam/a.flac"), "ValueError"),
    ],
)
def test_an_error_is_named_by_its_errno_else_by_its_type(error: Exception, name: str) -> None:
    assert log_text.error_name(error) == name
