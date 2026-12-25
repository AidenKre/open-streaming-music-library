"""Plain row builders for tests: tracks, a running conversion job, a storage limit.
And what an owner's library holds, read back: ``stored_tracks``, ``stored_artists``,
``stored_albums``.

``must`` unwraps a read that a test expects to find. Every other name is a function:
no resource is held between calls.
"""

from pathlib import Path
from typing import Literal, NamedTuple, TypedDict, Unpack

from app.core.storage_limit import StorageLimitKind
from app.database.database import Database
from app.library import Library
from app.models import Track, TrackMetaData
from tests.owned_database import OwnedTestDatabase
from tests.sqlite_helpers import sql_rows
from tests.track_removal import database_and_owner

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
    path: Path | str,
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
    path = Path(path)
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


class StoredArtist(NamedTuple):
    id: int
    name: str


class StoredAlbum(NamedTuple):
    id: int
    name: str | None
    artist: str
    artist_id: int
    year: int | None
    is_single_grouping: bool


def stored_tracks(
    target: Library | OwnedTestDatabase, *, owner_id: int | None = None
) -> list[Track]:
    """Every track the owner has. ``target`` as for ``delete_track``."""
    database, owner_id = database_and_owner(target, owner_id)
    uuids = database.get_all_track_uuids(owner_id=owner_id)
    return [must(database.get_track_by_uuid(uuid, owner_id=owner_id)) for uuid in uuids]


def stored_artists(target: Library | OwnedTestDatabase) -> list[StoredArtist]:
    """Every artist row the owner has."""
    database, owner_id = database_and_owner(target, None)
    rows = sql_rows(database, "SELECT id, name FROM artists WHERE owner_id = ?", (owner_id,))
    return [StoredArtist(*row) for row in rows]


def stored_albums(
    target: Library | OwnedTestDatabase, *, artist_id: int | None = None
) -> list[StoredAlbum]:
    """Every album row the owner has, or those of one of the owner's artists."""
    database, owner_id = database_and_owner(target, None)
    rows = sql_rows(
        database,
        "SELECT al.id, al.name, ar.name, al.artist_id, al.year, al.is_single_grouping"
        " FROM albums al JOIN artists ar ON ar.id = al.artist_id WHERE ar.owner_id = ?",
        (owner_id,),
    )
    albums = [StoredAlbum(*row[:5], is_single_grouping=bool(row[5])) for row in rows]
    return [a for a in albums if artist_id in (None, a.artist_id)]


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
