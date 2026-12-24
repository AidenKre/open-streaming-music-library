"""Uploads: batches, items, receipts, validation, commits, retention.

One part of ``Database`` (``app/database/database.py``). It imports the shared
core and never another part.
"""

import json
import sqlite3
import uuid
from collections.abc import Callable, Collection, Iterable, Mapping, Sequence
from sqlite3 import Connection
from typing import TYPE_CHECKING, Literal, TypeVar

from pydantic import BaseModel

import app.database.core as database_core
from app.core import job_runtime
from app.core.fast_upload import ExactMatchTags, FastDecision
from app.core.invariant import not_none
from app.core.owner import _require_owner
from app.core.storage_purposes import ALL_PURPOSES, UPLOAD_RECEIVE, UPLOAD_SOURCE, UPLOAD_WORK
from app.core.upload_states import (
    CANCELLABLE,
    ENDED_STATES,
    SOURCE_RELEASE_STATES,
    STAGED_MATCH_STATES,
    HoldReason,
)
from app.database.core import (
    FINGERPRINT_COLUMNS,
    IDENTITY_COLUMNS,
    AllocationTotals,
    DatabaseCore,
    tag_match_key,
)
from app.database.operation_receipts import Replay as OpReplay

if TYPE_CHECKING:
    from app.models.identity_types import AudioIdentity
    from app.models.track import Track
    from app.models.uploads import AllocationRequest, CommitOperation, ResolveDuplicateOperation

# Item columns the API may read; server-internal ones (part_path, source_path,
# lease_boot_id) are deliberately absent so a path cannot leak.
_UPLOAD_ITEM_API_COLUMNS = (
    "item_uuid",
    "batch_uuid",
    "parent_item_uuid",
    "filename",
    "selection_index",
    "member_order_key",
    "state",
    "expected_bytes",
    "expected_sha256",
    "received_bytes",
    "review_version",
    "error_code",
    "error_message",
    "error_retryable",
    "created_at",
    "updated_at",
    "detected_metadata",
    "duplicate_report",
    "kind",
    "skipped_members",
    "result_track_uuid",
    "result_revision",
    "duplicate_kind",
    "conflict_track_uuids",
    "hold_reason",
)


# Columns a state transition may set besides state/updated_at. Never
# interpolate a name that is not listed here.
_UPLOAD_TRANSITION_FIELDS = frozenset(
    {
        "error_code",
        "error_message",
        "error_retryable",
        "cancel_requested",
        "result_track_uuid",
        "result_revision",
        "lease_boot_id",
        "conflict_track_uuids",
        "duplicate_kind",
        "progress_at",
    }
)


# Item states a worker holds (a transfer or a validation): cancelling one sets
# the durable flag.
_LEASED_STATES = frozenset({"receiving", "validating"})
# One bound placeholder per ended state (``app.core.upload_states``), for ``state [NOT] IN (…)``.
_ENDED_MARKS = ", ".join("?" * len(ENDED_STATES))
# Spelled out, not bound: SQLite uses the partial indexes idx_upload_items_ended_* only for a
# statement spelling their exact list.
_ENDED_LITERALS = ", ".join(f"'{state}'" for state in ENDED_STATES)
# Every purpose, bound: no filter, but it lets the lookup seek idx_storage_reservations_owner.
_ALL_PURPOSE_MARKS = ", ".join("?" * len(ALL_PURPOSES))
# What keeps a batch item from the prune; bound: ENDED_STATES, updated_before, ALL_PURPOSES.
_PRUNE_KEPT_PREDICATE = (
    # Reason: Built at import from module constants only.
    f" state NOT IN ({_ENDED_MARKS})"  # noqa: S608
    " OR updated_at > ? OR source_path IS NOT NULL OR part_path IS NOT NULL"
    " OR EXISTS (SELECT 1 FROM storage_reservations r WHERE r.owner_id = upload_items.owner_id"
    "            AND r.purpose IN "
    f"({_ALL_PURPOSE_MARKS}) AND r.subject_ref = upload_items.item_uuid)"
    " OR EXISTS (SELECT 1 FROM upload_commit_journal j WHERE j.owner_id = upload_items.owner_id"
    "            AND j.item_uuid = upload_items.item_uuid)"
    # Never the table's newest identity row: its cascade would lower a running check's watermark.
    " OR EXISTS (SELECT 1 FROM upload_item_audio_identity i"
    " WHERE i.owner_id = upload_items.owner_id"
    "            AND i.item_uuid = upload_items.item_uuid"
    "            AND i.rowid = (SELECT MAX(rowid) FROM upload_item_audio_identity))"
)

# The identity rows of an owner's other items in the waiting states; bound:
# owner, the item itself, then STAGED_MATCH_STATES.
_STAGED_IDENTITY_ROWS = (
    # Reason: Built at import: one ? per state of a constant tuple.
    "SELECT i.* FROM upload_item_audio_identity i JOIN upload_items u"  # noqa: S608
    " ON u.owner_id = i.owner_id AND u.item_uuid = i.item_uuid"
    " WHERE i.owner_id = ? AND i.item_uuid <> ?"
    f" AND u.state IN ({', '.join('?' * len(STAGED_MATCH_STATES))})"
)

# The tracks' own title, artist and album (not the effective artist); bound: owner, then the uuids.
_EXACT_MATCH_TAGS_SQL = (
    "SELECT m.uuid_id, m.title, m.artist, m.album FROM live_tracks t"
    " JOIN trackmetadata m ON m.uuid_id = t.uuid_id"
    " WHERE t.owner_id = ? AND t.uuid_id IN ({marks})"
)


class _AutoCommitReceipt(BaseModel):
    """What the receipt of a server-made commit is the hash of."""

    item_uuid: str
    base_review_version: int


T = TypeVar("T")


class UploadItemsInUse(Exception):
    def __init__(self, item_uuids: list[str]) -> None:
        self.item_uuids = item_uuids
        super().__init__("Upload item IDs already in use")


class UploadsPart(DatabaseCore):
    """The ``upload_batches``, ``upload_items`` and ``upload_commit_journal`` rows
    with their identity and acknowledgement rows: allocation, the streamed
    receipt, validation and ZIP expansion, review, the commit steps, start-up
    reconcile, expiry and retention."""

    # ── upload receipt reconcile (startup; server-wide, owner taken from each row) ──

    def list_upload_receipts_to_reconcile(self, *, boot_id: str) -> list[dict]:
        """Receiving rows whose lease is not ``boot_id``, and non-receiving rows
        that still name a part file."""
        with self._connection() as conn:
            rows = conn.execute(
                "SELECT owner_id, item_uuid, batch_uuid, state, expected_bytes, expected_sha256,"
                " part_path, source_path FROM upload_items"
                " WHERE state = 'receiving' AND (lease_boot_id IS NULL OR lease_boot_id <> ?)"
                " UNION ALL"  # UNION ALL, not OR: each arm uses its own index
                " SELECT owner_id, item_uuid, batch_uuid, state, expected_bytes, expected_sha256,"
                " part_path, source_path FROM upload_items"
                " WHERE state <> 'receiving' AND part_path IS NOT NULL"
                " ORDER BY owner_id, item_uuid",
                (boot_id,),
            ).fetchall()
        return [dict(row) for row in rows]

    # ── upload validation (background worker; server-wide, owner taken from each row) ──

    def finish_upload_validation(
        self,
        *,
        owner_id: int,
        item_uuid: str,
        boot_id: str,
        review_version: int,
        detected_metadata: str,
        identity_columns: dict | None,
        check: Callable[[Connection, sqlite3.Row, list[sqlite3.Row]], str],
        watermark: int,
        now: int,
        decide: Callable[[Sequence[ExactMatchTags], str], FastDecision] | None = None,
        commit_fields: Callable[[dict, str, str], dict] | None = None,
    ) -> bool | FastDecision | None:
        """validating -> review_ready in one transaction, guarded by this boot's
        lease and the claimed review_version (False, nothing written, when it no
        longer holds). Stores the identity (when given), runs
        ``check(conn, own_identity_row, newer_rows) -> report_json`` and stores
        the report and detected metadata. ``newer_rows`` are the identity rows of
        the owner's other waiting items written after ``watermark`` (an
        ``upload_identity_watermark`` read before the report was computed).

        With ``decide`` (an item of an Import without review upload) the
        library copies of the report found under the lock are read with their
        tags and handed to ``decide`` with the report; its decision is written
        in the same transaction and returned (None, nothing written, when the
        lease no longer holds): ``skip`` ends the item ``duplicate`` of that track,
        ``hold`` leaves it ``review_ready`` with the reason, ``commit`` accepts a
        server-made commit whose journal fields ``commit_fields(row,
        operation_uuid, new_track_uuid)`` gives. An error raised by either rolls
        everything back."""
        owner = _require_owner(owner_id)
        key = str(uuid.UUID(str(item_uuid)))
        with self._connection(commit=True, immediate=True) as conn:
            held = conn.execute(
                "SELECT 1 FROM upload_items WHERE owner_id = ? AND item_uuid = ?"
                " AND state = 'validating' AND lease_boot_id = ? AND review_version = ?",
                (owner, key, boot_id, review_version),
            ).fetchone()
            if held is None:
                return None if decide is not None else False
            own, newer = self._store_identity_and_read_newer_in(
                conn, owner, key, identity_columns, watermark
            )
            report_json = check(conn, own, newer)
            decision = (
                None
                if decide is None
                else decide(self._exact_match_tags_in(conn, owner, report_json), report_json)
            )
            outcome = None if decision is None else decision.outcome
            conn.execute(
                "UPDATE upload_items SET state = ?, kind = 'audio',"
                " detected_metadata = ?, duplicate_report = ?, lease_boot_id = NULL,"
                " error_code = NULL, error_message = NULL, error_retryable = NULL, hold_reason = ?,"
                " updated_at = ?, progress_at = ? WHERE owner_id = ? AND item_uuid = ?",
                (
                    "validating" if outcome == "skip" else "review_ready",
                    detected_metadata,
                    report_json,
                    (
                        HoldReason(decision.hold_reason).value
                        if decision is not None and decision.outcome == "hold"
                        else None
                    ),
                    now,
                    now,
                    owner,
                    key,
                ),
            )
            if decision is not None and decision.outcome == "skip":
                if not self._end_item_as_duplicate_in(
                    conn,
                    owner_id=owner,
                    item_uuid=key,
                    from_states=("validating",),
                    track_uuid=not_none(decision.track_uuid, "a skip's track"),
                    kind="exact",
                    now=now,
                ):
                    raise RuntimeError("upload item left validating under the write lock")
            elif outcome == "commit":
                self._accept_server_commit_in(
                    conn, owner=owner, key=key, commit_fields=commit_fields, now=now
                )
            else:
                self._touch_upload_batch_in(conn, owner, key, now)
            return True if decide is None else decision

    @staticmethod
    def _store_identity_and_read_newer_in(
        conn: Connection,
        owner: int,
        key: str,
        identity_columns: dict | None,
        watermark: int,
    ) -> tuple[sqlite3.Row, list[sqlite3.Row]]:
        """Stores the item's identity row (when given), moves it above every
        other row and returns it with the owner's other waiting items' rows
        above ``watermark``. Rowids only grow because the newest row is never
        deleted (an ended item's row goes once a newer row exists), so every
        row written after a watermark lies above it."""
        (top,) = conn.execute(
            "SELECT COALESCE(MAX(rowid), 0) FROM upload_item_audio_identity"
        ).fetchone()
        if identity_columns is not None:
            names = list(identity_columns)
            allowed = {*IDENTITY_COLUMNS, *FINGERPRINT_COLUMNS, "fp_failure_reason"}
            if not set(names) <= allowed:
                raise ValueError("unknown upload identity column")
            conn.execute(
                # Reason: Columns are checked against the allowed set above; values are bound.
                f"INSERT OR REPLACE INTO upload_item_audio_identity"  # noqa: S608
                f" (owner_id, item_uuid, {', '.join(names)})"
                f" VALUES (?, ?, {', '.join('?' * len(names))})",
                (owner, key, *(identity_columns[n] for n in names)),
            )
        conn.execute(
            "UPDATE upload_item_audio_identity SET rowid ="
            " (SELECT COALESCE(MAX(rowid), 0) + 1 FROM upload_item_audio_identity)"
            " WHERE owner_id = ? AND item_uuid = ?",
            (owner, key),
        )
        own = conn.execute(
            "SELECT * FROM upload_item_audio_identity WHERE owner_id = ? AND item_uuid = ?",
            (owner, key),
        ).fetchone()
        # +owner_id and CROSS JOIN keep the planner on the rowid range.
        newer = conn.execute(
            # Reason: One ? per state of a constant tuple; the states are bound.
            "SELECT i.* FROM upload_item_audio_identity i CROSS JOIN upload_items u"  # noqa: S608
            " WHERE i.rowid > ? AND +i.owner_id = ? AND i.item_uuid <> ?"
            " AND u.owner_id = i.owner_id AND u.item_uuid = i.item_uuid"
            f" AND u.state IN ({', '.join('?' * len(STAGED_MATCH_STATES))})"
            " ORDER BY i.item_uuid",
            (int(watermark), owner, key, *STAGED_MATCH_STATES),
        ).fetchall()
        conn.execute(
            # Reason: Constant SQL from module constants only.
            "DELETE FROM upload_item_audio_identity WHERE rowid = ? AND EXISTS ("  # noqa: S608
            "SELECT 1 FROM upload_items u WHERE u.owner_id = upload_item_audio_identity.owner_id"
            " AND u.item_uuid = upload_item_audio_identity.item_uuid"
            f" AND u.state IN ({_ENDED_MARKS}))",
            (int(top), *ENDED_STATES),
        )
        return own, newer

    @staticmethod
    def _exact_match_tags_in(
        conn: Connection, owner: int, report_json: str
    ) -> list[ExactMatchTags]:
        """The library copies of a report (its exact library matches, finder
        order) that are still live tracks of ``owner``, with their own title,
        artist and album; inside the caller's transaction."""
        report = json.loads(report_json)
        found = [
            m["id"]
            for m in report.get("matches", ())
            if m.get("ref") == "library_track" and m.get("kind") == "exact"
        ]
        if not found:
            return []
        rows = conn.execute(
            _EXACT_MATCH_TAGS_SQL.format(marks=", ".join("?" * len(found))),
            (owner, *found),
        ).fetchall()
        tags = {row["uuid_id"]: row for row in rows}
        return [
            ExactMatchTags(
                track_uuid=u,
                title=tags[u]["title"],
                artist=tags[u]["artist"],
                album=tags[u]["album"],
            )
            for u in found
            if u in tags
        ]

    def _accept_server_commit_in(
        self,
        conn: Connection,
        *,
        owner: int,
        key: str,
        commit_fields: Callable[[dict, str, str], dict] | None,
        now: int,
    ) -> None:
        """The server-made commit of a checked item that is now ``review_ready``:
        its receipt (kind ``upload_auto_commit``), then the one acceptance of a
        commit, with an operation and a track UUID made here."""
        operation, new_track = str(uuid.uuid4()), str(uuid.uuid4())
        item = not_none(self._upload_item_in(conn, owner_id=owner, item_uuid=key), "the item")
        private = not_none(
            conn.execute(
                "SELECT source_path, detected_metadata FROM upload_items"
                " WHERE owner_id = ? AND item_uuid = ?",
                (owner, key),
            ).fetchone(),
            "the item's row",
        )
        self._with_operation_in(
            conn,
            owner_id=owner,
            operation_uuid=operation,
            kind="upload_auto_commit",
            request_model=_AutoCommitReceipt(
                item_uuid=key, base_review_version=item["review_version"]
            ),
            now=now,
        )
        fields = not_none(commit_fields, "the commit's fields")(
            {
                **item,
                "source_path": private["source_path"],
                "detected_metadata": private["detected_metadata"],
            },
            operation,
            new_track,
        )
        self._accept_commit_in(
            conn,
            owner_id=owner,
            item_uuid=key,
            operation_uuid=operation,
            fields=fields,
            decided_by="server",
            now=now,
        )
        self._set_operation_result_in(conn, owner_id=owner, operation_uuid=operation, result=key)

    def upload_identity_watermark(self) -> int:
        """The highest ``rowid`` of ``upload_item_audio_identity`` (0 when empty),
        on a read connection: identity rows above it were written later."""
        with self._connection() as conn:
            (top,) = conn.execute(
                "SELECT COALESCE(MAX(rowid), 0) FROM upload_item_audio_identity"
            ).fetchone()
        return int(top)

    def upload_item_identity_row(self, *, owner_id: int, item_uuid: str) -> dict | None:
        """The item's own stored identity row (None when the owner has none for
        it), on a read connection: an item re-checked without hashing."""
        owner = _require_owner(owner_id)
        key = str(uuid.UUID(str(item_uuid)))
        with self._connection() as conn:
            row = conn.execute(
                "SELECT * FROM upload_item_audio_identity WHERE owner_id = ? AND item_uuid = ?",
                (owner, key),
            ).fetchone()
        return None if row is None else dict(row)

    def upload_report_read(
        self,
        *,
        owner_id: int,
        item_uuid: str,
        report: Callable[[Connection, Callable[[], list[sqlite3.Row]]], T],
    ) -> T:
        """Run ``report(conn, read_rows)`` on one read connection (no write, no
        transaction held between statements) and return what it returns;
        raises what it raises. ``read_rows()`` reads, when the report asks, the
        identity rows of the owner's other items in the waiting states, ordered
        by item uuid; a report that never asks reads none."""
        owner = _require_owner(owner_id)
        key = str(uuid.UUID(str(item_uuid)))
        with self._connection() as conn:

            def read_rows() -> list[sqlite3.Row]:
                return conn.execute(
                    _STAGED_IDENTITY_ROWS + " ORDER BY i.item_uuid",
                    (owner, key, *STAGED_MATCH_STATES),
                ).fetchall()

            return report(conn, read_rows)

    def fail_upload_validation(
        self,
        *,
        owner_id: int,
        item_uuid: str,
        boot_id: str,
        review_version: int,
        error_code: str,
        error_message: str,
        error_retryable: bool,
        now: int,
    ) -> list[dict] | None:
        """validating -> failed, guarded by this boot's lease and review_version
        (None, nothing written, when it no longer holds); the source and its quota
        row stay. Archive children: unpublished ones are deleted a chunk per
        transaction (the parent's ``kind`` cleared first, so a cut run is finished
        by the next attempt); published ones keep their source, and those still
        ``validating`` end ``failed`` (not retryable). The skipped count is cleared.
        Returns every child (item_uuid, batch_uuid, source_path)."""
        owner = _require_owner(owner_id)
        key = str(uuid.UUID(str(item_uuid)))
        children = None
        batch = None
        pending: list[str] = []
        while True:
            with self._connection(commit=True, immediate=True) as conn:
                if children is None:
                    held = conn.execute(
                        "SELECT batch_uuid FROM upload_items WHERE owner_id = ? AND item_uuid = ?"
                        " AND state = 'validating' AND lease_boot_id = ? AND review_version = ?",
                        (owner, key, boot_id, review_version),
                    ).fetchone()
                    if held is None:
                        return None
                    # Children share the parent's batch (composite FK): naming it lets the
                    # lookup use the whole of idx_upload_items_parent.
                    batch = held["batch_uuid"]
                    children = [
                        dict(r)
                        for r in conn.execute(
                            "SELECT item_uuid, batch_uuid, source_path FROM upload_items"
                            " WHERE owner_id = ?"
                            " AND batch_uuid = ? AND parent_item_uuid = ?",
                            (owner, batch, key),
                        )
                    ]
                    pending = [c["item_uuid"] for c in children if c["source_path"] is None]
                if len(pending) > database_core.ROWS_PER_TRANSACTION:
                    cur = conn.execute(
                        "UPDATE upload_items SET kind = NULL WHERE owner_id = ? AND item_uuid = ?"
                        " AND state = 'validating' AND lease_boot_id = ? AND review_version = ?",
                        (owner, key, boot_id, review_version),
                    )
                    if cur.rowcount != 1:
                        return None
                    conn.execute(
                        "DELETE FROM upload_items WHERE owner_id = ? AND source_path IS NULL"
                        " AND item_uuid IN (SELECT value FROM json_each(?))",
                        (owner, json.dumps(pending[: database_core.ROWS_PER_TRANSACTION])),
                    )
                    pending = pending[database_core.ROWS_PER_TRANSACTION :]
                    continue
                cur = conn.execute(
                    "UPDATE upload_items SET state = 'failed', error_code = ?, error_message = ?,"
                    " error_retryable = ?, lease_boot_id = NULL, updated_at = ?,"
                    " progress_at = ?"
                    " WHERE owner_id = ? AND item_uuid = ? AND state = 'validating'"
                    " AND lease_boot_id = ? AND review_version = ?",
                    (
                        error_code,
                        error_message,
                        int(bool(error_retryable)),
                        now,
                        now,
                        owner,
                        key,
                        boot_id,
                        review_version,
                    ),
                )
                if cur.rowcount != 1:
                    return None
                published = [c["item_uuid"] for c in children if c["source_path"] is not None]
                if published:
                    conn.execute(
                        "UPDATE upload_items SET state = 'failed', error_code = ?,"
                        " error_message = ?,"
                        " error_retryable = 0, lease_boot_id = NULL, updated_at = ?,"
                        " progress_at = ?"
                        " WHERE owner_id = ? AND state = 'validating'"
                        " AND item_uuid IN (SELECT value FROM json_each(?))",
                        (error_code, error_message, now, now, owner, json.dumps(published)),
                    )
                conn.execute(
                    "DELETE FROM upload_items"
                    " WHERE owner_id = ? AND batch_uuid = ? AND parent_item_uuid = ?"
                    " AND source_path IS NULL",
                    (owner, batch, key),
                )
                conn.execute(
                    "UPDATE upload_items SET skipped_members = NULL"
                    " WHERE owner_id = ? AND item_uuid = ?",
                    (owner, key),
                )
                self._touch_upload_batch_in(conn, owner, key, now)
                return children

    def advance_dead_upload_receipt(
        self,
        *,
        owner_id: int,
        item_uuid: str,
        boot_id: str,
        source_path: str,
        received_bytes: int,
        received_sha256: str,
        receive_purpose: str,
        settled_purpose: str,
        now: int,
        keep_part: bool = False,
    ) -> bool:
        """A dead transfer's complete source: receiving -> validating, and its
        quota row becomes a durable on-disk row (restored if it was lost).
        ``keep_part`` keeps a part path recorded that could not be removed."""
        owner = _require_owner(owner_id)
        with self._connection(commit=True, immediate=True) as conn:
            cur = conn.execute(
                "UPDATE upload_items SET state = 'validating', source_path = ?, received_bytes = ?,"
                " received_sha256 = ?, part_path = CASE WHEN ? THEN part_path ELSE NULL END,"
                " lease_boot_id = NULL, error_code = NULL,"
                " error_message = NULL, error_retryable = NULL, progress_at = ?, updated_at = ?"
                " WHERE owner_id = ? AND item_uuid = ? AND state = 'receiving'"
                " AND (lease_boot_id IS NULL OR lease_boot_id <> ?)",
                (
                    source_path,
                    received_bytes,
                    received_sha256,
                    int(keep_part),
                    now,
                    now,
                    owner,
                    item_uuid,
                    boot_id,
                ),
            )
            if cur.rowcount != 1:
                return False
            self._touch_upload_batch_in(conn, owner, item_uuid, now)
            self._settle_upload_quota_in(
                conn,
                owner,
                item_uuid,
                settled_purpose=settled_purpose,
                nbytes=received_bytes,
                receive_purpose=receive_purpose,
            )
            return True

    def return_dead_upload_receipt(
        self,
        *,
        owner_id: int,
        item_uuid: str,
        boot_id: str,
        receive_purpose: str,
        error_code: str,
        error_message: str,
        now: int,
    ) -> bool:
        """A dead transfer without a complete source: receiving -> allocated with a
        retryable error, and its in-flight quota rows released."""
        owner = _require_owner(owner_id)
        with self._connection(commit=True, immediate=True) as conn:
            cur = conn.execute(
                "UPDATE upload_items SET state = 'allocated', error_code = ?, error_message = ?,"
                " error_retryable = 1, received_bytes = 0, received_sha256 = NULL,"
                " part_path = NULL,"
                " source_path = NULL, lease_boot_id = NULL, updated_at = ?"
                " WHERE owner_id = ? AND item_uuid = ? AND state = 'receiving'"
                " AND (lease_boot_id IS NULL OR lease_boot_id <> ?)",
                (error_code, error_message, now, owner, item_uuid, boot_id),
            )
            if cur.rowcount != 1:
                return False
            self._touch_upload_batch_in(conn, owner, item_uuid, now)
            self._delete_reservations_in(
                conn,
                where="owner_id = ? AND subject_ref = ? AND purpose = ?",
                args=(owner, item_uuid, receive_purpose),
            )
            return True

    def fail_dead_upload_receipt(
        self,
        *,
        owner_id: int,
        item_uuid: str,
        boot_id: str,
        error_code: str,
        error_message: str,
        now: int,
        kept_path: str | None = None,
    ) -> bool:
        """A dead transfer whose leftover could not be removed: receiving -> failed,
        a path kept so the next start retries the removal: the part path, or
        ``kept_path`` when the file left on disk is another (the source the part
        was renamed to)."""
        owner = _require_owner(owner_id)
        with self._connection(commit=True, immediate=True) as conn:
            cur = conn.execute(
                "UPDATE upload_items SET state = 'failed', error_code = ?, error_message = ?,"
                " error_retryable = 0, received_bytes = 0,"
                " part_path = COALESCE(?, part_path), lease_boot_id = NULL, updated_at = ?"
                " WHERE owner_id = ? AND item_uuid = ? AND state = 'receiving'"
                " AND (lease_boot_id IS NULL OR lease_boot_id <> ?)",
                (error_code, error_message, kept_path, now, owner, item_uuid, boot_id),
            )
            if cur.rowcount != 1:
                return False
            self._touch_upload_batch_in(conn, owner, item_uuid, now)
            self._keep_leftover_reservation_in(conn, owner, item_uuid)
            return True

    @staticmethod
    def _keep_leftover_reservation_in(conn: Connection, owner: int, item_uuid: str) -> None:
        """A part left on disk stays counted: its receive reservation loses its
        lease, so the start-up reconcile of other boots' leases keeps it."""
        rows = conn.execute(
            "SELECT id FROM storage_reservations"
            " WHERE owner_id = ? AND subject_ref = ? AND purpose = ?",
            (owner, item_uuid, UPLOAD_RECEIVE),
        ).fetchall()
        for row in rows:
            DatabaseCore._settle_reservation_in(conn, row[0], purpose=UPLOAD_RECEIVE)

    def clear_upload_part(self, *, owner_id: int, item_uuid: str) -> None:
        """Forget the part path and lease of a row that is no longer receiving,
        and the unleased receive reservation that kept a leftover part counted."""
        owner = _require_owner(owner_id)
        with self._connection(commit=True, immediate=True) as conn:
            cur = conn.execute(
                "UPDATE upload_items SET part_path = NULL, lease_boot_id = NULL"
                " WHERE owner_id = ? AND item_uuid = ? AND state <> 'receiving'",
                (owner, item_uuid),
            )
            if cur.rowcount == 1:
                self._delete_reservations_in(
                    conn,
                    where=(
                        "owner_id = ? AND subject_ref = ? AND purpose = ? AND lease_boot_id IS NULL"
                    ),
                    args=(owner, item_uuid, UPLOAD_RECEIVE),
                )

    def list_upload_source_reservations(self, *, purpose: str) -> list[dict]:
        """Each reservation of ``purpose`` with its owner and its item's state and
        source path (None when the item does not exist)."""
        with self._connection() as conn:
            rows = conn.execute(
                "SELECT r.id AS id, r.owner_id AS owner_id, i.state AS state,"
                " i.source_path AS source_path"
                " FROM storage_reservations r"
                " LEFT JOIN upload_items i"
                " ON i.owner_id = r.owner_id AND i.item_uuid = r.subject_ref"
                " WHERE r.purpose = ? ORDER BY r.id",
                (purpose,),
            ).fetchall()
        return [dict(row) for row in rows]

    # ── uploads ────────────────────────────────────────────────────

    def allocate_upload_batch(
        self,
        request: "AllocationRequest",
        *,
        owner_id: int,
        now: int,
        admit: Callable[[AllocationTotals], None],
        default_limit_bytes: int | None,
    ) -> bool:
        """True for a new allocation, False for an exact replay. A replay is answered
        before any limit; a new request is given to ``admit`` with the owner's totals,
        read in this transaction, and ``admit`` raises to refuse it."""
        owner = _require_owner(owner_id)
        batch_uuid = str(request.batch_uuid)
        with self._connection(commit=True, immediate=True) as conn:
            outcome = self._with_operation_in(
                conn,
                owner_id=owner,
                operation_uuid=batch_uuid,
                kind="upload_allocation",
                request_model=request,
                now=now,
            )
            if isinstance(outcome, OpReplay):
                return False
            usage = DatabaseCore._owner_usage_in(
                conn, owner, default_limit_bytes=default_limit_bytes, sums_when_unlimited=False
            )
            admit(
                AllocationTotals(
                    usage=usage,
                    announced=(
                        DatabaseCore._announced_bytes_in(conn, owner)
                        if usage.limit_bytes is not None
                        else None
                    ),
                )
            )
            taken = self._taken_upload_items_in(
                conn, owner, [str(item.item_uuid) for item in request.items]
            )
            if taken:
                raise UploadItemsInUse(sorted(taken))
            self._insert_upload_batch_in(conn, owner, batch_uuid, request, now)
            self._set_operation_result_in(
                conn, owner_id=owner, operation_uuid=batch_uuid, result=batch_uuid
            )
        return True

    @staticmethod
    def _taken_upload_items_in(conn: Connection, owner: int, item_uuids: list[str]) -> set[str]:
        """The UUIDs among ``item_uuids`` the owner already has an item for."""
        taken = set()
        for start in range(0, len(item_uuids), 500):
            chunk = item_uuids[start : start + 500]
            marks = ",".join("?" for _ in chunk)
            taken.update(
                row[0]
                for row in conn.execute(
                    # Reason: Constant SQL and one ? per value; the values are bound.
                    "SELECT item_uuid FROM upload_items "  # noqa: S608
                    f"WHERE owner_id = ? AND item_uuid IN ({marks})",
                    (owner, *chunk),
                )
            )
        return taken

    @staticmethod
    def _insert_upload_batch_in(
        conn: Connection, owner: int, batch_uuid: str, request: "AllocationRequest", now: int
    ) -> None:
        """The batch row and one ``allocated`` item per file of ``request``."""
        auto_import = int(request.auto_import)
        conn.execute(
            "INSERT INTO upload_batches (owner_id, batch_uuid, label, created_at, updated_at, "
            "auto_import) VALUES (?, ?, ?, ?, ?, ?)",
            (owner, batch_uuid, request.label, now, now, auto_import),
        )
        conn.executemany(
            "INSERT INTO upload_items (owner_id, item_uuid, batch_uuid, filename, "
            "selection_index, member_order_key, expected_bytes, expected_sha256, "
            "state, created_at, updated_at, progress_at, auto_import, import_duplicates) "
            "VALUES (?, ?, ?, ?, ?, '', ?, ?, 'allocated', ?, ?, ?, ?, ?)",
            [
                (
                    owner,
                    str(item.item_uuid),
                    batch_uuid,
                    item.filename,
                    index,
                    item.byte_length,
                    item.sha256,
                    *(now, now, now),
                    auto_import,
                    int(request.import_duplicates),
                )
                for index, item in enumerate(request.items)
            ],
        )

    def get_upload_batch(self, batch_uuid: str | uuid.UUID, *, owner_id: int) -> dict | None:
        owner = _require_owner(owner_id)
        key = str(uuid.UUID(str(batch_uuid)))
        with self._connection() as conn:
            row = conn.execute(
                "SELECT batch_uuid, label, created_at, updated_at, auto_import FROM upload_batches "
                "WHERE owner_id = ? AND batch_uuid = ?",
                (owner, key),
            ).fetchone()
            if row is None:
                return None
            counts = self._upload_state_counts_in(conn, owner, [key])
            held = self._upload_failed_import_counts_in(conn, owner, counts)
        return self._with_counts(dict(row), counts.get(key, {}), held.get(key, 0))

    def upload_batch_exists(self, batch_uuid: str | uuid.UUID, *, owner_id: int) -> bool:
        """Whether the owner has this batch: one lookup by its key, no counts."""
        owner = _require_owner(owner_id)
        key = str(uuid.UUID(str(batch_uuid)))
        with self._connection() as conn:
            return (
                conn.execute(
                    "SELECT 1 FROM upload_batches WHERE owner_id = ? AND batch_uuid = ?",
                    (owner, key),
                ).fetchone()
                is not None
            )

    @staticmethod
    def _upload_state_counts_in(conn: Connection, owner: int, batch_uuids: list[str]) -> dict:
        """{batch_uuid: {state: count}} for the caller's batches (non-zero only)."""
        marks = ",".join("?" for _ in batch_uuids)
        counts: dict[str, dict[str, int]] = {}
        for batch_uuid, state, count in conn.execute(
            # Reason: Constant SQL and one ? per value; the values are bound.
            "SELECT batch_uuid, state, count(*) FROM upload_items "  # noqa: S608
            "INDEXED BY idx_upload_items_parent "
            f"WHERE owner_id = ? AND batch_uuid IN ({marks}) "
            "GROUP BY batch_uuid, state",
            (owner, *batch_uuids),
        ):
            counts.setdefault(batch_uuid, {})[state] = count
        return counts

    @staticmethod
    def _upload_failed_import_counts_in(conn: Connection, owner: int, counts: dict) -> dict:
        """{batch_uuid: count} of the items held with the ``HoldReason.IMPORT_FAILED`` reason whose
        stored error is retryable (one the server calls not retryable cannot be helped by trying
        again), for the batches whose state counts show a ``review_ready`` item; no statement
        otherwise."""
        batch_uuids = [b for b, by_state in counts.items() if by_state.get("review_ready")]
        if not batch_uuids:
            return {}
        marks = ",".join("?" for _ in batch_uuids)
        return dict(
            conn.execute(
                # Reason: Constant SQL and one ? per value; the values are bound.
                "SELECT batch_uuid, count(*) FROM upload_items INDEXED BY idx_upload_items_parent "  # noqa: S608
                f"WHERE owner_id = ? AND batch_uuid IN ({marks}) "
                "AND state = 'review_ready' AND hold_reason = ? AND error_retryable = 1 "
                "GROUP BY batch_uuid",
                (owner, *batch_uuids, HoldReason.IMPORT_FAILED.value),
            ).fetchall()
        )

    @staticmethod
    def _with_counts(batch: dict, counts: dict, failed_imports: int = 0) -> dict:
        batch["item_count"] = sum(counts.values())
        batch["state_counts"] = counts
        batch["failed_imports"] = failed_imports
        return batch

    def list_upload_batches(
        self, *, owner_id: int, after: tuple[int, str] | None, limit: int
    ) -> list[dict]:
        """Keyset page ascending by (created_at, batch_uuid)."""
        owner = _require_owner(owner_id)
        sql = (
            "SELECT batch_uuid, label, created_at, updated_at, auto_import FROM upload_batches "
            "WHERE owner_id = ?"
        )
        params: list = [owner]
        if after is not None:
            sql += " AND (created_at, batch_uuid) > (?, ?)"
            params += [after[0], after[1]]
        sql += " ORDER BY created_at, batch_uuid LIMIT ?"
        params.append(limit)
        with self._connection() as conn:
            batches = [dict(row) for row in conn.execute(sql, params)]
            counts = (
                self._upload_state_counts_in(conn, owner, [b["batch_uuid"] for b in batches])
                if batches
                else {}
            )
            held = self._upload_failed_import_counts_in(conn, owner, counts)
        return [
            self._with_counts(b, counts.get(b["batch_uuid"], {}), held.get(b["batch_uuid"], 0))
            for b in batches
        ]

    def list_upload_items(
        self,
        batch_uuid: str | uuid.UUID,
        *,
        owner_id: int,
        top_level_only: bool = False,
        after: tuple[int, str, str] | None = None,
        limit: int | None = None,
    ) -> list[dict]:
        owner = _require_owner(owner_id)
        key = str(uuid.UUID(str(batch_uuid)))
        sql = (
            # Reason: The column list is a module constant.
            f"SELECT {', '.join(_UPLOAD_ITEM_API_COLUMNS)} FROM upload_items "  # noqa: S608
            "WHERE owner_id = ? AND batch_uuid = ?"
        )
        params: list[int | str] = [owner, key]
        if top_level_only:
            sql += " AND parent_item_uuid IS NULL"
        if after is not None:
            sql += " AND (selection_index, member_order_key, item_uuid) > (?, ?, ?)"
            params += list(after)
        sql += " ORDER BY selection_index, member_order_key, item_uuid"
        if limit is not None:
            sql += " LIMIT ?"
            params.append(limit)
        with self._connection() as conn:
            rows = conn.execute(sql, params).fetchall()
        return [self._upload_item_dict(row) for row in rows]

    def get_upload_item(self, item_uuid: str | uuid.UUID, *, owner_id: int) -> dict | None:
        with self._connection() as conn:
            return self._upload_item_in(conn, owner_id=owner_id, item_uuid=item_uuid)

    @staticmethod
    def _upload_item_in(
        conn: Connection, *, owner_id: int, item_uuid: str | uuid.UUID
    ) -> dict | None:
        """THE owner-scoped upload item lookup; reuse inside transactions."""
        owner = _require_owner(owner_id)
        key = str(uuid.UUID(str(item_uuid)))
        row = conn.execute(
            # Reason: The column list is a module constant.
            f"SELECT {', '.join(_UPLOAD_ITEM_API_COLUMNS)} FROM upload_items "  # noqa: S608
            "WHERE owner_id = ? AND item_uuid = ?",
            (owner, key),
        ).fetchone()
        return None if row is None else UploadsPart._upload_item_dict(row)

    @staticmethod
    def _transition_upload_item_in(
        conn: Connection,
        *,
        owner_id: int,
        item_uuid: str | uuid.UUID,
        from_states: Iterable[str],
        to_state: str,
        now: int,
        fields: dict | None = None,
        progress_at_most: int | None = None,
    ) -> bool:
        """THE item compare-and-swap: move an owned item between states only if
        it is still in one of from_states. The caller holds the write
        transaction. Does not touch progress_at; ``progress_at_most`` also requires the
        item's progress to be no newer than that."""
        if to_state == "review_ready":
            raise ValueError("an item enters review_ready only through its three writers")
        owner = _require_owner(owner_id)
        fields = fields or {}
        unknown = set(fields) - _UPLOAD_TRANSITION_FIELDS
        if unknown:
            raise ValueError(f"unsupported transition fields: {sorted(unknown)}")
        states = tuple(from_states)
        if not states:
            return False
        key = str(uuid.UUID(str(item_uuid)))
        # Leaving review_ready clears hold_reason; leaving
        # duplicate_conflict clears the conflict list.
        values = {"hold_reason": None}
        if to_state != "duplicate_conflict":
            values["conflict_track_uuids"] = None
        values.update(fields)
        names = sorted(values)
        assignments = "".join(f", {name} = ?" for name in names)
        marks = ",".join("?" for _ in states)
        bound = "" if progress_at_most is None else " AND progress_at <= ?"
        cur = conn.execute(
            # Reason: Field names are checked against the allowed set above; values are bound.
            f"UPDATE upload_items SET state = ?, updated_at = ?{assignments} "  # noqa: S608
            f"WHERE owner_id = ? AND item_uuid = ? AND state IN ({marks}){bound}",
            (
                to_state,
                now,
                *(values[n] for n in names),
                owner,
                key,
                *states,
                *(() if progress_at_most is None else (progress_at_most,)),
            ),
        )
        if cur.rowcount != 1:
            return False
        if to_state in ENDED_STATES:
            # Never the table's newest identity row: a running check's watermark must never fall
            # (the next finish removes it).
            conn.execute(
                "DELETE FROM upload_item_audio_identity WHERE owner_id = ? AND item_uuid = ?"
                " AND rowid < (SELECT MAX(rowid) FROM upload_item_audio_identity)",
                (owner, key),
            )
        UploadsPart._touch_upload_batch_in(conn, owner, key, now)
        return True

    @staticmethod
    def _touch_upload_batch_in(conn: Connection, owner: int, item_uuid: str, now: int) -> None:
        """Bump ``updated_at`` of the batch holding an item; the caller holds the transaction."""
        conn.execute(
            "UPDATE upload_batches SET updated_at = ? WHERE owner_id = ? AND batch_uuid = "
            "(SELECT batch_uuid FROM upload_items WHERE owner_id = ? AND item_uuid = ?)",
            (now, owner, owner, item_uuid),
        )

    def cancel_upload_item(
        self, item_uuid: str | uuid.UUID, *, owner_id: int, from_states: Iterable[str], now: int
    ) -> tuple[bool, dict | None, list[str]]:
        """Cancel an owned item in one write transaction. An item that a worker
        holds (``receiving`` or ``validating``, with any lease) also gets the durable
        ``cancel_requested`` flag; an ``allocated`` one does not. An archive that
        is then ``cancelled`` or ``expanded`` also cancels its children that are
        in ``from_states``; their uuids, sorted, are the third value. The children are
        cancelled by one set statement per chunk of ``ROWS_PER_TRANSACTION``, a
        chunk per transaction (the first in the parent's own). An expanded parent
        gets ``cancel_requested`` in its own transaction, which takes its children
        out of the check queue, and its children with a check in flight are
        cancelled there too."""
        owner = _require_owner(owner_id)
        states = tuple(from_states)
        size = database_core.ROWS_PER_TRANSACTION

        def cancel_chunk(conn: Connection, batch_uuid: str, chunk: list[str]) -> list[str]:
            return self._cancel_children_in(
                conn,
                owner_id=owner,
                batch_uuid=batch_uuid,
                chunk=chunk,
                from_states=states,
                now=now,
            )

        def cancel_one(conn: Connection, uuid_: str | uuid.UUID) -> bool:
            for state in states:
                flag = {"cancel_requested": 1} if state in _LEASED_STATES else None
                if self._transition_upload_item_in(
                    conn,
                    owner_id=owner_id,
                    item_uuid=uuid_,
                    from_states=(state,),
                    to_state="cancelled",
                    now=now,
                    fields=flag,
                ):
                    return True
            return False

        cancelled_children: list[str] = []
        children: list[str] = []
        with self._connection(commit=True, immediate=True) as conn:
            changed = cancel_one(conn, item_uuid)
            row = self._upload_item_in(conn, owner_id=owner_id, item_uuid=item_uuid)
            if row is not None and row["state"] in ("cancelled", "expanded"):
                # Sorted here, not in SQL: an ORDER BY would make the planner walk
                # the whole batch in item order instead of seeking the parent index.
                children = sorted(
                    r["item_uuid"]
                    for r in conn.execute(
                        "SELECT item_uuid FROM upload_items WHERE owner_id = ? AND batch_uuid = ?"
                        " AND parent_item_uuid = ?",
                        (owner, row["batch_uuid"], row["item_uuid"]),
                    )
                )
                if row["state"] == "expanded" and children:
                    # The flag takes the files out of the check queue
                    # at once; checks in flight are cancelled here.
                    conn.execute(
                        "UPDATE upload_items SET cancel_requested = 1"
                        " WHERE owner_id = ? AND item_uuid = ? AND state = 'expanded'",
                        (owner, row["item_uuid"]),
                    )
                    in_flight = [
                        r[0]
                        for r in conn.execute(
                            "SELECT item_uuid FROM upload_items"
                            " WHERE owner_id = ? AND batch_uuid = ?"
                            " AND parent_item_uuid = ? AND state IN ('receiving', 'validating')"
                            " AND lease_boot_id IS NOT NULL",
                            (owner, row["batch_uuid"], row["item_uuid"]),
                        )
                    ]
                    cancelled_children = cancel_chunk(conn, row["batch_uuid"], in_flight)
                cancelled_children += cancel_chunk(conn, row["batch_uuid"], children[:size])
        if row is not None:
            for start in range(size, len(children), size):
                with self._connection(commit=True, immediate=True) as conn:
                    cancelled_children += cancel_chunk(
                        conn, row["batch_uuid"], children[start : start + size]
                    )

        return changed, row, sorted(cancelled_children)

    @staticmethod
    def _cancel_children_in(
        conn: Connection,
        *,
        owner_id: int,
        batch_uuid: str,
        chunk: list[str],
        from_states: Iterable[str],
        now: int,
    ) -> list[str]:
        """Cancel the archive children of ``chunk`` that are in ``from_states``, in the
        caller's transaction; their uuids, sorted. The columns
        _transition_upload_item_in writes for 'cancelled'; the state guard leaves a
        child that has moved on alone."""
        states = tuple(from_states)
        leased = tuple(sorted(_LEASED_STATES))
        done = sorted(
            r[0]
            for r in conn.execute(
                # Reason: Constant SQL and one ? per value; the values are bound.
                "UPDATE upload_items SET state = 'cancelled', updated_at = ?, hold_reason = NULL,"  # noqa: S608
                " conflict_track_uuids = NULL, cancel_requested = CASE WHEN state IN"
                f" ({','.join('?' for _ in leased)}) THEN 1 ELSE cancel_requested END"
                " WHERE owner_id = ? AND item_uuid IN (SELECT value FROM json_each(?))"
                f" AND state IN ({','.join('?' for _ in states)}) RETURNING item_uuid",
                (now, *leased, owner_id, json.dumps(chunk), *states),
            )
        )
        if done:
            conn.execute(
                "UPDATE upload_batches SET updated_at = ? WHERE owner_id = ? AND batch_uuid = ?",
                (now, owner_id, batch_uuid),
            )
            conn.execute(
                "DELETE FROM upload_item_audio_identity WHERE owner_id = ?"
                " AND item_uuid IN (SELECT value FROM json_each(?))"
                " AND rowid < (SELECT MAX(rowid) FROM upload_item_audio_identity)",
                (owner_id, json.dumps(done)),
            )
        return done

    def list_orphaned_upload_children(self) -> list[dict]:
        """Janitor: every owner's archive child still in a cancellable state whose
        parent is ``cancelled``, or ``expanded`` with ``cancel_requested`` (a cancel
        cut short between its chunks), read without the write lock."""
        states = tuple(sorted(CANCELLABLE))
        with self._connection() as conn:
            rows = conn.execute(
                # Reason: Constant SQL and one ? per state; the states are bound.
                "SELECT c.owner_id, c.batch_uuid, c.parent_item_uuid, c.item_uuid"  # noqa: S608
                " FROM upload_items c"
                " WHERE c.parent_item_uuid IS NOT NULL"
                f" AND c.state IN ({','.join('?' for _ in states)})"
                " AND EXISTS (SELECT 1 FROM upload_items p WHERE p.owner_id = c.owner_id"
                " AND p.batch_uuid = c.batch_uuid AND p.item_uuid = c.parent_item_uuid"
                " AND (p.state = 'cancelled'"
                " OR (p.state = 'expanded' AND p.cancel_requested = 1)))",
                states,
            ).fetchall()
        return [dict(row) for row in rows]

    def cancel_orphaned_upload_children(
        self, *, owner_id: int, batch_uuid: str, parent_item_uuid: str, chunk: list[str], now: int
    ) -> int:
        """Janitor: the children of ``chunk`` are cancelled as the cancel itself does,
        in one write transaction, if their parent is still ``cancelled``, or
        ``expanded`` with ``cancel_requested`` (else nothing). Returns how many
        were cancelled."""
        with self._connection(commit=True, immediate=True) as conn:
            if (
                conn.execute(
                    "SELECT 1 FROM upload_items"
                    " WHERE owner_id = ? AND batch_uuid = ? AND item_uuid = ?"
                    " AND (state = 'cancelled' OR (state = 'expanded' AND cancel_requested = 1))",
                    (owner_id, batch_uuid, parent_item_uuid),
                ).fetchone()
                is None
            ):
                return 0
            return len(
                self._cancel_children_in(
                    conn,
                    owner_id=owner_id,
                    batch_uuid=batch_uuid,
                    chunk=chunk,
                    from_states=sorted(CANCELLABLE),
                    now=now,
                )
            )

    def retry_upload_item(
        self,
        item_uuid: str | uuid.UUID,
        *,
        owner_id: int,
        expected_review_version: int,
        source_checked: tuple[str | None, bool] | None,
        now: int,
    ) -> tuple[str, dict | None]:
        """Retry a ``duplicate_conflict`` or retryable ``failed`` item in one
        transaction, by compare-and-swap on ``review_version``. Outcomes:
        ``not_found``, ``version_conflict``, ``not_retryable`` or ``children_held``
        (an archive one of whose children still records a source; nothing written),
        ``validating`` or ``allocated`` (``review_version`` + 1). ``source_checked``
        is ``(path, present)``: the source path read before the transaction and
        whether its file was there, looked at outside any transaction; a failed
        item whose recorded path is no longer ``path`` is a ``version_conflict``.
        ``None`` means no look was made (the item was not a due retry when read):
        a failed item is then a ``version_conflict``, never a missing file."""
        owner = _require_owner(owner_id)
        key = str(uuid.UUID(str(item_uuid)))
        with self._connection(commit=True, immediate=True) as conn:
            row = self._upload_item_in(conn, owner_id=owner, item_uuid=key)
            if row is None:
                return "not_found", None
            if row["review_version"] != expected_review_version:
                return "version_conflict", row
            outcome = self._retry_outcome_in(conn, row, owner, key, source_checked)
            if outcome not in ("validating", "allocated"):
                return outcome, row
            self._write_retry_in(conn, owner, key, row["state"], outcome, now)
            return outcome, self._upload_item_in(conn, owner_id=owner, item_uuid=key)

    @staticmethod
    def _retry_outcome_in(
        conn: Connection,
        row: dict,
        owner: int,
        key: str,
        source_checked: tuple[str | None, bool] | None,
    ) -> Literal["validating", "allocated", "version_conflict", "children_held", "not_retryable"]:
        """The state a retry of ``row`` moves it to, or why it is refused."""
        state = row["state"]
        if state == "duplicate_conflict":
            return "validating"
        if state != "failed" or row["error_retryable"] != 1:
            return "not_retryable"
        if source_checked is None:
            return "version_conflict"  # became due after the read: no look was made
        checked_path, checked_present = source_checked
        # A child that still records a file would make the new run's manifest refuse.
        if (
            conn.execute(
                "SELECT 1 FROM upload_items WHERE owner_id = ? AND batch_uuid = ?"
                " AND parent_item_uuid = ? AND source_path IS NOT NULL LIMIT 1",
                (owner, row["batch_uuid"], key),
            ).fetchone()
            is not None
        ):
            return "children_held"
        recorded = conn.execute(
            "SELECT source_path FROM upload_items WHERE owner_id = ? AND item_uuid = ?",
            (owner, key),
        ).fetchone()["source_path"]
        if recorded != checked_path:
            return "version_conflict"  # the file looked at is no longer this item's
        present = recorded is not None and bool(checked_present)
        if not present and row["parent_item_uuid"] is not None:
            return "not_retryable"  # a child cannot be re-sent
        return "validating" if present else "allocated"

    def _write_retry_in(
        self, conn: Connection, owner: int, key: str, state: str, target: str, now: int
    ) -> None:
        """The retry's writes: ``state`` -> ``target``, inside the caller's transaction."""
        common = (
            "state = ?, review_version = review_version + 1, error_code = NULL,"
            " error_message = NULL, error_retryable = NULL, lease_boot_id = NULL,"
            " cancel_requested = 0, conflict_track_uuids = NULL,"
            " updated_at = ?, progress_at = ?"
        )
        if state == "duplicate_conflict":
            conn.execute(
                # Reason: The shared assignments are a literal built here; values are bound.
                f"UPDATE upload_items SET {common}, duplicate_report = NULL"  # noqa: S608
                " WHERE owner_id = ? AND item_uuid = ?",
                (target, now, now, owner, key),
            )
        else:
            conn.execute(
                "DELETE FROM upload_item_audio_identity WHERE owner_id = ? AND item_uuid = ?"
                " AND rowid < (SELECT MAX(rowid) FROM upload_item_audio_identity)",
                (owner, key),
            )
            if target == "validating":
                conn.execute(
                    # Reason: The shared assignments are a literal built here; values are bound.
                    f"UPDATE upload_items SET {common}, detected_metadata = NULL,"  # noqa: S608
                    " duplicate_report = NULL, kind = NULL WHERE owner_id = ? AND item_uuid = ?",
                    (target, now, now, owner, key),
                )
            else:
                conn.execute(
                    # Reason: The shared assignments are a literal built here; values are bound.
                    f"UPDATE upload_items SET {common}, detected_metadata = NULL,"  # noqa: S608
                    " duplicate_report = NULL, kind = NULL, source_path = NULL,"
                    " received_sha256 = NULL, received_bytes = 0"
                    " WHERE owner_id = ? AND item_uuid = ?",
                    (target, now, now, owner, key),
                )
                self._delete_reservations_in(
                    conn,
                    where="owner_id = ? AND subject_ref = ? AND purpose = ?",
                    args=(owner, key, UPLOAD_SOURCE),
                )
        self._touch_upload_batch_in(conn, owner, key, now)

    def _accept_commit_in(
        self,
        conn: Connection,
        *,
        owner_id: int,
        item_uuid: str,
        operation_uuid: str,
        fields: dict,
        decided_by: Literal["user", "server"],
        now: int,
    ) -> None:
        """THE acceptance of a commit, whoever made it: the item goes from ``review_ready`` to
        ``committing`` and its journal row is written, inside the caller's write transaction.
        ``fields`` are the journal fields to freeze (``commit_journal_fields``); the receipt is the
        caller's."""
        if not self._transition_upload_item_in(
            conn,
            owner_id=owner_id,
            item_uuid=item_uuid,
            from_states=("review_ready",),
            to_state="committing",
            now=now,
            fields={
                "error_code": None,
                "error_message": None,
                "error_retryable": None,
                "progress_at": now,
            },
        ):
            raise RuntimeError("upload item left review_ready under the write lock")
        conn.execute(
            "INSERT INTO upload_commit_journal (owner_id, operation_uuid, item_uuid, state, "
            "base_review_version, reserved_track_uuid, edits, write_tags, acknowledged_duplicates, "
            "source_path, work_path, decided_by, created_at, updated_at) "
            "VALUES (?, ?, ?, 'committing', ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
            (
                owner_id,
                operation_uuid,
                item_uuid,
                fields["base_review_version"],
                fields["reserved_track_uuid"],
                fields["edits"],
                fields["write_tags"],
                fields["acknowledged_duplicates"],
                fields["source_path"],
                fields["work_path"],
                decided_by,
                now,
                now,
            ),
        )

    def accept_upload_commit(
        self,
        item_uuid: str | uuid.UUID,
        *,
        owner_id: int,
        request_model: "CommitOperation",
        decide: Callable[[dict], dict],
        now: int,
    ) -> tuple[str, dict | None]:
        """Accept a commit in one write transaction.

        ``request_model`` carries the path item uuid and the request; its
        receipt is keyed by the operation uuid. Outcomes: ``not_found``;
        ``replay`` (row is the item plus ``journal_state``); ``accepted``
        (the item, now ``committing``). ``decide(row)`` either raises to refuse
        (rolling everything back) or returns the journal fields to freeze.
        ``OperationConflict`` propagates."""
        owner = _require_owner(owner_id)
        key = str(uuid.UUID(str(item_uuid)))
        operation = str(request_model.request.operation_uuid)
        with self._connection(commit=True, immediate=True) as conn:
            item = self._upload_item_in(conn, owner_id=owner, item_uuid=key)
            if item is None:
                return "not_found", None
            outcome = self._with_operation_in(
                conn,
                owner_id=owner,
                operation_uuid=operation,
                kind="upload_commit",
                request_model=request_model,
                now=now,
            )
            if isinstance(outcome, OpReplay):
                journal = conn.execute(
                    "SELECT state FROM upload_commit_journal"
                    " WHERE owner_id = ? AND operation_uuid = ?",
                    (owner, operation),
                ).fetchone()
                return "replay", {
                    **item,
                    "journal_state": None if journal is None else journal["state"],
                }
            private = conn.execute(
                "SELECT source_path, detected_metadata FROM upload_items "
                "WHERE owner_id = ? AND item_uuid = ?",
                (owner, key),
            ).fetchone()
            fields = decide(
                {
                    **item,
                    "source_path": private["source_path"],
                    "detected_metadata": private["detected_metadata"],
                }
            )
            self._accept_commit_in(
                conn,
                owner_id=owner,
                item_uuid=key,
                operation_uuid=operation,
                fields=fields,
                decided_by="user",
                now=now,
            )
            self._set_operation_result_in(
                conn, owner_id=owner, operation_uuid=operation, result=key
            )
            return "accepted", self._upload_item_in(conn, owner_id=owner, item_uuid=key)

    def _end_item_as_duplicate_in(
        self,
        conn: Connection,
        *,
        owner_id: int,
        item_uuid: str,
        from_states: tuple[str, ...],
        track_uuid: str,
        kind: str,
        now: int,
    ) -> bool:
        """THE ending of an item as a terminal ``duplicate`` of a library track, inside the
        caller's write transaction: False, nothing written, when the item is no longer in one
        of ``from_states``. The transition clears the item's hold reason and conflict list; no
        hold reason is written."""
        if not self._transition_upload_item_in(
            conn,
            owner_id=owner_id,
            item_uuid=item_uuid,
            from_states=from_states,
            to_state="duplicate",
            now=now,
            fields={
                "result_track_uuid": track_uuid,
                "duplicate_kind": kind,
                "error_code": None,
                "error_message": None,
                "error_retryable": None,
                "lease_boot_id": None,
            },
        ):
            return False
        self._remember_selected_file_in(
            conn, owner_id=owner_id, item_uuid=item_uuid, track_uuid=track_uuid, now=now
        )
        return True

    @staticmethod
    def _remember_selected_file_in(
        conn: Connection,
        *,
        owner_id: int,
        item_uuid: str | uuid.UUID,
        track_uuid: str,
        now: int,
    ) -> None:
        """Remember the item's digest and length as ``track_uuid``'s file, inside the
        caller's transaction. Only a selected file is remembered, never a ZIP member."""
        found = conn.execute(
            "SELECT expected_sha256, expected_bytes FROM upload_items "
            "WHERE owner_id = ? AND item_uuid = ? AND parent_item_uuid IS NULL",
            (owner_id, str(uuid.UUID(str(item_uuid)))),
        ).fetchone()
        if found is not None and found[0] is not None and found[1]:
            DatabaseCore._record_uploaded_file_in(
                conn,
                owner_id=owner_id,
                sha256=found[0],
                byte_length=found[1],
                track_uuid=track_uuid,
                now=now,
            )

    def resolve_upload_duplicate(
        self,
        item_uuid: str | uuid.UUID,
        *,
        owner_id: int,
        request_model: "ResolveDuplicateOperation",
        decide: Callable[
            [dict, Callable[[str], bool], Callable[[str], str | None]], tuple[str, str]
        ],
        now: int,
    ) -> tuple[str, dict | None]:
        """Close an item as a terminal ``duplicate`` in one write transaction.

        Outcomes: ``not_found``; ``replay`` (the current item); ``resolved``
        (the item, now ``duplicate``). ``decide(row, is_live, imported_track_of)``
        either raises to refuse (rolling everything back, so no receipt is written)
        or returns ``(existing_track_uuid, duplicate_kind)``; ``is_live(uuid)`` is
        true for one of the owner's live tracks; ``imported_track_of(item_uuid)``
        is the track an owner's imported item became, else None. Tracks, metadata, identity and the
        commit journal are never touched. ``OperationConflict`` propagates."""
        owner = _require_owner(owner_id)
        key = str(uuid.UUID(str(item_uuid)))
        operation = str(request_model.request.operation_uuid)
        with self._connection(commit=True, immediate=True) as conn:
            item = self._upload_item_in(conn, owner_id=owner, item_uuid=key)
            if item is None:
                return "not_found", None
            outcome = self._with_operation_in(
                conn,
                owner_id=owner,
                operation_uuid=operation,
                kind="upload_resolve_duplicate",
                request_model=request_model,
                now=now,
            )
            if isinstance(outcome, OpReplay):
                return "replay", item

            def is_live(track_uuid: str) -> bool:
                return (
                    conn.execute(
                        "SELECT 1 FROM live_tracks WHERE owner_id = ? AND uuid_id = ?",
                        (owner, track_uuid),
                    ).fetchone()
                    is not None
                )

            def imported_track_of(staged_uuid: str) -> str | None:
                found = conn.execute(
                    "SELECT result_track_uuid FROM upload_items"
                    " WHERE owner_id = ? AND item_uuid = ? AND state = 'imported'",
                    (owner, staged_uuid),
                ).fetchone()
                return None if found is None else found[0]

            track_uuid, kind = decide(item, is_live, imported_track_of)
            if not self._end_item_as_duplicate_in(
                conn,
                owner_id=owner,
                item_uuid=key,
                from_states=("review_ready", "duplicate_conflict"),
                track_uuid=track_uuid,
                kind=kind,
                now=now,
            ):
                raise RuntimeError("upload item left a resolvable state under the write lock")
            self._set_operation_result_in(
                conn, owner_id=owner, operation_uuid=operation, result=key
            )
            return "resolved", self._upload_item_in(conn, owner_id=owner, item_uuid=key)

    def release_upload_commit_lease(
        self, *, owner_id: int, operation_uuid: str, boot_id: str
    ) -> None:
        """Give a claimed, unfinished commit back (journal and item leases of
        ``boot_id``), so the next claim can take it again."""
        owner = _require_owner(owner_id)
        key = str(uuid.UUID(str(operation_uuid)))
        with self._connection(commit=True, immediate=True) as conn:
            conn.execute(
                "UPDATE upload_items SET lease_boot_id = NULL"
                " WHERE owner_id = ? AND lease_boot_id = ?"
                " AND item_uuid = (SELECT item_uuid FROM upload_commit_journal"
                " WHERE owner_id = ? AND operation_uuid = ? AND state = 'committing')",
                (owner, boot_id, owner, key),
            )
            conn.execute(
                "UPDATE upload_commit_journal SET lease_boot_id = NULL WHERE owner_id = ?"
                " AND operation_uuid = ? AND state = 'committing' AND lease_boot_id = ?",
                (owner, key, boot_id),
            )

    @staticmethod
    def _failed_import_reason_in(conn: Connection, owner: int, item_uuid: str) -> str | None:
        """The hold reason of an item whose commit failed back to ``review_ready``:
        ``HoldReason.IMPORT_FAILED`` when the item's own flag marks it Import without review,
        as the fast-upload decision reads it, whoever made the commit (a failed Try again stays
        under "Try again"), else None."""
        row = conn.execute(
            "SELECT auto_import FROM upload_items WHERE owner_id = ? AND item_uuid = ?",
            (owner, item_uuid),
        ).fetchone()
        return HoldReason.IMPORT_FAILED.value if row is not None and row["auto_import"] else None

    def fail_upload_commit(
        self,
        *,
        owner_id: int,
        operation_uuid: str,
        boot_id: str,
        error_code: str,
        error_message: str,
        item_state: str,
        reservation_id: int | None,
        now: int,
        keep_reservation: bool = False,
        retryable: bool = True,
    ) -> bool:
        """End a commit that failed before ``prepared`` in one transaction,
        guarded by journal state ``committing`` and this boot's lease (False,
        nothing written, otherwise). The journal becomes ``failed``; the item
        goes to ``item_state`` (``review_ready`` or ``failed``) with a new
        review version and the error (retryable unless ``retryable`` is False:
        a refusal every retry would meet again); the work reservation row is
        deleted, or, with ``keep_reservation`` (the work copy could not be removed),
        settled into the durable ``upload_work`` row so it stays counted.
        The staged source and its quota row are never touched."""
        if item_state not in ("review_ready", "failed"):
            raise ValueError("item_state must be review_ready or failed")
        owner = _require_owner(owner_id)
        key = str(uuid.UUID(str(operation_uuid)))
        with self._connection(commit=True, immediate=True) as conn:
            held = conn.execute(
                "SELECT item_uuid FROM upload_commit_journal"
                " WHERE owner_id = ? AND operation_uuid = ?"
                " AND state = 'committing' AND lease_boot_id = ?",
                (owner, key, boot_id),
            ).fetchone()
            if held is None:
                return False
            item = held["item_uuid"]
            conn.execute(
                "UPDATE upload_commit_journal SET state = 'failed', error_code = ?,"
                " lease_boot_id = NULL, updated_at = ? WHERE owner_id = ? AND operation_uuid = ?",
                (error_code, now, owner, key),
            )
            reason = (
                self._failed_import_reason_in(conn, owner, item)
                if item_state == "review_ready"
                else None
            )
            cursor = conn.execute(
                "UPDATE upload_items SET state = ?, review_version = review_version + 1,"
                " error_code = ?, error_message = ?, error_retryable = ?, hold_reason = ?,"
                " lease_boot_id = NULL,"
                " updated_at = ?, progress_at = ?"
                " WHERE owner_id = ? AND item_uuid = ? AND state = 'committing'",
                (
                    item_state,
                    error_code,
                    error_message,
                    1 if retryable else 0,
                    reason,
                    now,
                    now,
                    owner,
                    item,
                ),
            )
            if cursor.rowcount != 1:
                raise RuntimeError("commit item left committing under the write lock")
            if reservation_id is not None and keep_reservation:
                self._settle_reservation_in(conn, reservation_id, purpose=UPLOAD_WORK)
            elif reservation_id is not None:
                self._delete_reservations_in(
                    conn, where="id = ? AND owner_id = ?", args=(reservation_id, owner)
                )
            self._touch_upload_batch_in(conn, owner, item, now)
            return True

    def record_upload_commit_art(
        self,
        *,
        owner_id: int,
        operation_uuid: str,
        boot_id: str,
        cover_art_id: int | None,
        cover_art_created: bool,
        now: int,
    ) -> bool:
        """Journal the registered cover art and whether this operation created
        it, guarded by state ``committing`` and this boot's lease; with no art
        (None) both columns are cleared, as in a journal that never had art."""
        owner = _require_owner(owner_id)
        key = str(uuid.UUID(str(operation_uuid)))
        with self._connection(commit=True, immediate=True) as conn:
            cursor = conn.execute(
                "UPDATE upload_commit_journal SET cover_art_id = ?, cover_art_created = ?,"
                " updated_at = ? WHERE owner_id = ? AND operation_uuid = ?"
                " AND state = 'committing' AND lease_boot_id = ?",
                (
                    cover_art_id,
                    None if cover_art_id is None else 1 if cover_art_created else 0,
                    now,
                    owner,
                    key,
                    boot_id,
                ),
            )
            return cursor.rowcount == 1

    def adopt_upload_commit_art(
        self, *, owner_id: int, operation_uuid: str, cover_art_id: int, now: int
    ) -> bool:
        """Startup: journal ``cover_art_id`` as created by this operation when its
        journal is still ``committing`` with no art recorded and no track and no
        other commit journal references that art (checked in this transaction).
        False: nothing written; shared art is never adopted."""
        owner = _require_owner(owner_id)
        key = str(uuid.UUID(str(operation_uuid)))
        with self._connection(commit=True, immediate=True) as conn:
            cursor = conn.execute(
                "UPDATE upload_commit_journal SET cover_art_id = ?, cover_art_created = 1,"
                " updated_at = ? WHERE owner_id = ? AND operation_uuid = ?"
                " AND state = 'committing' AND cover_art_id IS NULL"
                " AND NOT EXISTS (SELECT 1 FROM trackmetadata WHERE cover_art_id = ?)"
                " AND NOT EXISTS (SELECT 1 FROM upload_commit_journal o WHERE o.cover_art_id = ?"
                "                 AND NOT (o.owner_id = ? AND o.operation_uuid = ?))",
                (cover_art_id, now, owner, key, cover_art_id, cover_art_id, owner, key),
            )
            return cursor.rowcount == 1

    @staticmethod
    def _exact_library_matches_in(
        conn: Connection,
        *,
        owner_id: int,
        item_uuid: str,
        identity: "AudioIdentity",
        acknowledged: dict[str, list[str]],
        exclude: Collection[str] = frozenset(),
    ) -> tuple[list[str], list[str]]:
        """Transaction helper (never opens, commits or closes a connection): the owner's live
        library tracks with ``identity``'s exact audio identity (``exact_library_matches``: one
        indexed lookup, uncapped, finder order), split into (acknowledged, unacknowledged) for the
        committing ``item_uuid``. Acknowledged: all, when the item has ``import_duplicates``; else
        listed in ``acknowledged['library_tracks']``, or published by an imported item listed in
        ``['staged_items']`` or whose persisted acknowledgements list ``item_uuid``."""
        # app.services imports this module
        from app.services.audio_identity import ExactAudioHash
        from app.services.duplicate_detection import exact_library_matches

        exact = identity.exact
        matches = (
            list(exact_library_matches(conn, exact, owner_id, frozenset(exclude)))
            if isinstance(exact, ExactAudioHash)
            else []
        )
        wanted = conn.execute(
            "SELECT import_duplicates FROM upload_items WHERE owner_id = ? AND item_uuid = ?",
            (owner_id, item_uuid),
        ).fetchone()
        if wanted is not None and wanted[0]:
            return matches, []
        listed = set(acknowledged.get("library_tracks", ()))
        staged = set(acknowledged.get("staged_items", ()))
        published: set[str] = set()
        rest = [t for t in matches if t not in listed]
        if rest:
            marks = ", ".join("?" * len(rest))
            rows = conn.execute(
                # Reason: Constant SQL and one ? per value; the values are bound.
                "SELECT i.result_track_uuid, i.item_uuid, EXISTS ("  # noqa: S608
                " SELECT 1 FROM upload_item_acknowledgements a"
                " WHERE a.owner_id = i.owner_id AND a.item_uuid = i.item_uuid"
                " AND a.subject_kind = 'staged_item' AND a.subject_ref = ?) AS acks_us"
                " FROM upload_items i WHERE i.owner_id = ? AND i.state = 'imported'"
                f" AND i.result_track_uuid IN ({marks})",
                (item_uuid, owner_id, *rest),
            ).fetchall()
            published = {r[0] for r in rows if r[1] in staged or r[2]}
        seen = listed | published
        return [t for t in matches if t in seen], [t for t in matches if t not in seen]

    def upload_commit_preflight(self, *, owner_id: int, operation_uuid: str) -> list[str] | None:
        """Uuids of the owner's live library tracks that exactly match a
        ``prepared`` commit's journaled identity and are not acknowledged
        (finder order); None when there is no prepared journal row. Writes
        nothing."""
        from app.services.audio_identity import identity_from_columns

        owner = _require_owner(owner_id)
        key = str(uuid.UUID(str(operation_uuid)))
        with self._connection() as conn:
            row = conn.execute(
                "SELECT * FROM upload_commit_journal"
                " WHERE owner_id = ? AND operation_uuid = ? AND state = 'prepared'",
                (owner, key),
            ).fetchone()
            if row is None:
                return None
            _, unacknowledged = self._exact_library_matches_in(
                conn,
                owner_id=owner,
                item_uuid=row["item_uuid"],
                identity=identity_from_columns(dict(row)),
                acknowledged=json.loads(row["acknowledged_duplicates"]),
                exclude=frozenset({row["reserved_track_uuid"]}),
            )
        return unacknowledged

    def _record_upload_conflict_in(
        self,
        conn: Connection,
        *,
        owner_id: int,
        operation_uuid: str,
        item_uuid: str,
        track_uuids: Sequence[str],
        now: int,
        clear_final_path: bool,
        drop_work_reservation: bool,
    ) -> Literal["duplicate_conflict", "duplicate"] | None:
        """The one recording of a ``duplicate_conflict`` (never opens or commits):
        the journal ends there; the item (``committing`` only, else None and
        nothing written) ends there listing ``track_uuids``, or, for a commit the
        server made whose final title, artist and album match one of those
        tracks, goes on to ``duplicate`` of the first such track (the skip,
        ``"duplicate"``). Source, review version and review data are untouched.
        ``clear_final_path`` NULLs the journal's final path (no file was placed);
        the work reservation row is dropped when ``drop_work_reservation``."""
        owner = _require_owner(owner_id)
        key = str(uuid.UUID(str(operation_uuid)))
        skip = self._skip_track_in(conn, owner, key, track_uuids)
        if skip is not None:
            if not self._end_item_as_duplicate_in(
                conn,
                owner_id=owner,
                item_uuid=item_uuid,
                from_states=("committing",),
                track_uuid=skip,
                kind="exact",
                now=now,
            ):
                return None
        elif not UploadsPart._transition_upload_item_in(
            conn,
            owner_id=owner,
            item_uuid=item_uuid,
            from_states=("committing",),
            to_state="duplicate_conflict",
            now=now,
            fields={
                "conflict_track_uuids": json.dumps(list(track_uuids)),
                "lease_boot_id": None,
                "error_code": None,
                "error_message": None,
                "error_retryable": None,
            },
        ):
            return None
        conn.execute(
            # Reason: A literal term added or not by a flag; values are bound.
            "UPDATE upload_commit_journal SET state = 'duplicate_conflict', updated_at = ?"  # noqa: S608
            + (", final_path = NULL" if clear_final_path else "")
            + " WHERE owner_id = ? AND operation_uuid = ?",
            (now, owner, key),
        )
        if drop_work_reservation:
            UploadsPart._delete_reservations_in(
                conn,
                where="owner_id = ? AND purpose = ? AND subject_ref = ?",
                args=(owner, UPLOAD_WORK, key),
            )
        return "duplicate_conflict" if skip is None else "duplicate"

    @staticmethod
    def _skip_track_in(
        conn: Connection, owner: int, operation_uuid: str, track_uuids: Sequence[str]
    ) -> str | None:
        """The track a server-made commit is skipped as a copy of: the first of
        ``track_uuids`` (finder order), a live track of ``owner``, whose title,
        artist and album match the journal's final metadata by ``tag_match_key``.
        None for a commit a person made, or when no track's tags match."""
        journal = conn.execute(
            "SELECT decided_by, final_metadata FROM upload_commit_journal"
            " WHERE owner_id = ? AND operation_uuid = ?",
            (owner, operation_uuid),
        ).fetchone()
        found = list(track_uuids)
        if (
            journal is None
            or journal["decided_by"] != "server"
            or not found
            or journal["final_metadata"] is None
        ):  # no final tags known: never skipped
            return None
        final = json.loads(journal["final_metadata"])
        wanted = tuple(tag_match_key(final.get(name)) for name in ("title", "artist", "album"))
        rows = conn.execute(
            _EXACT_MATCH_TAGS_SQL.format(marks=", ".join("?" * len(found))),
            (owner, *found),
        ).fetchall()
        tags = {row["uuid_id"]: row for row in rows}
        for track in found:
            row = tags.get(track)
            if (
                row is not None
                and tuple(tag_match_key(row[name]) for name in ("title", "artist", "album"))
                == wanted
            ):
                return track
        return None

    @staticmethod
    def _clears_final_path(state: str, placed: bool) -> bool:
        """The final-path rule: a ``prepared`` journal whose file was not placed
        loses its ``final_path`` when it ends; a ``moved`` one, or one whose final
        name is its work file's own link (``placed``), keeps it."""
        return state == "prepared" and not placed

    def record_upload_commit_conflict(
        self,
        *,
        owner_id: int,
        operation_uuid: str,
        track_uuids: Sequence[str],
        now: int,
        placed: bool = False,
    ) -> Literal["duplicate_conflict", "duplicate"] | None:
        """Step 3: a ``prepared`` (or ``moved``) commit with unacknowledged exact
        matches ends ``duplicate_conflict`` in one transaction, or is skipped as
        ``duplicate`` (``_record_upload_conflict_in``). None when the journal is
        in neither state or the item is not ``committing``. ``final_path`` is kept when ``moved`` or
        when ``placed`` (a prepared journal whose final name is the work file's own link). The work
        reservation stays until ``release_upload_work``."""
        owner = _require_owner(owner_id)
        key = str(uuid.UUID(str(operation_uuid)))
        with self._connection(commit=True, immediate=True) as conn:
            row = conn.execute(
                "SELECT item_uuid, state FROM upload_commit_journal"
                " WHERE owner_id = ? AND operation_uuid = ? AND state IN ('prepared', 'moved')",
                (owner, key),
            ).fetchone()
            if row is None:
                return None
            return self._record_upload_conflict_in(
                conn,
                owner_id=owner,
                operation_uuid=key,
                item_uuid=row["item_uuid"],
                track_uuids=track_uuids,
                now=now,
                clear_final_path=self._clears_final_path(row["state"], placed),
                drop_work_reservation=False,
            )

    def release_upload_work(self, *, owner_id: int, operation_uuid: str) -> None:
        """Drop the operation's durable ``upload_work`` reservation row."""
        owner = _require_owner(owner_id)
        key = str(uuid.UUID(str(operation_uuid)))
        with self._connection(commit=True, immediate=True) as conn:
            self._delete_reservations_in(
                conn,
                where="owner_id = ? AND purpose = ? AND subject_ref = ?",
                args=(owner, UPLOAD_WORK, key),
            )

    def fail_upload_publish(
        self,
        *,
        owner_id: int,
        operation_uuid: str,
        error_code: str,
        error_message: str,
        now: int,
        placed: bool = False,
        retryable: bool = True,
    ) -> bool:
        """A commit that failed in steps 3-5 (not a duplicate conflict) ends in
        one transaction guarded on journal state ``prepared`` or ``moved`` (False,
        nothing written, otherwise): journal ``failed`` (``final_path`` NULL unless this
        operation placed a file there: ``placed``, or a ``moved`` journal), item back to
        ``review_ready`` with a new review version and the error (retryable unless ``retryable`` is
        False). Reservations, the source and its quota row are untouched."""
        owner = _require_owner(owner_id)
        key = str(uuid.UUID(str(operation_uuid)))
        with self._connection(commit=True, immediate=True) as conn:
            row = conn.execute(
                "SELECT item_uuid, state FROM upload_commit_journal"
                " WHERE owner_id = ? AND operation_uuid = ? AND state IN ('prepared', 'moved')",
                (owner, key),
            ).fetchone()
            if row is None:
                return False
            conn.execute(
                # Reason: A literal term added or not by the row's state; values are bound.
                "UPDATE upload_commit_journal SET state = 'failed', error_code = ?, updated_at = ?"  # noqa: S608
                + (", final_path = NULL" if self._clears_final_path(row["state"], placed) else "")
                + " WHERE owner_id = ? AND operation_uuid = ?",
                (error_code, now, owner, key),
            )
            cursor = conn.execute(
                "UPDATE upload_items SET state = 'review_ready',"
                " review_version = review_version + 1,"
                " error_code = ?, error_message = ?, error_retryable = ?, hold_reason = ?,"
                " lease_boot_id = NULL,"
                " updated_at = ?, progress_at = ?"
                " WHERE owner_id = ? AND item_uuid = ? AND state = 'committing'",
                (
                    error_code,
                    error_message,
                    int(retryable),
                    self._failed_import_reason_in(conn, owner, row["item_uuid"]),
                    now,
                    now,
                    owner,
                    row["item_uuid"],
                ),
            )
            if cursor.rowcount != 1:
                raise RuntimeError("commit item left committing under the write lock")
            self._touch_upload_batch_in(conn, owner, row["item_uuid"], now)
            return True

    def record_upload_publish_art(
        self,
        *,
        owner_id: int,
        operation_uuid: str,
        cover_art_id: int,
        cover_art_created: bool,
        now: int,
    ) -> bool:
        """Journal re-registered cover art, guarded on journal state ``moved``."""
        owner = _require_owner(owner_id)
        key = str(uuid.UUID(str(operation_uuid)))
        with self._connection(commit=True, immediate=True) as conn:
            cursor = conn.execute(
                "UPDATE upload_commit_journal SET cover_art_id = ?, cover_art_created = ?,"
                " updated_at = ? WHERE owner_id = ? AND operation_uuid = ? AND state = 'moved'",
                (cover_art_id, 1 if cover_art_created else 0, now, owner, key),
            )
            return cursor.rowcount == 1

    def mark_upload_commit_moved(self, *, owner_id: int, operation_uuid: str, now: int) -> bool:
        """journal prepared -> moved in one transaction; False when it was not prepared."""
        owner = _require_owner(owner_id)
        key = str(uuid.UUID(str(operation_uuid)))
        with self._connection(commit=True, immediate=True) as conn:
            cursor = conn.execute(
                "UPDATE upload_commit_journal SET state = 'moved', updated_at = ?"
                " WHERE owner_id = ? AND operation_uuid = ? AND state = 'prepared'",
                (now, owner, key),
            )
            return cursor.rowcount == 1

    def publish_upload_commit(
        self,
        *,
        owner_id: int,
        operation_uuid: str,
        track: "Track",
        stat: tuple[int, int, int] | None,
        fingerprinter_present: bool,
        work_removed: bool,
        now: int,
    ) -> tuple[str, object]:
        """Step 5, one BEGIN IMMEDIATE transaction guarded on journal state
        ``moved``: repeat the exact-match rule, then insert the track, mark the
        item and journal ``imported`` and, when the work link is gone, drop the
        work reservation. Returns ("imported", revision), ("duplicate_conflict",
        uuids) with nothing inserted, ("duplicate", track_uuid) for a server-made
        commit skipped as a copy of that track (``_record_upload_conflict_in``;
        nothing inserted), or ("not_moved", None)."""
        from app.services.audio_identity import identity_from_columns

        owner = _require_owner(owner_id)
        key = str(uuid.UUID(str(operation_uuid)))
        with self._connection(commit=True, immediate=True) as conn:
            row = conn.execute(
                "SELECT * FROM upload_commit_journal"
                " WHERE owner_id = ? AND operation_uuid = ? AND state = 'moved'",
                (owner, key),
            ).fetchone()
            if row is None:
                return "not_moved", None
            frozen = json.loads(row["acknowledged_duplicates"])
            acknowledged, unacknowledged = self._exact_library_matches_in(
                conn,
                owner_id=owner,
                item_uuid=row["item_uuid"],
                identity=identity_from_columns(dict(row)),
                acknowledged=frozen,
                exclude=frozenset({row["reserved_track_uuid"]}),
            )
            if unacknowledged:
                status = self._record_upload_conflict_in(
                    conn,
                    owner_id=owner,
                    operation_uuid=key,
                    item_uuid=row["item_uuid"],
                    track_uuids=unacknowledged,
                    now=now,
                    clear_final_path=False,
                    drop_work_reservation=work_removed,
                )
                if status is None:
                    raise RuntimeError("upload item is not committing")
                if status == "duplicate":
                    skipped = conn.execute(
                        "SELECT result_track_uuid FROM upload_items"
                        " WHERE owner_id = ? AND item_uuid = ?",
                        (owner, row["item_uuid"]),
                    ).fetchone()
                    return "duplicate", skipped["result_track_uuid"]
                return "duplicate_conflict", unacknowledged
            revision = self._insert_track_in(
                conn,
                track,
                owner_id=owner,
                fingerprinter_present=fingerprinter_present,
                stat=stat,
                file_size=None if stat is None else stat[0],
            )
            self._seed_dismissed_candidates_in(conn, track.uuid_id, acknowledged)
            for kind, table, column, refs in (
                ("library_track", "tracks", "uuid_id", frozen.get("library_tracks", ())),
                ("staged_item", "upload_items", "item_uuid", frozen.get("staged_items", ())),
            ):
                if refs:
                    conn.execute(
                        # Reason: Table and column come from the literal pairs of the loop; values
                        # are bound.
                        "INSERT OR IGNORE INTO upload_item_acknowledgements"  # noqa: S608
                        " (owner_id, item_uuid, subject_kind, subject_ref)"
                        f" SELECT ?, ?, ?, {column} FROM {table}"
                        f" WHERE owner_id = ? AND {column} IN ({', '.join('?' * len(refs))})",
                        (owner, row["item_uuid"], kind, owner, *refs),
                    )
            if row["digest_check"] == "unverified":
                self._mark_audio_identity_stale_in(conn, track.uuid_id, "tag_write")
            if not self._transition_upload_item_in(
                conn,
                owner_id=owner,
                item_uuid=row["item_uuid"],
                from_states=("committing",),
                to_state="imported",
                now=now,
                fields={
                    "result_track_uuid": track.uuid_id,
                    "result_revision": revision,
                    "lease_boot_id": None,
                    "error_code": None,
                    "error_message": None,
                    "error_retryable": None,
                },
            ):
                raise RuntimeError("upload item is not committing")
            self._remember_selected_file_in(
                conn, owner_id=owner, item_uuid=row["item_uuid"], track_uuid=track.uuid_id, now=now
            )
            conn.execute(
                "UPDATE upload_commit_journal SET state = 'imported', updated_at = ?"
                " WHERE owner_id = ? AND operation_uuid = ?",
                (now, owner, key),
            )
            if work_removed:
                self._delete_reservations_in(
                    conn,
                    where="owner_id = ? AND purpose = ? AND subject_ref = ?",
                    args=(owner, UPLOAD_WORK, key),
                )
            return "imported", revision

    def prepare_upload_commit(
        self,
        *,
        owner_id: int,
        operation_uuid: str,
        boot_id: str,
        final_path: str,
        final_metadata: str,
        identity_columns: dict,
        digest_check: str,
        reservation_id: int,
        now: int,
    ) -> dict | None:
        """committing -> prepared in one transaction, guarded by this boot's
        lease (None, nothing written, when it no longer holds). Settles the
        work-copy reservation into the durable ``upload_work`` row and clears
        the item's lease. Returns the prepared journal row."""
        owner = _require_owner(owner_id)
        key = str(uuid.UUID(str(operation_uuid)))
        if not set(identity_columns) <= {*IDENTITY_COLUMNS, *FINGERPRINT_COLUMNS}:
            raise ValueError("unknown commit identity column")
        # A fingerprint column the identity does not carry is NULL = recompute.
        values = {**dict.fromkeys(FINGERPRINT_COLUMNS), **identity_columns}
        names = sorted(values)
        with self._connection(commit=True, immediate=True) as conn:
            held = conn.execute(
                "SELECT item_uuid FROM upload_commit_journal"
                " WHERE owner_id = ? AND operation_uuid = ?"
                " AND state = 'committing' AND lease_boot_id = ?",
                (owner, key, boot_id),
            ).fetchone()
            if held is None:
                return None
            assignments = "".join(f", {n} = ?" for n in names)
            conn.execute(
                # Reason: Columns are checked against the identity columns above; values are bound.
                "UPDATE upload_commit_journal SET state = 'prepared', final_path = ?,"  # noqa: S608
                " final_metadata = ?, digest_check = ?, lease_boot_id = NULL, updated_at = ?"
                f"{assignments} WHERE owner_id = ? AND operation_uuid = ?",
                (
                    final_path,
                    final_metadata,
                    digest_check,
                    now,
                    *(values[n] for n in names),
                    owner,
                    key,
                ),
            )
            self._settle_reservation_in(conn, reservation_id, purpose=UPLOAD_WORK)
            conn.execute(
                "UPDATE upload_items SET lease_boot_id = NULL WHERE owner_id = ? AND item_uuid = ?"
                " AND lease_boot_id = ?",
                (owner, held["item_uuid"], boot_id),
            )
            return dict(
                conn.execute(
                    "SELECT * FROM upload_commit_journal WHERE owner_id = ? AND operation_uuid = ?",
                    (owner, key),
                ).fetchone()
            )

    def get_upload_preview(self, item_uuid: str | uuid.UUID, *, owner_id: int) -> dict | None:
        """``source_path`` and ``detected_metadata`` of the owner's ``review_ready``
        item; None for anything else (unknown, foreign, other state)."""
        owner = _require_owner(owner_id)
        key = str(uuid.UUID(str(item_uuid)))
        with self._connection() as conn:
            row = conn.execute(
                "SELECT source_path, detected_metadata FROM upload_items"
                " WHERE owner_id = ? AND item_uuid = ? AND state = 'review_ready'",
                (owner, key),
            ).fetchone()
        return None if row is None else dict(row)

    def get_upload_item_source_path(
        self, item_uuid: str | uuid.UUID, *, owner_id: int
    ) -> str | None:
        """The recorded source path of an owned item (server-internal, never an API field)."""
        owner = _require_owner(owner_id)
        key = str(uuid.UUID(str(item_uuid)))
        with self._connection() as conn:
            row = conn.execute(
                "SELECT source_path FROM upload_items WHERE owner_id = ? AND item_uuid = ?",
                (owner, key),
            ).fetchone()
        return None if row is None else row["source_path"]

    def release_removed_upload_source(
        self,
        item_uuid: str | uuid.UUID,
        *,
        owner_id: int,
        source_path: str,
        now: int,
        from_states: Iterable[str] = ("cancelled",),
    ) -> bool:
        """After an ended item's source file is gone: clear ``source_path`` and
        delete its ``upload_source`` quota row in one transaction, guarded on the
        item being in one of ``from_states`` (``cancelled``, ``failed``, ``expanded``,
        ``imported``, ``duplicate`` or ``expired``) and on that path."""
        owner = _require_owner(owner_id)
        key = str(uuid.UUID(str(item_uuid)))
        states = tuple(from_states)
        allowed = set(SOURCE_RELEASE_STATES)
        if not states or not set(states) <= allowed:
            raise ValueError("from_states must be among " + ", ".join(sorted(allowed)))
        marks = ",".join("?" for _ in states)
        with self._connection(commit=True, immediate=True) as conn:
            cur = conn.execute(
                # Reason: Constant SQL and one ? per value; the values are bound.
                "UPDATE upload_items SET source_path = NULL, updated_at = ?"  # noqa: S608
                f" WHERE owner_id = ? AND item_uuid = ? AND state IN ({marks}) AND source_path = ?",
                (now, owner, key, *states, source_path),
            )
            if cur.rowcount != 1:
                return False
            self._delete_reservations_in(
                conn,
                where="owner_id = ? AND subject_ref = ? AND purpose = ?",
                args=(owner, key, UPLOAD_SOURCE),
            )
            self._touch_upload_batch_in(conn, owner, key, now)
            return True

    def ensure_upload_manifest(
        self,
        *,
        owner_id: int,
        item_uuid: str,
        boot_id: str,
        review_version: int,
        members: list,
        skipped: int,
        now: int,
        start: int = 0,
        chunk: int | None = None,
    ) -> list[dict] | None:
        """Write the archive's ordered child rows ``members[start:start + chunk]``
        (all from ``start`` when ``chunk`` is None; fresh item uuids) in one
        transaction. The manifest is complete only when the parent's ``kind`` is
        ``zip``, written by the chunk that reaches the end of ``members``, which
        returns every child; an earlier chunk returns an empty list. At ``start``
        0 a complete manifest gets its children back, nothing written; a parent
        that has children but no ``kind`` (a manifest a stopped run left
        part-written; its children were never staged) has them deleted, a chunk
        per transaction (a run cut between two finds the rest), and the
        manifest written again; a child that still records a source (a failed
        run's, whose file is not yet given back) is never deleted: RuntimeError,
        nothing written. None, nothing written, when the parent is no
        longer ``validating`` under this boot's lease and review_version."""
        owner = _require_owner(owner_id)
        key = str(uuid.UUID(str(item_uuid)))
        end = len(members) if chunk is None else min(len(members), start + chunk)
        while True:
            with self._connection(commit=True, immediate=True) as conn:
                parent = conn.execute(
                    "SELECT batch_uuid, selection_index, auto_import, import_duplicates, kind"
                    " FROM upload_items WHERE owner_id = ? AND item_uuid = ?"
                    " AND state = 'validating' AND lease_boot_id = ? AND review_version = ?",
                    (owner, key, boot_id, review_version),
                ).fetchone()
                if parent is None:
                    return None
                if start == 0:
                    existing = conn.execute(
                        "SELECT 1 FROM upload_items WHERE owner_id = ? AND batch_uuid = ?"
                        " AND parent_item_uuid = ? LIMIT 1",
                        (owner, parent["batch_uuid"], key),
                    ).fetchone()
                    if existing is not None and parent["kind"] == "zip":
                        return self._upload_children_in(conn, owner, parent["batch_uuid"], key)
                    if existing is not None:
                        if (
                            conn.execute(
                                "SELECT 1 FROM upload_items WHERE owner_id = ? AND batch_uuid = ?"
                                " AND parent_item_uuid = ? AND source_path IS NOT NULL LIMIT 1",
                                (owner, parent["batch_uuid"], key),
                            ).fetchone()
                            is not None
                        ):
                            raise RuntimeError("an archive child still holds its file")
                        cur = conn.execute(
                            "DELETE FROM upload_items"
                            " WHERE rowid IN (SELECT rowid FROM upload_items"
                            " WHERE owner_id = ? AND batch_uuid = ? AND parent_item_uuid = ?"
                            " AND source_path IS NULL LIMIT ?)",
                            (owner, parent["batch_uuid"], key, database_core.ROWS_PER_TRANSACTION),
                        )
                        if cur.rowcount == database_core.ROWS_PER_TRANSACTION:
                            continue  # a chunk per transaction; the next one deletes on
                    if parent["kind"] is not None and end < len(members):
                        conn.execute(
                            "UPDATE upload_items SET kind = NULL"
                            " WHERE owner_id = ? AND item_uuid = ?",
                            (owner, key),
                        )
                for name, declared in members[start:end]:
                    conn.execute(
                        "INSERT INTO upload_items"
                        " (owner_id, item_uuid, batch_uuid, parent_item_uuid,"
                        " filename, selection_index, member_order_key, expected_bytes, state,"
                        " created_at, updated_at, progress_at, auto_import, import_duplicates)"
                        " VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'validating', ?, ?, ?, ?, ?)",
                        (
                            owner,
                            str(uuid.uuid4()),
                            parent["batch_uuid"],
                            key,
                            name,
                            parent["selection_index"],
                            name,
                            declared,
                            *(now, now, now),
                            parent["auto_import"],
                            parent["import_duplicates"],
                        ),
                    )
                if end < len(members):
                    return []
                conn.execute(
                    "UPDATE upload_items SET kind = 'zip', skipped_members = ?, updated_at = ?"
                    " WHERE owner_id = ? AND item_uuid = ?",
                    (skipped, now, owner, key),
                )
                return self._upload_children_in(conn, owner, parent["batch_uuid"], key)

    @staticmethod
    def _upload_children_in(conn: Connection, owner: int, batch_uuid: str, key: str) -> list[dict]:
        rows = conn.execute(
            "SELECT item_uuid, batch_uuid, member_order_key, state, source_path FROM upload_items"
            " WHERE owner_id = ? AND batch_uuid = ? AND parent_item_uuid = ?"
            " ORDER BY member_order_key",
            (owner, batch_uuid, key),
        ).fetchall()
        return [dict(row) for row in rows]

    def finish_upload_expansion(
        self,
        *,
        owner_id: int,
        item_uuid: str,
        boot_id: str,
        review_version: int,
        staged: Sequence[tuple[str, str, int, str]],
        reservation_id: int,
        source_purpose: str,
        now: int,
        last: bool = True,
        costs: Mapping[str, int] | None = None,
        overhead_id: int | None = None,
        overheads: Mapping[str, int] | None = None,
    ) -> set[str] | Literal[False]:
        """Publish one chunk of staged children in one transaction, guarded as
        ``ensure_upload_manifest`` (the set of child uuids it published, or False,
        nothing written, when the guard fails). A child already published is
        not published again. A chunk that is not the ``last`` lowers the
        reservation by the ``costs`` (child uuid to its bytes there) of the
        children it publishes, and the ``overhead_id`` reservation by their
        ``overheads``; the last one deletes both and ends the archive as
        ``expanded``."""
        owner = _require_owner(owner_id)
        key = str(uuid.UUID(str(item_uuid)))
        with self._connection(commit=True, immediate=True) as conn:
            held = conn.execute(
                "SELECT 1 FROM upload_items WHERE owner_id = ? AND item_uuid = ?"
                " AND state = 'validating' AND lease_boot_id = ? AND review_version = ?",
                (owner, key, boot_id, review_version),
            ).fetchone()
            if held is None:
                return False
            published = set()
            for child, source_path, nbytes, sha256 in staged:
                cur = conn.execute(
                    "UPDATE upload_items SET source_path = ?, received_bytes = ?,"
                    " received_sha256 = ?,"
                    " progress_at = ?, updated_at = ? WHERE owner_id = ? AND item_uuid = ?"
                    " AND parent_item_uuid = ? AND state = 'validating' AND source_path IS NULL",
                    (source_path, nbytes, sha256, now, now, owner, child, key),
                )
                if cur.rowcount == 1:
                    published.add(child)
                    self._insert_reservation_in(
                        conn,
                        owner_id=owner,
                        purpose=source_purpose,
                        subject_ref=child,
                        nbytes=nbytes,
                        lease_boot_id=None,
                    )
            if not last:
                lowered = sum((costs or {}).get(child, 0) for child in published)
                conn.execute(
                    "UPDATE storage_reservations SET bytes = MAX(0, bytes - ?) WHERE id = ?",
                    (lowered, reservation_id),
                )
                if overhead_id is not None:
                    conn.execute(
                        "UPDATE storage_reservations SET bytes = MAX(0, bytes - ?) WHERE id = ?",
                        (sum((overheads or {}).get(child, 0) for child in published), overhead_id),
                    )
                self._touch_upload_batch_in(conn, owner, key, now)
                return published
            self._delete_reservations_in(conn, where="id = ?", args=(reservation_id,))
            if overhead_id is not None:
                self._delete_reservations_in(conn, where="id = ?", args=(overhead_id,))
            conn.execute(
                "UPDATE upload_items SET state = 'expanded', lease_boot_id = NULL,"
                " error_code = NULL,"
                " error_message = NULL, error_retryable = NULL, updated_at = ?"
                " WHERE owner_id = ? AND item_uuid = ?",
                (now, owner, key),
            )
            self._touch_upload_batch_in(conn, owner, key, now)
            return published

    def list_upload_children(self, *, owner_id: int, item_uuid: str) -> list[dict]:
        """An archive's child rows (ids, member name, state and source path only)."""
        owner = _require_owner(owner_id)
        key = str(uuid.UUID(str(item_uuid)))
        with self._connection() as conn:
            # The parent's batch (a missing parent has no children: NULL matches nothing).
            rows = conn.execute(
                "SELECT item_uuid, batch_uuid, member_order_key, state, source_path"
                " FROM upload_items"
                " WHERE owner_id = ? AND batch_uuid = (SELECT batch_uuid FROM upload_items"
                " WHERE owner_id = ? AND item_uuid = ?) AND parent_item_uuid = ?"
                " ORDER BY member_order_key",
                (owner, owner, key, key),
            ).fetchall()
        return [dict(row) for row in rows]

    def list_upload_children_holding_sources(self, *, owner_id: int, item_uuid: str) -> list[dict]:
        """An archive's failed or cancelled children that still record a source file
        (item id, state and source path only)."""
        owner = _require_owner(owner_id)
        key = str(uuid.UUID(str(item_uuid)))
        with self._connection() as conn:
            rows = conn.execute(
                "SELECT item_uuid, state, source_path FROM upload_items"
                " WHERE owner_id = ? AND batch_uuid = (SELECT batch_uuid FROM upload_items"
                " WHERE owner_id = ? AND item_uuid = ?) AND parent_item_uuid = ?"
                " AND state IN ('failed', 'cancelled') AND source_path IS NOT NULL",
                (owner, owner, key, key),
            ).fetchall()
        return [dict(row) for row in rows]

    def list_upload_commit_journals_to_resume(
        self, states: tuple = ("prepared", "moved")
    ) -> list[dict]:
        """Startup: every owner's commit journal in ``states`` (default still
        ``prepared`` or ``moved``)."""
        allowed = {"committing", "prepared", "moved"}
        if not states or not set(states) <= allowed:
            raise ValueError("states must be among " + ", ".join(sorted(allowed)))
        with self._connection() as conn:
            rows = conn.execute(
                "SELECT * FROM upload_commit_journal"
                " WHERE state IN (SELECT value FROM json_each(?))"
                " ORDER BY created_at, operation_uuid",
                (json.dumps(list(states)),),
            ).fetchall()
        return [dict(row) for row in rows]

    def list_finished_upload_commit_journals(
        self, *, updated_before: int | None = None
    ) -> list[dict]:
        """Startup and janitor: every owner's commit journal that ended (``imported``,
        ``duplicate_conflict`` or ``failed``) and still waits for its clean-up;
        with ``updated_before``, only those last updated at or before it."""
        bound = "" if updated_before is None else " AND updated_at <= ?"
        with self._connection() as conn:
            rows = conn.execute(
                # Reason: A literal term added or not by an argument; values are bound.
                "SELECT * FROM upload_commit_journal"  # noqa: S608
                " WHERE state IN ('imported', 'duplicate_conflict', 'failed')"
                + bound
                + " ORDER BY created_at, operation_uuid",
                () if updated_before is None else (updated_before,),
            ).fetchall()
        return [dict(row) for row in rows]

    def delete_finished_upload_commit_journal(
        self, *, owner_id: int, operation_uuid: str, state: str
    ) -> bool:
        """Delete a cleaned-up journal row, guarded on its finished ``state`` and on
        the operation holding no ``upload_work`` reservation. A person's receipt
        stays; a server-made commit's receipt, which no client can replay, goes
        with its journal."""
        owner = _require_owner(owner_id)
        key = str(uuid.UUID(str(operation_uuid)))
        if state not in ("imported", "duplicate_conflict", "failed"):
            raise ValueError("state must be a finished journal state")
        with self._connection(commit=True, immediate=True) as conn:
            cur = conn.execute(
                "DELETE FROM upload_commit_journal WHERE owner_id = ? AND operation_uuid = ?"
                " AND state = ? AND NOT EXISTS (SELECT 1 FROM storage_reservations"
                " WHERE owner_id = ? AND purpose = ? AND subject_ref = ?)",
                (owner, key, state, owner, UPLOAD_WORK, key),
            )
            if cur.rowcount != 1:
                return False
            conn.execute(
                "DELETE FROM operation_receipts WHERE owner_id = ? AND operation_uuid = ?"
                " AND kind = 'upload_auto_commit'",
                (owner, key),
            )
            return True

    def list_expirable_upload_items(self, *, progress_before: int) -> list[dict]:
        """Janitor: every owner's unconfirmed item (``allocated``, ``review_ready``,
        ``duplicate_conflict``, ``failed``) whose last progress is at or before
        ``progress_before``."""
        with self._connection() as conn:
            rows = conn.execute(
                "SELECT owner_id, item_uuid, state FROM upload_items WHERE state IN"
                " ('allocated', 'review_ready', 'duplicate_conflict', 'failed')"
                " AND progress_at <= ? ORDER BY owner_id, item_uuid",
                (progress_before,),
            ).fetchall()
        return [dict(row) for row in rows]

    def expire_upload_item(
        self,
        item_uuid: str | uuid.UUID,
        *,
        owner_id: int,
        from_state: str,
        progress_before: int,
        now: int,
    ) -> bool:
        """Janitor: an owned unconfirmed item becomes ``expired`` only if it is
        still in ``from_state`` and its progress is still at or before ``progress_before``
        (a concurrent user action wins)."""
        if from_state not in ("allocated", "review_ready", "duplicate_conflict", "failed"):
            raise ValueError("from_state must be an unconfirmed item state")
        with self._connection(commit=True, immediate=True) as conn:
            return self._transition_upload_item_in(
                conn,
                owner_id=owner_id,
                item_uuid=item_uuid,
                from_states=(from_state,),
                to_state="expired",
                now=now,
                fields={"lease_boot_id": None},
                progress_at_most=progress_before,
            )

    def list_ended_upload_items(self, *, updated_since: int | None = None) -> list[dict]:
        """Janitor: every owner's item in an ended state with its recorded paths;
        with ``updated_since``, only those last updated at or after it. The ended
        states are looked up through ``idx_upload_items_state``, and with ``updated_since``
        through the partial index on the ended rows' update time."""
        since = "" if updated_since is None else " AND updated_at >= ?"
        index = (
            "idx_upload_items_state" if updated_since is None else "idx_upload_items_ended_updated"
        )
        with self._connection() as conn:
            rows = conn.execute(
                # Reason: The index name and term are literals chosen by an argument; values are
                # bound.
                "SELECT owner_id, item_uuid, batch_uuid, state, source_path, part_path"  # noqa: S608
                f" FROM upload_items INDEXED BY {index}"
                f" WHERE state IN ({_ENDED_LITERALS}){since}"
                " ORDER BY owner_id, batch_uuid, item_uuid",
                () if updated_since is None else (updated_since,),
            ).fetchall()
        return [dict(row) for row in rows]

    def list_staged_ended_upload_items(self) -> list[dict]:
        """Janitor: every owner's item in a state that gives its source back and that
        still records a source or a part. An item whose file could not be removed keeps
        its path, so the next call returns it again. Looked up through
        ``idx_upload_items_ended_staged``, which holds only those rows (the states that give a
        source back are the ended states)."""
        with self._connection() as conn:
            rows = conn.execute(
                # Reason: Constant SQL from module constants only.
                "SELECT owner_id, item_uuid, batch_uuid, state, source_path, part_path"  # noqa: S608
                " FROM upload_items INDEXED BY idx_upload_items_ended_staged"
                f" WHERE state IN ({_ENDED_LITERALS})"
                " AND (source_path IS NOT NULL OR part_path IS NOT NULL)"
                " ORDER BY owner_id, batch_uuid, item_uuid",
            ).fetchall()
        return [dict(row) for row in rows]

    def count_live_upload_items(self, *, owner_id: int, batch_uuid: str) -> int:
        """Items of an owned batch that are not in an ended state."""
        owner = _require_owner(owner_id)
        with self._connection() as conn:
            return conn.execute(
                # Reason: Constant SQL from module constants only.
                "SELECT count(*) FROM upload_items WHERE owner_id = ? AND batch_uuid = ?"  # noqa: S608
                f" AND state NOT IN ({_ENDED_MARKS})",
                (owner, str(uuid.UUID(str(batch_uuid))), *ENDED_STATES),
            ).fetchone()[0]

    def list_upload_batches_for_retention(self, *, updated_before: int) -> list[dict]:
        """Janitor: every owner's batch last updated at or before ``updated_before``.
        A candidate list only; ``prune_upload_batch`` decides."""
        with self._connection() as conn:
            batches = conn.execute(
                "SELECT owner_id, batch_uuid"
                " FROM upload_batches INDEXED BY idx_upload_batches_updated"
                " WHERE updated_at <= ?"
                " ORDER BY owner_id, batch_uuid",
                (updated_before,),
            ).fetchall()
        return [{"owner_id": b["owner_id"], "batch_uuid": b["batch_uuid"]} for b in batches]

    def prune_upload_batch(
        self, *, owner_id: int, batch_uuid: str, updated_before: int, dry_run: bool = False
    ) -> bool:
        """Retention: delete an owned batch and its items (identity and
        acknowledgement rows cascade) when, checked in a write transaction,
        every item is ended and last updated at or before ``updated_before``,
        so is the batch, no item records a source or part path, no reservation
        names an item or its commit operation, and no commit journal remains.
        The items go in chunks of ``ROWS_PER_TRANSACTION``, one transaction per
        chunk, children first, the batch row last; the whole batch is checked
        once on a read connection before the first and again in the last
        transaction, every chunk checks the batch row and the rows it deletes
        under its own lock, and a cut leaves only ended rows that own nothing,
        which the next pass finishes. Receipts are never touched. True only when the
        batch row was deleted; False: kept. ``dry_run`` only answers whether it
        would prune, on a read connection: it takes no write lock, and the real
        prune checks again."""
        owner = _require_owner(owner_id)
        key = str(uuid.UUID(str(batch_uuid)))
        if dry_run:
            with self._connection() as conn:
                return self._upload_batch_may_be_pruned(conn, owner, key, updated_before)
        with self._connection() as conn:
            if not self._upload_batch_may_be_pruned(conn, owner, key, updated_before):
                return False
        for parent_clause in ("IS NOT NULL", "IS NULL"):
            while True:
                with self._connection(commit=True, immediate=True) as conn:
                    rowids = [
                        row[0]
                        for row in conn.execute(
                            # Reason: The clause is one of the two literals of the loop; values are
                            # bound.
                            "SELECT rowid FROM upload_items"  # noqa: S608
                            " WHERE owner_id = ? AND batch_uuid = ?"
                            f" AND parent_item_uuid {parent_clause}"
                            " LIMIT ?",
                            (owner, key, database_core.ROWS_PER_TRANSACTION),
                        )
                    ]
                    if rowids and not self._upload_chunk_may_be_pruned(
                        conn, owner, key, updated_before, rowids
                    ):
                        return False
                    if rowids:
                        conn.execute(
                            # Reason: One ? per row id; the ids are bound.
                            "DELETE FROM upload_items WHERE rowid IN "  # noqa: S608
                            f"({', '.join('?' * len(rowids))})",
                            rowids,
                        )
                if len(rowids) < database_core.ROWS_PER_TRANSACTION:
                    break
        with self._connection(commit=True, immediate=True) as conn:
            if not self._upload_batch_may_be_pruned(conn, owner, key, updated_before):
                return False
            conn.execute(
                "DELETE FROM upload_batches WHERE owner_id = ? AND batch_uuid = ?", (owner, key)
            )
            return True

    @staticmethod
    def _upload_batch_may_be_pruned(
        conn: Connection, owner: int, key: str, updated_before: int
    ) -> bool:
        batch = conn.execute(
            "SELECT 1 FROM upload_batches WHERE owner_id = ? AND batch_uuid = ?"
            " AND updated_at <= ?",
            (owner, key, updated_before),
        ).fetchone()
        if batch is None:
            return False
        kept = conn.execute(
            # Reason: Constant SQL from a module constant only.
            "SELECT 1 FROM upload_items WHERE owner_id = ? AND batch_uuid = ? AND ("  # noqa: S608
            + _PRUNE_KEPT_PREDICATE
            + ") LIMIT 1",
            (owner, key, *ENDED_STATES, updated_before, *ALL_PURPOSES),
        ).fetchone()
        return kept is None

    @staticmethod
    def _upload_chunk_may_be_pruned(
        conn: Connection, owner: int, key: str, updated_before: int, rowids: Sequence[int]
    ) -> bool:
        """A chunk's check: the batch row unchanged (every item writer
        touches its batch) and the kept predicate over this chunk's rows only."""
        batch = conn.execute(
            "SELECT 1 FROM upload_batches WHERE owner_id = ? AND batch_uuid = ?"
            " AND updated_at <= ?",
            (owner, key, updated_before),
        ).fetchone()
        if batch is None:
            return False
        kept = conn.execute(
            # Reason: One ? per row id and a module constant; the ids are bound.
            f"SELECT 1 FROM upload_items WHERE rowid IN ({', '.join('?' * len(rowids))})"  # noqa: S608
            " AND owner_id = ? AND batch_uuid = ? AND (" + _PRUNE_KEPT_PREDICATE + ") LIMIT 1",
            (*rowids, owner, key, *ENDED_STATES, updated_before, *ALL_PURPOSES),
        ).fetchone()
        return kept is None

    def list_expanded_upload_archives(self) -> list[dict]:
        """Startup: expanded archives that still record their source file."""
        with self._connection() as conn:
            rows = conn.execute(
                "SELECT owner_id, item_uuid, source_path FROM upload_items"
                " WHERE state = 'expanded' AND source_path IS NOT NULL ORDER BY owner_id, item_uuid"
            ).fetchall()
        return [dict(row) for row in rows]

    def list_ended_upload_children(self) -> list[dict]:
        """Startup: cancelled or failed archive children that record no source."""
        with self._connection() as conn:
            rows = conn.execute(
                "SELECT owner_id, item_uuid, batch_uuid FROM upload_items"
                " WHERE parent_item_uuid IS NOT NULL AND state IN ('cancelled', 'failed')"
                " AND source_path IS NULL ORDER BY owner_id, item_uuid"
            ).fetchall()
        return [dict(row) for row in rows]

    def reconcile_upload_validation(self, *, boot_id: str) -> int:
        """Startup: ``validating`` items leased by another boot go back to the
        queue (lease cleared). Idempotent; returns how many."""
        with self._connection(commit=True, immediate=True) as conn:
            cur = conn.execute(
                "UPDATE upload_items SET lease_boot_id = NULL WHERE state = 'validating'"
                " AND lease_boot_id IS NOT NULL AND lease_boot_id <> ?",
                (boot_id,),
            )
            return cur.rowcount

    def release_upload_validation_lease(
        self, *, owner_id: int, item_uuid: str, boot_id: str
    ) -> bool:
        """A step that ends without a result clears this boot's lease: a still
        ``validating`` item goes back to the queue, a ``cancelled`` one carries no
        stale lease."""
        owner = _require_owner(owner_id)
        key = str(uuid.UUID(str(item_uuid)))
        with self._connection(commit=True, immediate=True) as conn:
            cur = conn.execute(
                "UPDATE upload_items SET lease_boot_id = NULL WHERE owner_id = ? AND item_uuid = ?"
                " AND state IN ('validating', 'cancelled') AND lease_boot_id = ?",
                (owner, key, boot_id),
            )
            return cur.rowcount == 1

    @staticmethod
    def _settle_upload_quota_in(
        conn: Connection,
        owner: int,
        item_uuid: str,
        *,
        settled_purpose: str,
        nbytes: int,
        reservation_id: int | None = None,
        receive_purpose: str | None = None,
    ) -> None:
        """A received file always ends with exactly one durable quota row: settle
        the item's receive row (the given one, else those of ``receive_purpose``),
        and restore the row if none exists. The bytes are on disk: no admission."""
        if reservation_id is not None:
            ids = [reservation_id]
        else:
            ids = [
                row["id"]
                for row in conn.execute(
                    "SELECT id FROM storage_reservations WHERE owner_id = ? AND subject_ref = ?"
                    " AND purpose IN (?, ?) ORDER BY id",
                    (owner, item_uuid, receive_purpose, settled_purpose),
                )
            ]
        if ids:
            DatabaseCore._settle_reservation_in(conn, ids[0], purpose=settled_purpose)
            for extra in ids[1:]:
                DatabaseCore._delete_reservations_in(conn, where="id = ?", args=(extra,))
        has_row = conn.execute(
            "SELECT 1 FROM storage_reservations WHERE owner_id = ? AND subject_ref = ?"
            " AND purpose = ?",
            (owner, item_uuid, settled_purpose),
        ).fetchone()
        if has_row is None:
            DatabaseCore._insert_reservation_in(
                conn,
                owner_id=owner,
                purpose=settled_purpose,
                subject_ref=item_uuid,
                nbytes=nbytes,
                lease_boot_id=None,
            )

    def begin_upload_receipt(
        self, item_uuid: str | uuid.UUID, *, owner_id: int, boot_id: str, part_path: str, now: int
    ) -> bool:
        """Claim an allocated item for receiving (allocated -> receiving, leased to
        ``boot_id``) and record its part path before the file exists. False when
        the claim was lost or a cancel is already requested (nothing changes)."""
        owner = _require_owner(owner_id)
        key = str(uuid.UUID(str(item_uuid)))
        item_key = {"owner_id": owner, "item_uuid": key}
        with self._connection(commit=True, immediate=True) as conn:
            if not job_runtime.claim(
                conn,
                "upload_items",
                item_key,
                boot_id=boot_id,
                from_state="allocated",
                to_state="receiving",
            ):
                return False
            # A claim ignores the cancel flag on purpose; look at it now.
            if job_runtime.cancel_requested(conn, "upload_items", item_key):
                conn.rollback()
                return False
            conn.execute(
                "UPDATE upload_items SET part_path = ?, received_bytes = 0,"
                " received_sha256 = NULL, error_code = NULL, error_message = NULL,"
                " error_retryable = NULL, updated_at = ?, progress_at = ?"
                " WHERE owner_id = ? AND item_uuid = ?",
                (part_path, now, now, owner, key),
            )
            self._touch_upload_batch_in(conn, owner, key, now)
            return True

    def record_upload_progress(
        self,
        item_uuid: str | uuid.UUID,
        *,
        owner_id: int,
        boot_id: str,
        part_path: str,
        received_bytes: int,
        now: int,
    ) -> bool:
        """Persist how many bytes a receipt has written. False when the guard no
        longer holds (not receiving, another lease or part, or a cancel is requested)."""
        owner = _require_owner(owner_id)
        key = str(uuid.UUID(str(item_uuid)))
        with self._connection(commit=True, immediate=True) as conn:
            cur = conn.execute(
                "UPDATE upload_items SET received_bytes = ?, progress_at = ?, updated_at = ?"
                " WHERE owner_id = ? AND item_uuid = ? AND state = 'receiving'"
                " AND lease_boot_id = ? AND part_path = ? AND cancel_requested = 0",
                (received_bytes, now, now, owner, key, boot_id, part_path),
            )
            return cur.rowcount == 1

    def complete_upload_receipt(
        self,
        item_uuid: str | uuid.UUID,
        *,
        owner_id: int,
        boot_id: str,
        part_path: str,
        source_path: str,
        received_bytes: int,
        received_sha256: str,
        reservation_id: int,
        settled_purpose: str,
        now: int,
    ) -> bool:
        """receiving -> validating, guarded by this boot's lease and part path,
        with the upload's reservation settled in the same transaction. False
        (nothing changed) when the guard no longer holds."""
        owner = _require_owner(owner_id)
        key = str(uuid.UUID(str(item_uuid)))
        with self._connection(commit=True, immediate=True) as conn:
            cur = conn.execute(
                "UPDATE upload_items SET state = 'validating', source_path = ?,"
                " received_bytes = ?, received_sha256 = ?, part_path = NULL,"
                " lease_boot_id = NULL, progress_at = ?, updated_at = ?"
                " WHERE owner_id = ? AND item_uuid = ? AND state = 'receiving'"
                " AND lease_boot_id = ? AND part_path = ?",
                (
                    source_path,
                    received_bytes,
                    received_sha256,
                    now,
                    now,
                    owner,
                    key,
                    boot_id,
                    part_path,
                ),
            )
            if cur.rowcount != 1:
                return False
            self._touch_upload_batch_in(conn, owner, key, now)
            self._settle_upload_quota_in(
                conn,
                owner,
                key,
                settled_purpose=settled_purpose,
                nbytes=received_bytes,
                reservation_id=reservation_id,
            )
            return True

    def end_upload_receipt(
        self,
        item_uuid: str | uuid.UUID,
        *,
        owner_id: int,
        boot_id: str,
        part_path: str,
        to_state: str,
        error_code: str,
        error_message: str,
        error_retryable: bool,
        now: int,
        keep_part: bool = False,
        kept_path: str | None = None,
    ) -> bool:
        """An uncommitted receipt ends: receiving -> ``to_state`` with an error,
        guarded by lease and part path. Where the part path is still this
        receipt's, it and the lease are cleared even if the state already moved.
        ``keep_part`` keeps a path recorded for a leftover that could not be
        removed: the part path, or ``kept_path`` when the file left on disk is
        another (the source the part was renamed to); only the lease is cleared."""
        kept = part_path if kept_path is None else kept_path
        owner = _require_owner(owner_id)
        key = str(uuid.UUID(str(item_uuid)))
        with self._connection(commit=True, immediate=True) as conn:
            cur = conn.execute(
                "UPDATE upload_items SET state = ?, error_code = ?, error_message = ?,"
                " error_retryable = ?, received_bytes = 0,"
                " part_path = CASE WHEN ? THEN ? ELSE NULL END,"
                " lease_boot_id = NULL, updated_at = ?"
                " WHERE owner_id = ? AND item_uuid = ? AND state = 'receiving'"
                " AND lease_boot_id = ? AND part_path = ?",
                (
                    to_state,
                    error_code,
                    error_message,
                    int(error_retryable),
                    int(keep_part),
                    kept,
                    now,
                    owner,
                    key,
                    boot_id,
                    part_path,
                ),
            )
            changed = cur.rowcount == 1
            if changed:
                self._touch_upload_batch_in(conn, owner, key, now)
            else:
                cur = conn.execute(
                    "UPDATE upload_items SET lease_boot_id = NULL,"
                    " part_path = CASE WHEN ? THEN ? ELSE NULL END"
                    " WHERE owner_id = ? AND item_uuid = ? AND part_path = ?",
                    (int(keep_part), kept, owner, key, part_path),
                )
            if keep_part and cur.rowcount == 1:
                self._keep_leftover_reservation_in(conn, owner, key)
            return changed

    @staticmethod
    def _upload_item_dict(row: sqlite3.Row) -> dict:
        return {column: row[column] for column in _UPLOAD_ITEM_API_COLUMNS}

    @staticmethod
    def _seed_dismissed_candidates_in(
        conn: Connection, uuid_id: str, partner_uuids: Iterable[str]
    ) -> int:
        """Mark ``uuid_id`` and each partner as "keep both".

        Runs on the caller's connection and inside its transaction; it never
        opens, commits or closes anything. Inserts canonical exact pairs as
        ``dismissed``, or sets an existing open pair to dismissed (its kind,
        band and score are kept). Only live partners of the subject's owner
        count; an unknown or non-live subject changes nothing. Returns the
        number of rows inserted or dismissed.
        """
        # app.services imports this module
        from app.services.duplicate_detection import SEEDED_MATCHER_VERSION

        owner_row = conn.execute(
            "SELECT owner_id FROM live_tracks WHERE uuid_id = ?", (uuid_id,)
        ).fetchone()
        if owner_row is None:
            return 0
        owner = owner_row[0]
        changed = 0
        for partner in sorted(set(partner_uuids) - {uuid_id}):
            uuid_a, uuid_b = min(uuid_id, partner), max(uuid_id, partner)
            changed += conn.execute(
                "INSERT INTO track_duplicate_candidates "
                "(owner_id, uuid_a, uuid_b, kind, band_rank, "
                "sort_score, matcher_version, detected_at, status, status_changed_at) "
                "SELECT ?, ?, ?, 'exact', 0, 1.0, ?, unixepoch(), 'dismissed', unixepoch() "
                "WHERE EXISTS (SELECT 1 FROM live_tracks WHERE uuid_id = ? AND owner_id = ?) "
                "ON CONFLICT(uuid_a, uuid_b) DO UPDATE SET status = 'dismissed', "
                "status_changed_at = excluded.status_changed_at "
                "WHERE track_duplicate_candidates.status = 'open'",
                (owner, uuid_a, uuid_b, SEEDED_MATCHER_VERSION, partner, owner),
            ).rowcount
        return changed
