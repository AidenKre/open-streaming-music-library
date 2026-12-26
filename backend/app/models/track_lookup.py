from uuid import UUID

from pydantic import BaseModel, Field

from .client_track import ClientTrack

TRACK_LOOKUP_MAX = 50


class TrackLookupRequest(BaseModel):
    uuid_ids: list[UUID] = Field(min_length=1, max_length=TRACK_LOOKUP_MAX)


class TrackLookupResponse(BaseModel):
    tracks: list[ClientTrack]
