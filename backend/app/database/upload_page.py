"""The upload items page's two lookups: the tracks and the staged items its matches name.

One part of ``Database`` (``app/database/database.py``). It imports the shared
core and never another part. Each lookup is one query for a whole page, not
one per match; both are owner-scoped, so another user's row is simply absent.
"""

from collections.abc import Iterable, Sequence

from app.core.owner import _require_owner
from app.database.core import DatabaseCore
from app.database.library_tracks import LibraryTracks

# Bound values per statement: well under SQLite's limit of 32,766 (3.32 and later).
_MAX_BOUND = 30000


def _in_chunks(keys: Iterable[str]) -> list[list[str]]:
    unique = list(dict.fromkeys(keys))
    return [unique[i : i + _MAX_BOUND - 1] for i in range(0, len(unique), _MAX_BOUND - 1)]


class UploadPagePart(DatabaseCore):
    def upload_page_tracks(self, track_uuids: Sequence[str], *, owner_id: int) -> dict[str, dict]:
        """The owner's tracks among ``track_uuids``, in one query: per track its summary, file
        path and whether an accepted deletion names it. A track that is gone or another user's
        has no key."""
        owner = _require_owner(owner_id)
        found: dict[str, dict] = {}
        with self._connection() as conn:
            for chunk in _in_chunks(track_uuids):
                marks = ",".join("?" for _ in chunk)
                rows = conn.execute(
                    # Reason: only a list of placeholders is spliced; values are bound.
                    "SELECT t.uuid_id, tm.title, tm.artist, tm.album, tm.codec, tm.bitrate_kbps,"  # noqa: S608
                    " tm.sample_rate_hz, tm.duration, t.file_path,"
                    f" NOT EXISTS (SELECT 1 FROM {LibraryTracks.STAYING} s WHERE s.id = t.id)"
                    " AS pending_deletion"
                    " FROM tracks t JOIN trackmetadata tm ON tm.uuid_id = t.uuid_id"
                    f" WHERE t.owner_id = ? AND t.uuid_id IN ({marks})",
                    (owner, *chunk),
                ).fetchall()
                for row in rows:
                    found[row["uuid_id"]] = {
                        "file_path": row["file_path"],
                        "title": row["title"],
                        "artist": row["artist"],
                        "album": row["album"],
                        "codec": row["codec"],
                        "bitrate_kbps": row["bitrate_kbps"],
                        "sample_rate_hz": row["sample_rate_hz"],
                        "duration_s": row["duration"],
                        "pending_deletion": bool(row["pending_deletion"]),
                    }
        return found

    def upload_page_staged_items(
        self, item_uuids: Sequence[str], *, owner_id: int
    ) -> dict[str, dict]:
        """The owner's upload items among ``item_uuids``, in one query,
        each with the creation time of its batch (None when no batch row
        is found). An item that is gone or another user's has no key."""
        owner = _require_owner(owner_id)
        found: dict[str, dict] = {}
        with self._connection() as conn:
            for chunk in _in_chunks(item_uuids):
                marks = ",".join("?" for _ in chunk)
                rows = conn.execute(
                    # Reason: only a list of placeholders is spliced; values are bound.
                    "SELECT i.item_uuid, i.batch_uuid, i.state, i.filename, i.result_track_uuid,"  # noqa: S608
                    " b.created_at AS batch_created_at"
                    " FROM upload_items i LEFT JOIN upload_batches b"
                    "  ON b.owner_id = i.owner_id AND b.batch_uuid = i.batch_uuid"
                    f" WHERE i.owner_id = ? AND i.item_uuid IN ({marks})",
                    (owner, *chunk),
                ).fetchall()
                for row in rows:
                    found[row["item_uuid"]] = {
                        "item_uuid": row["item_uuid"],
                        "batch_uuid": row["batch_uuid"],
                        "state": row["state"],
                        "filename": row["filename"],
                        "result_track_uuid": row["result_track_uuid"],
                        "batch_created_at": row["batch_created_at"],
                    }
        return found
