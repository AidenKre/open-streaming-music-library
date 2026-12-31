"""Batch edit DTOs: one metadata edit applied to every track of one album or one
artist, saved all or nothing (``POST /tracks/batch-edit``), and where it stands
(``GET /tracks/batch-edit/{batch_id}``)."""

import unicodedata
from typing import Any, Literal, Self
from uuid import UUID

from pydantic import BaseModel, ConfigDict, Field, field_validator, model_validator

from app.core.sqlite_limits import SQLITE_INTEGER_MAX
from app.models.edit_fields import EDIT_FIELD_SPECS, TAG_TEXT_MAX_CHARS, EditableFields
from app.models.write_mode import WriteMode

# Room for every track of a very large artist. The one save of a batch takes about 0.1 ms
# a track and holds back every other write for that long: some 5 s for this many, after
# which a waiting write is refused as busy. So no larger.
BATCH_EDIT_MAX_TRACKS = 50_000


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

    Exactly one of ``album_id`` and ``artist_id`` is given, no track is listed
    twice, and a field that is ``one_track_only`` is edited on one track; anything
    else is a 422.

    ``new_artist_name`` renames the artist ``artist_id`` instead of setting a
    field: the target is then every live track with the old name as its Artist or
    its Album artist, whichever artist the track is under. It stands alone.
    ``expected_merge_artist_id`` goes with it: the artist the person agreed to merge
    with, or null when they expect that no other artist has the name.

    ``batch_id`` is made by the client and names this one batch: it is the
    operation uuid of its receipt."""

    model_config = ConfigDict(extra="forbid")

    batch_id: UUID
    album_id: int | None = Field(default=None, ge=1, le=SQLITE_INTEGER_MAX)
    artist_id: int | None = Field(default=None, ge=1, le=SQLITE_INTEGER_MAX)
    new_artist_name: str | None = None
    expected_merge_artist_id: int | None = Field(default=None, ge=1, le=SQLITE_INTEGER_MAX)
    tracks: list[BatchEditTrack] = Field(min_length=1, max_length=BATCH_EDIT_MAX_TRACKS)
    write_mode: WriteMode = WriteMode.db_only

    @field_validator("new_artist_name")
    @classmethod
    def _as_saved(cls, v: str | None) -> str | None:
        """The name as an artist's name is saved: NFC, surrounding white space gone."""
        if v is None:
            return None
        name = unicodedata.normalize("NFC", v).strip()
        if not name:
            raise ValueError("an artist's name cannot be blank")
        if len(name) > TAG_TEXT_MAX_CHARS:
            raise ValueError(f"an artist's name has at most {TAG_TEXT_MAX_CHARS} characters")
        return name

    @model_validator(mode="after")
    def _valid_batch(self) -> Self:
        if (self.album_id is None) == (self.artist_id is None):
            raise ValueError("give exactly one of album_id and artist_id")
        if len({t.uuid_id for t in self.tracks}) != len(self.tracks):
            raise ValueError("a track is listed twice")
        if self.new_artist_name is not None and (self.artist_id is None or self.edit_fields()):
            raise ValueError("new_artist_name needs artist_id and no other edit")
        if self.expected_merge_artist_id is not None and self.new_artist_name is None:
            raise ValueError("expected_merge_artist_id needs new_artist_name")
        if len(self.tracks) > 1:
            edited = self.edit_fields()
            refused = [s.label for s in EDIT_FIELD_SPECS if s.one_track_only and s.key in edited]
            if refused:
                raise ValueError(f"{' and '.join(refused)} can be edited on one track only")
        return self

    def base_revisions(self) -> dict[str, int | None]:
        """The revision each listed track is edited at, by uuid."""
        return {str(track.uuid_id): track.base_revision for track in self.tracks}

    def renamed_artist(self) -> tuple[int, str]:
        """The id and the new name of the artist a rename is about."""
        if self.artist_id is None or self.new_artist_name is None:
            raise ValueError("the batch renames no artist")
        return self.artist_id, self.new_artist_name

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


class RenamedAlbum(BaseModel):
    """An album that kept its id and got another name."""

    album_id: int
    old_name: str
    new_name: str


class BatchEditResponse(BaseModel):
    batch_id: str
    changed_count: int
    renamed_albums: list[RenamedAlbum]
    # Every changed track with its new revision, ordered by uuid.
    tracks: list[BatchEditedTrack]


class BatchEditAccepted(BaseModel):
    """The batch runs in the background: ask for it by its id."""

    batch_id: str


class BatchEditStatus(BaseModel):
    """Where a batch stands that was not refused (``BatchEditRefused``). ``saved`` comes
    with the result."""

    batch_id: str
    status: Literal["waiting", "running", "saved"]
    track_count: int
    # The tracks that need nothing more before the save.
    tracks_prepared: int
    # The saved tracks whose file is still to be written; null before the save.
    files_pending: int | None
    result: BatchEditResponse | None


class BatchEditRefused(BaseModel):
    """A batch that was refused in the background, with the HTTP error the request that
    sent it would have been answered with."""

    batch_id: str
    status: Literal["refused"]
    status_code: int
    detail: Any
