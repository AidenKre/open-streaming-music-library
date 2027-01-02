"""A path the file system refuses to describe."""

import os
from collections.abc import Callable
from pathlib import Path

import pytest


def refuse_looks_at(
    monkeypatch: pytest.MonkeyPatch, path: Path, error: int, *, only_through_links: bool = False
) -> None:
    """Every stat and lstat of ``path`` fails with ``error``. With ``only_through_links``
    its lstat answers: the path is a link whose target cannot be examined."""

    def refusing[**P](real: Callable[P, os.stat_result]) -> Callable[P, os.stat_result]:
        def look(*args: P.args, **kwargs: P.kwargs) -> os.stat_result:
            follows = kwargs.get("follow_symlinks", real is not real_lstat)
            if str(args[0]) == str(path) and (follows or not only_through_links):
                raise OSError(error, os.strerror(error), str(path))
            return real(*args, **kwargs)

        return look

    real_lstat = os.lstat
    monkeypatch.setattr(os, "stat", refusing(os.stat))
    monkeypatch.setattr(os, "lstat", refusing(real_lstat))
