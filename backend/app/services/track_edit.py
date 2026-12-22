from __future__ import annotations

from enum import StrEnum

from pydantic import ConfigDict, Field

from app.models.edit_fields import EDIT_FIELD_SPECS
from app.models.editable_fields import EditableFields

# (label, valueType) per editable column, in display order — derived from the
# single field-spec table (app/models/edit_fields.py).
EDITABLE_FIELD_META: dict[str, tuple[str, str]] = {
    spec.key: (spec.label, spec.value_type) for spec in EDIT_FIELD_SPECS
}


class WriteMode(StrEnum):
    """Where a metadata edit is persisted: ``db_only`` writes the database
    row; ``db_and_master`` also rewrites the master file's tags. The value is
    part of the request shape."""

    db_only = "db_only"
    db_and_master = "db_and_master"


class TrackPatchRequest(EditableFields):
    """Partial track metadata edit. Only the fields present in the request body
    are changed; an explicit ``null`` clears that field. ``extra='forbid'`` makes
    a non-allowlisted field a 422 (advertised set == accepted set), so the edit
    allowlist is enforced by the schema itself."""

    model_config = ConfigDict(extra="forbid")

    # Required but NULLABLE: a client with an unknown local base (Option A)
    # sends an explicit null, which must reach the DB layer's
    # `base_revision is None -> RevisionConflict` branch and come back as a
    # 409 conflict prompt — NOT a 422, which the client outbox treats as a
    # permanent rejection and silently discards. A *missing* field is still a
    # 422 (malformed request, not an unknown base).
    base_revision: int | None = Field(...)
    write_mode: WriteMode = WriteMode.db_only


# The request model's typed fields must exactly mirror the field-spec table:
# a spec without a model field would be advertised by /app/info but 422 on
# PATCH (extra='forbid'), and a model field without a spec would be accepted
# but never advertised. Fail at import, not at request time.
_CONTROL_FIELDS = {"base_revision", "write_mode"}
# Reason: An import-time check that the request model mirrors the field table.
assert set(TrackPatchRequest.model_fields) - _CONTROL_FIELDS == {  # noqa: S101
    spec.key for spec in EDIT_FIELD_SPECS
}, "TrackPatchRequest fields out of sync with EDIT_FIELD_SPECS"
