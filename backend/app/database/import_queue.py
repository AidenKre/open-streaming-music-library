"""The import queue: which ``committing`` journal an importer claims next, and
the reads of the journals a commit is continued from.

A user's commit is interactive (``decided_by = 'user'``) and a server-made one is
bulk (``'server'``). The claim takes users in turn and, for each, the first row of
``idx_upload_journal_queue`` at the level's ``decided_by``. One predicate
(``_claimable``) says what is work, for the claim and for the level alike.

It imports the shared core and nothing from ``app.services``.
"""

import json
import sqlite3
import uuid
from collections.abc import Callable

from app.core import job_runtime
from app.core.owner import _require_owner
from app.database.core import DatabaseCore, _age

RESUMABLE_JOURNAL_STATES = ("prepared", "moved")  # the journal states a commit is continued from
_DECIDED_BY = {"interactive": ("user",), "bulk": ("server",), None: ("user", "server")}


def _claimable() -> str:
    """The SQL that makes a journal ``j`` (with its item ``i``) work for an importer; its one
    parameter is this boot's id. A user being deleted gets no more work."""
    return (
        "j.state = 'committing' AND i.state = 'committing'"
        " AND (j.lease_boot_id IS NULL OR j.lease_boot_id <> ?)"
        " AND NOT EXISTS (SELECT 1 FROM users u WHERE u.id = j.owner_id"
        " AND u.deleting_at IS NOT NULL)"
    )


_SELECT = (
    "SELECT j.*, i.batch_uuid AS batch_uuid, i.filename AS filename,"
    " i.detected_metadata AS detected_metadata, i.received_sha256 AS received_sha256"
    " FROM upload_commit_journal j JOIN upload_items i"
    " ON i.owner_id = j.owner_id AND i.item_uuid = j.item_uuid"
)


def _probe(
    conn: sqlite3.Connection, *, boot_id: str, owner_id: int, decided_by: str
) -> sqlite3.Row | None:
    """The user's first claimable journal made by ``decided_by``, in the index's order."""
    return conn.execute(
        f"{_SELECT} WHERE j.owner_id = ? AND j.decided_by = ? AND {_claimable()}"
        " ORDER BY j.created_at, j.operation_uuid LIMIT 1",
        (owner_id, decided_by, boot_id),
    ).fetchone()


def _order_key(row: sqlite3.Row) -> tuple[int, str]:
    return (row["created_at"], row["operation_uuid"])


def _owners_with_work(
    conn: sqlite3.Connection, *, boot_id: str, decided_by: tuple[str, ...]
) -> list[int]:
    """The users with a claimable journal made by one of ``decided_by``, in ID order: one
    statement whatever the number of users, each user one index search."""
    marks = ", ".join("?" for _ in decided_by)
    return [
        r[0]
        for r in conn.execute(
            # Reason: spliced text is the fixed claim predicate and placeholders.
            "SELECT id FROM users WHERE deleting_at IS NULL AND EXISTS (SELECT 1"  # noqa: S608
            " FROM upload_commit_journal j JOIN upload_items i"
            " ON i.owner_id = j.owner_id AND i.item_uuid = j.item_uuid"
            f" WHERE j.owner_id = users.id AND j.decided_by IN ({marks}) AND {_claimable()})"
            " ORDER BY id",
            (*decided_by, boot_id),
        )
    ]


def _next_row(
    conn: sqlite3.Connection,
    *,
    boot_id: str,
    level: str | None,
    turns: Callable[[list[int]], list[int]] | None,
) -> sqlite3.Row | None:
    """The journal a claim at ``level`` (None: any) takes now, or None. With no level and no
    turns it is the oldest claimable journal of any owner. Only users with work are probed,
    so the cost does not grow with the users who have none."""
    if level not in _DECIDED_BY:
        raise ValueError(f"unknown import level {level!r}")
    ids = _owners_with_work(conn, boot_id=boot_id, decided_by=_DECIDED_BY[level])
    everyone = level is None and turns is None
    best = None
    for owner in turns(ids) if turns is not None else ids:
        found = [
            row
            for row in (
                _probe(conn, boot_id=boot_id, owner_id=owner, decided_by=decided_by)
                for decided_by in _DECIDED_BY[level]
            )
            if row is not None
        ]
        if not found:
            continue
        row = min(found, key=_order_key)
        if not everyone:
            return row
        if best is None or _order_key(row) < _order_key(best):
            best = row
    return best


def _claim_upload_commit_in(
    conn: sqlite3.Connection,
    *,
    boot_id: str,
    level: str | None,
    turns: Callable[[list[int]], list[int]] | None,
    served: Callable[[int], None] | None = None,
) -> dict | None:
    """Claim the next import at ``level`` on ``conn`` (a connection with no open transaction),
    stamping ``boot_id`` on the journal and the item, through ``job_runtime.claim_next``: the
    journal is selected again by the lease the read saw. None means only that nothing is
    claimable."""
    if served is not None and turns is None:
        raise ValueError("served needs turns")

    def reselect(conn: sqlite3.Connection, found: sqlite3.Row) -> sqlite3.Row | None:
        return conn.execute(
            f"{_SELECT} WHERE j.owner_id = ? AND j.operation_uuid = ? AND j.lease_boot_id IS ?"
            f" AND {_claimable()}",
            (found["owner_id"], found["operation_uuid"], found["lease_boot_id"], boot_id),
        ).fetchone()

    def take(conn: sqlite3.Connection, row: sqlite3.Row) -> dict | None:
        owner, item = row["owner_id"], row["item_uuid"]
        if not job_runtime.claim(
            conn,
            "upload_items",
            {"owner_id": owner, "item_uuid": item},
            boot_id=boot_id,
            from_state="committing",
            to_state="committing",
        ):
            return None  # taken meanwhile
        conn.execute(
            "UPDATE upload_commit_journal SET lease_boot_id = ? "
            "WHERE owner_id = ? AND operation_uuid = ?",
            (boot_id, owner, row["operation_uuid"]),
        )
        identity = conn.execute(
            "SELECT * FROM upload_item_audio_identity WHERE owner_id = ? AND item_uuid = ?",
            (owner, item),
        ).fetchone()
        return {
            **dict(row),
            "lease_boot_id": boot_id,
            "identity": None if identity is None else dict(identity),
        }

    return job_runtime.claim_next(
        conn,
        find=lambda conn: _next_row(conn, boot_id=boot_id, level=level, turns=turns),
        reselect=reselect,
        take=take,
        served=served,
    )


class ImportQueuePart(DatabaseCore):
    # The claim's own predicate at every decided_by. INDEXED BY: a plan that leaves the
    # queue's index is an error, not a slow scan.
    _UPLOAD_IMPORT_BACKLOG_SQL = (
        # Reason: spliced text is the fixed claim predicate from _claimable.
        "SELECT COUNT(*), MIN(j.created_at) FROM upload_commit_journal j"  # noqa: S608
        " INDEXED BY idx_upload_journal_queue JOIN upload_items i"
        " ON i.owner_id = j.owner_id AND i.item_uuid = j.item_uuid"
        f" WHERE {_claimable()}"
    )

    def claim_upload_commit(
        self,
        *,
        boot_id: str,
        level: str | None = None,
        turns: Callable[[list[int]], list[int]] | None = None,
        served: Callable[[int], None] | None = None,
    ) -> dict | None:
        """Claim the next ``committing`` journal at ``level`` (None: any level), users in the
        order ``turns`` gives (None: the oldest journal of any owner when ``level`` is None,
        else ID order), stamping ``boot_id`` on the journal and the item; ``served`` is told
        the claimed owner before the claim commits. Returns the journal row plus the item's
        batch_uuid, filename, detected_metadata, received_sha256 and the staged identity row
        (or None). None when there is no work."""
        with self._connection() as conn:
            return _claim_upload_commit_in(
                conn, boot_id=boot_id, level=level, turns=turns, served=served
            )

    def import_queue_level(self, *, boot_id: str) -> str | None:
        """``"interactive"`` when a claim at interactive level would find a journal now, else
        ``"bulk"`` when one at bulk level would, else None: the claim's own predicate and
        order, read in one snapshot."""
        with self._connection() as conn:
            conn.execute("BEGIN")
            for level in ("interactive", "bulk"):
                if _next_row(conn, boot_id=boot_id, level=level, turns=None) is not None:
                    return level
            return None

    def upload_import_backlog(self, now: int, boot_id: str) -> tuple[int, int | None]:
        """The journals in ``committing`` an importer of the boot ``boot_id`` would claim: how
        many and the age of the oldest ``created_at``."""
        with self._connection() as conn:
            waiting, oldest = conn.execute(self._UPLOAD_IMPORT_BACKLOG_SQL, (boot_id,)).fetchone()
        return waiting, _age(now, oldest)

    def list_upload_commit_journals_to_resume(
        self, states: tuple = RESUMABLE_JOURNAL_STATES
    ) -> list[dict]:
        """Startup: every owner's commit journal in ``states`` (default: those a
        commit is continued from)."""
        allowed = {"committing", *RESUMABLE_JOURNAL_STATES}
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

    def get_upload_commit_journal_to_resume(
        self, *, owner_id: int, operation_uuid: str
    ) -> dict | None:
        """The owner's journal of this operation while it can be resumed, else None."""
        owner = _require_owner(owner_id)
        key = str(uuid.UUID(str(operation_uuid)))
        with self._connection() as conn:
            row = conn.execute(
                "SELECT * FROM upload_commit_journal WHERE owner_id = ? AND operation_uuid = ?"
                " AND state IN (SELECT value FROM json_each(?))",
                (owner, key, json.dumps(RESUMABLE_JOURNAL_STATES)),
            ).fetchone()
        return None if row is None else dict(row)
