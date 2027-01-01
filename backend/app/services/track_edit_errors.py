"""API errors of the tag edits (``PATCH /tracks/{uuid}`` and
``POST /tracks/batch-edit``). The one home for them; ``/jobs`` shares those of a
missing track and of a stale revision. An error about the file of a track reads the
same for an edit of that track and for a batch.

The typed ones are a ``TrackEditError``. The others carry no ``message`` or
``retryable``, so they are the HTTP error itself."""

from collections.abc import Iterable

from fastapi import HTTPException

from app.core.api_errors import ApiError
from app.services.storage_ledger import InsufficientStorage


class TrackEditError(ApiError):
    """An error of a tag edit."""


class TagEditDiskFull(Exception):
    """The disk filled before the edit was saved, and nothing was changed: the
    tags, the file and the journal are as they were. Raised only by the editor,
    from the error that met the full disk."""


class MasterFileRefused(Exception):
    """The track's file could not be examined: permission refused; nothing was written."""


class NewFolderRefused(Exception):
    """The track's file could not be placed in its folder: permission refused; nothing
    was changed."""


def tag_edit_storage_refused(exc: InsufficientStorage) -> TrackEditError:
    return TrackEditError(
        507, exc.code, f"{exc.message} Nothing was changed.", retryable=True, needed=exc.needed
    )


def tag_edit_disk_full() -> TrackEditError:
    return TrackEditError(
        507,
        "insufficient_storage",
        "The server's disk is full. Nothing was changed.",
        retryable=True,
    )


def _named(title: str | None) -> str:
    return f'"{title}"' if title else "a track"


# The way round a clash of file names: an edit that leaves the files alone.
_WITHOUT_THE_FILE = 'To save it anyway, turn off "Update master file on server".'


def name_in_use(uuid_id: str, title: str | None) -> TrackEditError:
    return TrackEditError(
        409,
        "name_in_use",
        f"This edit would move the file of {_named(title)} to a folder that already has a file "
        f"with that name. Nothing was changed. {_WITHOUT_THE_FILE}",
        retryable=False,
        uuid_id=uuid_id,
    )


def new_path_occupied(uuid_id: str, title: str | None) -> TrackEditError:
    """The code of ``name_in_use``: to a client the new name is taken either way."""
    return TrackEditError(
        409,
        "name_in_use",
        f"A file is already where the file of {_named(title)} would go. Nothing was changed. "
        f"{_WITHOUT_THE_FILE}",
        retryable=False,
        uuid_id=uuid_id,
    )


def file_unreadable(uuid_id: str, title: str | None) -> TrackEditError:
    return TrackEditError(
        500,
        "track_file_unreadable",
        f"The server doesn't have permission to read the file of {_named(title)}. "
        "The server's admin needs to fix it. Nothing was changed.",
        retryable=False,
        uuid_id=uuid_id,
    )


def folder_not_writable(uuid_id: str, title: str | None) -> TrackEditError:
    return TrackEditError(
        500,
        "track_folder_not_writable",
        "The server doesn't have permission to write to the folder where the file of "
        f"{_named(title)} would go. The server's admin needs to fix it. Nothing was changed.",
        retryable=False,
        uuid_id=uuid_id,
    )


def earlier_change_unfinished(uuid_id: str, title: str | None) -> TrackEditError:
    """The code of ``folder_not_writable``: a right the admin has to give."""
    return TrackEditError(
        500,
        "track_folder_not_writable",
        "The server doesn't have permission to finish an earlier change to the file of "
        f"{_named(title)}. The server's admin needs to fix it. Nothing was changed.",
        retryable=False,
        uuid_id=uuid_id,
    )


def file_never_written(uuid_id: str, title: str | None) -> TrackEditError:
    """A 422, with which a client gives the edit up: its file never takes the tags."""
    return TrackEditError(
        422,
        "master_write_failed",
        f"The new tags can't be written to the file of {_named(title)}. Nothing was changed.",
        retryable=False,
        uuid_id=uuid_id,
    )


def file_not_written(uuid_id: str, title: str | None, reason: Exception) -> TrackEditError:
    return TrackEditError(
        500,
        "master_write_failed",
        f"The file of {_named(title)} could not be written: {reason}. Nothing was changed.",
        retryable=True,
        uuid_id=uuid_id,
    )


def album_name_in_use(album_name: str) -> TrackEditError:
    return TrackEditError(
        409,
        "album_name_in_use",
        f'The album name "{album_name}" is already in use. Nothing was changed.',
        retryable=False,
    )


def unexpected_artist_merge(artist_id: int, name: str) -> TrackEditError:
    return TrackEditError(
        409,
        "unexpected_artist_merge",
        f"Another artist is now called {name}. Renaming would merge the two. Nothing was changed.",
        retryable=False,
        artist_id=artist_id,
        artist_name=name,
    )


def track_not_found() -> HTTPException:
    return HTTPException(status_code=404, detail="Track not found")


def batch_target_not_found(entity: str) -> HTTPException:
    """``entity`` is what the batch edits: ``album`` or ``artist``."""
    return HTTPException(status_code=404, detail=f"{entity.capitalize()} not found")


def batch_edit_not_found() -> TrackEditError:
    return TrackEditError(404, "batch_edit_not_found", "Batch edit not found.", retryable=False)


def batch_target_mismatch() -> HTTPException:
    return HTTPException(
        status_code=422, detail="A listed track is not under the edited album or artist"
    )


def revision_conflict(current_revision: int) -> HTTPException:
    return HTTPException(
        status_code=409,
        detail={"error": "revision_conflict", "current_revision": current_revision},
    )


def batch_revision_conflict(conflicts: Iterable[tuple[str, int]]) -> HTTPException:
    """``conflicts``: each stale track's uuid and current revision."""
    return HTTPException(
        status_code=409,
        detail={
            "error": "revision_conflict",
            "conflicts": [{"uuid_id": u, "current_revision": r} for u, r in conflicts],
        },
    )


def empty_edit() -> HTTPException:
    return HTTPException(
        status_code=422,
        detail="This edit would leave a track with no title, artist, album or album artist."
        " Nothing was changed.",
    )
