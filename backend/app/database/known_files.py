"""The uploaded files the library already knows, by content.

One part of ``Database`` (``app/database/database.py``). It imports the shared
core and never another part. The rows it reads are the owner's
``uploaded_files`` (a file that ended as one of their library tracks) and their
``upload_items`` with the same SHA-256 and length.
"""

import sqlite3
from collections.abc import Callable, Sequence

from app.core.owner import _require_owner
from app.core.upload_states import CONTENT_FAILURE_CODES
from app.database.core import DatabaseCore
from app.database.library_tracks import LibraryTracks

# The states in which the server holds the bytes and the item has not ended.
_WAITING_STATES = ("validating", "review_ready", "committing", "duplicate_conflict")


def _rows_of(
    conn: sqlite3.Connection, owner: int, sha: str, length: int
) -> tuple[sqlite3.Row | None, list[sqlite3.Row]]:
    """The remembered track of one pair, and the upload items with it, newest first."""
    row = conn.execute(
        # Reason: Constant SQL; the values are bound.
        "SELECT f.track_uuid, t.file_path FROM uploaded_files f"  # noqa: S608
        f" JOIN {LibraryTracks.STAYING} t ON t.uuid_id = f.track_uuid AND t.owner_id = f.owner_id"
        " WHERE f.owner_id = ? AND f.sha256 = ? AND f.byte_length = ?",
        (owner, sha, length),
    ).fetchone()
    # converted_since: a finished conversion replaced the bytes. For an imported item
    # any conversion of its track counts; for a skipped one, one finished at or after
    # the item was made.
    items = conn.execute(
        # Reason: Constant SQL; the values are bound.
        "SELECT i.item_uuid, i.state, i.error_code, i.detected_metadata,"  # noqa: S608
        " t.uuid_id AS staying_track_uuid, t.file_path,"
        " EXISTS (SELECT 1 FROM conversion_jobs j INDEXED BY idx_conversion_jobs_uuid"
        " WHERE j.uuid_id = i.result_track_uuid AND j.owner_id = i.owner_id"
        " AND j.status = 'done'"
        " AND (i.state = 'imported' OR j.updated_at >= i.created_at)) AS converted_since"
        " FROM upload_items i"
        f" LEFT JOIN {LibraryTracks.STAYING} t ON t.uuid_id = i.result_track_uuid"
        " AND t.owner_id = i.owner_id"
        " WHERE i.owner_id = ? AND i.expected_sha256 = ? AND i.expected_bytes = ?"
        " ORDER BY i.created_at DESC, i.item_uuid DESC",
        (owner, sha, length),
    ).fetchall()
    return row, items


def _status_of(
    row: sqlite3.Row | None, items: list[sqlite3.Row], is_gone: Callable[[str, str], bool]
) -> dict | None:
    """The first status that applies to one pair, with its fields; None when it is unknown."""
    if row is not None and not is_gone(row["track_uuid"], row["file_path"]):
        return {"status": "in_library", "track_uuid": row["track_uuid"]}
    # A finished conversion replaced the bytes: an item whose
    # track was converted after it no longer names them.
    kept = next(
        (
            i
            for i in items
            if i["state"] in ("imported", "duplicate")
            and i["staying_track_uuid"] is not None
            and not i["converted_since"]
            and not is_gone(i["staying_track_uuid"], i["file_path"])
        ),
        None,
    )
    if kept is not None:
        return {"status": "in_library", "track_uuid": kept["staying_track_uuid"]}
    waiting = next((i for i in items if i["state"] in _WAITING_STATES), None)
    if waiting is not None:
        return {"status": "waiting", "item_uuid": waiting["item_uuid"], "state": waiting["state"]}
    return _failed_before(items[0]) if items else None


def _failed_before(newest: sqlite3.Row) -> dict | None:
    """``failed_before`` when the newest item was refused for its content."""
    if (
        newest["state"] == "failed"
        # An item that expired in review passed its check.
        or (newest["state"] == "expired" and newest["detected_metadata"] is None)
    ) and newest["error_code"] in CONTENT_FAILURE_CODES:
        return {"status": "failed_before", "error_code": newest["error_code"]}
    return None


class KnownFilesPart(DatabaseCore):
    """The lookup behind the app's question: which of these files does the server have?"""

    def known_uploaded_files(
        self,
        files: Sequence[tuple[str, int]],
        *,
        owner_id: int,
        is_gone: Callable[[str, str], bool] = lambda _uuid, _path: False,
    ) -> list[dict]:
        """One entry per known distinct ``(sha256, byte_length)`` pair, in first-seen order;
        unknown pairs are left out. The first status that applies: ``in_library`` (with
        ``track_uuid``), ``waiting`` (with ``item_uuid`` and ``state``), ``failed_before``
        (with ``error_code``, a ``CONTENT_FAILURE_CODES`` code on the newest item, which is
        ``failed`` or ``expired`` without ``detected_metadata``). An item still allocated or
        receiving is unknown. A track that an accepted deletion names, or for which
        ``is_gone(track_uuid, file_path)`` answers True (its file is lost), is not in the
        library."""
        owner = _require_owner(owner_id)
        pairs = list(dict.fromkeys((str(sha), int(length)) for sha, length in files))
        with self._connection() as conn:
            # A connection context alone does not give SELECTs a shared snapshot.
            conn.execute("BEGIN")
            found = [(sha, length, _rows_of(conn, owner, sha, length)) for sha, length in pairs]
        # The disk is looked at after the read: a slow mount must not hold the transaction.
        answers: list[dict] = []
        for sha, length, rows in found:
            status = _status_of(*rows, is_gone)
            if status is not None:
                answers.append({"sha256": sha, "byte_length": length, **status})
        return answers
