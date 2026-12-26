"""What an edit that writes files plans before it copies anything: for one track,
and for a batch."""

from dataclasses import dataclass
from pathlib import Path

from app.database.batch_edits import BatchPlanChanged
from app.library import Library
from app.models.batch_edit import TrackBatchEditRequest
from app.models.track import Track
from app.models.track_meta_data import TrackMetaData
from app.services.import_outcome import FileSignature
from app.services.metadata import build_ffmpeg_tags


@dataclass(frozen=True)
class PlannedCopy:
    """The new file an edit makes of a track's master."""

    uuid_id: str
    title: str | None  # before the edit
    source: Path
    dest: Path  # ``source`` itself when the edit keeps the path
    tags: dict[str, str | None]
    unedited_tags: frozenset[str]
    original_signature: FileSignature  # of the file the copy is made of

    @property
    def moves(self) -> bool:
        return self.dest != self.source


def tags_of_edit(
    merged: TrackMetaData, fields: dict
) -> tuple[dict[str, str | None], frozenset[str]]:
    """The tags of every edited field (None clears it) and of every field the library
    holds, and which of them were not edited. An untouched empty field may be "never
    read": it is left out, so the file's tag stays."""
    edited = build_ffmpeg_tags(fields)
    held = build_ffmpeg_tags(merged.model_dump(exclude_none=True))
    return held | edited, frozenset(held.keys() - edited.keys())


@dataclass(frozen=True)
class BatchPlan:
    """A batch edit that writes files, as it was found before the first look at one."""

    library: Library
    request: TrackBatchEditRequest
    edits: dict[str, dict]
    """The fields of each track, by uuid."""

    base_revisions: dict[str, int | None]

    def refuse_if_changed(self) -> None:
        """Raise what the save would when the batch is no longer the one that was planned."""
        if self.library.plan_batch_edit(self.request) != self.edits:
            raise BatchPlanChanged()

    def unchanged_track(self, uuid_id: str) -> Track:
        """The track, still as the request lists it. Refuses the batch when it is not: its
        file may be another one, elsewhere, or in quarantine, where it would pass for a
        missing one."""
        track = self.library.get_track_by_uuid(uuid_id)
        if (
            track is None
            or track.revision != self.base_revisions[uuid_id]
            or self.library.is_pending_deletion(uuid_id)
        ):
            self.refuse_if_changed()
            raise BatchPlanChanged()
        return track
