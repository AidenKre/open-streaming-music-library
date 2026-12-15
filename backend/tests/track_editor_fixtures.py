"""Shared setup of the tag-editor tests: a test database, the test owner's
library, a tiny real AAC file made by ffmpeg, and a catalog row for it."""

import subprocess
from pathlib import Path

from app.library import Library
from app.models.track import Track
from tests.database_fixtures import make_db
from tests.owned_database import OwnedTestDatabase
from tests.rows import track_of


def _make_audio(path: Path, **tags: object) -> None:
    """Generate a tiny real AAC/m4a file with the given tags via ffmpeg."""
    path.parent.mkdir(parents=True, exist_ok=True)
    cmd = [
        "ffmpeg",
        "-hide_banner",
        "-loglevel",
        "error",
        "-y",
        "-f",
        "lavfi",
        "-i",
        "sine=frequency=440:duration=0.3",
        "-c:a",
        "aac",
    ]
    for k, v in tags.items():
        cmd += ["-metadata", f"{k}={v}"]
    cmd.append(str(path))
    subprocess.run(cmd, check=True)


def _lib(db: OwnedTestDatabase) -> Library:
    """The test owner's Library (request-path services take one per call)."""
    root = db.context.database_path.parent / "music" / "owner"
    return Library(db, db.owner_id, root=root)


def _db(tmp_path: Path) -> OwnedTestDatabase:
    return make_db(tmp_path, name="database.db")


def _add_track(
    db: OwnedTestDatabase,
    file_path: Path | str,
    title: str | None,
    artist: str | None,
    album: str | None = None,
) -> Track:
    track = track_of(
        file_path,
        title,
        artist=artist,
        album=album,
        codec="aac",
        duration=1.0,
        bitrate_kbps=128.0,
        sample_rate_hz=44100,
        channels=2,
        track_number=None,
        disc_number=None,
    )
    assert db.add_track(track)
    return track
