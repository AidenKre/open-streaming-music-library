"""The editable track fields as a request model, shared by the single edit, the
batch edit and the edits of a staged upload."""

from pydantic import BaseModel, field_validator

from app.models.edit_fields import EDIT_FIELD_SPECS


class EditableFields(BaseModel):
    """The editable metadata columns with their shared field rules. Present
    fields are changed; an explicit ``null`` clears; a missing field is
    untouched."""

    title: str | None = None
    artist: str | None = None
    album: str | None = None
    album_artist: str | None = None
    year: int | None = None
    date: str | None = None
    genre: str | None = None
    track_number: int | None = None
    disc_number: int | None = None

    @field_validator("year")
    @classmethod
    def _year_in_range(cls, v: int | None) -> int | None:
        if v is not None and not (0 <= v <= 9999):
            raise ValueError("year must be between 0 and 9999")
        return v

    @field_validator("track_number", "disc_number")
    @classmethod
    def _non_negative(cls, v: int | None) -> int | None:
        if v is not None and v < 0:
            raise ValueError("must be non-negative")
        return v

    def edit_fields(self) -> dict:
        """The present subset of editable columns (preserving an explicit
        ``None`` so 'clear' is distinguishable from 'untouched'). Control fields
        of subclasses are not columns, so they are excluded."""
        return {
            spec.key: getattr(self, spec.key)
            for spec in EDIT_FIELD_SPECS
            if spec.key in self.model_fields_set
        }
