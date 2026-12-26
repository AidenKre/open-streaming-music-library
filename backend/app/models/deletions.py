"""Deletion API DTOs. The one home for deletion request/response models."""

from typing import Literal, Self
from uuid import UUID

from pydantic import BaseModel, ConfigDict, Field, StrictInt, model_validator

from app.core.deletion_states import ItemDetailCode, ItemErrorCode
from app.core.sqlite_limits import SQLITE_INTEGER_MAX

JobStatus = Literal["pending", "running", "succeeded", "partial", "failed"]


def _require_unique_targets(targets: list["DeletionTarget"]) -> None:
    uuids = [target.uuid_id for target in targets]
    if len(set(uuids)) != len(uuids):
        raise ValueError("uuid_id values must be unique")


class DeletionTarget(BaseModel):
    model_config = ConfigDict(extra="forbid")

    uuid_id: UUID
    base_revision: StrictInt = Field(ge=0, le=SQLITE_INTEGER_MAX)


class DeletionPreviewRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    targets: list[DeletionTarget] = Field(min_length=1, max_length=100)

    @model_validator(mode="after")
    def _unique_targets(self) -> Self:
        _require_unique_targets(self.targets)
        return self


class DeletionPreviewTarget(BaseModel):
    uuid_id: str
    base_revision: int
    revision: int | None
    title: str | None
    artist: str | None
    album: str | None
    master_exists: bool | None
    master_size: int | None
    unknown: bool
    already_deleted: bool
    missing_master: bool
    conflict: bool
    busy: bool
    # why `master_exists` is null when the cause is known: the system refused a look at the
    # file or a folder on its way (`permission_refused`); null otherwise
    master_error: Literal["permission_refused"] | None = None


class DeletionPreviewResponse(BaseModel):
    targets: list[DeletionPreviewTarget]


class DeletionReceiptRequest(BaseModel):
    """The request body the operation receipt hashes for a deletion job."""

    targets: list[DeletionTarget]
    confirmed_count: int
    must_remain: UUID | None


class DeletionJobRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    operation_uuid: UUID
    targets: list[DeletionTarget] = Field(min_length=1, max_length=100)
    confirmed_count: StrictInt
    must_remain: UUID | None = None

    @model_validator(mode="after")
    def _valid_job(self) -> Self:
        _require_unique_targets(self.targets)
        if self.confirmed_count != len(self.targets):
            raise ValueError("confirmed_count must equal the number of targets")
        if any(target.uuid_id == self.must_remain for target in self.targets):
            raise ValueError("must_remain must not be one of the targets")
        return self

    def receipt_model(self) -> DeletionReceiptRequest:
        """The hashed request, order-normalised. The receipt key is
        owner + operation uuid, so the hashed body carries every target."""
        return DeletionReceiptRequest(
            targets=sorted(self.targets, key=lambda t: (str(t.uuid_id), t.base_revision)),
            confirmed_count=self.confirmed_count,
            must_remain=self.must_remain,
        )


class DeletionJobItemOut(BaseModel):
    uuid_id: str
    base_revision: int
    status: Literal[
        "pending", "running", "deleted", "already_deleted", "conflict", "busy", "failed"
    ]
    error: ItemErrorCode | None
    tombstone_revision: int | None
    details: list[ItemDetailCode]
    title: str | None = None
    artist: str | None = None
    album: str | None = None


class DeletionJobOut(BaseModel):
    operation_uuid: str
    created_at: int
    status: JobStatus
    item_count: int
    items: list[DeletionJobItemOut]


class DeletionJobSummaryOut(BaseModel):
    operation_uuid: str
    created_at: int
    status: JobStatus
    item_count: int
    state_counts: dict[str, int]


class DeletionJobPage(BaseModel):
    jobs: list[DeletionJobSummaryOut]
    next_after: str | None
