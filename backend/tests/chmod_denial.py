"""Whether ``chmod`` takes access away here, and a way to take it for a while.

A test whose fault is a permission that ``chmod`` takes away carries
``requires_chmod_denial`` or uses ``without_access``. Where chmod does not deny
(the tests run as root, or the file system ignores mode bits) such a test is
skipped, never run to a false pass or a false failure. The check is a probe of
what chmod does here, not a user-id test.
"""

import contextlib
import functools
import os
import stat
import tempfile
from collections.abc import Iterator
from pathlib import Path

import pytest

CHMOD_SKIP_REASON = "chmod does not deny access here (root, or mode bits not enforced)"


def probe_chmod_denial() -> bool:
    """Whether chmod takes access away here: a folder made read-only refuses a
    new file and a file made unreadable refuses a read. Runs the probe again on
    every call, in a fresh temporary folder."""
    with tempfile.TemporaryDirectory(prefix="osml-chmod-probe-") as tmp:
        folder = os.path.join(tmp, "folder")
        os.mkdir(folder)
        probe = os.path.join(folder, "probe")
        with open(probe, "wb") as f:
            f.write(b"x")
        os.chmod(probe, 0)
        os.chmod(folder, 0o555)
        try:
            try:
                with open(os.path.join(folder, "new"), "wb"):
                    pass
                write_refused = False
            except PermissionError:
                write_refused = True
            try:
                with open(probe, "rb"):
                    pass
                read_refused = False
            except PermissionError:
                read_refused = True
            return write_refused and read_refused
        finally:
            os.chmod(folder, 0o755)
            os.chmod(probe, 0o644)


@functools.cache
def chmod_denies() -> bool:
    """``probe_chmod_denial`` once per test process (the answer is the machine's,
    the same for every test)."""
    return probe_chmod_denial()


@contextlib.contextmanager
def without_access(path: Path) -> Iterator[None]:
    """``path`` at mode 000, and its old mode again afterwards. Skips the test
    where chmod does not deny."""
    if not chmod_denies():
        pytest.skip(CHMOD_SKIP_REASON)
    mode = stat.S_IMODE(path.stat().st_mode)
    path.chmod(0)
    try:
        yield
    finally:
        path.chmod(mode)
