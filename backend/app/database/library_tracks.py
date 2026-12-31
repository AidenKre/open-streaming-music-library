"""Which tracks count as in the library: the row sets that a query joins.

A leaf module: the parts of ``Database`` and the duplicate finder import it.
"""

import sqlite3
from enum import StrEnum

from app.core.deletion_states import DELETION_ITEM_OPEN_STATES

_OPEN_STATES = ", ".join(f"'{state}'" for state in DELETION_ITEM_OPEN_STATES)


class LibraryTracks(StrEnum):
    """A set of tracks, as SQL to read ``FROM`` with an alias. Its columns: ``id``,
    ``uuid_id``, ``owner_id`` and ``file_path``."""

    # Every track whose deletion has not begun; an accepted one may be about to begin.
    LIVE = "live_tracks"

    # The live tracks that no accepted deletion names. Only these count as in the
    # library for a file that is added: the others may be gone in a moment. The planner
    # is held to the unfinished jobs, or it would read every item ever deleted.
    STAYING = (
        # Reason: Constant SQL; the spliced states are a constant tuple of the code.
        "(SELECT l.id, l.uuid_id, l.owner_id, l.file_path FROM live_tracks l WHERE NOT EXISTS "  # noqa: S608
        "(SELECT 1 FROM deletion_jobs j INDEXED BY idx_deletion_jobs_unfinished "
        "CROSS JOIN deletion_job_items p USING (owner_id, operation_uuid) "
        "WHERE j.owner_id = l.owner_id AND j.status = 'accepted' "
        f"AND p.uuid_id = l.uuid_id AND p.status IN ({_OPEN_STATES})))"
    )


def stays_in(conn: sqlite3.Connection, uuid_id: str, owner: int) -> bool:
    """True when this is a track of the owner that no accepted deletion names."""
    row = conn.execute(
        # Reason: Constant SQL from the enum above; the values are bound.
        f"SELECT 1 FROM {LibraryTracks.STAYING} WHERE uuid_id = ? AND owner_id = ?",  # noqa: S608
        (uuid_id, owner),
    ).fetchone()
    return row is not None
