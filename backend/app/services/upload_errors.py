"""Typed errors of the upload API. The one home for upload API errors."""

from collections.abc import Mapping
from typing import TYPE_CHECKING

from app.core.api_errors import ApiError
from app.core.byte_sizes import format_bytes
from app.core.invariant import not_none
from app.core.permission_refusal import PERMISSION_REFUSED_MESSAGE

if TYPE_CHECKING:
    from app.services.storage_ledger import InsufficientStorage


class UploadError(ApiError):
    """An error of the upload API."""


def upload_item_not_cancellable(state: str) -> UploadError:
    return UploadError(
        409,
        "upload_item_not_cancellable",
        "This upload item can no longer be cancelled.",
        retryable=False,
        state=state,
    )


def upload_batch_not_found() -> UploadError:
    return UploadError(404, "upload_batch_not_found", "Upload batch not found.", retryable=False)


def upload_batch_expired() -> UploadError:
    return UploadError(
        410,
        "upload_batch_expired",
        "This upload batch has expired. Start a new upload.",
        retryable=False,
    )


def upload_item_not_found() -> UploadError:
    return UploadError(404, "upload_item_not_found", "Upload item not found.", retryable=False)


def upload_limit_exceeded(
    limit: str, limit_value: int, message: str, **extra: object
) -> UploadError:
    return UploadError(
        413,
        "upload_limit_exceeded",
        message,
        retryable=False,
        limit=limit,
        limit_value=limit_value,
        # Reason: callers never pass headers in extra; pyright cannot see that.
        **extra,  # pyright: ignore[reportArgumentType]
    )


# This sign-in already runs its allowed number of transfers.
def upload_slots_busy(*, retry_after_s: int) -> UploadError:
    if not isinstance(retry_after_s, int) or isinstance(retry_after_s, bool) or retry_after_s <= 0:
        raise ValueError("retry_after_s must be a positive int")
    return UploadError(
        503,
        "upload_slots_busy",
        "This device is already sending as many files at once as the server allows. "
        "Try again when one of them finishes.",
        retryable=True,
        headers={"Retry-After": str(retry_after_s)},
        retry_after_s=retry_after_s,
    )


# The streamed byte receipt.
def upload_item_not_receivable(state: str) -> UploadError:
    return UploadError(
        409,
        "upload_item_not_receivable",
        "This upload item cannot take content in its current state.",
        retryable=False,
        state=state,
    )


def upload_storage_refused(exc: "InsufficientStorage") -> UploadError:
    """An InsufficientStorage from the ledger: 507 for disk, 413 for the caller's own
    storage limit. The disk refusals answer with a fixed message and only the caller's
    own size: remaining room would reveal other users' totals. The limit's refusal
    reports the caller's own numbers."""
    if exc.code == "storage_limit_exceeded":
        return UploadError(
            413,
            exc.code,
            "This upload would take your library past its storage limit.",
            retryable=False,
            used_bytes=exc.used,
            sizes_unknown=exc.sizes_unknown,
            limit_bytes=exc.limit,
            needed_bytes=exc.needed,
        )
    if exc.code in ("insufficient_storage", "free_space_unknown"):
        return UploadError(
            507,
            exc.code,
            "The server cannot store this upload right now. Try again later.",
            retryable=True,
            needed=exc.needed,
        )
    raise ValueError(f"unknown storage refusal {exc.code}")


def upload_archive_over_limit(exc: "InsufficientStorage", *, unpacked_bytes: int) -> UploadError:
    """The ledger's storage_limit_exceeded for a received ZIP before it is unpacked. An
    item error stores no fields, so the message carries the caller's own byte counts."""
    limit = not_none(exc.limit, "a storage limit refusal's limit")
    used = not_none(exc.used, "a storage limit refusal's used bytes")
    left = max(0, limit - used)
    return UploadError(
        413,
        "storage_limit_exceeded",
        "This archive would take your library past its storage limit "
        f"({format_bytes(unpacked_bytes)} unpacked, {format_bytes(left)} left of "
        f"{format_bytes(limit)}). Nothing was unpacked. Delete tracks or ask the "
        "server's admin to raise the limit.",
        retryable=False,
        used_bytes=used,
        sizes_unknown=exc.sizes_unknown,
        limit_bytes=limit,
        needed_bytes=exc.needed,
    )


def upload_interrupted() -> UploadError:
    return UploadError(
        400,
        "upload_interrupted",
        "The upload was interrupted before it completed. Send it again.",
        retryable=True,
    )


def upload_incomplete() -> UploadError:
    return UploadError(
        422,
        "upload_incomplete",
        "The upload ended before all of its bytes arrived. Send it again.",
        retryable=True,
    )


def upload_digest_mismatch() -> UploadError:
    return UploadError(
        422,
        "upload_digest_mismatch",
        "The received bytes do not match the allocated digest.",
        retryable=False,
    )


def upload_stored_file_changed() -> UploadError:
    """A received file that is no longer what was received, found at its import."""
    return UploadError(
        422,
        "upload_stored_file_changed",
        "This file changed on the server after it was received. Add it again to upload it.",
        retryable=False,
    )


def upload_disk_full() -> UploadError:
    return UploadError(
        507,
        "insufficient_storage",
        "The server ran out of disk space while receiving the upload.",
        retryable=True,
    )


def upload_write_failed() -> UploadError:
    return UploadError(
        500,
        "upload_write_failed",
        "The server could not write the upload. Try again.",
        retryable=True,
    )


def upload_too_large() -> UploadError:
    return UploadError(
        413,
        "upload_too_large",
        "The upload body is larger than the size it was allocated for.",
        retryable=False,
    )


def upload_length_mismatch() -> UploadError:
    return UploadError(
        422,
        "upload_length_mismatch",
        "The declared content length does not match the allocated size.",
        retryable=False,
    )


def upload_item_cancelled() -> UploadError:
    return UploadError(
        409,
        "upload_item_cancelled",
        "This upload was cancelled.",
        retryable=False,
    )


def upload_idle_timeout() -> UploadError:
    return UploadError(
        408,
        "upload_idle_timeout",
        "No upload data arrived for too long. Send it again.",
        retryable=True,
    )


def upload_transfer_in_progress() -> UploadError:
    return UploadError(
        409,
        "upload_transfer_in_progress",
        "This upload is already being received. Check its status and try again.",
        retryable=True,
    )


def upload_cleanup_failed() -> UploadError:
    return UploadError(
        500,
        "upload_cleanup_failed",
        "The server could not remove the leftovers of this upload.",
        retryable=False,
    )


# The quick probe of a received upload.
def probe_timeout() -> UploadError:
    return UploadError(
        503,
        "probe_timeout",
        "Checking the upload took too long. Try again.",
        retryable=True,
    )


def probe_unavailable() -> UploadError:
    return UploadError(
        503,
        "probe_unavailable",
        "The server could not run its audio check. Try again later.",
        retryable=True,
    )


def upload_invalid_audio() -> UploadError:
    return UploadError(
        422,
        "upload_invalid_audio",
        "The upload is not a readable audio file.",
        retryable=False,
    )


def upload_unsupported_audio() -> UploadError:
    return UploadError(
        422,
        "upload_unsupported_audio",
        "The upload is audio in a format this server does not accept.",
        retryable=False,
    )


# Failures of a validation step.
def upload_source_missing(*, from_archive: bool = False) -> UploadError:
    if from_archive:  # a file from an archive cannot be sent again on its own
        return UploadError(
            409,
            "upload_source_missing",
            "The server no longer has this file from the archive. "
            "Add the archive again to upload it.",
            retryable=False,
        )
    return UploadError(
        409,
        "upload_source_missing",
        "The received file is no longer on the server. Send it again.",
        retryable=True,
    )


def upload_archive_unsupported() -> UploadError:
    return UploadError(
        422,
        "upload_archive_unsupported",
        "ZIP archives are not accepted here.",
        retryable=False,
    )


def upload_validation_failed() -> UploadError:
    return UploadError(
        500,
        "upload_validation_failed",
        "The server could not finish checking this upload. Try again.",
        retryable=True,
    )


# Retry.
def upload_review_version_conflict(review_version: int) -> UploadError:
    return UploadError(
        409,
        "upload_review_version_conflict",
        "This upload item changed since you last looked at it.",
        retryable=False,
        review_version=review_version,
    )


def upload_item_not_retryable(state: str) -> UploadError:
    return UploadError(
        409,
        "upload_item_not_retryable",
        "This upload item cannot be retried in its current state.",
        retryable=False,
        state=state,
    )


def upload_archive_children_held(state: str) -> UploadError:
    """A failed archive whose children still hold files: a new expansion would refuse."""
    return UploadError(
        409,
        "upload_archive_children_held",
        "Some files from this archive are still held on the server. "
        "Cancel the archive, then add it again.",
        retryable=False,
        state=state,
    )


# The preview of a staged source.
def range_not_satisfiable(headers: Mapping[str, str] | None = None) -> UploadError:
    return UploadError(
        416,
        "range_not_satisfiable",
        "The requested byte range cannot be served.",
        retryable=False,
        headers=headers,
    )


# The picture inside a staged source.
def upload_cover_unread() -> UploadError:
    return UploadError(
        503,
        "upload_cover_unread",
        "The server could not read the picture in this file. Try again.",
        retryable=True,
    )


# The commit.
def upload_item_not_committable(state: str) -> UploadError:
    return UploadError(
        409,
        "upload_item_not_committable",
        "This upload item cannot be imported in its current state.",
        retryable=False,
        state=state,
    )


def tag_write_unsupported() -> UploadError:
    return UploadError(
        422,
        "tag_write_unsupported",
        "This file type cannot take written tags. Import without writing tags.",
        retryable=True,
    )


# Failures before a commit is prepared (all retryable).
def tag_write_failed() -> UploadError:
    return UploadError(
        500,
        "tag_write_failed",
        "The tags couldn't be written to the file. Try again, or import without writing tags.",
        retryable=True,
    )


def commit_disk_full() -> UploadError:
    return UploadError(
        507,
        "insufficient_storage",
        "The server ran out of disk space while preparing the import.",
        retryable=True,
    )


def upload_commit_failed() -> UploadError:
    return UploadError(
        500,
        "upload_commit_failed",
        "The import could not be prepared. Try again.",
        retryable=True,
    )


def upload_permission_refused() -> UploadError:
    """Placing into the owner's library was refused by permission: its own code,
    the one sentence, final until the admin acts."""
    return UploadError(
        500,
        "permission_refused",
        PERMISSION_REFUSED_MESSAGE,
        retryable=False,
    )


def upload_library_unusable() -> UploadError:
    """The owner's library folder is a link to nothing or a link loop: no retry
    helps until the server's admin fixes it."""
    return UploadError(
        503,
        "library_folder_unusable",
        "This account's music folder on the server is not usable. "
        "The server's admin needs to fix it.",
        retryable=False,
    )


def upload_prepared_unreadable() -> UploadError:
    return UploadError(
        500,
        "upload_prepared_unreadable",
        "The server couldn't read the file after preparing it.",
        retryable=True,
    )


def upload_library_changed() -> UploadError:
    return UploadError(
        500,
        "upload_library_changed",
        "This file could not be imported: the server's library folder was changed outside the"
        " server. After the server's admin fixes it, cancel this upload and add the file again.",
        retryable=False,
    )


# ZIP expansion.
def upload_archive_invalid() -> UploadError:
    return UploadError(
        422,
        "upload_archive_invalid",
        "The ZIP archive is not valid.",
        retryable=False,
    )


def upload_archive_corrupt() -> UploadError:
    return UploadError(
        422,
        "upload_archive_corrupt",
        "The ZIP archive is damaged and could not be read.",
        retryable=False,
    )


def upload_archive_unsafe_path() -> UploadError:
    return UploadError(
        422,
        "upload_archive_unsafe_path",
        "The ZIP archive contains an unsafe file path.",
        retryable=False,
    )


def upload_archive_unsafe_member() -> UploadError:
    return UploadError(
        422,
        "upload_archive_unsafe_member",
        "The ZIP archive contains a file of a kind that is not allowed.",
        retryable=False,
    )


def upload_archive_encrypted() -> UploadError:
    return UploadError(
        422,
        "upload_archive_encrypted",
        "The ZIP archive contains encrypted files, which are not supported.",
        retryable=False,
    )


def upload_archive_unsupported_compression() -> UploadError:
    return UploadError(
        422,
        "upload_archive_unsupported_compression",
        "The ZIP archive uses a compression method that is not supported.",
        retryable=False,
    )


def upload_archive_duplicate_names() -> UploadError:
    return UploadError(
        422,
        "upload_archive_duplicate_names",
        "The ZIP archive contains files with duplicate names.",
        retryable=False,
    )


def upload_archive_nested() -> UploadError:
    return UploadError(
        422,
        "upload_archive_nested",
        "The ZIP archive contains another archive, which is not allowed.",
        retryable=False,
    )


def upload_archive_too_many_members() -> UploadError:
    return UploadError(
        422,
        "upload_archive_too_many_members",
        "The ZIP archive contains too many files.",
        retryable=False,
    )


def upload_archive_ratio_exceeded() -> UploadError:
    return UploadError(
        422,
        "upload_archive_ratio_exceeded",
        "The ZIP archive is compressed suspiciously well and was rejected.",
        retryable=False,
    )


# Resolve-duplicate.
def upload_item_not_resolvable(state: str) -> UploadError:
    return UploadError(
        409,
        "upload_item_not_resolvable",
        "This upload item cannot be closed as a duplicate in its current state.",
        retryable=False,
        state=state,
    )


def upload_duplicate_match_unavailable() -> UploadError:
    return UploadError(
        409,
        "upload_duplicate_match_unavailable",
        "That track is not an available match for this upload item.",
        retryable=False,
    )
