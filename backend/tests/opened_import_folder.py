"""A loose import file taken by its name in its opened folder, as the ingest hands it on."""

import os
from collections.abc import Iterator
from contextlib import contextmanager
from pathlib import Path

from app.services.file_ops import OpenedSource


@contextmanager
def opened_import_folder(song: Path) -> Iterator[OpenedSource]:
    folder = os.open(song.parent, os.O_RDONLY | os.O_DIRECTORY)
    try:
        found = os.stat(song)
        yield OpenedSource(song, folder, song.name, (found.st_dev, found.st_ino))
    finally:
        os.close(folder)
