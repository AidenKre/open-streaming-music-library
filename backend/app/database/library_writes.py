"""A track's rows and the rows around it, inside a caller's transaction.

A base of ``DatabaseCore`` (``app/database/core.py``). It imports no part and
nothing from ``app.services`` at its top.
"""

import json
import sqlite3
import uuid
from collections.abc import Collection, Mapping
from pathlib import Path
from sqlite3 import Connection
from typing import Literal, NamedTuple

from app.core.invariant import not_none
from app.core.owner import _require_owner
from app.database.errors import CoverArtGone, OwnerMismatch, TrackAlreadyDeleted, TrackNotFound
from app.database.identity_writes import IdentityWrites
from app.database.revisions import Revisions
from app.database.track_paths import TrackPathTaken, _is_taken_path, track_path_values
from app.database.track_rows import _library_identity, _track_search_text, tag_match_key
from app.database.track_writes import SIZE_UNCHANGED, AudioColumns, _SizeUnchanged, _with_path
from app.models.batch_edit import RenamedAlbum
from app.models.track import Track
from app.models.track_meta_data import TrackMetaData

# Which upload commit journal rows keep the cover art they name: ``"any"`` row, any
# but the row of the commit ``(owner_id, operation_uuid)``, or (None) no row.
type KeepIfJournaled = Literal["any"] | tuple[int, str] | None


class _AlbumPlace(NamedTuple):
    """Where a track's tags put it: an artist and an album, or for a track with no
    album (``name`` None) the artist's singles of a year."""

    artist: str
    name: str | None
    year: int | None


def other_artist_named(
    conn: Connection, name: str, *, artist_id: int, owner_id: int
) -> sqlite3.Row | None:
    """The id and name of the owner's artist, other than ``artist_id``, a track with
    the artist ``name`` belongs to."""
    return conn.execute(
        "SELECT id, name FROM artists WHERE owner_id = ? AND name_lower = LOWER(?) AND id != ?",
        (owner_id, name, artist_id),
    ).fetchone()


class LibraryWrites(IdentityWrites, Revisions):
    """The track insert and delete and the rows around a track: transaction primitives of
    ``DatabaseCore``."""

    @staticmethod
    def _delete_cover_art_if_unreferenced_in(
        conn: Connection, cover_art_id: int, *, keep_if_journaled: KeepIfJournaled = None
    ) -> str | None:
        """The file name of the row deleted; None when it is gone, or a track or a
        journal row of ``keep_if_journaled`` still uses it."""
        if keep_if_journaled is None:
            journaled, args = "", ()
        elif keep_if_journaled == "any":
            journaled = (
                " AND NOT EXISTS (SELECT 1 FROM upload_commit_journal WHERE cover_art_id = ?)"
            )
            args = (cover_art_id,)
        else:
            journal_owner, operation_uuid = keep_if_journaled
            journaled = (
                " AND NOT EXISTS (SELECT 1 FROM upload_commit_journal o WHERE o.cover_art_id = ?"
                " AND NOT (o.owner_id = ? AND o.operation_uuid = ?))"
            )
            args = (
                cover_art_id,
                _require_owner(journal_owner),
                str(uuid.UUID(str(operation_uuid))),
            )
        rows = conn.execute(
            # Reason: spliced text is a fixed fragment chosen above; values are bound.
            "DELETE FROM cover_arts WHERE id = ? AND NOT EXISTS "  # noqa: S608
            "(SELECT 1 FROM trackmetadata WHERE cover_art_id = ?)"
            + journaled
            + " RETURNING file_path",
            (cover_art_id, cover_art_id, *args),
        ).fetchall()
        return Path(rows[0]["file_path"]).name if rows else None

    def _insert_track_in(
        self,
        conn: Connection,
        track: Track,
        *,
        owner_id: int,
        fingerprinter_present: bool,
        file_size: int | None,
    ) -> int:
        """Insert a track and its dependent rows inside the caller's transaction.

        Never opens, commits, rolls back or closes a connection; raises on any
        failure. Returns the allocated revision.
        """
        _require_owner(owner_id)
        metadata = track.metadata

        artist_id, album_id = self._upsert_identity(
            conn,
            owner_id,
            metadata.artist,
            metadata.album,
            metadata.album_artist,
            metadata.year,
        )
        self._assert_parents_owned(conn, owner_id, artist_id, album_id)

        # Clear the owner's own stale tombstone so a re-added uuid is not also
        # streamed as a delete. Never another user's tombstone: that one is theirs.
        conn.execute(
            "DELETE FROM track_tombstones WHERE uuid_id = ? AND owner_id = ?",
            (track.uuid_id, owner_id),
        )

        revision = self._next_revision(conn)
        track.revision = revision
        track.owner_id = owner_id
        track.master_size = file_size
        track.bits_per_sample = self._bit_depth(track.audio_identity)
        tracks_entry = (
            track.uuid_id,
            *track_path_values(track.file_path),
            track.created_at,
            track.last_updated,
            revision,
            revision,
            owner_id,
            file_size,
            track.bits_per_sample,
        )
        tracks_sql_query = (
            "INSERT INTO tracks "
            "(uuid_id, file_path, file_path_fold, file_folder_fold, created_at, last_updated, "
            "revision, change_revision, owner_id, file_size, bits_per_sample) "
            "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)"
        )
        try:
            temp = conn.cursor().execute(tracks_sql_query, tracks_entry)
        except sqlite3.IntegrityError as e:
            if _is_taken_path(e):
                raise TrackPathTaken(track.uuid_id) from e
            raise
        track_db_id = not_none(temp.lastrowid, "the new track's id")

        self._require_cover_art_in(conn, metadata.cover_art_id)
        self._insert_trackmetadata_in(
            conn, track_db_id, track.uuid_id, metadata, artist_id, album_id
        )
        self._insert_audio_identity_in(
            conn,
            track.uuid_id,
            track.audio_identity,
            fingerprinter_present=fingerprinter_present,
        )
        return revision

    @staticmethod
    def _require_cover_art_in(conn: Connection, cover_art_id: int | None) -> None:
        """Raise CoverArtGone if a track names a cover art row that is not there."""
        # The write lock is held now: the art row cannot vanish between
        # this check and the commit.
        if (
            cover_art_id is not None
            and conn.execute("SELECT 1 FROM cover_arts WHERE id = ?", (cover_art_id,)).fetchone()
            is None
        ):
            raise CoverArtGone(cover_art_id)

    def _insert_trackmetadata_in(
        self,
        conn: Connection,
        track_db_id: int,
        uuid_id: str,
        metadata: TrackMetaData,
        artist_id: int | None,
        album_id: int | None,
    ) -> None:
        """Insert a new track's metadata row, then its search row."""
        trackmetadata_entry = (
            track_db_id,
            uuid_id,
            metadata.title,
            metadata.artist,
            metadata.album,
            metadata.album_artist,
            artist_id,
            album_id,
            metadata.year,
            metadata.date,
            metadata.genre,
            metadata.track_number,
            metadata.disc_number,
            metadata.codec,
            metadata.duration,
            metadata.bitrate_kbps,
            metadata.sample_rate_hz,
            metadata.channels,
            metadata.has_album_art,
            metadata.cover_art_id,
        )
        trackmetadata_sql_query = (
            "INSERT INTO trackmetadata (track_id, uuid_id, title, artist, album, album_artist, "
            'artist_id, album_id, "year", "date", genre, track_number, disc_number, codec, '
            "duration, "
            "bitrate_kbps, sample_rate_hz, channels, has_album_art, cover_art_id) "
            "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)"
        )
        conn.cursor().execute(trackmetadata_sql_query, trackmetadata_entry)

        self._fts_add_track_in(
            conn,
            track_db_id,
            metadata.title,
            metadata.artist,
            metadata.album,
            metadata.album_artist,
        )

    @staticmethod
    def _assert_parents_owned(
        conn: Connection, owner_id: int, artist_id: int | None, album_id: int | None
    ) -> None:
        """Raise OwnerMismatch unless the linked artist/album belong to owner_id."""
        if (
            artist_id is not None
            and conn.execute(
                "SELECT 1 FROM artists WHERE id = ? AND owner_id = ?",
                (artist_id, owner_id),
            ).fetchone()
            is None
        ):
            raise OwnerMismatch(f"artist {artist_id} is not owned by {owner_id}")
        if (
            album_id is not None
            and conn.execute(
                "SELECT 1 FROM albums JOIN artists ON artists.id = albums.artist_id "
                "WHERE albums.id = ? AND artists.owner_id = ?",
                (album_id, owner_id),
            ).fetchone()
            is None
        ):
            raise OwnerMismatch(f"album {album_id} is not owned by {owner_id}")

    def _upsert_identity(
        self,
        conn: Connection,
        owner_id: int,
        artist: str | None,
        album: str | None,
        album_artist: str | None,
        year: int | None,
    ) -> tuple[int | None, int | None]:
        """The ids of the artist and album rows a track with these tags belongs
        to, each created when new. Both None when the track has no artist (an
        album row requires one)."""
        effective, album_name = _library_identity(artist, album, album_artist)
        if effective is None:
            return None, None
        artist_id = self._upsert_artist(conn, effective, owner_id)
        album_id = self._upsert_album(conn, album_name, artist_id, year, effective)
        return artist_id, album_id

    def _upsert_artist(self, conn: Connection, effective_artist: str, owner_id: int) -> int:
        conn.execute(
            'INSERT OR IGNORE INTO artists ("name", "owner_id") VALUES (?, ?)',
            (effective_artist, owner_id),
        )
        was_new_artist = conn.execute("SELECT changes()").fetchone()[0] > 0
        row = conn.execute(
            "SELECT id FROM artists WHERE owner_id = ? AND name_lower = LOWER(?)",
            (owner_id, effective_artist),
        ).fetchone()
        artist_id = row["id"]

        if was_new_artist:
            self._fts_add_artist_in(conn, artist_id, effective_artist)

        return artist_id

    def _upsert_album(
        self,
        conn: Connection,
        album_name: str | None,
        artist_id: int,
        year: int | None,
        effective_artist: str,
    ) -> int:
        if album_name is not None:
            conn.execute(
                'INSERT OR IGNORE INTO albums ("name", "artist_id", "year", "is_single_grouping") '
                "VALUES (?, ?, ?, 0)",
                (album_name, artist_id, year),
            )
            was_new_album = conn.execute("SELECT changes()").fetchone()[0] > 0
            conn.execute(
                "UPDATE albums SET year = ? "
                "WHERE name_lower = LOWER(?) AND artist_id = ? AND is_single_grouping = 0 "
                "AND (year IS NULL OR year < ?)",
                (year, album_name, artist_id, year),
            )
        else:
            conn.execute(
                'INSERT OR IGNORE INTO albums ("name", "artist_id", "year", "is_single_grouping") '
                "VALUES (NULL, ?, ?, 1)",
                (artist_id, year),
            )
            was_new_album = conn.execute("SELECT changes()").fetchone()[0] > 0

        album_id = not_none(self._find_album(conn, album_name, artist_id, year), "the album's id")
        if was_new_album:
            self._fts_add_album_in(conn, album_id, album_name, effective_artist)
        return album_id

    @staticmethod
    def _find_album(
        conn: Connection, album_name: str | None, artist_id: int, year: int | None
    ) -> int | None:
        """The artist's album of that name, or with no name the artist's singles of ``year``."""
        if album_name is not None:
            row = conn.execute(
                "SELECT id FROM albums WHERE name_lower = LOWER(?) AND artist_id = ? "
                "AND is_single_grouping = 0",
                (album_name, artist_id),
            ).fetchone()
        else:
            row = conn.execute(
                "SELECT id FROM albums WHERE artist_id = ? "
                "AND COALESCE(year, -1) = COALESCE(?, -1) AND is_single_grouping = 1",
                (artist_id, year),
            ).fetchone()
        return None if row is None else row["id"]

    def _rename_whole_artist_in(
        self,
        conn: Connection,
        artist_id: int,
        name: str,
        edited: Collection[str],
        *,
        owner_id: int,
    ) -> None:
        """Change the name in the artist's own row, before its tracks are ``edited``.
        Nothing when another artist has the name, or when a track that is not edited
        (it is being deleted) is under the artist: it must still fit its row if the
        deletion is taken back."""
        if other_artist_named(conn, name, artist_id=artist_id, owner_id=owner_id) is not None:
            return
        tracks = conn.execute(
            "SELECT uuid_id FROM trackmetadata WHERE artist_id = ?", (artist_id,)
        ).fetchall()
        if any(track["uuid_id"] not in edited for track in tracks):
            return
        albums = conn.execute(
            "SELECT id, name FROM albums WHERE artist_id = ?", (artist_id,)
        ).fetchall()
        # The search rows are removed by the text they hold: before the name changes.
        for album in albums:
            self._fts_delete_album_in(conn, album["id"])
        self._fts_delete_artist_in(conn, artist_id)
        conn.execute("UPDATE artists SET name = ? WHERE id = ?", (name, artist_id))
        self._fts_add_artist_in(conn, artist_id, name)
        for album in albums:
            self._fts_add_album_in(conn, album["id"], album["name"], name)

    def _change_whole_albums_in(
        self, conn: Connection, edits: Mapping[str, dict], *, owner_id: int
    ) -> list[RenamedAlbum]:
        """Give each album whose tracks all go to one album that is not there yet that
        name and artist in its own row, before the ``edits`` (fields by uuid) are made:
        they then find the album and it keeps its id. The albums with another name."""
        renamed = []
        for album_id, place in self._new_album_places_in(conn, edits):
            old = conn.execute(
                "SELECT name, artist_id, year FROM albums WHERE id = ?", (album_id,)
            ).fetchone()
            if (old["name"] is None) != (place.name is None):
                continue
            artist_id = self._upsert_artist(conn, place.artist, owner_id)
            if self._find_album(conn, place.name, artist_id, place.year) not in (None, album_id):
                continue
            year = old["year"] if place.name is not None else place.year
            if (place.name, artist_id, year) == tuple(old):
                continue
            artist = conn.execute("SELECT name FROM artists WHERE id = ?", (artist_id,)).fetchone()
            self._fts_delete_album_in(conn, album_id)
            conn.execute(
                "UPDATE albums SET name = ?, artist_id = ?, year = ? WHERE id = ?",
                (place.name, artist_id, year, album_id),
            )
            self._fts_add_album_in(conn, album_id, place.name, artist["name"])
            if place.name is not None and place.name != old["name"]:
                renamed.append(
                    RenamedAlbum(album_id=album_id, old_name=old["name"], new_name=place.name)
                )
        return renamed

    @staticmethod
    def _new_album_places_in(
        conn: Connection, edits: Mapping[str, dict]
    ) -> list[tuple[int, _AlbumPlace]]:
        """By id, the albums whose tracks are all given another album or artist, and
        all go to one place."""
        moved = [
            uuid_id
            for uuid_id, fields in edits.items()
            if not fields.keys().isdisjoint(("artist", "album", "album_artist"))
        ]
        rows = {
            row["uuid_id"]: row
            for row in conn.execute(
                # The album's name is its row's: the tags may spell it otherwise.
                "SELECT m.uuid_id, m.artist, a.name AS album, m.album_artist, m.year, m.album_id "
                "FROM trackmetadata m JOIN albums a ON a.id = m.album_id "
                "WHERE m.uuid_id IN (SELECT value FROM json_each(?))",
                (json.dumps(moved),),
            )
        }
        places: dict[int, list[_AlbumPlace | None]] = {}
        for uuid_id in moved:
            row = rows.get(uuid_id)
            if row is None:
                continue
            tags = dict(row) | edits[uuid_id]
            artist, name = _library_identity(tags["artist"], tags["album"], tags["album_artist"])
            places.setdefault(row["album_id"], []).append(
                None
                if artist is None
                else _AlbumPlace(artist, name, tags["year"] if name is None else None)
            )
        whole = []
        for album_id, found in sorted(places.items()):
            count = conn.execute(
                "SELECT COUNT(*) FROM trackmetadata WHERE album_id = ?", (album_id,)
            ).fetchone()[0]
            keys = {place and (tag_match_key(place.artist), *place[1:]) for place in found}
            if len(found) == count and len(keys) == 1 and found[0] is not None:
                whole.append((album_id, found[0]))
        return whole

    @staticmethod
    def _recompute_named_album_year(conn: Connection, album_id: int | None) -> None:
        """Reset a *named* album's year to MAX over its remaining members.
        ``_upsert_album`` only ever raises an album's year, so a downward edit
        (a member lowering/clearing its year, or leaving the album) needs this.
        Single-grouping albums carry year as identity and are reconciled by the
        normal upsert path, so they are excluded."""
        if album_id is None:
            return
        conn.execute(
            'UPDATE albums SET "year" = '
            '(SELECT MAX("year") FROM trackmetadata WHERE album_id = ?) '
            "WHERE id = ? AND is_single_grouping = 0",
            (album_id, album_id),
        )

    @staticmethod
    def _orphan_gc_album(conn: Connection, album_id: int | None) -> None:
        """Delete ``album_id`` and its FTS row iff no trackmetadata references
        it. The FTS ``'delete'`` values are derived from the album's own
        artist join, so they always match what ``_upsert_album`` inserted."""
        if album_id is None:
            return
        remaining = conn.execute(
            "SELECT COUNT(*) FROM trackmetadata WHERE album_id = ?", (album_id,)
        ).fetchone()[0]
        if remaining != 0:
            return
        LibraryWrites._fts_delete_album_in(conn, album_id)
        conn.execute("DELETE FROM albums WHERE id = ?", (album_id,))

    @staticmethod
    def _fts_add_album_in(
        conn: Connection, album_id: int, album_name: str | None, artist_name: str
    ) -> None:
        conn.execute(
            "INSERT INTO fts_albums(rowid, name, artist_name) VALUES (?, ?, ?)",
            (album_id, album_name or "", artist_name),
        )

    @staticmethod
    def _fts_delete_album_in(conn: Connection, album_id: int) -> None:
        row = conn.execute(
            "SELECT a.name AS album_name, ar.name AS artist_name "
            "FROM albums a JOIN artists ar ON ar.id = a.artist_id "
            "WHERE a.id = ?",
            (album_id,),
        ).fetchone()
        album_name = (row["album_name"] or "") if row else ""
        artist_name = (row["artist_name"] or "") if row else ""
        conn.execute(
            "INSERT INTO fts_albums(fts_albums, rowid, name, artist_name) "
            "VALUES('delete', ?, ?, ?)",
            (album_id, album_name, artist_name),
        )

    @staticmethod
    def _orphan_gc_artist(conn: Connection, artist_id: int | None) -> None:
        """Delete ``artist_id`` and its FTS row iff no trackmetadata references
        it. Call after ``_orphan_gc_album`` — an album row references an artist."""
        if artist_id is None:
            return
        remaining = conn.execute(
            "SELECT COUNT(*) FROM trackmetadata WHERE artist_id = ?", (artist_id,)
        ).fetchone()[0]
        if remaining != 0:
            return
        LibraryWrites._fts_delete_artist_in(conn, artist_id)
        conn.execute("DELETE FROM artists WHERE id = ?", (artist_id,))

    @staticmethod
    def _fts_add_artist_in(conn: Connection, artist_id: int, name: str) -> None:
        conn.execute("INSERT INTO fts_artists(rowid, name) VALUES (?, ?)", (artist_id, name))

    @staticmethod
    def _fts_delete_artist_in(conn: Connection, artist_id: int) -> None:
        row = conn.execute("SELECT name FROM artists WHERE id = ?", (artist_id,)).fetchone()
        artist_name = (row["name"] or "") if row else ""
        conn.execute(
            "INSERT INTO fts_artists(fts_artists, rowid, name) VALUES('delete', ?, ?)",
            (artist_id, artist_name),
        )

    @staticmethod
    def _fts_add_track_in(
        conn: Connection,
        track_db_id: int,
        title: str | None,
        artist: str | None,
        album: str | None,
        album_artist: str | None,
    ) -> None:
        conn.execute(
            "INSERT INTO fts_tracks(rowid, title, artist_name, album_name) VALUES (?, ?, ?, ?)",
            (track_db_id, *_track_search_text(title, artist, album, album_artist)),
        )

    @staticmethod
    def _fts_delete_track_in(conn: Connection, meta_row: sqlite3.Row) -> None:
        """Remove a track's ``fts_tracks`` row. ``meta_row`` holds the stored
        track_id, title, artist, album and album_artist."""
        conn.execute(
            "INSERT INTO fts_tracks(fts_tracks, rowid, title, artist_name, album_name) "
            "VALUES('delete', ?, ?, ?, ?)",
            (
                meta_row["track_id"],
                *_track_search_text(
                    meta_row["title"],
                    meta_row["artist"],
                    meta_row["album"],
                    meta_row["album_artist"],
                ),
            ),
        )

    def _delete_track_in(self, conn: Connection, uuid_id: str, *, owner_id: int) -> int:
        """Delete the owner's track inside the caller's transaction.

        Runs inside the caller's ``BEGIN IMMEDIATE``; never opens, commits,
        rolls back or closes a connection. Records a tombstone (a plain INSERT,
        never a replace, so an existing tombstone is not re-bumped), deletes
        trackmetadata/tracks/FTS rows and prunes orphaned album/artist parents.
        Returns the tombstone revision. Does not touch ``deletion_journal``.

        Raises ``TrackAlreadyDeleted(uuid, revision)`` when the owner's own
        tombstone exists for the uuid, and ``TrackNotFound`` otherwise when no
        live track of this owner has it (an unknown uuid, another user's live
        track and another user's tombstone are indistinguishable). Nothing is
        written in either case.

        The deletion worker must hold the track's ``TrackLocks`` lock (lock
        order: track -> directory -> DB).
        """
        _require_owner(owner_id)
        # Fetch metadata before deletion for FTS cleanup
        meta_row = conn.execute(
            "SELECT tm.track_id, tm.artist_id, tm.album_id, tm.title, "
            "tm.artist, tm.album, tm.album_artist "
            "FROM trackmetadata tm JOIN tracks t ON t.uuid_id = tm.uuid_id "
            "WHERE tm.uuid_id = ? AND t.owner_id = ?",
            (uuid_id, owner_id),
        ).fetchone()

        if meta_row is None:
            tomb = conn.execute(
                "SELECT revision FROM track_tombstones WHERE uuid_id = ? AND owner_id = ?",
                (uuid_id, owner_id),
            ).fetchone()
            if tomb is not None:
                raise TrackAlreadyDeleted(uuid_id, tomb["revision"])
            raise TrackNotFound(uuid_id)

        artist_id = meta_row["artist_id"]
        album_id = meta_row["album_id"]

        # The tombstone is the sync clients' only sign that the track is gone.
        revision = self._next_revision(conn)
        conn.execute(
            "INSERT INTO track_tombstones "
            "(uuid_id, deleted_at, revision, owner_id) "
            "VALUES (?, unixepoch(), ?, ?)",
            (uuid_id, revision, owner_id),
        )

        conn.execute("DELETE FROM trackmetadata WHERE uuid_id = ?", (uuid_id,))
        conn.execute("DELETE FROM tracks WHERE uuid_id = ?", (uuid_id,))

        self._fts_delete_track_in(conn, meta_row)

        # The album lost a member: a named album's year may have to come down.
        self._recompute_named_album_year(conn, album_id)
        # Cleanup now-orphaned parents (album before artist — an album
        # row references an artist).
        self._orphan_gc_album(conn, album_id)
        self._orphan_gc_artist(conn, artist_id)
        return revision

    @staticmethod
    def _record_new_file_in(
        conn: Connection,
        uuid_id: str,
        path: str | None,
        *,
        file_size: "int | _SizeUnchanged | None",
    ) -> None:
        """The track has a new file, which counts its version up: at ``path`` (None:
        where the old one was), ``file_size`` bytes long (None: unknown). Nothing is
        written when neither says that there is one. The only statements that change
        a track's path and its folded forms. Raises ``TrackPathTaken`` when another
        track's row names the path (any spelling of it); a new spelling of the
        track's own path is fine."""
        if path is None:
            if file_size is not SIZE_UNCHANGED:
                conn.execute(
                    "UPDATE tracks SET file_size = ?, file_version = file_version + 1 "
                    "WHERE uuid_id = ?",
                    (file_size, uuid_id),
                )
            return
        try:
            conn.execute(
                "UPDATE tracks SET file_path = ?, file_path_fold = ?, file_folder_fold = ?, "
                "file_size = ?, file_version = file_version + 1 WHERE uuid_id = ?",
                (*track_path_values(path), _with_path(file_size), uuid_id),
            )
        except sqlite3.IntegrityError as e:
            if _is_taken_path(e):
                raise TrackPathTaken(uuid_id) from e
            raise

    def _apply_conversion_result(
        self,
        conn: Connection,
        uuid_id: str,
        audio: AudioColumns,
        *,
        file_path: str | None = None,
        file_size: "int | _SizeUnchanged | None",
        bits_per_sample: int | None = None,
    ) -> int:
        """Pure-DB sibling of ``_update_track_metadata``: writes only the
        intrinsic audio fields a conversion (re)probed (the duration only when
        ``audio`` has one), plus ``file_path`` if the extension changed, and
        ``bits_per_sample`` (None until the new file is analysed). Shares
        ``_bump_track_revision`` but does no artist/album reconciliation and no
        FTS update (codec/bitrate aren't FTS-indexed) -- those columns are
        untouched by a conversion. These columns are deliberately NOT part of
        ``EDITABLE_METADATA_COLUMNS``; only ingestion or conversion may (re)write
        them."""
        row = conn.execute(
            "SELECT track_id FROM trackmetadata WHERE uuid_id = ?", (uuid_id,)
        ).fetchone()
        if row is None:
            raise TrackNotFound(uuid_id)

        conn.execute(
            "UPDATE trackmetadata SET codec = ?, bitrate_kbps = ?, "
            "sample_rate_hz = ?, channels = ? WHERE uuid_id = ?",
            (audio.codec, audio.bitrate_kbps, audio.sample_rate_hz, audio.channels, uuid_id),
        )
        if audio.duration is not None:
            conn.execute(
                "UPDATE trackmetadata SET duration = ? WHERE uuid_id = ?",
                (audio.duration, uuid_id),
            )
        self._record_new_file_in(conn, uuid_id, file_path, file_size=file_size)
        conn.execute(
            "UPDATE tracks SET bits_per_sample = ? WHERE uuid_id = ?", (bits_per_sample, uuid_id)
        )
        return self._bump_track_revision(conn, uuid_id)

    def _refresh_file_in(
        self,
        conn: Connection,
        uuid_id: str,
        audio: AudioColumns,
        stale_reason: str,
        *,
        owner_id: int,
        file_path: str | None = None,
        file_size: int | None,
    ) -> int | None:
        """Transaction primitive: the fields and the revision of an owned track with
        a new file, its identity marked stale for ``stale_reason``."""
        owned = conn.execute(
            "SELECT 1 FROM tracks WHERE uuid_id = ? AND owner_id = ?", (uuid_id, owner_id)
        ).fetchone()
        if owned is None:
            return None
        revision = self._apply_conversion_result(
            conn, uuid_id, audio, file_path=file_path, file_size=file_size
        )
        self._mark_audio_identity_stale_in(conn, uuid_id, stale_reason)
        # The mark says the old file's art was unusable; the new file's is unread.
        conn.execute(
            "UPDATE trackmetadata SET cover_art_unusable = 0 "
            "WHERE uuid_id = ? AND cover_art_unusable = 1",
            (uuid_id,),
        )
        return revision
