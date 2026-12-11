"""Effective upload limits."""

from app.config import Settings
from app.models.api_return_models import UploadLimitsInfo


def effective_upload_limits(settings: Settings) -> UploadLimitsInfo:
    """The upload limits as advertised and checked, read from the settings."""
    return UploadLimitsInfo(
        max_files_per_batch=settings.upload_max_files_per_batch,
        max_file_bytes=settings.upload_max_file_bytes,
        max_batch_bytes=settings.upload_max_batch_bytes,
        max_archive_entries=settings.archive_max_entries,
        max_compression_ratio=settings.archive_max_compression_ratio,
        receives_per_device=settings.upload_max_receives_per_device,
    )
