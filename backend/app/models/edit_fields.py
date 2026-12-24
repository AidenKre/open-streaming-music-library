"""The user-editable track tag fields: ``EDIT_FIELD_SPECS``, the table, and
``EditableFields``, its request model.

``GET /app/info`` advertises the table and the client's form renders from it; the
database's edit allowlist, and the file tag names that differ from the column's,
come from it too.

To add a field, add its spec and its typed field here; the import fails when one
of them is missing. Nothing checks the rest, which names each field by hand:

- the ``trackmetadata`` column in ``database/init.sql`` and the statements in
  ``app/database/`` that read and write it;
- ``TrackMetaData``, and reading and writing the file's tags in
  ``services/metadata.py``;
- the tags of a staged upload in ``services/upload_validation.py`` and
  ``services/upload_commit.py``;
- the Flutter app's database table and track models.

Imports nothing of the app, so the database layer, the services and the API
models can all import it without cycles.
"""

from dataclasses import dataclass

from pydantic import BaseModel, field_validator


@dataclass(frozen=True)
class EditFieldSpec:
    key: str
    """DB column name == PATCH body key == /app/info field key."""

    label: str
    """Human-readable label the client form displays."""

    value_type: str
    """Open/extensible set consumed by the client's schema-driven form
    (text/int/year today; e.g. a future ``image`` slots in without refactor)."""

    ffmpeg_key: str | None = None
    """The file tag name when it differs from the column (``None`` = same).
    ``year``/``date`` are special-cased by the tag writer (both target the
    file's single ``date`` tag), not here."""

    @property
    def file_tag(self) -> str:
        """The tag of the file that holds the field."""
        raise NotImplementedError


# In display order — /app/info advertises fields in this order.
EDIT_FIELD_SPECS: tuple[EditFieldSpec, ...] = (
    EditFieldSpec("title", "Title", "text"),
    EditFieldSpec("artist", "Artist", "text"),
    EditFieldSpec("album", "Album", "text"),
    EditFieldSpec("album_artist", "Album Artist", "text"),
    EditFieldSpec("year", "Year", "year"),
    EditFieldSpec("date", "Date", "text"),
    EditFieldSpec("genre", "Genre", "text"),
    EditFieldSpec("track_number", "Track Number", "int", ffmpeg_key="track"),
    EditFieldSpec("disc_number", "Disc Number", "int", ffmpeg_key="disc"),
)


class EditableFields(BaseModel):
    """The editable columns with their field rules, shared by the single edit, the
    batch edit and the edits of a staged upload. Present fields are changed; an
    explicit ``null`` clears; a missing field is untouched."""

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


# A spec without a typed field would be advertised and then refused; a typed field
# without a spec would be accepted and never advertised.
# Reason: An import-time check that the request model mirrors the field table.
assert set(EditableFields.model_fields) == {  # noqa: S101
    spec.key for spec in EDIT_FIELD_SPECS
}, "EditableFields out of sync with EDIT_FIELD_SPECS"
