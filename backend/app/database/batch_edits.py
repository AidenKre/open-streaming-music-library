"""What the batch edit's save checks and records: its refusals, the check that comes
before any write, the tags a rename gives, and the form of its receipt's result."""

import json
from collections.abc import Collection, Sequence
from sqlite3 import Connection, Row
from typing import Literal, NamedTuple

from app.core.invariant import not_none
from app.database.errors import TrackNotFound, TrackPendingDeletion
from app.database.library_writes import other_artist_named
from app.database.operation_receipts import Replay
from app.database.track_rows import effective_artist, tag_match_key
from app.models.batch_edit import (
    BatchEditedTrack,
    BatchEditResponse,
    RenamedAlbum,
    TrackBatchEditRequest,
)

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


class UnexpectedArtistMerge(Exception):
    """The new name of an artist belongs to another artist, and the request does not
    expect a merge with that one."""

    def __init__(self, artist_id: int, name: str) -> None:
        self.artist_id = artist_id
        self.name = name
        super().__init__("the rename would merge two artists")


class BatchPlanChanged(Exception):
    """The library changed while the batch's files were copied, and the save would now
    give a track other tags than its copy has."""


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


class SavedBatch(NamedTuple):
    tracks: dict[str, SavedTrack]
    """Every changed track by uuid."""

    renamed_albums: list[RenamedAlbum]


def batch_result(saved: SavedBatch) -> str:
    """The receipt's result."""
    return json.dumps(
        {
            "tracks": {
                u: {"revision": track.revision, "copied": track.copied}
                for u, track in saved.tracks.items()
            },
            "renamed_albums": [album.model_dump() for album in saved.renamed_albums],
        }
    )


def saved_batch(replay: Replay) -> SavedBatch:
    """The batch whose receipt was found."""
    stored = json.loads(not_none(replay.result, "the batch edit's result"))
    return SavedBatch(
        {u: SavedTrack(**track) for u, track in stored["tracks"].items()},
        [RenamedAlbum(**album) for album in stored["renamed_albums"]],
    )


def end_batch_edit_job(conn: Connection, request: TrackBatchEditRequest, owner_id: int) -> None:
    """The batch is saved: its receipt takes the place of its background job, if it has one."""
    conn.execute(
        "DELETE FROM batch_edit_jobs WHERE owner_id = ? AND batch_id = ?",
        (owner_id, str(request.batch_id)),
    )


def batch_answer(
    batch_id: str, saved: SavedBatch, unfinished: Collection[str]
) -> BatchEditResponse:
    """``unfinished``: the tracks whose file is still to be written."""
    return BatchEditResponse(
        batch_id=batch_id,
        changed_count=len(saved.tracks),
        renamed_albums=saved.renamed_albums,
        files_pending=len(unfinished),
        tracks=[
            BatchEditedTrack(
                uuid_id=uuid_id,
                revision=track.revision,
                master_written=track.copied and uuid_id not in unfinished,
            )
            for uuid_id, track in sorted(saved.tracks.items())
        ],
    )


def _artist_tags_matching(track: Row, key: str | None) -> list[str]:
    """Which of the track's tags that name an artist have this ``tag_match_key``."""
    return [tag for tag in ("artist", "album_artist") if tag_match_key(track[tag]) == key]


def _target(conn: Connection, request: TrackBatchEditRequest, owner_id: int) -> dict[str, int]:
    """The revision of every track the batch is about, by uuid."""
    if request.new_artist_name is None:
        # The id that was not given is NULL, which matches no track. The + keeps SQLite from
        # reading every track of the owner instead of the album's or artist's.
        return dict(
            conn.execute(
                "SELECT t.uuid_id, t.revision FROM live_tracks l "
                "JOIN tracks t ON t.id = l.id JOIN trackmetadata m ON m.uuid_id = t.uuid_id "
                "WHERE +l.owner_id = ? AND (m.album_id = ? OR m.artist_id = ?)",
                (owner_id, request.album_id, request.artist_id),
            )
        )
    artist = conn.execute(
        "SELECT name FROM artists WHERE id = ? AND owner_id = ?", (request.artist_id, owner_id)
    ).fetchone()
    if artist is None:
        return {}
    key = tag_match_key(artist["name"])
    tracks = conn.execute(
        "SELECT t.uuid_id, t.revision, m.artist, m.album_artist FROM live_tracks l "
        "JOIN tracks t ON t.id = l.id JOIN trackmetadata m ON m.uuid_id = t.uuid_id "
        "WHERE l.owner_id = ?",
        (owner_id,),
    )
    return {t["uuid_id"]: t["revision"] for t in tracks if _artist_tags_matching(t, key)}


def _revisions_outside(conn: Connection, uuids: list[str], owner_id: int) -> dict[str, int]:
    """The revision of each of these listed tracks that are not in the batch's target.
    ``TrackNotFound`` / ``TrackPendingDeletion`` for the first that has none."""
    if not uuids:
        return {}
    stored = {
        row["uuid_id"]: row
        for row in conn.execute(
            "SELECT t.uuid_id, t.revision, l.id AS live FROM tracks t "
            "LEFT JOIN live_tracks l ON l.id = t.id WHERE t.owner_id = ? "
            "AND t.uuid_id IN (SELECT value FROM json_each(?))",
            (owner_id, json.dumps(uuids)),
        )
    }
    for uuid_id in uuids:
        if uuid_id not in stored:
            raise TrackNotFound(uuid_id)
        if stored[uuid_id]["live"] is None:
            raise TrackPendingDeletion(uuid_id)
    return {uuid_id: stored[uuid_id]["revision"] for uuid_id in uuids}


def checked_batch(conn: Connection, request: TrackBatchEditRequest, owner_id: int) -> list[str]:
    """The uuids a batch edit changes, ordered. Writes nothing; raises for a
    batch that cannot be saved whole: ``TrackNotFound`` / ``TrackPendingDeletion``
    for a listed track, ``BatchRevisionConflict``, ``BatchTargetNotFound``,
    ``BatchTargetMismatch``, in this order."""
    listed = request.base_revisions()
    target = _target(conn, request, owner_id)
    others = _revisions_outside(conn, sorted(listed.keys() - target.keys()), owner_id)
    conflicts = [(u, r) for u, r in sorted((target | others).items()) if listed.get(u) != r]
    if conflicts:
        raise BatchRevisionConflict(conflicts)
    if not target:
        raise BatchTargetNotFound("album" if request.album_id is not None else "artist")
    if not listed.keys() <= target.keys():
        raise BatchTargetMismatch()
    return sorted(target)


def rename_fields(
    conn: Connection, request: TrackBatchEditRequest, uuids: Sequence[str], owner_id: int
) -> dict[str, dict]:
    """The fields that rename the batch's artist on each of these tracks, by uuid. When another
    artist has the name, the tracks get it as that artist's tracks spell it, and an album both
    have gets the old name in parentheses. Raises ``UnexpectedArtistMerge`` when the request
    does not expect that artist, and ``AlbumNameInUse``; writes nothing."""
    artist_id, new_name = request.renamed_artist()
    old_name = conn.execute("SELECT name FROM artists WHERE id = ?", (artist_id,)).fetchone()[0]
    other = other_artist_named(conn, new_name, artist_id=artist_id, owner_id=owner_id)
    albums: dict[int, str] = {}
    if other is not None:
        new_name = _name_on_tracks(conn, other["id"]) or other["name"]
        if other["id"] != request.expected_merge_artist_id:
            raise UnexpectedArtistMerge(other["id"], new_name)
        spelled = _name_on_tracks(conn, artist_id) or old_name
        albums = _names_of_shared_albums(conn, artist_id, spelled, other["id"])
    key = tag_match_key(old_name)
    tracks = {
        track["uuid_id"]: track
        for track in conn.execute(
            "SELECT uuid_id, artist, album_artist, album_id FROM trackmetadata "
            "WHERE uuid_id IN (SELECT value FROM json_each(?))",
            (json.dumps(uuids),),
        )
    }
    fields: dict[str, dict] = {}
    for uuid_id in uuids:
        track = tracks[uuid_id]
        fields[uuid_id] = dict.fromkeys(_artist_tags_matching(track, key), new_name)
        if track["album_id"] in albums:
            fields[uuid_id]["album"] = albums[track["album_id"]]
    return fields


def _name_on_tracks(conn: Connection, artist_id: int) -> str | None:
    """The artist's name as the live track of theirs that changed last spells it, which a
    synced device shows; the artist's own row keeps the first spelling it had. None when
    no live track is under the artist."""
    track = conn.execute(
        "SELECT m.artist, m.album_artist FROM trackmetadata m "
        "JOIN live_tracks l ON l.id = m.track_id JOIN tracks t ON t.id = l.id "
        "WHERE m.artist_id = ? ORDER BY t.change_revision DESC LIMIT 1",
        (artist_id,),
    ).fetchone()
    return None if track is None else effective_artist(track["album_artist"], track["artist"])


def _album_name_on_tracks(conn: Connection, album_id: int) -> str | None:
    """The album's name as its live track that was saved last spells it; the album's own
    row keeps the first spelling it had. None when no live track is on the album."""
    track = conn.execute(
        "SELECT m.album FROM trackmetadata m "
        "JOIN live_tracks l ON l.id = m.track_id JOIN tracks t ON t.id = l.id "
        "WHERE m.album_id = ? ORDER BY t.revision DESC LIMIT 1",
        (album_id,),
    ).fetchone()
    return None if track is None else track["album"].strip()


def _names_of_shared_albums(
    conn: Connection, artist_id: int, artist_name: str, other_id: int
) -> dict[int, str]:
    """The new names of the artist's albums whose name the other artist has too, by id."""
    shared = conn.execute(
        "SELECT a.id, a.name FROM albums a JOIN albums b ON b.name_lower = a.name_lower "
        "WHERE a.artist_id = ? AND b.artist_id = ? "
        "AND a.is_single_grouping = 0 AND b.is_single_grouping = 0 ORDER BY a.id",
        (artist_id, other_id),
    ).fetchall()
    names = {
        album["id"]: f"{_album_name_on_tracks(conn, album['id']) or album['name']} ({artist_name})"
        for album in shared
    }
    for name in names.values():
        taken = conn.execute(
            "SELECT 1 FROM albums WHERE name_lower = LOWER(?) AND artist_id IN (?, ?)",
            (name, artist_id, other_id),
        ).fetchone()
        if taken is not None:
            raise AlbumNameInUse(name)
    return names
