"""A track's library identity and search text, and the columns and mapper of a track row.

A leaf module: the core and the parts import it, and it imports no database module.
"""

import sqlite3
import unicodedata
from pathlib import Path

from app.models.track import Track
from app.models.track_meta_data import TrackMetaData


def effective_artist(album_artist: str | None, artist: str | None) -> str | None:
    """The artist that owns a track's library identity: album_artist wins, then
    artist, else None. Shared by ``add_track``, the metadata-edit spine, and the
    organizer's ``sanitized_destination_path`` so DB identity and on-disk layout are
    computed one way everywhere and can't diverge."""
    if album_artist and album_artist.strip():
        return album_artist.strip()
    if artist and artist.strip():
        return artist.strip()
    return None


_ASCII_LOWER = {code: code + 32 for code in range(ord("A"), ord("Z") + 1)}


def tag_match_key(value: str | None) -> str | None:
    """The key two tags are compared by: NFC, surrounding white space stripped,
    ASCII ``A-Z`` lowered only (as SQLite ``LOWER()`` does, which is how the
    catalog finds an artist or album again). Empty is ``None``, a missing value.
    Two values match when both are ``None`` or both are present and equal."""
    if value is None:
        return None
    key = unicodedata.normalize("NFC", value).strip()
    if not key:
        return None
    return key.translate(_ASCII_LOWER)


def _library_identity(
    artist: str | None, album: str | None, album_artist: str | None
) -> tuple[str | None, str | None]:
    """A track's library identity from its tags: the effective artist (see
    ``effective_artist``) and the album name, stripped as the artist's is (None
    when blank). Derived here only, for insert, edit and the search text."""
    album_name = album.strip() if album is not None else ""
    return effective_artist(album_artist, artist), album_name or None


def _track_search_text(
    title: str | None,
    artist: str | None,
    album: str | None,
    album_artist: str | None,
) -> tuple[str, str, str]:
    """The (title, artist_name, album_name) a track's ``fts_tracks`` row holds.
    The table is contentless: a row is removed only by repeating exactly this
    text, so insert, edit and delete all derive it here from the stored tags."""
    effective, album_name = _library_identity(artist, album, album_artist)
    return title or "", effective or "", album_name or ""


def _row_to_track(row: sqlite3.Row) -> Track:
    metadata = TrackMetaData(
        title=row["title"],
        artist=row["artist"],
        album=row["album"],
        album_artist=row["album_artist"],
        artist_id=row["artist_id"],
        album_id=row["album_id"],
        year=row["year"],
        date=row["date"],
        genre=row["genre"],
        track_number=row["track_number"],
        disc_number=row["disc_number"],
        codec=row["codec"],
        duration=row["duration"],
        bitrate_kbps=row["bitrate_kbps"],
        sample_rate_hz=row["sample_rate_hz"],
        channels=row["channels"],
        has_album_art=bool(row["has_album_art"]),
        cover_art_id=row["cover_art_id"],
    )
    keys = row.keys()
    return Track(
        uuid_id=row["uuid_id"],
        file_path=Path(row["file_path"]),
        metadata=metadata,
        created_at=row["created_at"],
        last_updated=row["last_updated"],
        revision=row["revision"] if "revision" in keys else 0,
        owner_id=row["owner_id"] if "owner_id" in keys else None,
        master_size=row["file_size"],
        bits_per_sample=row["bits_per_sample"],
        file_version=row["file_version"],
    )


TRACK_SELECT_COLUMNS = (
    "tm.uuid_id, tm.title, tm.artist, tm.album, tm.album_artist, "
    'tm.artist_id, tm.album_id, tm."year", tm."date", tm.genre, '
    "tm.track_number, tm.disc_number, tm.codec, tm.duration, "
    "tm.bitrate_kbps, tm.sample_rate_hz, tm.channels, "
    "tm.has_album_art, tm.cover_art_id, t.file_path, "
    "t.created_at, t.last_updated, t.revision, t.owner_id, t.file_size, t.bits_per_sample, "
    "t.file_version"
)


CONVERSION_JOB_COLUMNS = (
    "id, uuid_id, target_codec, target_container, target_bitrate, "
    "base_revision, status, error_text, retryable, batch_id, created_at, updated_at, owner_id"
)

# A track as an import compares it: its stored hash, and ``live``: 0 while a deletion still
# names or journals it. Binds ``DELETION_ITEM_OPEN_STATES``; reads ``tracks t``,
# ``track_audio_identity i`` and ``deletion_journal d``.
TRACK_IDENTITY_SELECT = (
    "SELECT t.uuid_id, t.file_path, i.exact_state, i.exact_kind, i.exact_digest, "
    "i.sample_rate_hz, i.channels, i.bits_per_sample, d.uuid_id IS NULL AND NOT EXISTS "
    "(SELECT 1 FROM deletion_jobs j INDEXED BY idx_deletion_jobs_unfinished "
    "JOIN deletion_job_items p USING (owner_id, operation_uuid) "
    "WHERE j.owner_id = t.owner_id AND j.status = 'accepted' "
    "AND p.uuid_id = t.uuid_id AND p.status IN (?, ?)) AS live "
)
