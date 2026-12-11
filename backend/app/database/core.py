"""The shared core of the server's database class.

``Database`` (``app/database/database.py``) is composed from one part per
domain, and every part inherits ``DatabaseCore``. A member is here when more
than one domain uses it:

- the connection (``open_connection``, ``_connection``) and the durable point (``make_durable``);
- the revision counter (``_next_revision``, ``_bump_track_revision``);
- operation receipts, the storage settle and the storage-usage reads
  (the ledger's totals and the owner's usage, whose sums the ledger's
  admission and ``StorageUsagePart`` both read);
- the transaction primitives that more than one domain runs inside a
  transaction of its own: a track's rows with its artist, album and search
  rows; a track's audio-identity row; the release of a cover-art row.

The module-level names here are the connection opener and its context, and
the tuning constants. The rest of what the parts share moved to leaf modules
beside this one, imported back here so ``app.database.core`` names them still:
``errors``, ``track_paths`` (the stored forms of a path), ``track_rows`` (the
track row mapper, its columns and the library identity), ``identity_states`` and
``usage_types``. The owner checks are a leaf of their own (``app/core/owner.py``).

Imports go one way: this module imports the ``app/core`` leaves, ``app.models``
and the plain modules beside it. A domain module imports this one, and never
another domain module or ``database.py``. The imports of ``app.services``
inside two functions below stay there until the services package stops
importing its modules when it loads (it imports modules that import the
database).
"""

import os
import sqlite3
import uuid
import weakref
from collections.abc import Iterator
from contextlib import contextmanager
from dataclasses import dataclass
from pathlib import Path
from sqlite3 import Connection
from typing import TYPE_CHECKING

from pydantic import BaseModel

from app.core.invariant import not_none
from app.core.owner import _require_owner
from app.database.errors import (
    CoverArtGone,
    DatabaseConstraintError,
    DatabaseError,
    DatabaseRefused,
    OwnerMismatch,
    TrackAlreadyDeleted,
    TrackNotFound,
)
from app.database.identity_states import (
    EXACT_NOT_COMPARABLE_STATES,
    FINGERPRINT_COLUMNS,
    FINGERPRINT_NOT_COMPARABLE_STATES,
    IDENTITY_COLUMNS,
    STALE_REASONS,
)
from app.database.identity_writes import IdentityWrites
from app.database.operation_receipts import (
    New as OpNew,
)
from app.database.operation_receipts import (
    OperationConflict,
    request_hash,
)
from app.database.operation_receipts import (
    Replay as OpReplay,
)
from app.database.storage_rows import StorageRows
from app.database.track_paths import (
    TrackPathTaken,
    _fold_path,
    _is_taken_path,
    track_path_values,
)
from app.database.track_rows import (
    CONVERSION_JOB_COLUMNS,
    _library_identity,
    _row_to_track,
    _track_search_text,
    _track_select_columns,
    effective_artist,
    tag_match_key,
)
from app.database.usage_types import AllocationTotals, OwnerUsage, StorageTotals
from app.models.track import Track

# Names the module's importers take from here; they moved to the leaf modules above.
__all__ = [
    "CONVERSION_JOB_COLUMNS",
    "EXACT_NOT_COMPARABLE_STATES",
    "FINGERPRINT_COLUMNS",
    "FINGERPRINT_NOT_COMPARABLE_STATES",
    "IDENTITY_COLUMNS",
    "STALE_REASONS",
    "AllocationTotals",
    "CoverArtGone",
    "DatabaseConstraintError",
    "DatabaseError",
    "DatabaseRefused",
    "OwnerMismatch",
    "OwnerUsage",
    "StorageTotals",
    "TrackAlreadyDeleted",
    "TrackNotFound",
    "TrackPathTaken",
    "_fold_path",
    "_is_taken_path",
    "_row_to_track",
    "_track_search_text",
    "_track_select_columns",
    "effective_artist",
    "tag_match_key",
    "track_path_values",
]

if TYPE_CHECKING:
    pass

# The rows one write transaction of a long run writes (a ZIP's manifest, its
# publication, an archive's cancel), so that none holds the write lock long.
ROWS_PER_TRANSACTION = 1_000


@dataclass(frozen=True)
class DatabaseContext:
    database_path: Path
    init_sql_path: Path


# The size the write-ahead log is cut back to after a checkpoint. While the
# server holds a connection open the log is never deleted, so without a limit
# (SQLite's default on most builds) it keeps its largest size until the server
# stops. 16 MiB is four times the log at which the automatic checkpoint runs
# (1,000 pages of 4 KiB), so an ordinary log is never cut and grown again; only
# a log that one large transaction grew past it is cut.
JOURNAL_SIZE_LIMIT_BYTES = 16 * 1024 * 1024


def open_connection(
    database_path: str | os.PathLike[str],
    *,
    timeout: float = 5,
    check_same_thread: bool = True,
    isolation_level: str | None = "",
) -> Connection:
    """Open a read-write connection to the server's database.

    This is the one place the server opens such a connection, and every
    connection it returns commits durably. ``synchronous=FULL`` syncs the
    write-ahead log before a commit returns. ``fullfsync=ON`` makes that sync
    ``F_FULLFSYNC`` on macOS, which flushes the drive's own cache (a plain
    ``fsync`` does not there). On Linux there is no such call: the flag changes
    nothing and the sync is ``fsync``/``fdatasync``, which asks the drive to
    flush.

    ``check_same_thread=False`` is only for the one connection the server holds
    open while idle; every other caller keeps the default.
    ``isolation_level=None`` (autocommit) is for the callers that run
    ``VACUUM`` or their own ``BEGIN``/``COMMIT``: the Last.fm purge's compaction
    and the table rebuild (``app/database/table_rebuild.py``). The default is
    ``sqlite3.connect``'s own.
    """
    conn = sqlite3.connect(
        database_path,
        timeout=timeout,
        check_same_thread=check_same_thread,
        # Reason: "" is sqlite3.connect's own default; the stub's literals leave it out.
        isolation_level=isolation_level,  # pyright: ignore[reportArgumentType]
    )
    try:
        conn.execute("PRAGMA journal_mode=WAL")
        conn.execute("PRAGMA synchronous=FULL")
        conn.execute("PRAGMA fullfsync=ON")
        conn.execute(f"PRAGMA journal_size_limit={JOURNAL_SIZE_LIMIT_BYTES}")
        conn.execute("PRAGMA foreign_keys=ON")
        conn.row_factory = sqlite3.Row
    except BaseException:
        conn.close()
        raise
    return conn


def _age(now: int, oldest: int | None) -> int | None:
    """Seconds since ``oldest`` (None when nothing waits)."""
    return None if oldest is None else max(0, now - oldest)


class DatabaseCore(StorageRows, IdentityWrites):
    """What every part of ``Database`` shares. See the module docstring."""

    def __init__(self, context: DatabaseContext) -> None:
        self.context = context
        self._held = None  # the finalizer of the held connection, or None

    @contextmanager
    def _connection(
        self, *, commit: bool = False, timeout: float = 5, immediate: bool = False
    ) -> Iterator[Connection]:
        conn = open_connection(self.context.database_path, timeout=timeout)
        try:
            if immediate:
                # Take the write lock before the caller reads anything, so a
                # check-then-write is atomic across connections: a plain SELECT
                # holds no lock, and another connection's check could pass on
                # the same stale value before this write lands.
                conn.execute("BEGIN IMMEDIATE")
            yield conn
            if commit:
                conn.commit()
        except BaseException:
            if commit:
                conn.rollback()
            raise
        finally:
            conn.close()

    def hold_open(self) -> None:
        """Keep one idle connection to the database open until ``close()``.

        While it is open, no call's close is the last one, so SQLite does not
        checkpoint the write-ahead log at the end of every call. It
        never writes and keeps no transaction open, so it blocks no writer, no
        reader and no checkpoint. It is opened with the durable settings,
        because its own close is as a rule the last one and then runs the
        checkpoint (not when the admin tool, or a worker that outlived the
        shutdown, still has a connection open: the last close is then theirs).

        The server holds one from start-up to shutdown; the admin tool and
        tests need none. It cannot leak: ``close()`` closes it, and so does
        dropping this object (a finalizer), also at interpreter exit. It may be
        closed from another thread than the one that opened it
        (``check_same_thread=False``). Holding twice opens nothing.
        """
        if self._held is not None:
            return
        # open_connection's first pragma read the file, so this connection now
        # holds SQLite's shared lock; that pragma's cursor is already dropped,
        # so no read transaction stays open. Nothing else runs on it.
        conn = open_connection(self.context.database_path, check_same_thread=False)
        # The finalizer is the only reference to the connection.
        self._held = weakref.finalize(self, conn.close)

    def close(self) -> None:
        """Close the held connection, if any.

        With no other connection open, this close is the last one: SQLite
        checkpoints the write-ahead log into the database file. The object
        stays usable (each call opens its own connection, as before) and
        ``hold_open()`` may be called again.
        """
        held, self._held = self._held, None
        if held is not None:
            held()

    @staticmethod
    def _with_operation_in(
        conn: Connection,
        *,
        owner_id: int,
        operation_uuid: str | uuid.UUID,
        kind: str,
        request_model: BaseModel,
        now: int,
    ) -> OpNew | OpReplay:
        """Record or replay an operation receipt.

        The caller must hold BEGIN IMMEDIATE, so the check-then-insert is atomic
        across connections; without an open transaction this raises RuntimeError.
        The request model must carry every target id the operation acts on (for
        example, the path's item uuid), because the receipt is keyed by owner +
        operation uuid alone. Without that, reusing one operation uuid on a
        second target with the same body would replay instead of conflicting.
        """
        owner = _require_owner(owner_id)
        if not conn.in_transaction:
            raise RuntimeError("operation receipts require the caller's write transaction")
        digest = request_hash(request_model)
        key = str(uuid.UUID(str(operation_uuid)))
        row = conn.execute(
            "SELECT kind, request_hash, result_ref FROM operation_receipts "
            "WHERE owner_id = ? AND operation_uuid = ?",
            (owner, key),
        ).fetchone()
        if row is None:
            conn.execute(
                "INSERT INTO operation_receipts "
                "(owner_id, operation_uuid, kind, request_hash, created_at, result_ref) "
                "VALUES (?, ?, ?, ?, ?, NULL)",
                (owner, key, kind, digest, now),
            )
            return OpNew()
        if row[0] == kind and row[1] == digest:
            return OpReplay(row[2])
        raise OperationConflict(f"operation {key} was already used for a different request")

    @staticmethod
    def _set_operation_result_in(
        conn: Connection, *, owner_id: int, operation_uuid: str | uuid.UUID, result_ref: str
    ) -> None:
        """Store the result of an operation; the caller must hold BEGIN IMMEDIATE."""
        owner = _require_owner(owner_id)
        if not conn.in_transaction:
            raise RuntimeError("operation receipts require the caller's write transaction")
        key = str(uuid.UUID(str(operation_uuid)))
        cur = conn.execute(
            "UPDATE operation_receipts SET result_ref = ? "
            "WHERE owner_id = ? AND operation_uuid = ?",
            (result_ref, owner, key),
        )
        if cur.rowcount != 1:
            raise LookupError(f"no operation receipt for {operation_uuid}")

    @staticmethod
    def _record_uploaded_file_in(
        conn: Connection,
        *,
        owner_id: int,
        sha256: str,
        byte_length: int,
        track_uuid: str,
        now: int,
    ) -> None:
        """Remember that the file with this digest and length ended as one of the owner's
        library tracks (``uploaded_files``); never opens or commits a transaction. Two items
        may carry the same bytes: while the first track is live the second changes nothing;
        a row whose track is pending deletion is taken over by the new track, so the file
        stays known when the old track's row goes."""
        conn.execute(
            "INSERT INTO uploaded_files "
            "(owner_id, sha256, byte_length, track_uuid, recorded_at) VALUES (?, ?, ?, ?, ?) "
            "ON CONFLICT (owner_id, sha256, byte_length) DO UPDATE SET "
            "track_uuid = excluded.track_uuid, recorded_at = excluded.recorded_at "
            "WHERE NOT EXISTS (SELECT 1 FROM live_tracks l "
            "WHERE l.uuid_id = uploaded_files.track_uuid AND l.owner_id = uploaded_files.owner_id)",
            (owner_id, sha256, byte_length, track_uuid, now),
        )

    @staticmethod
    def _next_revision(conn: Connection) -> int:
        """Allocate the next monotonic revision on ``conn``'s open transaction.

        Safe under SQLite's single-writer serialization — the increment and
        read-back happen inside the caller's exclusive write transaction, so
        no two writers can observe the same value. Must be called before the
        row write that stores the returned revision."""
        conn.execute("UPDATE revision_counter SET value = value + 1 WHERE id = 0")
        return conn.execute("SELECT value FROM revision_counter WHERE id = 0").fetchone()[0]

    @staticmethod
    def _bump_track_revision(conn: Connection, uuid_id: str) -> int:
        """Bump the track to the next monotonic revision; returns the value
        written so callers don't need a redundant read-back."""
        revision = DatabaseCore._next_revision(conn)
        conn.execute(
            "UPDATE tracks SET revision = ?, last_updated = unixepoch() WHERE uuid_id = ?",
            (revision, uuid_id),
        )
        return revision

    @staticmethod
    def _delete_cover_art_if_unreferenced_in(conn: Connection, cover_art_id: int) -> bool:
        cursor = conn.execute(
            "DELETE FROM cover_arts WHERE id = ? AND NOT EXISTS "
            "(SELECT 1 FROM trackmetadata WHERE cover_art_id = ?)",
            (cover_art_id, cover_art_id),
        )
        return cursor.rowcount > 0

    def _insert_track_in(
        self,
        conn: Connection,
        track: Track,
        *,
        owner_id: int,
        fingerprinter_present: bool,
        stat: tuple[int, int, int] | None,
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
        tracks_entry = (
            track.uuid_id,
            *track_path_values(track.file_path),
            track.created_at,
            track.last_updated,
            revision,
            owner_id,
            file_size,
        )
        tracks_sql_query = (
            "INSERT INTO tracks "
            "(uuid_id, file_path, file_path_fold, file_folder_fold, created_at, last_updated, "
            "revision, owner_id, file_size) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)"
        )
        try:
            temp = conn.cursor().execute(tracks_sql_query, tracks_entry)
        except sqlite3.IntegrityError as e:
            if _is_taken_path(e):
                raise TrackPathTaken(track.uuid_id) from e
            raise
        track_db_id = not_none(temp.lastrowid, "the new track's id")

        # The write lock is held now: the art row cannot vanish between
        # this check and the commit.
        if (
            metadata.cover_art_id is not None
            and conn.execute(
                "SELECT 1 FROM cover_arts WHERE id = ?", (metadata.cover_art_id,)
            ).fetchone()
            is None
        ):
            raise CoverArtGone(metadata.cover_art_id)

        trackmetadata_entry = (
            track_db_id,
            track.uuid_id,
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

        self._insert_audio_identity_in(
            conn,
            track.uuid_id,
            track.audio_identity,
            fingerprinter_present=fingerprinter_present,
            stat=stat,
        )
        return revision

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
            conn.execute(
                "INSERT INTO fts_artists(rowid, name) VALUES (?, ?)",
                (artist_id, effective_artist),
            )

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
            row = conn.execute(
                "SELECT id FROM albums WHERE name_lower = LOWER(?) AND artist_id = ? "
                "AND is_single_grouping = 0",
                (album_name, artist_id),
            ).fetchone()
            album_id = row["id"]

            if was_new_album:
                conn.execute(
                    "INSERT INTO fts_albums(rowid, name, artist_name) VALUES (?, ?, ?)",
                    (album_id, album_name, effective_artist),
                )
        else:
            conn.execute(
                'INSERT OR IGNORE INTO albums ("name", "artist_id", "year", "is_single_grouping") '
                "VALUES (NULL, ?, ?, 1)",
                (artist_id, year),
            )
            was_new_album = conn.execute("SELECT changes()").fetchone()[0] > 0
            row = conn.execute(
                "SELECT id FROM albums WHERE artist_id = ? "
                "AND COALESCE(year, -1) = COALESCE(?, -1) AND is_single_grouping = 1",
                (artist_id, year),
            ).fetchone()
            album_id = row["id"]

            if was_new_album:
                conn.execute(
                    "INSERT INTO fts_albums(rowid, name, artist_name) VALUES (?, ?, ?)",
                    (album_id, "", effective_artist),
                )

        return album_id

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
        DatabaseCore._fts_delete_album_in(conn, album_id)
        conn.execute("DELETE FROM albums WHERE id = ?", (album_id,))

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
        DatabaseCore._fts_delete_artist_in(conn, artist_id)
        conn.execute("DELETE FROM artists WHERE id = ?", (artist_id,))

    @staticmethod
    def _fts_delete_artist_in(conn: Connection, artist_id: int) -> None:
        row = conn.execute("SELECT name FROM artists WHERE id = ?", (artist_id,)).fetchone()
        artist_name = (row["name"] or "") if row else ""
        conn.execute(
            "INSERT INTO fts_artists(fts_artists, rowid, name) VALUES('delete', ?, ?)",
            (artist_id, artist_name),
        )

    def make_durable(self, *, timeout: float = 1) -> bool:
        """True only when every transaction committed before this call is in
        the database file and that file was synced. A reader
        on an older snapshot or a writer that outlasts ``timeout`` answers
        False (a FULL checkpoint holds the write lock while it waits for
        readers; the next pass retries). Exceptions propagate.

        The flush is SQLite's own, on its own descriptors. A checkpoint that
        copies the last frames syncs the database file with its connection's
        settings, and every connection ``open_connection`` makes has
        synchronous=FULL and fullfsync=ON. When nothing is left to copy, the
        checkpoint that copied the last frames (an automatic one, or a last
        connection's close) did that sync, and each commit was flushed when it
        returned. That holds while only this product's connections write to
        the database: a checkpoint by an outside program syncs with that
        program's settings.

        This method must never open a descriptor of its own on the database
        file or its -wal or -shm file: closing one drops every lock the
        process holds on that file (SQLite, "How To Corrupt An SQLite Database
        File", section 2.2), and with the held connection they would not come
        back."""
        with self._connection(timeout=timeout) as conn:
            busy, log, checkpointed = conn.execute("PRAGMA wal_checkpoint(FULL)").fetchone()
        return busy == 0 and log >= 0 and log == checkpointed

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
