"""Plain row builders for tests: tracks, a running conversion job, a storage limit.

``must`` unwraps a read that a test expects to find. Every other name is a function:
no resource is held between calls.
"""

from pathlib import Path
from typing import Literal, TypedDict, Unpack

from app.core.storage_limit import StorageLimitKind
from app.database.database import Database
from app.library import Library
from app.models import Track, TrackMetaData
from tests.owned_database import OwnedTestDatabase

# The bytes of a stand-in audio file (not real FLAC).
MARKER = b"not really flac"


class TrackKeywords(TypedDict, total=False):
    artist: str | None
    album: str | None
    write: bytes | None
    album_artist: str | None
    artist_id: int | None
    album_id: int | None
    year: int | None
    date: str | None
    genre: str | None
    track_number: int | None
    disc_number: int | None
    codec: str | None
    duration: float | None
    bitrate_kbps: float | None
    sample_rate_hz: int | None
    channels: int | None
    has_album_art: bool
    cover_art_id: int | None


def must[T](value: T | None) -> T:
    """``value``, which the test expects to be present: fails when it is ``None``, and
    tells the type checker that it is not."""
    if value is None:
        raise AssertionError("expected a value, got None")
    return value


def track_of(
    # Reason: one caller passes a str; the body needs a Path, so a union does not fit
    path,  # noqa: ANN001
    title: str | None = "Airbag",
    *,
    artist: str | None = "Radiohead",
    album: str | None = "OK Computer",
    write: bytes | None = None,
    **metadata: object,
) -> Track:
    """A ``Track`` at ``path`` with FLAC-shaped tags; ``metadata`` replaces any default.

    The file and its parent folders are created only when ``write`` (the bytes
    of the file) is given.
    """
    if write is not None:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(write)
    fields = {
        "title": title,
        "artist": artist,
        "album": album,
        "codec": "flac",
        "duration": 1.0,
        "bitrate_kbps": 900.0,
        "sample_rate_hz": 44100,
        "channels": 2,
        "track_number": 1,
        "disc_number": 1,
    }
    fields.update(metadata)
    return Track(file_path=path, metadata=TrackMetaData(**fields))


def library_track(
    library: Library, path: Path, *, title: str | None = "Lucky", **metadata: Unpack[TrackKeywords]
) -> Track:
    """A track added through an owner-bound ``Library`` and read back from its row."""
    track = track_of(path, title, **metadata)
    assert library.add_track(track)
    return library.get_track_by_uuid(track.uuid_id)


def running_conversion_job(
    db: OwnedTestDatabase,
    uuid_id: str,
    *,
    codec: str = "aac",
    container: str = "m4a",
    bitrate: int = 256,
) -> int:
    """A conversion job inserted for ``uuid_id`` and moved to running."""
    job_id = db.insert_conversion_job(uuid_id, codec, container, bitrate, base_revision=None)
    assert db.mark_conversion_job_running(job_id)
    return job_id


def set_storage_limit(db: Database, owner_id: int, value: int | Literal["none"]) -> None:
    """Give ``owner_id`` no limit (``"none"``) or a limit of ``value`` bytes."""
    if value == "none":
        db.set_storage_limit(StorageLimitKind.NONE, owner_id=owner_id)
    else:
        db.set_storage_limit(StorageLimitKind.BYTES, value, owner_id=owner_id)
