"""Where an edit that writes a track's file may read and place it."""

from pathlib import Path

from app.models.track import Track
from app.services.path_sanitize import PathEscapesRoot, assert_within
from app.services.track_edit_errors import TrackOutsideLibrary


def assert_track_within(track: Track, source: Path, dest: Path, root: Path) -> None:
    """Raise ``TrackOutsideLibrary`` unless the track's file and its new place are both
    inside ``root`` once resolved."""
    for path, new_place in ((source, False), (dest, True)):
        try:
            assert_within(path, root)
        except PathEscapesRoot as error:
            title = track.metadata.title
            raise TrackOutsideLibrary(track.uuid_id, title, new_place=new_place) from error
