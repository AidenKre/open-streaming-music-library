from __future__ import annotations

from enum import StrEnum

from pydantic import ConfigDict, Field

from app.models.edit_fields import EditableFields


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
