"""What the track writers share: the file-size sentinel, the conversion writers' values and
the conversion job's refusals.

A leaf module: the core and the parts import it, and it imports no database module.
"""

from dataclasses import dataclass
from typing import TYPE_CHECKING, NamedTuple, Self

if TYPE_CHECKING:
    from app.models.identity_types import AudioIdentity
    from app.models.track_meta_data import TrackMetaData


class _SizeUnchanged:
    """Sentinel for ``apply_track_metadata_edit(file_size=...)``: the edit changes
    no file, so the stored size is left as it is (None would mean "unknown")."""

    def __repr__(self) -> str:
        return "SIZE_UNCHANGED"


SIZE_UNCHANGED = _SizeUnchanged()


def _with_path(file_size: "int | _SizeUnchanged | None") -> int | None:
    """The size written with a new path: a path change always has its file's size."""
    if isinstance(file_size, _SizeUnchanged):
        raise TypeError("a new path is written with its file's size")
    return file_size


@dataclass(frozen=True)
class AudioColumns:
    """The intrinsic audio columns a probe reads, as written to a track's row
    (None: unknown). ``duration`` None leaves the stored duration as it is."""

    codec: str | None
    bitrate_kbps: float | None
    sample_rate_hz: int | None
    channels: int | None
    duration: float | None = None

    @classmethod
    def of(cls, metadata: "TrackMetaData") -> Self:
        return cls(
            codec=metadata.codec,
            bitrate_kbps=metadata.bitrate_kbps,
            sample_rate_hz=metadata.sample_rate_hz,
            channels=metadata.channels,
            duration=metadata.duration,
        )


@dataclass(frozen=True)
class ConversionResult:
    """What ``complete_conversion_job`` commits besides the file's size: the
    probed columns, the new ``file_path`` (None: the path does not change),
    the same-path journal row ``(old_path, temp_path)`` of an in-place swap,
    and the new master's identity (None: left untouched) with
    ``audio_unchanged``."""

    audio: AudioColumns
    file_path: str | None = None
    inplace_journal: tuple[str, str] | None = None
    identity: "AudioIdentity | None" = None
    audio_unchanged: bool = False


@dataclass(frozen=True)
class ConversionUndo:
    """What ``undo_inplace_conversion`` takes back besides the file's size: the
    commit's journal row, the text the job fails with, the columns as they were
    before the commit, and the job's retryable flag."""

    journal_id: int
    error_text: str
    audio: AudioColumns
    retryable: bool | None = None


class JournalRow(NamedTuple):
    """An ``edit_journal`` row to be written: a destructive file step not made yet.
    A "relocate" row with only ``new_path`` is the note of an import."""

    intent: str
    uuid_id: str
    old_path: str | None = None
    new_path: str | None = None
    temp_path: str | None = None
    conversion_job_id: int | None = None


class StagedMaster(NamedTuple):
    """The new file of a saved edit or conversion, while its journal row stands."""

    path: str
    converted: bool
    """Other audio than the file it replaces, not only other tags."""


class ConversionJobActive(Exception):
    """A conversion is already queued or running for this uuid."""

    def __init__(self, uuid_id: str, job_id: int) -> None:
        self.uuid_id = uuid_id
        self.job_id = job_id
        super().__init__(f"conversion job {job_id} already active for {uuid_id}")


class ConversionJobNotRunning(Exception):
    """The job left 'running' (e.g. cancelled) before its result committed."""
