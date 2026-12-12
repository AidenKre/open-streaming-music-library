"""The revision counter and a track's revision bump.

A base of ``DatabaseCore`` (``app/database/core.py``). It imports no part and
nothing from ``app.services`` at its top.
"""

from sqlite3 import Connection


class Revisions:
    """The monotonic revision counter: transaction primitives of ``DatabaseCore``."""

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
        revision = Revisions._next_revision(conn)
        conn.execute(
            "UPDATE tracks SET revision = ?, last_updated = unixepoch() WHERE uuid_id = ?",
            (revision, uuid_id),
        )
        return revision
