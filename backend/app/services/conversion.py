"""Master-type conversion orchestration.

Reuses the metadata edit's shared crash-safety machinery end to end: the per-uuid
``TrackLocks`` lock, the ``edit_journal`` table (via a third ``"convert"``
intent, settled by both journal recoveries: ``journal_settle`` at start-up and
``journal_recovery.reconcile_one`` at runtime), and the existing
work pool (via ``EncoderCoordinator.submit_conversion``).
"""

import contextlib
import enum
import logging
import os
import stat
import threading
import time
from collections.abc import Callable
from dataclasses import dataclass, field, replace
from pathlib import Path
from typing import Any

from app.core.disk_full import is_disk_full, output_says_disk_full
from app.core.durable_fs import fsync_file
from app.core.invariant import not_none
from app.core.log_text import escape_unprintable
from app.core.media_types import CODEC_TO_EXT, is_lossless, is_lossy
from app.core.operator_log import operator_logger
from app.core.permission_refusal import (
    ENTER_FOLDER,
    OPEN_FOR_READING,
    OPEN_FOR_WRITING,
    PERMISSION_REFUSED_MESSAGE,
    READ_DETAILS,
    read_refusal,
    report_permission_refusal,
)
from app.core.sqlite_busy import is_sqlite_busy
from app.database import ANY_OWNER
from app.database.core import TrackNotFound
from app.database.database import Database
from app.database.deletion import TrackPendingDeletion
from app.database.tracks import (
    EDITABLE_METADATA_COLUMNS,
    RevisionConflict,
)
from app.library import Library, folder_entry_refusal, library_root
from app.models.track import Track
from app.services import audio_identity
from app.services.audio_identity import AudioIdentity, ExactAudioHash, ExactUnavailable
from app.services.conversion_texts import TRACK_CHANGED_ERROR
from app.services.encoded_cache import EncodedCache, evict_track_caches
from app.services.encoder_coordinator import EncoderCoordinator
from app.services.ffmpeg_runner import FfmpegProcessRegistry, ToolOptions
from app.services.file_ops import flush_move
from app.services.journal_recovery import (
    PendingOldMasters,
    file_identity,
    finish_track_journal_rows,
    is_regular_file,
    reached_durable_point,
    swap_waits_for_start,
)
from app.services.master_replace import MoveRefused, move_to_new_path, report_move_refusal
from app.services.metadata import (
    TagReadbackError,
    TagWriteError,
    build_ffmpeg_tags,
    build_track_metadata,
    ffprobe_for_metadata,
    tool_options,
    write_metadata_tags,
)
from app.services.path_sanitize import PathEscapesRoot, assert_within
from app.services.storage_ledger import CONVERSION, InsufficientStorage, StorageLedger
from app.services.track_locks import TrackLocks
from app.services.transcoder import (
    QUALITY_BITRATES_KBPS,
    SUPPORTED_TARGET_CODECS,
    SourceAudioParams,
    transcode,
)
from app.services.waiting_work import WaitingWork
from app.services.work_pool import BUSY_RETRY_S, Slot, UserTurns

LOSSY_BITRATE_PRESETS_KBPS: frozenset[int] = frozenset(QUALITY_BITRATES_KBPS.values())

AUDIO_CHECK_STOPPED_ERROR = (
    "Conversion stopped before its audio check finished, so the original was kept."
)
AUDIO_UNREADABLE_ERROR = (
    "Conversion stopped: the converted audio could not be read back, so the original was kept."
)
AUDIO_MISMATCH_ERROR = (
    "Conversion stopped: the converted audio did not match the original, so the original was kept."
)
AUDIO_UNVERIFIED_ERROR = (
    "Conversion stopped: the converted audio could not be verified against "
    "the original, so the original was kept."
)
SOURCE_DAMAGED_ERROR = (
    "Conversion stopped: the original has damaged audio, so it was not converted."
)
# What a job says when it failed for a reason the server has no sentence for.
# Such a job never committed (only a queued or running job is marked failed), so
# the original is still the track's file.
CONVERSION_FAILED_ERROR = "The conversion failed. The original was kept."
TRACK_DELETING_ERROR = "This track is being deleted, so it was not converted."
MASTER_MISSING_ERROR = "The track's file is missing on the server, so it was not converted."
TRACK_GONE_ERROR = "This track no longer exists, so it was not converted."
OUTSIDE_LIBRARY_ERROR = "This track's file is outside the library folder, so it was not converted."
# The places a job's run refuses, each with the sentence that is true for it: the
# track's own file (OUTSIDE_LIBRARY_ERROR), the name the converted file would
# take, and the owner's library folder.
DESTINATION_OUTSIDE_ERROR = (
    "The place the converted file would go is outside the library folder, "
    "so the track was not converted."
)
# A library folder that leads outside the music folder; a refused one stores the
# permission sentence.
LIBRARY_FOLDER_ERROR = (
    "This account's library folder is not usable, so the track was not converted."
)
# Raised when the job's row says cancelled; the cancel itself stores no text.
_CANCELLED_REASON = "cancelled"
# The failures of the run's own steps; in each the original was kept.
PROBE_FAILED_ERROR = (
    "Conversion stopped: the converted file could not be read after it was written, "
    "so the original was kept."
)
TAG_WRITE_FAILED_ERROR = (
    "Conversion stopped: the tags could not be written to the converted file, "
    "so the original was kept."
)
WRITE_FAILED_ERROR = (
    "Conversion stopped: the converted file could not be written to disk, so the original was kept."
)
PLACEMENT_FAILED_ERROR = (
    "Conversion stopped: the converted file could not be put in place, so the original was kept."
)
TARGET_FILE_TAKEN_ERROR = (
    "A file already exists where the converted file would go, so the track was not converted."
)
TARGET_TRACK_TAKEN_ERROR = (
    "Another track is recorded where the converted file would go, so the track was not converted."
)
UNFINISHED_OPERATION_ERROR = (
    "This track had an unfinished file operation that the server had not settled "
    "when the conversion ran, so it was not converted."
)
INTERRUPTED_ERROR = "Interrupted by a server restart."
CONVERSION_DISK_FULL_ERROR = (
    "The server's disk is full. The conversion stopped and the original was kept."
)
# A same-file swap that was refused is taken back once: the conversion fails and
# says to convert again.
SWAP_REFUSED_ERROR = (
    "The converted file could not replace the original, so the original was kept. Convert it again."
)
# Only when that could not be taken back: the committed conversion and
# its journal row stay, and every start reads the row again: it settles the job
# from what it finds, or keeps the row (the rename may or may not have happened,
# and may be refused again).
SWAP_PENDING_ERROR = (
    "The conversion could not be finished. The server checks this track at its next start."
)
# A lossy target whose codec the track already has, at a preset no lower than the
# stored bitrate (less this tolerance: encoders land near, not on, their preset),
# would only lose quality: re-encoding cannot add what the file lacks.
SAME_FORMAT_BITRATE_TOLERANCE_KBPS = 8.0
# The longest wait before lost claims are tried again: a claim error that is not
# a busy database doubles the wait from BUSY_RETRY_S up to this.
CLAIM_RETRY_MAX_S = 300.0
ALREADY_IN_FORMAT_ERROR = (
    "The track is already in this format. Converting it again at this bitrate cannot improve it."
)

_INT_SAMPLE_FMT_BITS = {"u8": 8, "u8p": 8, "s16": 16, "s16p": 16, "s32": 32, "s32p": 32}


logger = logging.getLogger(__name__)


class MasterNotFound(Exception):
    """The track exists but its master file is missing on disk -- unlike
    the metadata PATCH, conversion has no DB-only fallback."""


class TrackFileUnreadable(Exception):
    """The track's file could not be examined (not missing: a look at it was
    refused) while its library folder can be entered.

    refused: the look was refused by permission (EACCES/EPERM)."""

    def __init__(self, *, refused: bool = False) -> None:
        super().__init__()
        self.refused = refused


class LibraryFolderUnusable(Exception):
    """A look at the track's file was refused because its library folder
    cannot be entered or read."""


def master_is_there(source: Path, root: Path | None, *, owner_id: int | None = None) -> bool:
    """Whether the track's file is there: False only when it is missing. A file
    that cannot be examined is never missing: the folder is probed again to
    tell whose problem it is. With ``owner_id`` a refusal of access is named
    on the operator's log."""
    try:
        return source.exists()
    except OSError as e:
        if root is not None:
            folder = folder_entry_refusal(root)
            if folder is not None:
                if owner_id is not None:
                    report_permission_refusal(
                        user_id=owner_id, root=root, path=root, attempt=ENTER_FOLDER, exc=folder
                    )
                raise LibraryFolderUnusable() from folder
        refused = isinstance(e, PermissionError)
        if refused and owner_id is not None and root is not None:
            report_permission_refusal(
                user_id=owner_id, root=root, path=source, attempt=READ_DETAILS, exc=e
            )
        raise TrackFileUnreadable(refused=refused) from e


class ConversionRequestInvalid(ValueError):
    """A conversion request the server refuses (POST /jobs answers 422 with its
    text). Raised only by ``_validate_request``; a ValueError, so any caller
    that catches ValueError still does.

    ``job_text`` is the whole sentence a queued job stores when it meets the
    refusal only when it runs (None: the text itself is already one)."""

    def __init__(self, message: str, *, job_text: str | None = None) -> None:
        super().__init__(message)
        self.job_text = job_text


class NoOpConversion(Exception):
    """Hard-blocked: lossless source and target are the same codec (e.g.
    flac -> flac)."""


# Not enough free space for the converted file's temporaries (the storage
# ledger's refusal; its message carries numbers, never a path).
InsufficientDiskSpace = InsufficientStorage


# What holds the converted master's path (``TargetPathTaken.taken_by``; the
# values are part of the 409 ``target_exists`` answer).
TAKEN_BY_FILE = "file"
TAKEN_BY_TRACK = "track"


class TargetPathTaken(Exception):
    """The converted master's path (same stem, new extension) is taken.
    ``taken_by`` is ``TAKEN_BY_FILE`` when a different file is at the path, and
    ``TAKEN_BY_TRACK`` when nothing is there and another track's row names it."""

    def __init__(self, *, taken_by: str) -> None:
        super().__init__(taken_by)
        self.taken_by = taken_by


class PendingRecovery(Exception):
    """An earlier destructive step on this track (a journal row) is still
    awaiting reconcile; converting now could clobber or orphan it.

    ``message`` is the client-shown sentence when one fits the state (a swap
    that waits for the next start: its job's own ``SWAP_PENDING_ERROR``), else
    None."""

    def __init__(self, *args: object, message: str | None = None) -> None:
        super().__init__(*args)
        self.message = message


class ConversionFailed(Exception):
    """The pipeline itself failed (transcode, tag-bake, verify, or a
    cancellation arriving mid-run) -- distinct from a rejected enqueue()."""

    def __init__(self, *args: object, retryable: bool = True) -> None:
        super().__init__(*args)
        self.retryable = retryable


class _KeptFailure:
    """A job's failure whose two writes were refused, waiting in the list of waiting work
    under one key per job (in memory only: a stop forgets it). The list hands it back on its
    own thread, at its own pace: the same write, bound to 'running' as the first, so a cancel
    or a stop that moved the row keeps its state. Refused again, it waits again; landed or
    moved on, its wait ends. No new run of the job."""

    def __init__(
        self,
        database: Database,
        waiting_work: WaitingWork,
        job_id: int,
        owner_id: int,
        text: str,
        retryable: bool,
    ) -> None:
        self._database = database
        self._waiting = waiting_work
        self._job_id = job_id
        self._owner_id = owner_id
        self._text = text
        self._retryable = retryable
        self._key = ("conversion_failure", job_id)

    def wait(self) -> None:
        self._waiting.wait(self._key, None, None, self)

    def __call__(self) -> None:
        try:
            self._database.mark_conversion_job_failed(
                self._job_id,
                self._text,
                owner_id=self._owner_id,
                expect="running",
                retryable=self._retryable,
            )
        # Reason: A failed mark of any kind keeps the failure waiting to be written again.
        except Exception:  # noqa: BLE001
            self.wait()
            return
        self._waiting.forget(self._key)


class _StoppedByShutdown(Exception):
    """The job's tool was killed because the server is stopping (its registry
    closed), not by a cancel and not by a failure of its own: the job goes back
    to ``queued`` and runs again after the next start."""


class ConversionJobStatus(enum.Enum):
    QUEUED = "queued"
    RUNNING = "running"
    DONE = "done"
    FAILED = "failed"
    CANCELLED = "cancelled"


def _audio_stream_count(raw: dict | None) -> int:
    return sum(
        1
        for st in (raw or {}).get("streams", [])
        if {k.lower(): v for k, v in st.items()}.get("codec_type") == "audio"
    )


def _source_params_from_probe(
    raw: dict | None, source_codec: str | None
) -> SourceAudioParams | None:
    """Source rate/channels/bit depth to mirror onto a lossless target.
    A lossy source has no meaningful bit depth -- it decodes to float -- so
    it gets 16-bit, the standard for a lossless copy of lossy audio."""
    if raw is None:
        return None
    for raw_stream in raw.get("streams", []):
        stream = {k.lower(): v for k, v in raw_stream.items()}
        if stream.get("codec_type") != "audio":
            continue
        raw_bits = str(stream.get("bits_per_raw_sample", ""))
        if source_codec is not None and is_lossy(source_codec):
            bits: int | None = 16
        elif raw_bits.isdigit() and int(raw_bits) > 0:
            bits = int(raw_bits)
        else:
            bits = _INT_SAMPLE_FMT_BITS.get(str(stream.get("sample_fmt", "")))
        sample_rate = str(stream.get("sample_rate", ""))
        channels = stream.get("channels")
        return SourceAudioParams(
            bits_per_sample=bits,
            sample_rate_hz=int(sample_rate) if sample_rate.isdigit() else None,
            channels=channels if isinstance(channels, int) and channels > 0 else None,
        )
    return None


def _probe_intrinsic_fields(
    path: Path, target_codec: str
) -> tuple[str, float | None, int | None, int | None]:
    """Re-probe a converted file to get the codec/bitrate/sample_rate/channels
    that actually landed, using the same builder as ingestion so stored
    values match it exactly (including its format.bit_rate fallback for
    FLAC, which has no stream-level bit_rate)."""
    raw = ffprobe_for_metadata(path)
    if raw is None:
        logger.warning("post-conversion probe of %s failed", path.name)  # no folder
        raise ConversionFailed(PROBE_FAILED_ERROR)
    metadata = build_track_metadata(raw)
    if metadata is None or metadata.codec != target_codec:
        # What it reads as is for the log; a person reads the job's text.
        logger.warning(
            "the converted file reads as %s, not as %s",
            metadata.codec if metadata is not None else "nothing readable",
            target_codec,
        )
        raise ConversionFailed(CONVERSION_FAILED_ERROR)
    return target_codec, metadata.bitrate_kbps, metadata.sample_rate_hz, metadata.channels


def _estimate_output_bytes(
    track: Track, source_size: int, target_codec: str, target_bitrate_kbps: int | None
) -> int:
    meta = track.metadata
    duration = meta.duration or 0.0
    if is_lossy(target_codec) and target_bitrate_kbps and duration > 0:
        return int(duration * target_bitrate_kbps * 1000 / 8)
    if meta.codec is not None and is_lossless(meta.codec):
        return source_size  # lossless -> lossless: roughly the same size
    if duration > 0 and meta.sample_rate_hz and meta.channels:
        return int(duration * meta.sample_rate_hz * meta.channels * 2)  # 16-bit PCM bound
    return source_size * 10


# What one temporary file may hold for a cover picture whose size is not known.
ART_UNKNOWN_BYTES = 16 * 1024 * 1024


def _art_bytes(library: Library, track: Track) -> int | None:
    """The size of the track's attached picture, read without a tool: 0 when the
    track has none; the size on disk of the stored image (the embedded picture's
    bytes unchanged) when the track has one; None when that is not known."""
    meta = track.metadata
    if not meta.has_album_art:
        return 0
    if meta.cover_art_id is None:
        return None
    cover = library.get_owned_cover_art(meta.cover_art_id)
    if cover is None:
        return None
    try:
        return os.stat(cover.file_path).st_size
    except OSError:
        return None


def _reservation_bytes(
    track: Track,
    source: Path,
    target_codec: str,
    target_bitrate_kbps: int | None,
    *,
    art_bytes: int | None = None,
) -> int:
    """Peak usage is the transcoded temp + the tag-baked temp side by side
    (the final move is a same-filesystem rename, the old master already
    exists), so reserve ~2x the estimated output plus headroom. The picture is
    copied into both temporary files, so it counts twice: ``art_bytes`` (None:
    not known, so ``ART_UNKNOWN_BYTES`` per file)."""
    try:
        source_size = source.stat().st_size
    except OSError:
        source_size = 0
    estimate = _estimate_output_bytes(track, source_size, target_codec, target_bitrate_kbps)
    art = art_bytes if art_bytes is not None else ART_UNKNOWN_BYTES
    return int(estimate * 2.2) + 16 * 1024 * 1024 + art * 2


def _resolve_dest(
    source: Path, target_codec: str, named_by_another_track: Callable[[Path], bool]
) -> Path:
    """The converted master's path: same stem, the target's extension. When
    that names the source itself (same extension, or one differing only in
    case on a case-insensitive filesystem) the source path is returned, and
    the conversion replaces the master in place. Raises ``TargetPathTaken``
    if the path belongs to a different file -- checked before transcoding,
    and never left for ``move_file``/reconcile to trip over. The path also
    counts as taken when another track's row names it, even with no file
    there."""
    dest = source.with_suffix("." + CODEC_TO_EXT[target_codec])
    if dest == source:
        return source
    if dest.exists():
        if os.path.samefile(dest, source):
            return source
        raise TargetPathTaken(taken_by=TAKEN_BY_FILE)
    if named_by_another_track(dest):
        raise TargetPathTaken(taken_by=TAKEN_BY_TRACK)
    return dest


def _master_identity(path: Path) -> tuple | None:
    """Which file a master's path names and which file it reads as (through a
    link: its target), each with its size and times. None when either cannot be
    read: unknown is never "unchanged"."""
    own, read_as = file_identity(path), file_identity(path, follow=True)
    return None if own is None or read_as is None else (own, read_as)


def _validate_request(
    track: Track,
    target_codec: str,
    target_bitrate_kbps: int | None,
    available_encoders: frozenset[str],
) -> None:
    if target_codec not in SUPPORTED_TARGET_CODECS or target_codec not in available_encoders:
        raise ConversionRequestInvalid(
            f"unsupported or unavailable target codec: {target_codec}",
            job_text=(
                f"The server cannot convert to {target_codec}, so the track was not converted."
            ),
        )
    if is_lossy(target_codec):
        if target_bitrate_kbps not in LOSSY_BITRATE_PRESETS_KBPS:
            *others, lowest = sorted(LOSSY_BITRATE_PRESETS_KBPS, reverse=True)
            offered = f"{', '.join(str(kbps) for kbps in others)} or {lowest} kbps"
            raise ConversionRequestInvalid(
                f"{target_codec} requires a target bitrate of {offered}",
                job_text=(
                    f"Converting to {target_codec} needs a target bitrate of {offered}, "
                    "so the track was not converted."
                ),
            )
    elif target_bitrate_kbps is not None:
        raise ConversionRequestInvalid(
            f"{target_codec} is lossless and takes no target bitrate",
            job_text=(
                f"Converting to {target_codec} takes no target bitrate, "
                "so the track was not converted."
            ),
        )

    source_codec = track.metadata.codec
    source_bitrate = track.metadata.bitrate_kbps
    if (
        is_lossy(target_codec)
        and source_codec == target_codec
        and source_bitrate is not None
        and not_none(target_bitrate_kbps, "a lossy target's bitrate")
        >= source_bitrate - SAME_FORMAT_BITRATE_TOLERANCE_KBPS
    ):
        # Re-encoding a lossy file into its own codec at the same or a
        # higher bitrate only loses quality (e.g. a Retry after the next start
        # finished the swap; ffmpeg's AAC can land far below its preset).
        raise ConversionRequestInvalid(ALREADY_IN_FORMAT_ERROR)
    if (
        source_codec is not None
        and is_lossless(source_codec)
        and is_lossless(target_codec)
        and source_codec == target_codec
    ):
        raise NoOpConversion(track.uuid_id)


@dataclass(frozen=True)
class _SourceSide:
    """The source half of the lossless audio check: its exact hash, the identity
    generation it was taken under, whether the hash came from storage (rather
    than being computed in this job), and the file and codec it describes."""

    exact: Any
    generation: int | None
    stored: bool
    path: Path
    codec: str


@dataclass
class _Run:
    """One job's run: what its steps share and what its clean-up reads."""

    job_id: int
    uuid_id: str
    target_codec: str
    target_bitrate: int | None
    slot: Slot
    transcoded_temp: Path
    tagged_temp: Path
    journal_owns_temp: bool = False  # a journal row names tagged_temp: the clean-up leaves it
    committed: bool = False  # the clean-up evicts the track's caches


@dataclass(frozen=True)
class _Converted:
    """The staged copy as read back: the columns the commit writes, its audio
    identity, whether the audio check proved the audio unchanged, and the
    source side that check ended with."""

    codec: str
    bitrate_kbps: float | None
    sample_rate_hz: int | None
    channels: int | None
    identity: AudioIdentity
    audio_unchanged: bool
    source_side: _SourceSide | None


@dataclass
class ConversionOrchestrator:
    database: Database
    music_library_dir: Path
    staging_dir: Path
    track_locks: TrackLocks
    encoder_coordinator: EncoderCoordinator
    cache: EncodedCache
    default_cache: EncodedCache | None
    available_encoders: frozenset[str]
    storage_ledger: StorageLedger
    identity_signal: Any | None = None
    pending_old_masters: PendingOldMasters | None = None
    # The list of waiting work: a failure no write could record waits there.
    waiting_work: Any | None = None
    compute_identity: Callable[..., AudioIdentity] = field(default=audio_identity.compute_identity)
    check_strict_decode: Callable[..., str | None] = field(
        default=audio_identity.check_strict_decode
    )
    _registry: FfmpegProcessRegistry = field(default_factory=FfmpegProcessRegistry)
    _turns: UserTurns = field(default_factory=UserTurns)
    # Must match the pool's clock: due times are compared at its ticks.
    _clock: Callable[[], float] = field(default=time.monotonic)
    _owed: int = field(default=0, init=False)
    _owed_due: float | None = field(default=None, init=False)
    _owed_failure: str | None = field(default=None, init=False)
    _owed_logged: bool = field(default=True, init=False)
    _claim_wait: float = field(default=BUSY_RETRY_S, init=False)
    _retries_lock: threading.Lock = field(default_factory=threading.Lock, init=False)
    _on_pool_clock: bool = field(default=False, init=False)
    # A failure whose write was refused: its text until the second write is made.
    _refused_texts: dict = field(default_factory=dict, init=False)

    def __post_init__(self) -> None:
        if self.pending_old_masters is None:
            self.pending_old_masters = PendingOldMasters()

    def _finish_journal_rows(self, library: Library, uuid_id: str) -> None:
        """Finish this track's kept journal rows at runtime; the caller holds the
        track lock."""
        finish_track_journal_rows(
            library,
            uuid_id,
            self.music_library_dir,
            self.identity_signal,
            self.pending_old_masters,
        )

    def _named_by_another_track(self, uuid_id: str) -> Callable[[Path], bool]:
        """Whether a path is the master path of a track other than ``uuid_id``
        (any owner; letter case and Unicode form folded)."""
        return lambda path: self.database.track_path_in_use(
            str(path), owner_id=ANY_OWNER, exclude_uuid=uuid_id
        )

    def enqueue(
        self,
        library: Library,
        uuid_id: str,
        target_codec: str,
        target_bitrate_kbps: int | None,
        base_revision: int | None,
    ) -> int:
        """Validate everything synchronously and persist a queued job, then
        schedule the worker. All input validation happens here -- the
        scheduler's worker loop logs only the type of any exception a submitted
        function raises and drops it, so nothing may rely on it to surface a
        bad request.
        Raises ``ConversionJobActive`` if the track already has one queued or
        running (a double-tap, or a retry of a timed-out-but-landed POST,
        must not re-encode an already-converted master). Raises
        ``TrackPendingDeletion`` for a track whose deletion is pending; the
        check and the job insert run under the track lock.
        """
        # TODO(bulk-jobs): accept a set/album/artist selector and mint one job
        # per track under a shared batch_id (best-effort, per-job independent).
        # Uploads are not a job type: they live under /tracks/uploads.
        # The deletion worker writes its journal row only under this track
        # lock and treats a queued job as busy, so the pending-deletion check
        # and the job insert must be atomic with respect to the lock: a
        # deletion that marks the track while this request waits for the lock
        # must still stop it.
        with self.track_locks.lock(uuid_id):
            # Read under the lock so every check uses the row as it is now.
            track = library.get_track_by_uuid(uuid_id)
            if track is None:
                raise TrackNotFound(uuid_id)
            if library.is_pending_deletion(uuid_id):
                raise TrackPendingDeletion(uuid_id)
            if base_revision is None or base_revision != track.revision:
                raise RevisionConflict(uuid_id, base_revision, track.revision)

            source = Path(track.file_path)
            if not master_is_there(source, library.root, owner_id=library.owner_id):
                raise MasterNotFound(uuid_id)
            refused = read_refusal(source)
            if refused is not None:
                if library.root is not None:
                    report_permission_refusal(
                        user_id=library.owner_id,
                        root=library.root,
                        path=source,
                        attempt=OPEN_FOR_READING,
                        exc=refused,
                    )
                raise TrackFileUnreadable(refused=True) from refused

            self._finish_journal_rows(library, uuid_id)
            # Before the request's own checks: while an earlier file operation (e.g.
            # a same-file swap that only the next start settles) is kept,
            # the track's stored format may not be its file's yet.
            if library.has_journal_entry_for_uuid(uuid_id):
                waits = swap_waits_for_start(library, uuid_id)
                raise PendingRecovery(uuid_id, message=SWAP_PENDING_ERROR if waits else None)
            _validate_request(track, target_codec, target_bitrate_kbps, self.available_encoders)
            _resolve_dest(source, target_codec, self._named_by_another_track(uuid_id))

            self.staging_dir.mkdir(parents=True, exist_ok=True)
            # Read-only: a queued job holds nothing; the run reserves.
            self.storage_ledger.check(
                owner_id=library.owner_id,
                purpose=CONVERSION,
                nbytes=_reservation_bytes(
                    track,
                    source,
                    target_codec,
                    target_bitrate_kbps,
                    art_bytes=_art_bytes(library, track),
                ),
            )

            job_id = library.insert_conversion_job(
                uuid_id,
                target_codec,
                CODEC_TO_EXT[target_codec],
                target_bitrate_kbps,
                base_revision=base_revision,
            )
        self.encoder_coordinator.submit_conversion(self._claim_and_run)
        return job_id

    def resume_queued(self) -> None:
        """Startup: submit one call per job still ``queued`` (the in-memory pool
        queue doesn't survive a restart). Each claimed job re-validates when it
        starts."""
        deleting = self.database.get_deleting_user_ids()
        for job in self.database.list_conversion_jobs_with_status("queued", owner_id=ANY_OWNER):
            if job["owner_id"] in deleting:
                continue
            self.encoder_coordinator.submit_conversion(self._claim_and_run)

    def cancel(self, library: Library, job_id: int) -> bool:
        """Cancel a queued or running job. A queued job is no longer
        claimed (_claim_and_run); a running one has its ffmpeg
        killed (and any later ffmpeg step killed on start). Whatever step it
        is in, its result can no longer commit -- complete_conversion_job is
        conditioned on the job still being 'running' -- so a successful
        cancel always leaves the original master in place."""
        cancelled = library.mark_conversion_job_cancelled(job_id)
        if cancelled:
            self._registry.kill(job_id)
        return cancelled

    def shutdown(self) -> None:
        self._registry.close()

    def requeue_running(self) -> None:
        """At a stop, after ``shutdown`` and before the database closes: every job
        still ``running`` goes back to ``queued``, whether or not its own thread
        wrote its outcome first. A row found ``running`` at the next start can
        then only come from a hard kill or a crash. One job that cannot be put
        back does not keep the others ``running``; the first error is raised
        after the last, so the stop still reports it."""
        first_error = None
        for job in self.database.list_conversion_jobs_with_status("running", owner_id=ANY_OWNER):
            try:
                self.database.requeue_conversion_job(job["id"], owner_id=job["owner_id"])
            # Reason: One job that cannot be requeued must not keep the others running; first error
            # re-raised.
            except Exception as e:  # noqa: BLE001
                logger.warning("conversion job could not be queued again: %s", type(e).__name__)
                if first_error is None:
                    first_error = e
        if first_error is not None:
            raise first_error

    @staticmethod
    def _job_error_text(e: Exception) -> str:
        """The text a client reads in ``GET /jobs``: curated for the named
        failures, never an arbitrary exception's text (it may name a path) and
        never a class name (that goes to the server's log)."""
        if is_disk_full(e):
            return CONVERSION_DISK_FULL_ERROR
        if isinstance(e, (ConversionFailed, PendingRecovery)):
            return str(e) or CONVERSION_FAILED_ERROR
        if isinstance(e, InsufficientDiskSpace):
            return e.message  # numbers only, no path
        if isinstance(e, TrackPendingDeletion):
            return TRACK_DELETING_ERROR
        if isinstance(e, PathEscapesRoot):
            return OUTSIDE_LIBRARY_ERROR
        if isinstance(e, MasterNotFound):
            return MASTER_MISSING_ERROR
        # The type only, and only in the log: an arbitrary exception's text may
        # name a path, and a person reads the job's text.
        logger.warning("conversion job failed: %s", type(e).__name__)
        return CONVERSION_FAILED_ERROR

    @staticmethod
    def _job_failure_retryable(e: Exception) -> bool:
        """Whether trying the job again can help, beside ``_job_error_text``'s
        text: an unknown failure may pass, so it says yes."""
        if is_disk_full(e):
            return True
        if isinstance(e, ConversionFailed):
            return e.retryable
        if isinstance(e, PendingRecovery):
            return True
        if isinstance(e, InsufficientDiskSpace):
            return True
        return not isinstance(
            e,
            (
                TrackPendingDeletion,
                PathEscapesRoot,
                MasterNotFound,
                TargetPathTaken,
                NoOpConversion,
            ),
        )

    def _claim_and_run(self, slot: Slot) -> None:
        """The call ``submit_conversion`` submits, naming no job: once granted,
        it claims the oldest queued job of the least recently served user (marked
        ``running`` in the claim) and runs it under ``slot``. It handles its own
        errors: the pool keeps a raised exception in a future nobody reads."""
        if self._registry.closed:
            # shutting down: the job stays queued; resume_queued submits it at the next start
            return
        try:
            job = self.database.claim_next_conversion(
                order=self._turns.order, served=self._turns.served, now=int(time.time())
            )
        # Reason: Runs in the pool, where a raised error is never read; the claim failure is
        # handled.
        except Exception as e:  # noqa: BLE001
            self._claim_failed(e)
            return
        with self._retries_lock:
            self._claim_wait = BUSY_RETRY_S  # a claim succeeded: the back-off starts over
        if job is None:
            return  # nothing queued (a job cancelled while this call waited is not)
        try:
            self._run_job(job, slot)
        # Reason: Runs in the pool, where a raised error is never read; any error fails this job.
        except Exception as e:  # noqa: BLE001
            self._run_failed(job, e)

    def _run_failed(self, job: dict, e: Exception) -> None:
        """An error that escapes the job's run is that job's failure: it is marked
        failed, and no claim is owed (every queued job has its own call)."""
        logger.error("conversion failed: %s", type(e).__name__)
        # The job's own text when its first write was refused: the server knew the reason.
        text, retryable = self._refused_texts.pop(job["id"], None) or (
            CONVERSION_FAILED_ERROR,
            True,
        )
        try:
            self.database.mark_conversion_job_failed(
                job["id"],
                text,
                owner_id=job["owner_id"],
                expect="running",
                retryable=retryable,
            )
        # Reason: Any failed mark keeps the failure in memory to be written later.
        except Exception as mark_error:  # noqa: BLE001
            logger.warning(
                "conversion job could not be marked failed: %s", type(mark_error).__name__
            )
            self._keep_unrecorded(job["id"], job["owner_id"], text, retryable, mark_error)

    def _keep_unrecorded(
        self, job_id: int, owner_id: int, text: str, retryable: bool, error: Exception
    ) -> None:
        """Both writes of a job's failure were refused: it stays ``running`` until
        a write lands. Its failure waits in the list of waiting work, which writes
        it again on its own thread (no new run of the job)."""
        logger.error(
            "conversion job failed and its failure could not be recorded: %s; retrying later",
            type(error).__name__,
        )
        if self.waiting_work is not None:
            _KeptFailure(self.database, self.waiting_work, job_id, owner_id, text, retryable).wait()

    def _join_pool_clock(self) -> None:
        pool = getattr(self.encoder_coordinator, "pool", None)
        with self._retries_lock:
            register = pool is not None and not self._on_pool_clock
            if register:
                self._on_pool_clock = True
        if register and pool is not None:
            pool.register_worker(self)

    def _claim_failed(self, e: Exception) -> None:
        """A failed claim named no job: its call is owed and submitted again at
        the owed calls' one due time, so no queued job is left without a call. A
        busy database waits ``BUSY_RETRY_S``; any other error doubles the wait of
        each consecutive failing round, up to ``CLAIM_RETRY_MAX_S``. No thread
        waits, and no slot is held meanwhile."""
        busy = is_sqlite_busy(e)
        with self._retries_lock:
            self._owed += 1
            if self._owed_due is None:  # the first lost call of a round
                self._owed_failure = None
                self._owed_logged = False
                if busy:
                    wait = BUSY_RETRY_S
                else:
                    wait = self._claim_wait
                    self._claim_wait = min(wait * 2, CLAIM_RETRY_MAX_S)
                self._owed_due = self._clock() + wait
            if not busy:
                self._owed_failure = type(e).__name__
        self._join_pool_clock()

    def on_tick(self) -> None:
        """The pool's clock: one line for the round of lost claims, and the owed
        calls submitted once their due time has come."""
        if self._registry.closed:
            return  # the queued jobs wait for the next start's resume_queued
        now = self._clock()
        with self._retries_lock:
            line = None
            if self._owed_due is not None and not self._owed_logged:
                self._owed_logged = True
                line = (self._owed_failure, self._owed)
            due = 0
            if self._owed_due is not None and self._owed_due <= now:
                due, self._owed, self._owed_due = self._owed, 0, None
        if line is not None:
            failure, owed = line
            if failure is None:
                logger.info("conversion: database busy; retrying later")
            else:
                logger.error(
                    "conversion claim failed: %s; calls owed: %d; retrying later", failure, owed
                )
        for _ in range(due):
            self.encoder_coordinator.submit_conversion(self._claim_and_run)

    def _run_job(self, job: dict, slot: Slot) -> None:
        # Mandatory outer catch: the work pool keeps any exception a submitted
        # function raises in a future nobody reads, so nothing upstream of this
        # would ever learn the job failed.
        job_id = job["id"]
        try:
            # The claimed row names its owner; everything after runs as that owner.
            library = Library(self.database, job["owner_id"])
            try:
                # Every tool of the job, its probes included, starts under its slot.
                with tool_options(ToolOptions(held=slot)):
                    self._run_job_inner(library, job_id, slot)
            except _StoppedByShutdown:
                # If this write is lost (the database already closed), the stop's
                # own requeue_running put the row back before the close.
                with contextlib.suppress(Exception):
                    library.requeue_conversion_job(job_id)
                logger.info(
                    "A conversion to %s was interrupted by the server's stop; "
                    "the job is put back and runs again after the next start.",
                    job["target_codec"],
                )
            # Reason: Any error in the job's run is recorded as that job's failure.
            except Exception as e:  # noqa: BLE001
                # Bound to 'running': a late failure never undoes the stop's 'queued'.
                text = self._job_error_text(e)
                retryable = self._job_failure_retryable(e)
                try:
                    library.mark_conversion_job_failed(
                        job_id, text, expect="running", retryable=retryable
                    )
                except Exception:
                    # Kept for the second write (_run_failed): if that is refused too,
                    # the job's own text is the one written again later.
                    self._refused_texts[job_id] = (text, retryable)
                    raise
        finally:
            self._registry.forget(job_id)

    def _run_job_inner(self, library: Library, job_id: int, slot: Slot) -> None:
        job = library.get_conversion_job(job_id)
        uuid_id = job["uuid_id"]
        target_codec = job["target_codec"]
        target_bitrate = job["target_bitrate"]
        track, root, source, dest = self._preflight(library, job)
        self.staging_dir.mkdir(parents=True, exist_ok=True)
        reservation = self.storage_ledger.reserve(
            owner_id=library.owner_id,
            purpose=CONVERSION,
            nbytes=_reservation_bytes(
                track,
                source,
                target_codec,
                target_bitrate,
                art_bytes=_art_bytes(library, track),
            ),
            subject_ref=str(job_id),
        )
        # Job-scoped names: a later job for the same track can never touch
        # (and unlink) a temp an earlier job's journal row still owns.
        ext = "." + CODEC_TO_EXT[target_codec]
        run = _Run(
            job_id=job_id,
            uuid_id=uuid_id,
            target_codec=target_codec,
            target_bitrate=target_bitrate,
            slot=slot,
            transcoded_temp=self.staging_dir / f"{uuid_id}.{job_id}.convert{ext}",
            tagged_temp=self.staging_dir / f"{uuid_id}.{job_id}.tagged{ext}",
        )
        try:
            # The transcode and the tag write run without the track lock: they
            # take minutes for a large lossless file, and a PATCH meanwhile must
            # not wait. The lock is taken for the placement, where the revision
            # check catches an edit that landed in between.
            source_side = self._transcode(library, run, track, source)
            self._bake_tags(library, run, track)
            converted = self._read_converted(library, run, source_side)
            with self.track_locks.lock(uuid_id):
                current = self._recheck(library, run, track, converted.source_side)
                if dest != source:
                    self._place_at_new_path(library, run, converted, source, dest, root)
                else:
                    self._swap_in_place(library, run, converted, current, source, root)
        finally:
            self._clean_up(run, reservation)

    def _preflight(self, library: Library, job: dict) -> tuple[Track, Path, Path, Path]:
        """Every check ``enqueue`` made, made again: a queued job can sit behind
        other work (or a restart) while the track moves on. Answers the track,
        its owner's library folder, the master's path and the converted
        master's path."""
        uuid_id = job["uuid_id"]
        target_codec = job["target_codec"]
        track = library.get_track_by_uuid(uuid_id)
        if track is None:
            raise ConversionFailed(TRACK_GONE_ERROR, retryable=False)
        root = self._enterable_root(library)
        source = Path(track.file_path)
        self._require_readable_master(library, uuid_id, source, root)
        if job["base_revision"] is not None and track.revision != job["base_revision"]:
            raise ConversionFailed(TRACK_CHANGED_ERROR)
        try:
            _validate_request(track, target_codec, job["target_bitrate"], self.available_encoders)
        except ConversionRequestInvalid as e:
            raise ConversionFailed(e.job_text or str(e), retryable=False) from e
        try:
            dest = _resolve_dest(source, target_codec, self._named_by_another_track(uuid_id))
        except TargetPathTaken as e:
            raise ConversionFailed(
                TARGET_FILE_TAKEN_ERROR
                if e.taken_by == TAKEN_BY_FILE
                else TARGET_TRACK_TAKEN_ERROR,
                retryable=False,
            ) from e
        assert_within(source, root)
        try:
            assert_within(dest, root)
        except PathEscapesRoot as e:
            raise ConversionFailed(DESTINATION_OUTSIDE_ERROR, retryable=False) from e
        with self.track_locks.lock(uuid_id):
            self._finish_journal_rows(library, uuid_id)
            if library.has_journal_entry_for_uuid(uuid_id):
                raise PendingRecovery(UNFINISHED_OPERATION_ERROR)
        if library.is_pending_deletion(uuid_id):
            raise TrackPendingDeletion(uuid_id)
        return track, root, source, dest

    def _enterable_root(self, library: Library) -> Path:
        """The owner's library folder, probed before the file is looked at: a
        folder that cannot be entered says so. A missing user row raises here
        and fails the job."""
        try:
            root = library_root(self.music_library_dir, self.database.get_user(library.owner_id))
        except PathEscapesRoot as e:
            raise ConversionFailed(LIBRARY_FOLDER_ERROR, retryable=False) from e
        refusal = folder_entry_refusal(root)
        if refusal is not None:
            report_permission_refusal(
                user_id=library.owner_id, root=root, path=root, attempt=ENTER_FOLDER, exc=refusal
            )
            raise ConversionFailed(PERMISSION_REFUSED_MESSAGE, retryable=False)
        return root

    @staticmethod
    def _require_readable_master(library: Library, uuid_id: str, source: Path, root: Path) -> None:
        """The master is there and the system lets the server open it."""
        try:
            there = master_is_there(source, root, owner_id=library.owner_id)
        except LibraryFolderUnusable as e:
            raise ConversionFailed(PERMISSION_REFUSED_MESSAGE, retryable=False) from e
        except TrackFileUnreadable as e:
            if e.refused:
                raise ConversionFailed(PERMISSION_REFUSED_MESSAGE, retryable=False) from e
            # Any other fault: the OSError itself, stored and logged.
            # Reason: Re-raises the original OSError itself; a from clause would chain it to its own
            # wrapper.
            raise not_none(e.__cause__, "the unreadable master's error")  # noqa: B904
        if not there:
            raise MasterNotFound(uuid_id)
        refused = read_refusal(source)
        if refused is not None:
            report_permission_refusal(
                user_id=library.owner_id,
                root=root,
                path=source,
                attempt=OPEN_FOR_READING,
                exc=refused,
            )
            raise ConversionFailed(PERMISSION_REFUSED_MESSAGE, retryable=False) from refused

    def _tool_options(self, run: _Run) -> ToolOptions:
        return ToolOptions(registry=self._registry, job_id=run.job_id, held=run.slot)

    def _transcode(
        self, library: Library, run: _Run, track: Track, source: Path
    ) -> _SourceSide | None:
        """Transcode the master into ``run.transcoded_temp``. Answers the source
        side of the audio check, taken first: it hashes the bytes the
        transcoder reads."""
        raw_probe = ffprobe_for_metadata(source) if is_lossless(run.target_codec) else None
        source_params = _source_params_from_probe(raw_probe, track.metadata.codec)
        source_side = self._source_exact(
            library, run.uuid_id, source, track, run.target_codec, run.job_id, raw_probe, run.slot
        )
        result = transcode(
            source,
            run.transcoded_temp,
            run.target_codec,
            run.target_bitrate,
            source_params=source_params,
            strip_video=False,
            options=self._tool_options(run),
        )
        self._raise_if_cancelled(library, run.job_id)
        if not result.ok:
            if self._registry.closed:
                raise _StoppedByShutdown()
            if output_says_disk_full(result.stderr):
                raise ConversionFailed(CONVERSION_DISK_FULL_ERROR)
            # ffmpeg's text names files and tags: it stays in result.stderr.
            logger.warning(
                "conversion job %s: transcode to %s failed", run.job_id, run.target_codec
            )
            raise ConversionFailed(CONVERSION_FAILED_ERROR)
        return source_side

    def _bake_tags(self, library: Library, run: _Run, track: Track) -> None:
        """Write every editable tag the database holds into ``run.tagged_temp``:
        the transcode carried over only what was in the source file, which a
        database-only edit leaves stale. An empty column is left out, not
        cleared: the database cannot tell "cleared" from "never read"."""
        fields = {
            col: value
            for col in EDITABLE_METADATA_COLUMNS
            if (value := getattr(track.metadata, col)) is not None
        }
        try:
            write_metadata_tags(
                run.transcoded_temp,
                run.tagged_temp,
                build_ffmpeg_tags(fields),
                options=self._tool_options(run),
            )
        except TagWriteError as e:
            self._raise_if_cancelled(library, run.job_id)
            if self._registry.closed:
                raise _StoppedByShutdown() from e
            if is_disk_full(e):
                raise ConversionFailed(CONVERSION_DISK_FULL_ERROR) from e
            logger.warning("tag write failed: %s", e)
            if isinstance(e, TagReadbackError):
                # The tags were written; the copy could not be read back.
                raise ConversionFailed(PROBE_FAILED_ERROR) from e
            raise ConversionFailed(TAG_WRITE_FAILED_ERROR) from e
        run.transcoded_temp.unlink(missing_ok=True)
        self._raise_if_cancelled(library, run.job_id)

    def _read_converted(
        self, library: Library, run: _Run, source_side: _SourceSide | None
    ) -> _Converted:
        """Probe and hash the staged copy, check its audio against the source
        side, and flush it."""
        codec, bitrate_kbps, sample_rate_hz, channels = _probe_intrinsic_fields(
            run.tagged_temp, run.target_codec
        )
        # Never raises: a failure is a 'failed' value the writer stores as pending.
        identity = self.compute_identity(
            run.tagged_temp, run.target_codec, options=self._tool_options(run)
        )
        self._raise_if_cancelled(library, run.job_id)
        audio_unchanged, source_side = self._verify_lossless(
            library, run.uuid_id, run.job_id, source_side, identity, run.slot
        )
        try:
            fsync_file(run.tagged_temp)
        except OSError as e:
            raise ConversionFailed(WRITE_FAILED_ERROR) from e
        return _Converted(
            codec, bitrate_kbps, sample_rate_hz, channels, identity, audio_unchanged, source_side
        )

    def _recheck(
        self, library: Library, run: _Run, track: Track, source_side: _SourceSide | None
    ) -> Track:
        """Under the track lock, just before the commit: the track is still the
        one the job read (an edit in between would leave the baked tags stale),
        is not being deleted, has the audio identity the check read, and the
        job was not cancelled. Answers the track as it is now."""
        current = library.get_track_by_uuid(run.uuid_id)
        if (
            current is None
            or current.revision != track.revision
            or current.file_path != track.file_path
        ):
            raise ConversionFailed(TRACK_CHANGED_ERROR)
        # Authoritative: the deletion worker marks only under this lock.
        if library.is_pending_deletion(run.uuid_id):
            raise TrackPendingDeletion(run.uuid_id)
        if (
            source_side is not None
            and self._generation(library, run.uuid_id) != source_side.generation
        ):
            raise ConversionFailed(TRACK_CHANGED_ERROR)
        self._raise_if_cancelled(library, run.job_id)
        return current

    def _place_at_new_path(
        self,
        library: Library,
        run: _Run,
        converted: _Converted,
        source: Path,
        dest: Path,
        root: Path,
    ) -> None:
        """Commit the conversion with the staged copy moved to ``dest``. The
        caller holds the track lock."""
        # From here the journal owns the staged copy: the clean-up may drop it
        # only after the moving sequence released it (its row is gone, or was
        # never written), so no way out, an interruption included, drops it
        # while the row exists.
        run.journal_owns_temp = True

        def release_staged() -> None:
            run.journal_owns_temp = False

        def after_commit() -> None:
            run.committed = True
            self._evict(run.uuid_id)

        def commit() -> tuple[int, int | None]:
            stat = audio_identity.stat_snapshot(dest)
            return library.complete_conversion_job(
                run.job_id,
                run.uuid_id,
                converted.codec,
                converted.bitrate_kbps,
                converted.sample_rate_hz,
                converted.channels,
                file_path=str(dest),
                identity=converted.identity,
                audio_unchanged=converted.audio_unchanged,
                stat=stat,
                file_size=audio_identity.snapshot_size(stat),
            )

        try:
            # A commit that raises (a cancel in the meantime included) is undone
            # by the sequence: the copy goes back to staging, the old master stays.
            move_to_new_path(
                library,
                run.uuid_id,
                intent="convert",
                source=source,
                dest=dest,
                staged=run.tagged_temp,
                root=root,
                pending_old_masters=not_none(self.pending_old_masters, "pending_old_masters"),
                commit=commit,
                release_staged=release_staged,
                after_commit=after_commit,
            )
        except MoveRefused as refused:
            raise self._placement_error(library, run.uuid_id, root, dest, refused) from None
        self._notify_identity()

    def _swap_in_place(
        self,
        library: Library,
        run: _Run,
        converted: _Converted,
        current: Track,
        source: Path,
        root: Path,
    ) -> None:
        """Commit the conversion and replace the master at its own path by the
        staged copy. The caller holds the track lock; ``current`` is the track
        as read under it."""
        staged = run.tagged_temp
        # The journal row commits with the database update, so "row exists"
        # means "database advanced": what start-up recovery assumes when it
        # redoes a pending replace. From here the journal owns the staged copy.
        _, entry = library.complete_conversion_job(
            run.job_id,
            run.uuid_id,
            converted.codec,
            converted.bitrate_kbps,
            converted.sample_rate_hz,
            converted.channels,
            file_path=None,
            inplace_journal=(str(source), str(staged)),
            file_size=audio_identity.snapshot_size(audio_identity.stat_snapshot(staged)),
        )
        run.committed = True
        run.journal_owns_temp = True
        # Best effort: the replace goes ahead either way.
        if not reached_durable_point(self.database):
            operator_logger.warning(
                "conversion of track %s: its file is about to be replaced although "
                "it could not be confirmed just now that database.db holds every "
                "saved change (the conversion itself is already on disk)",
                run.uuid_id,
            )
        # The original as it is just before the swap: a refused swap is
        # taken back only while this very file is still in place.
        original = _master_identity(source)
        try:
            os.replace(staged, source)
        except OSError as e:
            self._swap_failed(library, run, entry, current, source, root, original, e)
            return
        flush_move(source, staged)
        self._evict(run.uuid_id)
        try:
            library.write_conversion_identity(
                run.uuid_id,
                converted.identity,
                audio_unchanged=converted.audio_unchanged,
                stat=audio_identity.stat_snapshot(source),
            )
        # Reason: The job stays done; the kept journal row lets recovery mark the identity stale.
        except Exception as e:  # noqa: BLE001
            # The job stays done; the kept journal row lets the identity worker
            # (when idle) or start-up recovery mark the identity stale.
            logger.warning(
                "conversion identity write failed for %s: %s",
                run.uuid_id,
                type(e).__name__,
            )
            return
        library.delete_journal_entry(entry)
        self._notify_identity()

    def _swap_failed(
        self,
        library: Library,
        run: _Run,
        entry: int,
        current: Track,
        source: Path,
        root: Path,
        original: tuple | None,
        error: OSError,
    ) -> None:
        """The one attempt at the swap failed: say why once, and take the commit
        back so the conversion fails and the original is kept. ``original`` is
        the master's identity just before the swap."""
        refused = error if isinstance(error, PermissionError) else None
        if refused:
            # The operator's one line for this path is the whole report.
            report_permission_refusal(
                user_id=library.owner_id,
                root=root,
                path=source,
                attempt=OPEN_FOR_WRITING,
                exc=error,
            )
        else:
            logger.warning(
                "conversion of %s: the converted file could not replace the original (%s)",
                run.uuid_id,
                type(error).__name__,
            )
        self._undo_refused_swap(
            library,
            run.job_id,
            run.uuid_id,
            entry,
            current,
            run.tagged_temp,
            original_in_place=(original is not None and _master_identity(source) == original),
            original_size=None if original is None else original[1][2],
            refused=refused,
        )

    def _clean_up(self, run: _Run, reservation: int) -> None:
        """The run's way out, whatever happened: the reservation is held until
        the temps are gone and eviction is done, and released exactly once."""
        try:
            run.transcoded_temp.unlink(missing_ok=True)
            if not run.journal_owns_temp:
                run.tagged_temp.unlink(missing_ok=True)
            if run.committed:
                # Covers an exception after the commit; a hard crash there is
                # covered by start-up evicting every uuid with a convert
                # journal row (eviction always precedes the row's deletion).
                self._evict(run.uuid_id)
        finally:
            self._release(reservation)

    @staticmethod
    def _placement_error(
        library: Library, uuid_id: str, root: Path, dest: Path, refused: MoveRefused
    ) -> ConversionFailed:
        """The job's failure when the converted master could not be placed at ``dest``."""
        if refused.refusal is not None:
            report_move_refusal(library, root, dest, refused.refusal)
            return ConversionFailed(PERMISSION_REFUSED_MESSAGE, retryable=False)
        logger.warning("could not place the converted master of %s", uuid_id)
        if refused.reason == MoveRefused.PATH_RECORDED:
            return ConversionFailed(TARGET_TRACK_TAKEN_ERROR, retryable=False)
        if os.path.lexists(dest):
            return ConversionFailed(TARGET_FILE_TAKEN_ERROR, retryable=False)
        return ConversionFailed(PLACEMENT_FAILED_ERROR)

    def _undo_refused_swap(
        self,
        library: Library,
        job_id: int,
        uuid_id: str,
        entry: int,
        before: Track,
        staged: Path,
        *,
        original_in_place: bool,
        original_size: int | None,
        refused: PermissionError | None = None,
    ) -> None:
        """The same-file swap was refused after its commit: take the commit back.
        The caller holds the track lock; ``before`` is the track as read under
        it just before the commit; ``original_in_place`` says that the file at
        the master's path is still the very file that was there just before the
        swap (same file, size and times); ``original_size`` is the size of the
        file it reads as, written back with the row (None: unknown).

        One transaction (``undo_inplace_conversion``) writes the catalog row back,
        deletes the journal row and fails the job: with ``SWAP_REFUSED_ERROR``,
        retryable, or, when ``refused`` (the swap was refused by permission) is
        not None, with ``PERMISSION_REFUSED_MESSAGE``, not retryable.
        Then, in this order: the identity worker is woken (the commit's mark
        stays: the unchanged file is hashed again, no old digest is put back
        unverified); a durable point; the staged copy goes. Without the durable
        point the staged copy stays: a power cut could bring its journal row
        back, which needs it; the next start removes a copy no row names.

        When the commit cannot be taken back (the transaction is refused; the
        staged copy is no longer there, so the rename may have happened; or the
        original is not shown to be in place: a file system that copies instead
        of renaming can write over it and fail with the staged copy still there)
        nothing is improvised: the committed conversion, its journal row and
        whatever is staged stay, as after a crash at this instant, the job says
        the next start checks the track, and every start reads the row until it
        is settled."""
        undone = None
        if original_in_place and is_regular_file(staged):
            meta = before.metadata
            try:
                undone = library.undo_inplace_conversion(
                    job_id,
                    uuid_id,
                    entry,
                    SWAP_REFUSED_ERROR if refused is None else PERMISSION_REFUSED_MESSAGE,
                    codec=meta.codec,
                    bitrate_kbps=meta.bitrate_kbps,
                    sample_rate_hz=meta.sample_rate_hz,
                    channels=meta.channels,
                    file_size=original_size,
                    retryable=refused is None,
                )
            # Reason: Any failure to take the commit back is logged; the operator line below reports
            # it.
            except Exception as e:  # noqa: BLE001
                logger.warning(
                    "conversion of %s: the commit could not be taken back (%s)",
                    uuid_id,
                    type(e).__name__,
                )
        if undone is None:
            operator_logger.warning(
                'conversion of "%s" of user %s: the swap of its new file for the old one '
                "reported an error and the change could not be taken back; the track cannot be "
                "edited or converted until the server is next started, and the start settles it",
                escape_unprintable(Path(before.file_path).name),
                before.owner_id,
            )
            library.mark_conversion_job_failed(
                job_id, SWAP_PENDING_ERROR, expect="done", retryable=False
            )
            return
        self._notify_identity()
        if not reached_durable_point(self.database):
            logger.warning("conversion of %s: its staged copy waits for the next start", uuid_id)
            return
        try:
            staged.unlink(missing_ok=True)
        except OSError as e:
            logger.warning(
                "conversion of %s: its staged copy could not be removed (%s)",
                uuid_id,
                type(e).__name__,
            )

    def _release(self, reservation: int) -> None:
        try:
            self.storage_ledger.release(reservation)
        # Reason: A failed release keeps the job's own outcome; startup reconcile handles the row.
        except Exception as e:  # noqa: BLE001
            # Keep the job's own outcome; the row is left for startup reconcile.
            logger.warning("conversion storage release failed (%s)", type(e).__name__)

    @staticmethod
    def _generation(library: Library, uuid_id: str) -> int | None:
        row = library.get_audio_identity(uuid_id)
        return row["generation"] if row is not None else None

    @staticmethod
    def _skip_check(uuid_id: str, reason: str) -> None:
        logger.info("conversion audio check skipped for %s: %s", uuid_id, reason)

    def _source_exact(
        self,
        library: Library,
        uuid_id: str,
        source: Path,
        track: Track,
        target_codec: str,
        job_id: int,
        raw_probe: dict | None,
        slot: Slot,
    ) -> _SourceSide | None:
        """The source side, taken before the transcode, or None when the check
        cannot apply (logged). Where it applies, the original is first decoded
        strictly: damaged audio refuses the conversion. Uses the stored digest
        when it is current (and records that it did), else computes it in this job."""
        codec = track.metadata.codec
        if not is_lossless(target_codec):
            self._skip_check(uuid_id, "lossy target")
            return None
        if codec is not None and is_lossy(codec):
            self._skip_check(uuid_id, "lossy source")
            return None
        if codec in audio_identity.FLOAT_PCM_CODECS:
            self._skip_check(uuid_id, "float source")
            return None
        if codec is None or not is_lossless(codec):
            self._skip_check(uuid_id, "unknown source codec")
            return None
        if raw_probe is None:
            logger.warning("conversion audio check unavailable for %s: %s", uuid_id, "probe_error")
            return None
        if _audio_stream_count(raw_probe) > 1:
            # The transcoder may not pick the stream the hash reads (0:a:0).
            self._skip_check(uuid_id, "multiple audio streams")
            return None
        self._check_source_decodes(library, uuid_id, source, job_id, codec, slot)
        row = library.get_audio_identity(uuid_id)
        generation = row["generation"] if row is not None else None
        if (
            row is not None
            and row["exact_state"] == "current"
            and row["exact_kind"] == audio_identity.KIND_PCM
        ):
            stored = True
            exact = ExactAudioHash(
                row["exact_kind"],
                row["exact_digest"],
                row["sample_rate_hz"],
                row["channels"],
                row["bits_per_sample"],
            )
        else:
            stored = False
            exact = self.compute_identity(
                source,
                codec,
                options=ToolOptions(registry=self._registry, job_id=job_id, held=slot),
            ).exact
        return _SourceSide(exact, generation, stored, source, codec)

    def _check_source_decodes(
        self,
        library: Library,
        uuid_id: str,
        source: Path,
        job_id: int,
        codec: str,
        slot: Slot,
    ) -> None:
        """Strict decode of the original: damaged audio fails the
        job, a killed decode stops it, any other failure only logs (the hash
        check still runs). A FLAC that fails it is decoded once more without a
        recognised trailing tag or padding (ffmpeg reads FLAC to the end of the
        file); that second result is the verdict when it is one (a pass, damaged
        or killed), else the first stands. The retry tries each candidate audio
        end (a last CRC byte 0x00 can read as padding) until one is not damaged."""
        options = ToolOptions(registry=self._registry, job_id=job_id, low_priority=True, held=slot)
        reason = self.check_strict_decode(source, options=options)
        if reason == audio_identity.REASON_DECODE_ERROR and codec == "flac":
            ends = audio_identity.audio_end_candidates(source)
            if ends:
                logger.info("strict decode retried without a trailing tag for %s", uuid_id)
                retry = self.check_strict_decode(source, options=options, audio_end=ends[0])
                for end in ends[1:]:
                    if retry != audio_identity.REASON_DECODE_ERROR:
                        break
                    retry = self.check_strict_decode(source, options=options, audio_end=end)
                if retry in (
                    None,
                    audio_identity.REASON_DECODE_ERROR,
                    audio_identity.REASON_KILLED,
                ):
                    reason = retry
                else:
                    # No verdict from the retry: the first one (damaged) stands.
                    logger.info("strict decode retry for %s gave no verdict: %s", uuid_id, retry)
        if reason is None:
            return
        if reason == audio_identity.REASON_DECODE_ERROR:
            raise ConversionFailed(SOURCE_DAMAGED_ERROR, retryable=False)
        if reason == audio_identity.REASON_KILLED:
            self._raise_if_cancelled(library, job_id)
            if self._registry.closed:
                raise _StoppedByShutdown()
            raise ConversionFailed(AUDIO_CHECK_STOPPED_ERROR)
        logger.warning(
            "conversion audio check unavailable for %s: %s", uuid_id, f"strict decode {reason}"
        )

    def _verify_lossless(
        self,
        library: Library,
        uuid_id: str,
        job_id: int,
        source_side: _SourceSide | None,
        identity: AudioIdentity,
        slot: Slot,
    ) -> tuple[bool, _SourceSide | None]:
        """The check: ``(audio_unchanged, source_side)``. ``audio_unchanged`` is
        True when the PCM digest is unchanged (fingerprint kept), False when the
        check does not apply or cannot run. Raises ``ConversionFailed`` on a
        killed check, a source change or a digest mismatch.

        A stored source hash that disagrees with the converted audio in any way
        (digest or sample rate/channels) is not trusted yet: the source is hashed
        once more and the decision is made on the fresh hash. If it differs from
        the stored one, the identity row is marked stale (the stored hash did not
        describe this file) and the worker is woken; the returned source side then
        carries the new generation. Then, with different parameters the check is
        skipped (a real parameter change), with the same digest it passes, and
        otherwise it fails. A re-hash that cannot run (and was
        not killed) leaves the mismatch unexplained: the identity row is marked
        stale so it is recomputed, and the job fails as unverified. When the
        source digest was unusable from the start, nothing was compared and the
        check is simply unavailable. A hash computed in this job is trusted: a
        parameter change skips the check and a digest mismatch fails at once."""
        if source_side is None:
            return False, None
        source_hash, generation = source_side.exact, source_side.generation
        temp_hash = identity.exact
        for exact in (source_hash, temp_hash):
            if not isinstance(exact, ExactAudioHash):
                reason = "unsupported" if exact.state == "unsupported" else exact.reason
                if reason == audio_identity.REASON_KILLED:
                    self._raise_if_cancelled(library, job_id)
                    if self._registry.closed:
                        raise _StoppedByShutdown()
                    raise ConversionFailed(AUDIO_CHECK_STOPPED_ERROR)
        if not isinstance(temp_hash, ExactAudioHash) and getattr(temp_hash, "reason", None) in (
            audio_identity.REASON_DECODE_ERROR,
            audio_identity.REASON_PROBE_ERROR,
            audio_identity.REASON_OUTPUT_ERROR,
        ):
            raise ConversionFailed(AUDIO_UNREADABLE_ERROR)
        if not isinstance(source_hash, ExactAudioHash):
            return self._check_unavailable(uuid_id, source_hash, source_side)
        if not isinstance(temp_hash, ExactAudioHash):
            return self._check_unavailable(uuid_id, temp_hash, source_side)
        if not source_side.stored:
            if not self._same_parameters(source_hash, temp_hash):
                self._skip_check(uuid_id, "parameter change")
                return False, source_side
            if self._generation(library, uuid_id) != generation:
                raise ConversionFailed(TRACK_CHANGED_ERROR)
            if audio_identity.exact_match(source_hash, temp_hash):
                return True, source_side
            raise ConversionFailed(AUDIO_MISMATCH_ERROR, retryable=False)
        if self._generation(library, uuid_id) != generation:
            raise ConversionFailed(TRACK_CHANGED_ERROR)
        if self._same_parameters(source_hash, temp_hash) and audio_identity.exact_match(
            source_hash, temp_hash
        ):
            return True, source_side
        fresh = self.compute_identity(
            source_side.path,
            source_side.codec,
            options=ToolOptions(registry=self._registry, job_id=job_id, held=slot),
        ).exact
        if not isinstance(fresh, ExactAudioHash):
            if getattr(fresh, "reason", None) == audio_identity.REASON_KILLED:
                self._raise_if_cancelled(library, job_id)
                if self._registry.closed:
                    raise _StoppedByShutdown()
                raise ConversionFailed(AUDIO_CHECK_STOPPED_ERROR)
            # The stored digest disagreed with the converted audio and nothing
            # clears that: mark the stored identity stale so it is recomputed,
            # and fail so the original is kept.
            logger.warning("conversion audio check unavailable for %s: %s", uuid_id, fresh.reason)
            self._mark_identity_stale(library, uuid_id, generation)
            raise ConversionFailed(AUDIO_UNVERIFIED_ERROR)
        if (
            fresh.digest != source_hash.digest
            or fresh.sample_rate_hz != source_hash.sample_rate_hz
            or fresh.channels != source_hash.channels
        ):
            # Another writer's bump during the re-hash is a track change, never
            # absorbed: the mark must be the only bump (generation + 1).
            self._mark_identity_stale(library, uuid_id, generation)
            expected = not_none(generation, "a stored hash's generation") + 1
            if self._generation(library, uuid_id) != expected:
                raise ConversionFailed(TRACK_CHANGED_ERROR)
            source_side = replace(source_side, generation=expected)
        if not self._same_parameters(fresh, temp_hash):
            self._skip_check(uuid_id, "parameter change")
            return False, source_side
        if audio_identity.exact_match(fresh, temp_hash):
            return True, source_side
        raise ConversionFailed(AUDIO_MISMATCH_ERROR, retryable=False)

    @staticmethod
    def _same_parameters(source: ExactAudioHash, converted: ExactAudioHash) -> bool:
        return (
            source.sample_rate_hz is not None
            and source.channels is not None
            and source.sample_rate_hz == converted.sample_rate_hz
            and source.channels == converted.channels
        )

    @staticmethod
    def _check_unavailable(
        uuid_id: str, exact: ExactUnavailable, source_side: _SourceSide
    ) -> tuple[bool, _SourceSide | None]:
        reason = "unsupported" if exact.state == "unsupported" else exact.reason
        logger.warning("conversion audio check unavailable for %s: %s", uuid_id, reason)
        return False, source_side

    def _mark_identity_stale(self, library: Library, uuid_id: str, generation: int | None) -> None:
        if self._generation(library, uuid_id) != generation:
            raise ConversionFailed(TRACK_CHANGED_ERROR)
        library.mark_audio_identity_stale(uuid_id, "settle")
        self._notify_identity()

    def _notify_identity(self) -> None:
        if self.identity_signal is not None:
            self.identity_signal.notify()

    def _evict(self, uuid_id: str) -> None:
        # Lazy re-warm: the next stream re-encodes from the new master.
        evict_track_caches(uuid_id, self.cache, self.default_cache)

    def _raise_if_cancelled(self, library: Library, job_id: int) -> None:
        job = library.get_conversion_job(job_id)
        if job is not None and job["status"] == "cancelled":
            raise ConversionFailed(_CANCELLED_REASON)


def reconcile_conversion_jobs(database: Database, staging_dir: Path) -> None:
    """Startup pass, run AFTER reconcile_journal: no worker thread survives
    a process restart, so any conversion_jobs row still 'running' is
    orphaned -- flip it to failed (the master is untouched: conversion only
    writes temps until its commit, which also marks the job done). Then
    sweep every staged temp (conversion or master edit) that no journal row
    owns any more (a crash before the commit leaves them behind).

    A hard-killed server leaves its conversion ffmpeg running (each has its
    own session), still writing a temp this sweep deletes. Start-up kills
    those before it comes here (``main``: ``kill_orphaned_ffmpeg`` over every
    internal dir, staging among them, before any ffmpeg of this process
    exists); this function lists no processes itself."""
    for job in database.list_conversion_jobs_with_status("running", owner_id=ANY_OWNER):
        database.mark_conversion_job_failed(
            job["id"], INTERRUPTED_ERROR, owner_id=job["owner_id"], retryable=True
        )
    owned = {
        e["temp_path"] for e in database.list_journal_entries(owner_id=ANY_OWNER) if e["temp_path"]
    }
    if not staging_dir.is_dir():
        return
    for path in staging_dir.iterdir():
        if (".convert." in path.name or ".tagged." in path.name or ".edit." in path.name) and str(
            path
        ) not in owned:
            _remove_staged_entry(path)


def _remove_staged_entry(path: Path) -> None:
    """Remove a regular file or a symbolic link (its name, never its target);
    leave anything else (a folder). Never raises: one entry never stops startup."""
    try:
        mode = os.lstat(path).st_mode
        if stat.S_ISREG(mode) or stat.S_ISLNK(mode):
            path.unlink(missing_ok=True)
    except OSError as e:
        logger.warning("staging sweep skipped an entry: %s", type(e).__name__)
