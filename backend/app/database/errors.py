"""The database layer's own errors and its three names for sqlite3's.

A leaf module: the core and the parts import it, and it imports no database module.
"""

import sqlite3


class CoverArtGone(Exception):
    """A track insert referenced a cover_art_id whose row was released after the
    id was handed out; the caller must re-register the art and retry."""


class OwnerMismatch(Exception):
    """A track's artist or album row belongs to a different owner than the track.

    Raised by the post-upsert consistency check; it means an owner predicate was
    missed somewhere, never a normal condition.
    """


DatabaseError = sqlite3.Error


DatabaseRefused = sqlite3.OperationalError


DatabaseConstraintError = sqlite3.IntegrityError


class TrackNotFound(Exception):
    """Raised when a metadata edit targets a uuid that no longer exists."""


class TrackPendingDeletion(Exception):
    """A mutator met the pending-deletion marker (a ``deletion_journal`` row)
    under the track lock. Retryable: a rolled-back deletion leaves a healthy
    track."""

    def __init__(self, uuid_id: str) -> None:
        self.uuid_id = uuid_id
        super().__init__(f"track {uuid_id} is pending deletion")


class TrackAlreadyDeleted(Exception):
    """``_delete_track_in`` met the owner's own tombstone for the uuid: the
    track is already deleted, and its tombstone revision is not bumped again."""

    def __init__(self, uuid_id: str, revision: int) -> None:
        self.uuid_id = uuid_id
        self.revision = revision
        super().__init__(f"track {uuid_id} is already deleted (revision {revision})")
