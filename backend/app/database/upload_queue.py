"""The upload check queue: which ``validating`` item a checker claims next.

The claim takes users in turn, the oldest item of a user first and the files of
one ZIP in ``member_order_key`` order, at the level its slot was granted: a
reviewed item (``auto_import = 0``) is interactive while its owner has fewer
than ``INTERACTIVE_READY_LIMIT`` reviewed items in ``review_ready``, every other
item is bulk. One predicate (``_check_queue_predicate``) says what is work.

It imports the shared core and nothing from ``app.services``.
"""

import sqlite3
from collections.abc import Callable, Collection

from app.core import job_runtime
from app.database.core import DatabaseCore, _age

# A user with this many reviewed items in review_ready
# gets their reviewed items checked at bulk level.
INTERACTIVE_READY_LIMIT = 20

# The count of ``_at_ready_limit``.
_READY_LIMIT_COUNT_SQL = (
    "SELECT COUNT(*) FROM (SELECT 1 FROM upload_items WHERE owner_id = ? AND state = 'review_ready'"
    " AND auto_import = 0 LIMIT ?)"
)

_CLAIM_COLUMNS = (
    "owner_id",
    "item_uuid",
    "batch_uuid",
    "parent_item_uuid",
    "source_path",
    "review_version",
    "detected_metadata",
    "auto_import",
    "import_duplicates",
)


def _check_queue_predicate(alias: str = "i") -> str:
    """The SQL that makes a row of ``upload_items`` (as ``alias``) work for a checker; its one
    parameter is this boot's id. ``source_path IS NOT NULL`` lets ``idx_upload_items_check_queue``
    serve it; a ZIP's child is work only once its parent is ``expanded``, and no longer once a
    cancel of the parent is asked for."""
    a = alias
    return (
        # Reason: The alias is a literal passed by this module's callers.
        f"{a}.state = 'validating' AND {a}.source_path IS NOT NULL"  # noqa: S608
        f" AND {a}.cancel_requested = 0"
        f" AND ({a}.lease_boot_id IS NULL OR {a}.lease_boot_id <> ?)"
        f" AND NOT EXISTS (SELECT 1 FROM users u WHERE u.id = {a}.owner_id"
        " AND u.deleting_at IS NOT NULL)"
        f" AND ({a}.parent_item_uuid IS NULL OR EXISTS (SELECT 1 FROM upload_items p"
        f" WHERE p.owner_id = {a}.owner_id AND p.item_uuid = {a}.parent_item_uuid"
        " AND p.state = 'expanded' AND p.cancel_requested = 0))"
    )


def _probe(
    conn: sqlite3.Connection,
    *,
    boot_id: str,
    owner_id: int,
    auto_import: int,
    exclude: Collection[str] = (),
) -> sqlite3.Row | None:
    """The user's first work item with this ``auto_import``, in the index's order,
    passing over the items in ``exclude``."""
    columns = ", ".join(f"i.{c}" for c in _CLAIM_COLUMNS)
    skip = tuple(exclude)
    passed_over = f" AND i.item_uuid NOT IN ({', '.join('?' * len(skip))})" if skip else ""
    return conn.execute(
        # Reason: Module constants, the queue predicate and one ? per skipped item.
        f"SELECT {columns}, i.progress_at, i.member_order_key, i.lease_boot_id FROM upload_items i"  # noqa: S608
        f" WHERE i.owner_id = ? AND i.auto_import = ?"
        f" AND {_check_queue_predicate('i')}{passed_over}"
        " ORDER BY i.progress_at, i.member_order_key, i.item_uuid LIMIT 1",
        (owner_id, auto_import, boot_id, *skip),
    ).fetchone()


def _at_ready_limit(conn: sqlite3.Connection, owner_id: int) -> bool:
    """Whether the user has ``INTERACTIVE_READY_LIMIT`` or more of their reviewed items
    (``auto_import = 0``) in ``review_ready``; a file held from an Import without review
    upload counts only once it was sent back to review.
    Read through ``idx_upload_items_owner_state``, never more rows than the limit."""
    count = conn.execute(_READY_LIMIT_COUNT_SQL, (owner_id, INTERACTIVE_READY_LIMIT)).fetchone()[0]
    return count >= INTERACTIVE_READY_LIMIT


def _order_key(row: sqlite3.Row) -> tuple[int, str, str]:
    return (row["progress_at"], row["member_order_key"], row["item_uuid"])


def _owners_with_work(
    conn: sqlite3.Connection, *, boot_id: str, auto_import: int | None
) -> list[int]:
    """The users with check work (with this ``auto_import``; None: either), in ID order:
    one statement whatever the number of users, each user one index search."""
    only = "" if auto_import is None else " AND i.auto_import = ?"
    return [
        r[0]
        for r in conn.execute(
            # Reason: The queue predicate and a literal term chosen by a flag.
            "SELECT id FROM users WHERE deleting_at IS NULL"  # noqa: S608
            " AND EXISTS (SELECT 1 FROM upload_items i"
            " INDEXED BY idx_upload_items_check_queue"
            f" WHERE i.owner_id = users.id{only} AND {_check_queue_predicate('i')}) ORDER BY id",
            (() if auto_import is None else (auto_import,)) + (boot_id,),
        )
    ]


def _next_row(
    conn: sqlite3.Connection,
    *,
    boot_id: str,
    level: str | None,
    turns: Callable[[list[int]], list[int]] | None,
    exclude: Collection[tuple[int, str]] = (),
) -> sqlite3.Row | None:
    """The row a claim at ``level`` (None: any) takes now, or None, passing over the items
    in ``exclude`` ((owner ID, item UUID) pairs). Only users with work are probed, so the
    cost does not grow with the users who have none."""
    if level not in ("interactive", "bulk", None):
        raise ValueError(f"unknown check level {level!r}")
    passed_over: dict[int, list[str]] = {}
    for owner_id, item_uuid in exclude:
        passed_over.setdefault(owner_id, []).append(item_uuid)
    ids = _owners_with_work(
        conn, boot_id=boot_id, auto_import=0 if level == "interactive" else None
    )
    for owner in turns(ids) if turns is not None else ids:
        skip = passed_over.get(owner, ())
        if level == "interactive":
            if _at_ready_limit(conn, owner):
                continue
            rows = [_probe(conn, boot_id=boot_id, owner_id=owner, auto_import=0, exclude=skip)]
        elif level == "bulk":
            rows = [_probe(conn, boot_id=boot_id, owner_id=owner, auto_import=1, exclude=skip)]
            if _at_ready_limit(conn, owner):
                rows.append(
                    _probe(conn, boot_id=boot_id, owner_id=owner, auto_import=0, exclude=skip)
                )
        else:
            rows = [
                _probe(conn, boot_id=boot_id, owner_id=owner, auto_import=n, exclude=skip)
                for n in (0, 1)
            ]
        found = [row for row in rows if row is not None]
        if found:
            return min(found, key=_order_key)
    return None


def _claim_upload_validation_in(
    conn: sqlite3.Connection,
    *,
    boot_id: str,
    level: str | None,
    turns: Callable[[list[int]], list[int]] | None,
    served: Callable[[int], None] | None = None,
    exclude: Collection[tuple[int, str]] = (),
) -> dict | None:
    """Claim the next check-queue item at ``level`` on ``conn`` (a connection with no open
    transaction), stamping ``boot_id`` as its lease, through ``job_runtime.claim_next``: the
    row is selected again by the lease the read saw, and one cancelled meanwhile is passed
    over like one taken; the items in ``exclude`` are passed over. None means only that
    nothing is claimable."""
    if served is not None and turns is None:
        raise ValueError("served needs turns")
    columns = ", ".join(f"i.{c}" for c in _CLAIM_COLUMNS)

    def reselect(conn: sqlite3.Connection, found: sqlite3.Row) -> sqlite3.Row | None:
        return conn.execute(
            # Reason: Module constants and the queue predicate; values are bound.
            f"SELECT {columns} FROM upload_items i"  # noqa: S608
            " WHERE i.owner_id = ? AND i.item_uuid = ? AND i.lease_boot_id IS ?"
            f" AND {_check_queue_predicate('i')}",
            (found["owner_id"], found["item_uuid"], found["lease_boot_id"], boot_id),
        ).fetchone()

    def take(conn: sqlite3.Connection, row: sqlite3.Row) -> dict | None:
        item_key = {"owner_id": row["owner_id"], "item_uuid": row["item_uuid"]}
        if not job_runtime.claim(
            conn,
            "upload_items",
            item_key,
            boot_id=boot_id,
            from_state="validating",
            to_state="validating",
        ):
            return None  # taken meanwhile
        if job_runtime.cancel_requested(conn, "upload_items", item_key):
            return None  # cancelled meanwhile
        has_identity = (
            conn.execute(
                "SELECT 1 FROM upload_item_audio_identity WHERE owner_id = ? AND item_uuid = ?",
                (row["owner_id"], row["item_uuid"]),
            ).fetchone()
            is not None
        )
        batch_auto_import = conn.execute(
            "SELECT auto_import FROM upload_batches WHERE owner_id = ? AND batch_uuid = ?",
            (row["owner_id"], row["batch_uuid"]),
        ).fetchone()[0]
        return {
            **{c: row[c] for c in _CLAIM_COLUMNS},
            "has_identity": has_identity,
            "batch_auto_import": batch_auto_import,
        }

    return job_runtime.claim_next(
        conn,
        find=lambda conn: _next_row(
            conn, boot_id=boot_id, level=level, turns=turns, exclude=exclude
        ),
        reselect=reselect,
        take=take,
        served=served,
    )


class UploadQueuePart(DatabaseCore):
    # Grouped by the item's own auto_import, 0 once it was sent back to review. INDEXED BY: a
    # plan that leaves the queue's index is an error, not a slow scan.
    _UPLOAD_CHECK_BACKLOG_SQL = (
        # Reason: Built at import from the queue predicate only.
        "SELECT i.owner_id, i.auto_import, COUNT(*), MIN(i.progress_at) FROM upload_items i"  # noqa: S608
        " INDEXED BY idx_upload_items_check_queue"
        f" WHERE {_check_queue_predicate('i')} GROUP BY i.owner_id, i.auto_import"
    )

    def claim_upload_validation(
        self,
        *,
        boot_id: str,
        level: str | None = None,
        turns: Callable[[list[int]], list[int]] | None = None,
        served: Callable[[int], None] | None = None,
        exclude: Collection[tuple[int, str]] = (),
    ) -> dict | None:
        """Claim the next item of the check queue at ``level`` (None: any level), users in
        the order ``turns`` gives (None: ID order), stamping ``boot_id``, passing over the
        items in ``exclude`` ((owner ID, item UUID) pairs: ZIPs waiting for an unpack slot);
        ``served`` is told the claimed owner before the claim commits. None when there is no
        work."""
        with self._connection() as conn:
            return _claim_upload_validation_in(
                conn, boot_id=boot_id, level=level, turns=turns, served=served, exclude=exclude
            )

    def check_queue_level(
        self, *, boot_id: str, exclude: Collection[tuple[int, str]] = ()
    ) -> str | None:
        """``"interactive"`` when a claim at interactive level would find an item now, else
        ``"bulk"`` when one at bulk level would, else None: the claim's own predicate and
        order, read in one snapshot, passing over the items in ``exclude`` like the claim."""
        with self._connection() as conn:
            conn.execute("BEGIN")
            for level in ("interactive", "bulk"):
                if (
                    _next_row(conn, boot_id=boot_id, level=level, turns=None, exclude=exclude)
                    is not None
                ):
                    return level
            return None

    def upload_check_backlog(self, now: int, boot_id: str) -> dict[str, tuple[int, int | None]]:
        """``{"interactive": (waiting, oldest_age_s), "bulk": (...)}`` for the items in
        ``validating`` that have a source file and that a checker of the boot ``boot_id``
        would claim; the age is of ``progress_at``."""
        counted = {"interactive": [0, None], "bulk": [0, None]}
        with self._connection() as conn:
            for owner_id, auto_import, waiting, oldest in conn.execute(
                self._UPLOAD_CHECK_BACKLOG_SQL, (boot_id,)
            ).fetchall():
                # At the ready limit the queue checks reviewed
                # files at bulk level, so they count as bulk.
                bulk = bool(auto_import) or _at_ready_limit(conn, owner_id)
                level = counted["bulk" if bulk else "interactive"]
                level[0] += waiting
                if oldest is not None and (level[1] is None or oldest < level[1]):
                    level[1] = oldest
        return {level: (waiting, _age(now, oldest)) for level, (waiting, oldest) in counted.items()}
