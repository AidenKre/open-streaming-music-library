"""Cover art rows.

One part of ``Database`` (``app/database/database.py``). It imports the shared
core and never another part.
"""

import sqlite3
import uuid
from collections.abc import Callable
from pathlib import Path
from typing import Literal

from app.core.invariant import not_none
from app.core.operator_log import operator_logger
from app.core.owner import ANY_OWNER, Owner, _and_owner, _require_owner
from app.database.core import DatabaseCore, _row_to_track, _track_select_columns
from app.models.cover_art import CoverArt
from app.models.track import Track


class CoverArtPart(DatabaseCore):
    """The shared ``cover_arts`` rows and a track's reference to one."""

    def get_cover_art_file_paths(self) -> set[str]:
        with self._connection() as conn:
            rows = conn.execute("SELECT file_path FROM cover_arts").fetchall()
        return {row[0] for row in rows}

    _COVER_ART_SELECT = "SELECT id, sha256, phash, phash_prefix, file_path FROM cover_arts"

    @staticmethod
    def _cover_art_from_row(row: sqlite3.Row) -> CoverArt:
        return CoverArt(
            id=row["id"],
            sha256=row["sha256"],
            phash=row["phash"],
            phash_prefix=row["phash_prefix"],
            file_path=Path(row["file_path"]),
        )

    def get_cover_art_by_id(self, cover_art_id: int) -> CoverArt | None:
        """The row, or None."""
        with self._connection() as conn:
            row = conn.execute(
                f"{self._COVER_ART_SELECT} WHERE id = ?",
                (cover_art_id,),
            ).fetchone()
            if row is None:
                return None
            return self._cover_art_from_row(row)

    def get_cover_art_by_sha256(self, sha256: str) -> CoverArt | None:
        """The row, or None."""
        with self._connection() as conn:
            row = conn.execute(
                f"{self._COVER_ART_SELECT} WHERE sha256 = ?",
                (sha256,),
            ).fetchone()
            if row is None:
                return None
            return self._cover_art_from_row(row)

    def insert_cover_art(self, sha256: str, phash: str, phash_prefix: str, file_path: str) -> int:
        try:
            with self._connection(commit=True) as conn:
                cursor = conn.execute(
                    "INSERT INTO cover_arts (sha256, phash, phash_prefix, file_path) "
                    "VALUES (?, ?, ?, ?)",
                    (sha256, phash, phash_prefix, file_path),
                )
                return not_none(cursor.lastrowid, "the cover art's id")
        except Exception as e:
            operator_logger.error("Error inserting cover art: %s", e)
            raise

    def delete_cover_art(
        self,
        cover_art_id: int,
        *,
        owner_id: Owner,
        remove_file: Callable[[], None] | None = None,
        keep_if_journaled: Literal["any"] | tuple[int, str] | None = None,
    ) -> bool:
        """Delete the row only when no trackmetadata references it. The check
        spans every owner, so only ANY_OWNER is accepted. When the row matched,
        ``remove_file`` runs inside the same write transaction before the
        commit; if it raises, the deletion rolls back (the row stays) and the
        exception propagates. ``keep_if_journaled`` also refuses, in the same
        transaction, while an upload commit journal row names the art: ``"any"``
        row at all, or, given a commit's ``(owner_id, operation_uuid)``, any row
        but that commit's own (another owner's row with the same operation UUID
        included)."""
        if owner_id is not ANY_OWNER:
            raise TypeError("delete_cover_art requires owner_id=ANY_OWNER")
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
        with self._connection(commit=True, immediate=True) as conn:
            deleted = (
                conn.execute(
                    # Reason: spliced text is a fixed fragment chosen above; values are bound.
                    "DELETE FROM cover_arts WHERE id = ? AND NOT EXISTS "  # noqa: S608
                    "(SELECT 1 FROM trackmetadata WHERE cover_art_id = ?)" + journaled,
                    (cover_art_id, cover_art_id, *args),
                ).rowcount
                > 0
            )
            if deleted and remove_file is not None:
                remove_file()
            return deleted

    def owns_cover_art(self, cover_art_id: int, *, owner_id: int) -> bool:
        """True when a track owned by owner_id references this cover art."""
        _require_owner(owner_id)
        with self._connection() as conn:
            row = conn.execute(
                "SELECT EXISTS (SELECT 1 FROM trackmetadata tm "
                "JOIN tracks t ON t.uuid_id = tm.uuid_id "
                "WHERE tm.cover_art_id = ? AND t.owner_id = ?)",
                (cover_art_id, owner_id),
            ).fetchone()
        return bool(row[0])

    def get_owned_cover_art(self, cover_art_id: int, *, owner_id: int) -> CoverArt | None:
        """The cover art row when a track of owner_id references it, else None
        (foreign and unknown ids alike). A database error raises."""
        if not self.owns_cover_art(cover_art_id, owner_id=owner_id):
            return None
        return self.get_cover_art_by_id(cover_art_id)

    def get_tracks_missing_cover_art(self, *, owner_id: Owner) -> list[Track]:
        """The tracks with album art but no stored cover art, unusable ones left out."""
        suffix, params = _and_owner("t.owner_id", owner_id)
        with self._connection() as conn:
            rows = conn.execute(
                # Reason: spliced text is a module constant and the owner suffix.
                f"SELECT {_track_select_columns()} "  # noqa: S608
                "FROM trackmetadata AS tm "
                "JOIN tracks AS t ON tm.uuid_id = t.uuid_id "
                "WHERE tm.has_album_art = 1 AND tm.cover_art_id IS NULL "
                "AND tm.cover_art_unusable = 0" + suffix,
                params,
            ).fetchall()
            return [_row_to_track(row) for row in rows]

    def mark_cover_art_unusable(self, uuid_id: str, *, owner_id: int) -> bool:
        """Record that the track's embedded art was read and proved unusable, so
        the start-up backfill does not read it again. Nothing a client reads
        changes, so no revision is allocated. False: nothing to mark, the track
        got art or is gone."""
        _require_owner(owner_id)
        suffix, params = _and_owner("owner_id", owner_id)
        with self._connection(commit=True) as conn:
            cursor = conn.execute(
                # Reason: only the fixed owner suffix is spliced; values are bound.
                "UPDATE trackmetadata SET cover_art_unusable = 1 WHERE uuid_id = ? "  # noqa: S608
                "AND cover_art_id IS NULL "
                "AND uuid_id IN (SELECT uuid_id FROM live_tracks WHERE uuid_id = ?" + suffix + ")",
                (uuid_id, uuid_id, *params),
            )
            return cursor.rowcount > 0

    def update_track_cover_art_id(self, uuid_id: str, cover_art_id: int, *, owner_id: int) -> bool:
        """Set cover_art_id for a specific track identified by uuid_id, only while
        it has none and the image row still exists, in the one statement: another
        path may release a still unreferenced image between its store and this
        assignment, and art the track got meanwhile is left alone.

        Allocates a fresh revision so the frontend's incremental sync sees the
        cover-art assignment — without it, a backfill-only change would never
        appear in a ``GET /changes`` page.
        """
        _require_owner(owner_id)
        suffix, params = _and_owner("owner_id", owner_id)
        try:
            with self._connection(commit=True) as conn:
                cursor = conn.execute(
                    # Reason: only the fixed owner suffix is spliced; values are bound.
                    "UPDATE trackmetadata SET cover_art_id = ?, cover_art_unusable = 0 "  # noqa: S608
                    "WHERE uuid_id = ? "
                    "AND cover_art_id IS NULL AND EXISTS (SELECT 1 FROM cover_arts WHERE id = ?) "
                    "AND uuid_id IN (SELECT uuid_id FROM live_tracks WHERE uuid_id = ?"
                    + suffix
                    + ")",
                    (cover_art_id, uuid_id, cover_art_id, uuid_id, *params),
                )
                if cursor.rowcount > 0:
                    self._bump_track_revision(conn, uuid_id)
                return cursor.rowcount > 0
        except sqlite3.OperationalError:
            # Refused (full, busy): rolled back; the caller counts it.
            raise
        # Reason: Refusals were re-raised above; any other failure is logged and reported as not
        # updated.
        except Exception as e:  # noqa: BLE001
            operator_logger.error("Failed to update cover_art_id for track %s: %s", uuid_id, e)
            return False
