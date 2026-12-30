"""The reads and the writes behind the size pass: the tracks whose file size is unknown,
the sizes the pass found, and the check after start of the sizes already recorded.

One part of ``Database`` (``app/database/database.py``). It imports the shared core and
never another part. Every method is server-wide: they take no owner, because the pass
serves every owner.
"""

from typing import NamedTuple

from app.database.core import DatabaseCore


class MissingSize(NamedTuple):
    owner: int
    uuid_id: str
    path: str
    revision: int


class FoundSize(NamedTuple):
    uuid_id: str
    path: str
    revision: int
    size: int


class KnownSize(NamedTuple):
    id: int
    owner_id: int
    uuid_id: str
    path: str
    revision: int
    recorded: int


class ChangedSize(NamedTuple):
    uuid_id: str
    path: str
    revision: int
    recorded: int
    size: int


class SizePassQueriesPart(DatabaseCore):
    """What ``services/size_pass.py`` reads and writes."""

    def tracks_missing_size(
        self, *, limit: int, last_owner: int | None = None, resume: dict[int, int] | None = None
    ) -> list[MissingSize]:
        """The tracks with an unknown size and no ``edit_journal`` row, at most ``limit`` in
        total, owner by owner in ID order starting above ``last_owner`` and wrapping round, so
        no owner holds every pass. ``resume`` (owner to track ID), when given, is the caller's
        place in each owner's rows: an owner whose read filled its share keeps its last ID, one
        whose read came short is dropped and starts again. The revision is what
        ``fill_track_sizes`` checks."""
        found: list[MissingSize] = []
        if limit <= 0:
            return found
        with self._connection() as conn:
            owners = [
                row[0]
                for row in conn.execute(
                    "SELECT id FROM users u WHERE u.deleting_at IS NULL"
                    " AND EXISTS (SELECT 1 FROM tracks t"
                    " WHERE t.owner_id = u.id AND t.file_size IS NULL) ORDER BY u.id"
                )
            ]
            if resume is not None:
                listed = set(owners)
                for owner in [o for o in resume if o not in listed]:
                    del resume[owner]
            if last_owner is not None:
                owners = [o for o in owners if o > last_owner] + [
                    o for o in owners if o <= last_owner
                ]
            for owner in owners:
                wanted = limit - len(found)
                after_id = None if resume is None else resume.get(owner)
                if after_id is None:
                    rows = conn.execute(
                        "SELECT t.id, t.uuid_id, t.file_path, t.revision FROM tracks t "
                        "WHERE t.owner_id = ? AND t.file_size IS NULL "
                        "AND t.uuid_id NOT IN (SELECT uuid_id FROM edit_journal) "
                        "ORDER BY t.id LIMIT ?",
                        (owner, wanted),
                    ).fetchall()
                else:
                    rows = conn.execute(
                        "SELECT t.id, t.uuid_id, t.file_path, t.revision FROM tracks t "
                        "WHERE t.owner_id = ? AND t.file_size IS NULL AND t.id > ? "
                        "AND t.uuid_id NOT IN (SELECT uuid_id FROM edit_journal) "
                        "ORDER BY t.id LIMIT ?",
                        (owner, after_id, wanted),
                    ).fetchall()
                if resume is not None:
                    if len(rows) == wanted:
                        resume[owner] = rows[-1][0]
                    else:
                        resume.pop(owner, None)
                found.extend(
                    MissingSize(owner, uuid_id, path, revision)
                    for _id, uuid_id, path, revision in rows
                )
                if len(found) >= limit:
                    break
        return found

    def fill_track_sizes(self, rows: list[FoundSize]) -> int:
        """Write the sizes in one short transaction, each only where the track's ``file_path``
        is still the path the file was read at, its revision is still the one read with it (an
        in-place write between the read and this write bumps it, and the size it left, even an
        unknown one, is newer than the one measured) and its size is still unknown, and no
        ``edit_journal`` row names it (an edit that began after the read may swap the file at any
        moment: such a track is left for a later pass). Each written track gets a place of its
        own in the change stream. Returns how many rows were written."""
        if not rows:
            return 0
        written = 0
        # The write lock is taken before the first check, so no edit comes between a check
        # and its write.
        with self._connection(commit=True, immediate=True) as conn:
            for uuid_id, path, revision, size in rows:
                as_measured = conn.execute(
                    "SELECT 1 FROM tracks "
                    "WHERE uuid_id = ? AND file_path = ? AND revision = ? "
                    "AND file_size IS NULL AND NOT EXISTS (SELECT 1 FROM edit_journal "
                    "WHERE edit_journal.uuid_id = tracks.uuid_id "
                    "AND edit_journal.owner_id = tracks.owner_id)",
                    (uuid_id, path, revision),
                ).fetchone()
                if as_measured is not None:
                    self._record_file_facts_in(conn, uuid_id, {"file_size": size})
                    written += 1
        return written

    def tracks_with_known_size(self, *, limit: int, after_id: int) -> list[KnownSize]:
        """The tracks with a recorded size and no ``edit_journal`` row (such a track's path may
        hold another track's file), in ID order after ``after_id``, at most ``limit``."""
        with self._connection() as conn:
            return [
                KnownSize(*row)
                for row in conn.execute(
                    "SELECT t.id, t.owner_id, t.uuid_id, t.file_path, t.revision, t.file_size "
                    "FROM tracks t "
                    "WHERE t.id > ? AND t.file_size IS NOT NULL "
                    "AND t.uuid_id NOT IN (SELECT uuid_id FROM edit_journal) "
                    "ORDER BY t.id LIMIT ?",
                    (after_id, limit),
                ).fetchall()
            ]

    def changed_tracks_still_as_read(self, rows: list[ChangedSize]) -> list[str]:
        """The uuids of the rows whose track's path, revision and recorded size are still the
        ones read and that no ``edit_journal`` row names, in input order.
        Writes nothing: the check hands these tracks to the settle check, whose
        refresh records the size, the revision and the identity in one go."""
        if not rows:
            return []
        with self._connection() as conn:
            return [
                uuid_id
                for uuid_id, path, revision, recorded_size, _size in rows
                if conn.execute(
                    "SELECT 1 FROM tracks WHERE uuid_id = ? AND file_path = ? AND revision = ? "
                    "AND file_size = ? AND NOT EXISTS (SELECT 1 FROM edit_journal "
                    "WHERE edit_journal.uuid_id = tracks.uuid_id "
                    "AND edit_journal.owner_id = tracks.owner_id)",
                    (uuid_id, path, revision, recorded_size),
                ).fetchone()
                is not None
            ]
