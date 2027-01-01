"""Tracks whose own file is gone from the library folder: an imported file with the same
audio takes the place of the lost one, when only one lost track has that audio."""

import logging
import os
from collections.abc import Iterable, Iterator, Mapping
from contextlib import contextmanager
from pathlib import Path
from typing import TYPE_CHECKING, NamedTuple

# As a module: it loads the services, this one too, before it has its own names.
from app import library as owner_library
from app.core.invariant import not_none
from app.core.log_text import escape_unprintable
from app.database import DatabaseError
from app.database.core import _fold_path
from app.database.database import Database
from app.database.track_writes import AudioColumns
from app.models.track import Track
from app.services.audio_identity import (
    ExactAudioHash,
    exact_match,
    snapshot_size,
    stat_snapshot,
)
from app.services.folder_tracks import family_number, searchable_hash
from app.services.identity_wakeup import Notifier
from app.services.import_outcome import tell_operator
from app.services.path_sanitize import PathEscapesRoot
from app.services.track_locks import TrackLocks

if TYPE_CHECKING:
    from app.library import Library

logger = logging.getLogger(__name__)


class LostTrack(NamedTuple):
    uuid_id: str
    path: Path


class LostSearch(NamedTuple):
    replaced: LostTrack | None  # the one whose place the imported file takes
    uuids: frozenset[str]  # every lost track with the file's audio


class LossUnknown(Exception):
    """Whether a file is gone for good cannot be told now; the message says why."""


def is_gone(path: Path, root: Path) -> bool:
    """Whether nothing lies at ``path``, inside the library folder ``root``. Raises
    ``LossUnknown`` when that cannot be told now."""
    try:
        os.lstat(path)
    except (FileNotFoundError, NotADirectoryError):
        # On a disk that is not mounted every file seems gone.
        if not os.path.isdir(root):
            raise LossUnknown("the library folder is not there") from None
        return True
    except OSError as e:
        raise LossUnknown("the path of the file cannot be examined") from e
    return False


class LostTracks:
    def __init__(
        self, library: "Library", track_locks: TrackLocks, identity_signal: Notifier | None
    ) -> None:
        self._library = library
        self._track_locks = track_locks
        self._identity_signal = identity_signal

    def find(
        self, destination: Path, incoming: object, folder_tracks: Iterable[dict]
    ) -> LostSearch:
        """The owner's lost tracks with the exact hash ``incoming``, and the one a file imported
        as ``destination`` replaces: the only one, when its path names the file's format. Without
        one, the lost tracks of that name among ``folder_tracks`` that cannot be found by a
        hash are named to the operator. Raises ``LossUnknown`` while the library folder is not
        there, a track's path cannot be examined, or an edit of it is not finished."""
        lost = self._with_audio(incoming)
        uuids = frozenset(track.uuid_id for track in lost)
        # The track keeps its path.
        if len(lost) == 1 and _fold_path(lost[0].path.suffix) == _fold_path(destination.suffix):
            return LostSearch(lost[0], uuids)
        self._tell_unprinted(destination, folder_tracks)
        return LostSearch(None, uuids)

    def _with_audio(self, incoming: object) -> list[LostTrack]:
        if not isinstance(incoming, ExactAudioHash):
            return []
        rows = self._library.track_identities_with_hash(incoming.kind, incoming.digest)
        return [
            LostTrack(row["uuid_id"], Path(row["file_path"]))
            for row in rows
            if exact_match(incoming, searchable_hash(row)) and self._is_lost(row)
        ]

    def _tell_unprinted(self, destination: Path, folder_tracks: Iterable[dict]) -> None:
        for row in folder_tracks:
            path = Path(row["file_path"])
            if (
                searchable_hash(row) is None
                and row["live"]
                and family_number(destination.name, path.name) is not None
                and has_lost_file(self._library, row["uuid_id"], str(path))
            ):
                tell_operator(
                    'The lost file of "%s" of user %s has no stored sound print; '
                    "it is not replaced",
                    escape_unprintable(path.name),
                    self._library.owner_id,
                )

    @contextmanager
    def held(self, lost: LostTrack) -> Iterator[bool]:
        """The track's lock, held for the ``with`` block, and whether the track is still lost:
        a deletion or an edit may have ended while the lock was waited for."""
        with self._track_locks.lock(lost.uuid_id):
            yield any(
                LostTrack(row["uuid_id"], Path(row["file_path"])) == lost and self._is_lost(row)
                for row in self._library.track_identities_in_folder(str(lost.path.parent))
            )

    def _is_lost(self, row: dict) -> bool:
        return bool(row["live"]) and _is_lost(self._library, row["uuid_id"], Path(row["file_path"]))

    def record_new_file(self, track: Track) -> bool:
        """Store the audio properties and the size of the file now at the track's path.
        False when the database did not take them."""
        meta = track.metadata
        try:
            revision = self._library.refresh_same_audio_file(
                track.uuid_id,
                AudioColumns(
                    meta.codec,
                    meta.bitrate_kbps,
                    meta.sample_rate_hz,
                    meta.channels,
                    meta.duration,
                ),
                file_size=snapshot_size(stat_snapshot(track.file_path)),
            )
        except DatabaseError as e:
            logger.warning("a track's new file could not be recorded: %s", type(e).__name__)
            return False
        if revision is not None and self._identity_signal is not None:
            self._identity_signal.notify()
        return revision is not None


def _is_lost(library: "Library", uuid_id: str, path: Path) -> bool:
    """Whether the file of a live track is proven gone. Raises ``LossUnknown``."""
    if not is_gone(path, not_none(library.root, "the library folder")):
        return False
    if library.has_journal_entry_for_uuid(uuid_id):
        raise LossUnknown("an edit of the track is not finished")
    return True


def has_lost_file(library: "Library", uuid_id: str, path: str) -> bool:
    """Whether the file of the track at ``path`` is proven gone from the library folder:
    no upload is a copy of such a track. What cannot be told now counts as there."""
    if library.root is None:
        return False
    try:
        return _is_lost(library, uuid_id, Path(path))
    except LossUnknown:
        return False


def gone_tracks(library: "Library", uuid_ids: Iterable[str]) -> frozenset[str]:
    """The tracks of ``uuid_ids`` whose file is lost (``has_lost_file``)."""
    return gone_among(library, {u: library.get_track_file_path(u) for u in uuid_ids})


def gone_among(library: "Library", paths: Mapping[str, str | None]) -> frozenset[str]:
    """``gone_tracks`` of the keys of ``paths``, each track's file path by its UUID."""
    return frozenset(u for u, path in paths.items() if path and has_lost_file(library, u, path))


def gone_tracks_of(
    database: Database, music_library_dir: Path, owner_id: int, uuid_ids: Iterable[str]
) -> frozenset[str]:
    """``gone_tracks`` for a worker, which has no request's library."""
    try:
        root = owner_library.library_root(music_library_dir, database.get_user(owner_id))
    except (PathEscapesRoot, OSError):
        return frozenset()
    return gone_tracks(owner_library.Library(database, owner_id, root), uuid_ids)
