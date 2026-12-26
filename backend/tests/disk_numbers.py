"""A disk that answers other numbers for the same files, as a network share, a
pooled disk or a volume mounted again does."""

import os
from collections.abc import Callable
from typing import Any, cast

import pytest


def shifted(
    look: Callable[..., os.stat_result], *, device: int = 0, inode: int = 0, mtime_ns: int = 0
) -> Callable[..., os.stat_result]:
    """``look`` (``os.lstat`` or its like) with these added to the numbers it answers."""

    def answer(*args: object, **kwargs: object) -> os.stat_result:
        found = look(*args, **kwargs)
        # The ten plain fields, then those a stat result has by name only.
        fields, by_name = cast("tuple[Any, tuple[Any, dict[str, Any]]]", found.__reduce__())[1]
        plain = list(fields)
        plain[1] += inode
        plain[2] += device
        return os.stat_result(
            tuple(plain), {**by_name, "st_mtime_ns": found.st_mtime_ns + mtime_ns}
        )

    return answer


def shift_disk_numbers(
    monkeypatch: pytest.MonkeyPatch, *, device: int = 0, inode: int = 0, mtime_ns: int = 0
) -> None:
    """From here on every look at a file adds these to the numbers of the real disk."""
    for name in ("stat", "lstat", "fstat"):
        look = shifted(getattr(os, name), device=device, inode=inode, mtime_ns=mtime_ns)
        monkeypatch.setattr(os, name, look)
