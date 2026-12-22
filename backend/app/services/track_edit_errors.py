"""Typed API errors of the tag edits (``PATCH /tracks/{uuid}`` and
``POST /tracks/batch-edit``). The one home for them."""

from app.core.api_errors import ApiError
from app.services.storage_ledger import InsufficientStorage

EMPTY_EDIT_DETAIL = "Edit would leave the track with no title, artist, album, or album artist"


class TrackEditError(ApiError):
    """An error of a tag edit."""


class TagEditDiskFull(Exception):
    """The disk filled before the edit was saved, and nothing was changed: the
    tags, the file and the journal are as they were. Raised only by the editor,
    from the error that met the full disk."""


def tag_edit_storage_refused(exc: InsufficientStorage) -> TrackEditError:
    return TrackEditError(507, exc.code, exc.message, retryable=True, needed=exc.needed)


def tag_edit_disk_full() -> TrackEditError:
    return TrackEditError(
        507,
        "insufficient_storage",
        "The server's disk is full. The tags were not changed.",
        retryable=True,
    )


def name_in_use() -> TrackEditError:
    return TrackEditError(
        409,
        "name_in_use",
        "Another track in your library already has this file name.",
        retryable=False,
    )


def server_busy() -> TrackEditError:
    return TrackEditError(
        503,
        "server_busy",
        "The server is busy. Nothing was changed.",
        retryable=True,
        headers={"Retry-After": "5"},
        retry_after_s=5,
    )
