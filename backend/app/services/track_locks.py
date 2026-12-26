from app.services.keyed_locks import KeyedLocks

# Longest wait of a tag edit for its turn: the pool slot of an edit that rewrites
# the file, its track's lock, or all the track locks of a batch; then the answer is
# server_busy. An edit can wait for the slot and then for the lock, and rewrites the file
# after that: the app gives the answer of an edit 30 s.
TAG_EDIT_WAIT_S = 5.0

# Longest wait of a request for a track's file for the edit or conversion that is
# saved and is about to put its new file into place.
FILE_SWAP_WAIT_S = 2.0

# A swap that ends this close to that wait counts as late: a request can see the
# save, and begin its wait, before the save has returned to its writer.
FILE_SWAP_MARGIN_S = 0.5


class TrackLocks(KeyedLocks[str]):
    """Per-uuid mutual exclusion for track mutations.

    ``Database.apply_track_metadata_edit`` opens its revision-check-then-write
    transaction with ``BEGIN IMMEDIATE``, so the in-transaction 409 check is
    itself authoritative against another concurrent *database* write for the
    same uuid, independent of this lock. This lock exists to serialize the
    **non-transactional** work around an edit — the master-file staging/move —
    and the conversion worker must share this *same instance* so a long
    FS operation excludes a racing PATCH. Entries are created lazily and never
    deleted (see ``KeyedLocks``), so two callers for the same uuid always get
    the identical lock object.
    """
