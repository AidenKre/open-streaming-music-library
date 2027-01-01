"""For a test of why the editor refused a file: the reason itself, without the track it
is reported for."""

from collections.abc import Iterator
from contextlib import contextmanager

from app.services.track_editor import TrackFileStopsEdit


@contextmanager
def bare_file_errors() -> Iterator[None]:
    try:
        yield
    except TrackFileStopsEdit as stop:
        raise stop.error from None
