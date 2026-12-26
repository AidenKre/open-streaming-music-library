"""What an edit that writes files plans for one track, before it copies anything."""

from dataclasses import dataclass
from pathlib import Path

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
