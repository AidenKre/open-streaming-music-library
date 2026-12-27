from typing import Literal, Self

from pydantic import BaseModel, ConfigDict, Field, model_validator

from .album import Album
from .artist import Artist
from .change_stream import ChangeStreamAnswer
from .client_track import ClientTrack


class GetTracksResponse(BaseModel):
    data: list[ClientTrack]
    nextCursor: str | None = None


class ChangeEntry(BaseModel):
    """One ordered entry in the revision-based change stream. ``track`` is set
    for upserts and ``None`` for deletes; ``uuid_id`` identifies the row in
    both cases.

    ``revision`` is the entry's place in the stream. ``track.revision`` is the
    track's own version, the base an edit names; it is lower when only the
    size or the bit depth of the track's file was recorded since."""

    type: Literal["upsert", "delete"]
    revision: int
    uuid_id: str
    track: ClientTrack | None = None

    @model_validator(mode="after")
    def validate_track_payload(self) -> Self:
        if self.type == "upsert" and self.track is None:
            raise ValueError("upsert change entries must include track")
        if self.type == "delete" and self.track is not None:
            raise ValueError("delete change entries must not include track")
        return self


class GetChangesResponse(ChangeStreamAnswer):
    changes: list[ChangeEntry]
    # Stream revision to request next when the raw page filled and the client should
    # probe again; ``None`` once the client has caught up.
    nextCursor: int | None = None
    # Highest stream revision of the owner at query time — informational. The client should
    # persist the last *applied* entry's revision, not this.
    latestRevision: int


class GetArtistsResponse(BaseModel):
    data: list[Artist]
    nextCursor: str | None = None


class GetAlbumsResponse(BaseModel):
    data: list[Album]
    nextCursor: str | None = None


class GetSearchResponse(BaseModel):
    tracks: list[ClientTrack] = []
    artists: list[Artist] = []
    albums: list[Album] = []


class WarmRequest(BaseModel):
    session_id: str | None = None
    current_index: int = Field(ge=0)
    quality: str
    track_uuids: list[str]
    # How many uuids (from current_index) to warm. Defaults to the server's
    # prefetch_lookahead window (the queue look-ahead use case). The
    # download-driven path passes the full batch length so every queued
    # download is warmed, not just the first look-ahead window.
    count: int | None = Field(default=None, ge=1)


class WarmResponse(BaseModel):
    accepted: bool
    # Only background encodes that were actually scheduled. Cache hits and
    # ORIGINAL_QUALITY pass-throughs count toward [prefetch_skipped], not
    # this field.
    prefetch_queued: int
    prefetch_skipped: int = 0


class FieldDescriptor(BaseModel):
    """One editable field advertised by ``/app/info``. ``valueType`` is an
    intentionally open string set (text/int/year/enum/bool now, ``image`` later
    for cover art) so a new type doesn't force a client refactor."""

    key: str
    label: str
    valueType: str
    editable: bool = True


class EntityInfo(BaseModel):
    fields: list[FieldDescriptor] = []
    # Non-mutation operations (e.g. master-type conversion).
    actions: list[str] = []


class ConversionTargetInfo(BaseModel):
    """One codec this server can actually encode to (ffmpeg-probed at
    startup). ``is_lossless`` lets the client derive a *per-track* allowed
    target list itself (filtering out the lossless-same-codec no-op) without
    a second, per-track endpoint -- the doc's "stays OUT of the cached
    bootstrap blob" requirement is met by computing that filtered list live,
    client-side, from this global list + the track's own source codec."""

    codec: str
    is_lossless: bool


class ConversionCapabilities(BaseModel):
    targets: list[ConversionTargetInfo]
    # Reuses the existing streaming-quality presets (320/256/192/128) --
    # see transcoder.QUALITY_BITRATES_KBPS. Lossless targets ignore this.
    bitrate_presets: list[int]


class ServerInfo(BaseModel):
    instance_id: str


class HistoryCapabilities(BaseModel):
    version: Literal[1] = 1


class AuthCapabilities(BaseModel):
    version: Literal[1] = 1
    signup_enabled: bool


class UploadLimitsInfo(BaseModel):
    """Effective upload limits: the one type ``effective_upload_limits``
    returns, checked by the server and advertised by ``/app/info``."""

    model_config = ConfigDict(extra="forbid")

    max_files_per_batch: int
    max_file_bytes: int | None
    max_batch_bytes: int
    max_archive_entries: int
    max_compression_ratio: int
    receives_per_device: int


class UploadsCapabilities(BaseModel):
    version: int = 1
    limits: UploadLimitsInfo
    # Sorted, lower case, without the leading dot.
    audio_extensions: list[str]


class LibraryToolsCapabilities(BaseModel):
    version: int = 1
    server_delete: bool
    duplicate_review: bool = False


class LastfmCapability(BaseModel):
    available: bool


class IntegrationsCapabilities(BaseModel):
    version: int = 1
    lastfm: LastfmCapability


class AppInfoResponse(BaseModel):
    """App-level bootstrap blob. The home for app-global facts so new ones
    extend it (e.g. the ``conversion`` block) rather than add endpoints.
    Per-entity *live* data stays out of it; this is cached client-side."""

    entities: dict[str, EntityInfo]
    conversion: ConversionCapabilities
    server: ServerInfo
    history: HistoryCapabilities
    auth: AuthCapabilities
    uploads: UploadsCapabilities
    library_tools: LibraryToolsCapabilities
    integrations: IntegrationsCapabilities


class JobResponse(BaseModel):
    """Current state of one async job. Only ``type="conversion"`` exists
    today; the shape is forward-looking per the doc's generic-/jobs design."""

    job_id: int
    type: Literal["conversion"] = "conversion"
    uuid_id: str
    target_codec: str
    target_container: str
    target_bitrate: int | None = None
    status: Literal["queued", "running", "done", "failed", "cancelled"]
    error_text: str | None = None
    retryable: bool | None = None
    created_at: int
    updated_at: int


class GetJobsResponse(BaseModel):
    data: list[JobResponse]
    # The last job id consumed when the page filled exactly `limit` (more may
    # exist); None once the client has caught up. Mirrors GetChangesResponse's
    # int-cursor convention.
    nextCursor: int | None = None


class DeleteJobResponse(BaseModel):
    # False for both "already terminal" and "unknown job_id": DELETE is
    # idempotent, so neither case is an error.
    cancelled: bool


class PatchTrackResponse(BaseModel):
    uuid_id: str
    revision: int
    # Whether the master file's tags were rewritten. False for a db_only edit,
    # for the db_and_master degradations (WAV / missing master), so the client
    # can tell the user the file on disk was left untouched, and while
    # master_pending is true.
    master_written: bool = False
    # Whether the file is still to be rewritten: the edit is saved, but the new
    # file could not be put in place yet.
    master_pending: bool = False


class QualitySettingResponse(BaseModel):
    quality: str


class SetQualityRequest(BaseModel):
    quality: str


class SetQualityResponse(BaseModel):
    quality: str
    warming: bool
