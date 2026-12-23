"""Batch edit DTOs: one metadata edit applied to every track of one album or one
artist, saved all or nothing (``POST /tracks/batch-edit``)."""

from typing import Self
from uuid import UUID

from pydantic import BaseModel, ConfigDict, Field, model_validator

from app.core.sqlite_limits import SQLITE_INTEGER_MAX
from app.models.edit_fields import EditableFields
from app.models.write_mode import WriteMode


class BatchEditTrack(BaseModel):
    """One track as the client last saw it."""

    model_config = ConfigDict(extra="forbid")

    uuid_id: UUID
    # Required but nullable, as in the single edit: an unknown local base is a
    # revision conflict, not a 422.
    base_revision: int | None = Field(...)


class TrackBatchEditRequest(EditableFields):
    """The edit (the editable fields and the write mode, as in the single edit),
    its target and the client's view of the target's tracks.

    Exactly one of ``album_id`` and ``artist_id`` is given, and no track is
    listed twice; anything else is a 422.

    ``batch_id`` is made by the client and names this one batch: it is the
    operation uuid of its receipt."""

    model_config = ConfigDict(extra="forbid")

    batch_id: UUID
    album_id: int | None = Field(default=None, ge=1, le=SQLITE_INTEGER_MAX)
    artist_id: int | None = Field(default=None, ge=1, le=SQLITE_INTEGER_MAX)
    tracks: list[BatchEditTrack] = Field(min_length=1)
    write_mode: WriteMode = WriteMode.db_only

    @model_validator(mode="after")
    def _valid_batch(self) -> Self:
        if (self.album_id is None) == (self.artist_id is None):
            raise ValueError("give exactly one of album_id and artist_id")
        if len({t.uuid_id for t in self.tracks}) != len(self.tracks):
            raise ValueError("a track is listed twice")
        return self

    def receipt_model(self) -> BaseModel:
        """The hashed request: every target id, base revision, edited field and the
        write mode, the same for any order of ``tracks``."""
        return self.model_copy(update={"tracks": sorted(self.tracks, key=lambda t: str(t.uuid_id))})


class BatchEditedTrack(BaseModel):
    uuid_id: str
    revision: int
    # Whether the track's file holds the edit and nothing of the write is left to do.
    # False for a database-only edit, a WAV, a missing file, a file still to be swapped
    # in, and a moved file whose old one is still to be deleted.
    master_written: bool


class BatchEditResponse(BaseModel):
    batch_id: str
    # Every changed track with its new revision, ordered by uuid.
    tracks: list[BatchEditedTrack]
