"""What the batch edit's save checks and records: its refusals, the check that comes
before any write, and the form of its receipt's result."""

import json
from sqlite3 import Connection
from typing import Literal, NamedTuple

from app.core.invariant import not_none
from app.database.errors import TrackNotFound, TrackPendingDeletion
from app.database.operation_receipts import Replay
from app.models.batch_edit import TrackBatchEditRequest

# The kind of a batch edit's operation receipt.
BATCH_EDIT_KIND = "track_batch_edit"


class BatchRevisionConflict(Exception):
    """Tracks of a batch edit whose base revision is not the stored one, as
    ``(uuid_id, current_revision)`` ordered by uuid. A track of the target that
    the batch does not list counts: its base is unknown."""

    def __init__(self, conflicts: list[tuple[str, int]]) -> None:
        self.conflicts = conflicts
        super().__init__(f"revision conflict on {len(conflicts)} tracks")


class BatchTargetNotFound(Exception):
    """The owner has no live track under the batch edit's album or artist."""

    def __init__(self, entity: Literal["album", "artist"]) -> None:
        self.entity = entity
        super().__init__(f"{entity} not found")


class BatchTargetMismatch(Exception):
    """A batch edit lists a track that is not under its album or artist."""


class AlbumNameInUse(Exception):
    """A merge would give an album the name ``name``, which another album has."""

    def __init__(self, name: str) -> None:
        self.name = name
        super().__init__("album name in use")


class PreparedCopy(NamedTuple):
    """A track's file with the edit's tags, made before the save."""

    path: str
    """The track's file path from the save on."""

    file_size: int | None

    staged: str | None
    """Where the copy waits to be swapped in at ``path`` after the save; None when it
    is at ``path`` already."""


class SavedTrack(NamedTuple):
    """One track of a saved batch edit."""

    revision: int
    copied: bool
    """Whether the save had a ``PreparedCopy`` of the track."""

    journal_id: int | None = None
    """The ``edit_journal`` row of a swap still to be made; not in the receipt."""


def batch_result(saved: dict[str, SavedTrack]) -> str:
    """The receipt's result, by uuid."""
    return json.dumps(
        {u: {"revision": track.revision, "copied": track.copied} for u, track in saved.items()}
    )


def saved_batch(replay: Replay) -> dict[str, SavedTrack]:
    """The tracks of the batch whose receipt was found."""
    stored = json.loads(not_none(replay.result, "the batch edit's result"))
    return {u: SavedTrack(**track) for u, track in stored.items()}


def checked_batch(conn: Connection, request: TrackBatchEditRequest, owner_id: int) -> list[str]:
    """The uuids a batch edit changes, ordered. Writes nothing; raises for a
    batch that cannot be saved whole: ``TrackNotFound`` / ``TrackPendingDeletion``
    for a listed track, ``BatchRevisionConflict``, ``BatchTargetNotFound``,
    ``BatchTargetMismatch``, in this order."""
    if request.new_artist_name is not None:
        raise NotImplementedError
    listed = {str(t.uuid_id): t.base_revision for t in request.tracks}
    stored = {}
    for uuid_id in sorted(listed):
        row = conn.execute(
            "SELECT t.revision, l.id AS live FROM tracks t "
            "LEFT JOIN live_tracks l ON l.id = t.id WHERE t.uuid_id = ? AND t.owner_id = ?",
            (uuid_id, owner_id),
        ).fetchone()
        if row is None:
            raise TrackNotFound(uuid_id)
        if row["live"] is None:
            raise TrackPendingDeletion(uuid_id)
        stored[uuid_id] = row["revision"]
    # The id that was not given is NULL, which matches no track.
    target = dict(
        conn.execute(
            "SELECT t.uuid_id, t.revision FROM live_tracks l "
            "JOIN tracks t ON t.id = l.id JOIN trackmetadata m ON m.uuid_id = t.uuid_id "
            "WHERE l.owner_id = ? AND (m.album_id = ? OR m.artist_id = ?)",
            (owner_id, request.album_id, request.artist_id),
        )
    )
    conflicts = [(u, r) for u, r in sorted((target | stored).items()) if listed.get(u) != r]
    if conflicts:
        raise BatchRevisionConflict(conflicts)
    if not target:
        raise BatchTargetNotFound("album" if request.album_id is not None else "artist")
    if not listed.keys() <= target.keys():
        raise BatchTargetMismatch()
    return sorted(target)
