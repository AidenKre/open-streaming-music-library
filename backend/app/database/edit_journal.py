"""The ``edit_journal`` rows once they are written: how they are read and ended.

One part of ``Database`` (``app/database/database.py``). It imports the shared
core and never another part.
"""

from collections.abc import Collection
from sqlite3 import Connection

from app.core.owner import Owner, _and_owner, _owner_predicate, _require_owner
from app.database.core import DatabaseCore
from app.database.track_writes import StagedMaster


class EditJournalPart(DatabaseCore):
    _JOURNAL_COLUMNS = (
        "id, intent, uuid_id, old_path, new_path, temp_path, "
        "conversion_job_id, created_at, owner_id"
    )

    def list_journal_entries(self, *, owner_id: Owner, uuid_id: str | None = None) -> list[dict]:
        """All outstanding journal rows, oldest first; with ``uuid_id``, that track's."""
        clause, params = _owner_predicate("owner_id", owner_id)
        if uuid_id is not None:
            clause = " AND ".join(filter(None, ("uuid_id = ?", clause)))
            params = (uuid_id, *params)
        with self._connection() as conn:
            rows = conn.execute(
                # Reason: only fixed columns and owner terms are spliced; values are bound.
                f"SELECT {self._JOURNAL_COLUMNS} FROM edit_journal"  # noqa: S608
                + (f" WHERE {clause}" if clause else "")
                + " ORDER BY id",
                params,
            ).fetchall()
            return [dict(row) for row in rows]

    def get_journal_entry(self, entry_id: int, *, owner_id: Owner) -> dict | None:
        """One outstanding journal row, or None when it is finished."""
        suffix, params = _and_owner("owner_id", owner_id)
        with self._connection() as conn:
            row = conn.execute(
                # Reason: only fixed columns and owner terms are spliced; values are bound.
                f"SELECT {self._JOURNAL_COLUMNS} FROM edit_journal WHERE id = ?" + suffix,  # noqa: S608
                (entry_id, *params),
            ).fetchone()
            return dict(row) if row is not None else None

    def has_journal_entry_for_uuid(self, uuid_id: str, *, owner_id: Owner) -> bool:
        """Whether a file of this track is still to be replaced or removed."""
        suffix, params = _and_owner("owner_id", owner_id)
        with self._connection() as conn:
            return (
                conn.execute(
                    # Reason: only the fixed owner suffix is spliced; values are bound.
                    "SELECT 1 FROM edit_journal WHERE uuid_id = ?" + suffix + " LIMIT 1",  # noqa: S608
                    (uuid_id, *params),
                ).fetchone()
                is not None
            )

    def staged_master_copy(self, uuid_id: str, *, owner_id: Owner) -> StagedMaster | None:
        """The file that the row already describes but that is not in the master's
        place yet: the copy a same-path replace has still to move there."""
        suffix, params = _and_owner("owner_id", owner_id)
        with self._connection() as conn:
            row = conn.execute(
                # Reason: only the fixed owner suffix is spliced; values are bound.
                "SELECT temp_path, intent FROM edit_journal WHERE uuid_id = ? "  # noqa: S608
                "AND new_path IS NULL AND temp_path IS NOT NULL"
                + suffix
                + " ORDER BY id DESC LIMIT 1",
                (uuid_id, *params),
            ).fetchone()
        return None if row is None else StagedMaster(row[0], converted=row[1] == "convert")

    def delete_journal_entry(
        self, entry_id: int, *, owner_id: int, late_file: bool = False
    ) -> None:
        """``late_file``: the row's new file came into place after requests may have
        got the old one under its version, so its version goes up in the same commit."""
        _require_owner(owner_id)
        with self._connection(commit=True) as conn:
            if late_file:
                self._count_late_file_in(conn, entry_id, owner_id=owner_id)
            self._delete_journal_rows_in(conn, (entry_id,), owner_id=owner_id)

    def delete_journal_entries(self, entry_ids: Collection[int], *, owner_id: int) -> None:
        """``delete_journal_entry`` for many rows, all in one commit."""
        _require_owner(owner_id)
        with self._connection(commit=True) as conn:
            self._delete_journal_rows_in(conn, entry_ids, owner_id=owner_id)

    def finish_swaps(
        self, entry_ids: Collection[int], *, late: Collection[int] = (), owner_id: int
    ) -> None:
        """End the rows of edits whose new tags are in their files, in one commit:
        each track's audio identity is marked stale, and each row is deleted. A row
        in ``late`` counts as ``late_file`` of ``delete_journal_entry``."""
        _require_owner(owner_id)
        with self._connection(commit=True, immediate=True) as conn:
            for entry_id in entry_ids:
                row = conn.execute(
                    "SELECT uuid_id FROM edit_journal WHERE id = ? AND owner_id = ?",
                    (entry_id, owner_id),
                ).fetchone()
                if row is None:
                    continue
                self._mark_audio_identity_stale_in(conn, row[0], "tag_write")
                if entry_id in late:
                    self._count_late_file_in(conn, entry_id, owner_id=owner_id)
            self._delete_journal_rows_in(conn, entry_ids, owner_id=owner_id)

    @staticmethod
    def _delete_journal_rows_in(
        conn: Connection, entry_ids: Collection[int], *, owner_id: int
    ) -> None:
        conn.executemany(
            "DELETE FROM edit_journal WHERE id = ? AND owner_id = ?",
            [(entry_id, owner_id) for entry_id in entry_ids],
        )
