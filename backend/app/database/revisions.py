"""The revision counter and the two numbers a track takes from it: ``revision``,
its own version, and ``change_revision``, its place in the change stream.

A base of ``DatabaseCore`` (``app/database/core.py``). It imports no part and
nothing from ``app.services`` at its top.
"""

from sqlite3 import Connection
from typing import TypedDict


class FileFacts(TypedDict, total=False):
    """What a track's row records of its master file (None: unknown). A fact left
    out stays as it is stored."""

    file_size: int | None
    bits_per_sample: int | None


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
            "UPDATE tracks SET revision = ?, change_revision = ?, last_updated = unixepoch() "
            "WHERE uuid_id = ?",
            (revision, revision, uuid_id),
        )
        return revision

    @staticmethod
    def _count_late_file_in(conn: Connection, journal_id: int, *, owner_id: int) -> None:
        """Count up the version of the file of the track that the owner's journal row
        names. The track itself is as its edit saved it: only its place in the
        change stream moves, so clients learn the version."""
        conn.execute(
            "UPDATE tracks SET file_version = file_version + 1, change_revision = ? "
            "WHERE uuid_id = (SELECT uuid_id FROM edit_journal WHERE id = ? AND owner_id = ?)",
            (Revisions._next_revision(conn), journal_id, owner_id),
        )

    @staticmethod
    def _record_file_facts_in(conn: Connection, uuid_id: str, facts: FileFacts) -> None:
        """Write facts of the file that are no change of the track: only
        ``change_revision`` moves, so clients read the row again while their
        downloads and waiting edits stay valid. Facts equal to the stored ones
        write nothing."""
        row = conn.execute(
            "SELECT file_size, bits_per_sample FROM tracks WHERE uuid_id = ?", (uuid_id,)
        ).fetchone()
        if row is None:
            return
        size = facts.get("file_size", row[0])
        bits = facts.get("bits_per_sample", row[1])
        if (size, bits) == (row[0], row[1]):
            return
        conn.execute(
            "UPDATE tracks SET file_size = ?, bits_per_sample = ?, change_revision = ? "
            "WHERE uuid_id = ?",
            (size, bits, Revisions._next_revision(conn), uuid_id),
        )
