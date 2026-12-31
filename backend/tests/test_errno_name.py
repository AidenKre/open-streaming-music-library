"""A system error has one short name: its errno name, else its exception type."""

import errno

import pytest

from app.core.errno_name import errno_name


@pytest.mark.parametrize(
    "error, name",
    [
        (OSError(errno.EACCES, "x"), "EACCES"),
        (OSError(99999, "x"), "OSError"),
        (PermissionError(), "PermissionError"),
        (TimeoutError("slow"), "TimeoutError"),
    ],
    ids=["known", "unknown-number", "no-number", "no-number-subclass"],
)
def test_the_short_name_of_a_system_error(error: OSError, name: str) -> None:
    assert errno_name(error) == name
