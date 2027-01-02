"""Puts back into a tagged copy the tags of the original that ffmpeg left out."""

from collections.abc import Collection
from pathlib import Path


class UnreadableTags(Exception):
    """A block of tags is cut off, broken or of a form that is not read here."""


def put_back_tags(source: Path, dest: Path, edited: Collection[str]) -> None:
    """Add to ``dest``, ffmpeg's copy of ``source``, each tag of ``source`` that it lacks."""
    raise NotImplementedError
