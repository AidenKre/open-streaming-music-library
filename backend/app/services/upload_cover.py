"""The picture stored inside an uploaded file that waits for review."""

from pathlib import Path
from typing import NamedTuple

from app.library import Library
from app.services.cover_art_manager import open_cover_art
from app.services.ffmpeg_runner import ToolOptions
from app.services.media_input import demuxer_for
from app.services.metadata import CoverArtTooLarge, extract_cover_art_bytes, tool_options
from app.services.upload_errors import upload_cover_unread
from app.services.uploads import open_review_source
from app.services.work_pool import Slot

# Longest wait for the slot one picture is read in. Below the app's own time limit per
# attempt (10 s); then the answer is server_busy.
UPLOAD_COVER_WAIT_S = 5.0


class UploadCover(NamedTuple):
    data: bytes
    mime: str


def has_no_cover(library: Library, item_uuid: str, uploads_root: Path) -> bool:
    """Whether the check of the caller's own review_ready item found no picture in it;
    False too when that is unknown. An item that ``open_preview`` does not serve is
    the same ``upload_item_not_found``."""
    source, detected = open_review_source(library, item_uuid, uploads_root)
    source.close()
    return detected.get("has_album_art") is False


def read_upload_cover(
    library: Library, item_uuid: str, uploads_root: Path, slot: Slot
) -> UploadCover | None:
    """The picture of the caller's own review_ready item, read under ``slot`` and
    not stored; None when the file has none that an import would keep. An item that
    ``open_preview`` does not serve is the same ``upload_item_not_found``, also when it
    left the review during the read; any other read that failed is the retryable
    ``upload_cover_unread``."""
    source, detected = open_review_source(library, item_uuid, uploads_root)
    with source:
        container = detected.get("container")
        demuxer = demuxer_for(container) if isinstance(container, str) else None
        if demuxer is None:  # never left to ffmpeg to guess
            return None
        try:
            with tool_options(ToolOptions(held=slot)):
                data = extract_cover_art_bytes(Path(source.name), input_format=demuxer)
        except CoverArtTooLarge:
            return None
    if data is None:
        open_review_source(library, item_uuid, uploads_root)[0].close()
        raise upload_cover_unread()
    if not data:
        return None
    try:
        _, kind = open_cover_art(data)
    except ValueError:
        return None
    return UploadCover(data, kind.mime)
