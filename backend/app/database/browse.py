"""The change-stream read, with the entry it returns.

One part of ``Database`` (``app/database/database.py``). It imports the shared
core and never another part.
"""

from dataclasses import dataclass
from typing import Literal

from app.core.owner import _require_owner
from app.database.core import TRACK_SELECT_COLUMNS, DatabaseCore, _row_to_track
from app.models.track import Track


@dataclass(frozen=True)
class TrackChange:
    """One entry of the change stream at its place in it, ``revision`` (not the
    track's own). ``track`` is the hydrated row, ``None`` for a ``"delete"``."""

    type: Literal["upsert", "delete"]
    revision: int
    uuid_id: str
    track: Track | None = None


class BrowsePart(DatabaseCore):
    """The revision-ordered change stream."""

    def get_changes(
        self, after_revision: int, limit: int, timeout: float = 5, *, owner_id: int
    ) -> tuple[list[TrackChange], int, int | None]:
        """Return up to ``limit`` change entries with ``revision >
        after_revision`` (ascending), the current latest revision, and the
        next cursor (the highest revision consumed, or ``None`` once caught up).

        Upserts (live ``tracks``, by ``change_revision``) and deletes
        (``track_tombstones``, by ``revision``) take their numbers from one
        counter and interleave by them, so a single ordered stream carries both.

        ``next_cursor`` is derived from the *raw* stream length, not the
        returned ``changes``: an upsert whose track was concurrently deleted
        between this query and the hydration JOIN is dropped from ``changes``,
        which would otherwise shrink the page below ``limit`` and falsely
        signal "caught up", stranding higher-revision rows until the next
        sync. Advancing past the consumed revision is safe — the dropped
        row's delete carries a higher revision and arrives on a later page.

        Only the owner's rows stream, and ``latest`` is the owner's highest
        revision (the revision counter itself stays global)."""
        _require_owner(owner_id)
        with self._connection(timeout=timeout) as conn:
            # Two single-table MAX subqueries, so each is one seek on its
            # owner-and-number index; a MAX over a UNION ALL reads every
            # one of the owner's rows.
            latest = conn.execute(
                "SELECT max("
                "COALESCE((SELECT MAX(change_revision) FROM tracks WHERE owner_id = ?), 0), "
                "COALESCE((SELECT MAX(revision) FROM track_tombstones WHERE owner_id = ?), 0))",
                (owner_id, owner_id),
            ).fetchone()[0]
            stream = conn.execute(
                "SELECT 'upsert' AS change_type, change_revision AS revision, uuid_id "
                "FROM tracks WHERE change_revision > ? AND owner_id = ? "
                "UNION ALL "
                "SELECT 'delete' AS change_type, revision, uuid_id "
                "FROM track_tombstones WHERE revision > ? AND owner_id = ? "
                "ORDER BY revision ASC LIMIT ?",
                (after_revision, owner_id, after_revision, owner_id, limit),
            ).fetchall()

            upsert_uuids = [r["uuid_id"] for r in stream if r["change_type"] == "upsert"]
            track_by_uuid: dict[str, Track] = {}
            if upsert_uuids:
                placeholders = ",".join("?" * len(upsert_uuids))
                hydrated = conn.execute(
                    # Reason: The fixed track columns and one ? per uuid; the uuids are bound.
                    f"SELECT {TRACK_SELECT_COLUMNS} "  # noqa: S608
                    "FROM trackmetadata AS tm "
                    "JOIN tracks AS t ON tm.uuid_id = t.uuid_id "
                    f"WHERE t.uuid_id IN ({placeholders}) AND t.owner_id = ?",
                    (*upsert_uuids, owner_id),
                ).fetchall()
                track_by_uuid = {row["uuid_id"]: _row_to_track(row) for row in hydrated}

            changes: list[TrackChange] = []
            for r in stream:
                if r["change_type"] == "upsert":
                    track = track_by_uuid.get(r["uuid_id"])
                    if track is None:
                        continue
                    changes.append(
                        TrackChange(
                            type="upsert",
                            revision=r["revision"],
                            uuid_id=r["uuid_id"],
                            track=track,
                        )
                    )
                else:
                    changes.append(
                        TrackChange(
                            type="delete",
                            revision=r["revision"],
                            uuid_id=r["uuid_id"],
                        )
                    )

            # Normally, a cursor is needed only when the raw stream hit
            # the page limit. If hydration dropped raw upsert rows, return
            # a cursor even on a short final page so clients can advance
            # past the consumed revision instead of requesting it forever.
            last_consumed_revision = stream[-1]["revision"] if stream else None
            last_returned_revision = changes[-1].revision if changes else after_revision
            should_advance_past_dropped_rows = (
                last_consumed_revision is not None
                and last_consumed_revision > last_returned_revision
            )
            next_cursor = (
                last_consumed_revision
                if len(stream) == limit or should_advance_past_dropped_rows
                else None
            )
            return changes, latest, next_cursor
