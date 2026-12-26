"""The user-editable track tag fields: ``EDIT_FIELD_SPECS``, the table, and
``EditableFields``, its request model.

``GET /app/info`` advertises the table and the client's form renders from it. The
statements of an edit, reading and writing the file's tags, and the tags of an upload
come from it too.

To add a field, add its spec and its typed field here; the import fails when one
of them is missing. These places name each field by hand:

- the ``trackmetadata`` column in ``database/init.sql``, and the statements in
  ``app/database/`` that add a track and read one;
- ``TrackMetaData``;
- the Flutter app's database table and track models.

``tests/test_edit_field_round_trip.py`` sends every field through an edit, a batch and
an upload, and fails for one that the server's places leave out.

Imports nothing of the app, so the database layer, the services and the API
models can all import it without cycles.
"""

from dataclasses import dataclass
from typing import Annotated

from pydantic import AfterValidator, BaseModel, Field, field_validator

# What a track's tags may hold, read from a file or edited: a longer text of a file is
# cut and an edit's refused; a file's number above the limit is unknown and an edit's refused.
TAG_TEXT_MAX_CHARS = 1_000
TAG_NUMBER_MAX = 2_147_483_647


def known_text(value: str | None) -> str | None:
    """``value``, or None when it holds nothing but white space: a blank tag is unknown."""
    return value if value and value.strip() else None


type _TagText = Annotated[str, Field(max_length=TAG_TEXT_MAX_CHARS), AfterValidator(known_text)]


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
    """The file tag name when it differs from the column (``None`` = same)."""

    one_track_only: bool = False
    """Tells the tracks of an album apart, so a batch of more than one track may not
    edit it."""

    @property
    def file_tag(self) -> str:
        """The tag of the file that holds the field."""
        return self.ffmpeg_key or self.key


# In display order — /app/info advertises fields in this order.
EDIT_FIELD_SPECS: tuple[EditFieldSpec, ...] = (
    EditFieldSpec("title", "Title", "text", one_track_only=True),
    EditFieldSpec("artist", "Artist", "text"),
    EditFieldSpec("album", "Album", "text"),
    EditFieldSpec("album_artist", "Album artist", "text"),
    # A file has one tag for both: the date, whose first four digits are the year.
    EditFieldSpec("year", "Year", "year", ffmpeg_key="date"),
    EditFieldSpec("date", "Release date", "text"),
    EditFieldSpec("genre", "Genre", "text"),
    EditFieldSpec("track_number", "Track number", "int", ffmpeg_key="track", one_track_only=True),
    EditFieldSpec("disc_number", "Disc number", "int", ffmpeg_key="disc"),
)


class EditableFields(BaseModel):
    """The editable columns with their field rules, shared by the single edit, the
    batch edit and the edits of a staged upload. Present fields are changed; an
    explicit ``null`` clears; a missing field is untouched."""

    title: _TagText | None = None
    artist: _TagText | None = None
    album: _TagText | None = None
    album_artist: _TagText | None = None
    year: int | None = None
    date: _TagText | None = None
    genre: _TagText | None = None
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
    def _tag_number_in_range(cls, v: int | None) -> int | None:
        if v is not None and not (0 <= v <= TAG_NUMBER_MAX):
            raise ValueError(f"must be between 0 and {TAG_NUMBER_MAX}")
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
