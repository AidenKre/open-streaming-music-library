"""The picture stored inside an uploaded file that waits for review."""

from pathlib import Path
from typing import TYPE_CHECKING, NamedTuple

from app.services.work_pool import Slot

if TYPE_CHECKING:
    from app.library import Library


class UploadCover(NamedTuple):
    data: bytes
    mime: str


def read_upload_cover(
    library: "Library", item_uuid: str, uploads_root: Path, slot: Slot
) -> UploadCover | None:
    """The picture of the caller's own review_ready item, read under ``slot`` and
    not stored; None when the file has none that an import would keep. An item that
    ``open_preview`` does not serve is the same ``upload_item_not_found``."""
    raise NotImplementedError
