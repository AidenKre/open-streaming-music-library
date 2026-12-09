from typing import Optional

from pydantic import BaseModel


class Album(BaseModel):
    id: int
    name: str | None = None
    artist: str | None = None
    artist_id: int
    year: int | None = None
    is_single_grouping: bool = False
