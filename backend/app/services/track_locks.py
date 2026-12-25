from app.services.keyed_locks import KeyedLocks

# Longest wait of a tag edit for its turn: the pool slot of an edit that rewrites
# the file, its track's lock, or all the track locks of a batch. Also that of a request for
# the picture inside an uploaded file, for its slot. Below the app's own time limit per
# attempt (10 s); then the answer is server_busy.
TAG_EDIT_WAIT_S = 5.0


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
