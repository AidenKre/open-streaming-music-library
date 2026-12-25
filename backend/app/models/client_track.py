from __future__ import annotations

from pydantic import BaseModel

from .track import Track
from .track_meta_data import TrackMetaData


class ClientTrack(BaseModel):
    uuid_id: str
    metadata: TrackMetaData
    created_at: int
    last_updated: int
    # Monotonic per-track revision — the conflict-detection base for edits
    # (Option A). Always a concrete int; the hydrated Track carries it, so it
    # lights up wherever ClientTrack is built.
    revision: int
    # The master file's size in bytes; None = unknown, never 0.
    master_size: int | None
    # The master file's bit depth; None = a lossy file, or not analysed yet.
    bits_per_sample: int | None
    # Counts the master files the track has had. A stream address that names it is
    # refused once the track has another file.
    file_version: int

    @classmethod
    def from_track(cls, track: Track) -> ClientTrack:
        return cls(
            uuid_id=track.uuid_id,
            metadata=track.metadata,
            created_at=track.created_at,
            last_updated=track.last_updated,
            revision=track.revision,
            master_size=track.master_size,
            bits_per_sample=track.bits_per_sample,
            file_version=track.file_version,
        )
