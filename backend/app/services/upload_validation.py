"""Upload validation: the probe of a received upload, its detected metadata,
and the bounded validation worker (``UploadValidationWorker``)."""

import functools
import itertools
import json
import logging
import os
import sqlite3
import time
from collections.abc import Callable, Hashable, Iterable, Mapping, Sequence
from dataclasses import replace
from enum import StrEnum
from pathlib import Path
from typing import TYPE_CHECKING, Any, NoReturn, Protocol

from app.config import Settings
from app.core.disk_full import is_disk_full
from app.core.fast_upload import ExactMatchTags, FastDecision
from app.core.invariant import not_none
from app.core.job_runtime import CancelToken, CancelTokens
from app.core.operator_log import operator_logger
from app.core.sqlite_busy import is_sqlite_busy
from app.core.upload_states import HoldReason
from app.database.core import FINGERPRINT_COLUMNS, IDENTITY_COLUMNS, tag_match_key
from app.database.database import Database
from app.services import audio_identity, upload_errors
from app.services.audio_identity import (
    AudioIdentity,
    ExactAudioHash,
    ExactUnavailable,
    FingerprintIdentity,
    FingerprintUnavailable,
    identity_from_columns,
    identity_to_columns,
)
from app.services.duplicate_detection import (
    DuplicateMatch,
    DuplicateReport,
    LayerCoverage,
    MatcherParams,
    StagedIdentity,
    StagedRef,
    TrackRef,
    _compare_prints,
    _fingerprint_matches,
    _rank_key,
    coverage,
    exact_upload_matches,
    merge_duplicate_report,
    prepare_fingerprint,
)
from app.services.ffmpeg_runner import (
    NO_OPTIONS,
    CaptureResult,
    FfmpegProcessRegistry,
    ToolOptions,
    run_capture,
)
from app.services.identity_reasons import (
    REASON_INTERNAL_ERROR,
    REASON_KILLED,
    REASON_OUTPUT_ERROR,
    REASON_TIMEOUT,
    REASON_TOOL_MISSING,
    reason_for_capture_exception,
    reason_for_exit,
)
from app.services.matching_helper import MatchingHelper, MatchingUnavailable
from app.services.media_input import UPLOAD_PROBE_ARGS, demuxer_for
from app.services.metadata import METADATA_PROBE_MAX_STDOUT_BYTES, build_track_metadata
from app.services.path_sanitize import assert_within
from app.services.upload_journal import commit_journal_fields, validated_extension

# Importing upload_receipt also registers the upload_items job table.
from app.services.upload_receipt import (
    ReceiptFiles,
    discard_child_files,
    owner_dir,
    release_staged_source,
    remove_verified,
)
from app.services.work_pool import (
    WIDE_DECODE_SLOTS,
    Slot,
    SourceLevel,
    UserTurns,
    WorkLevel,
    WorkPool,
    WorkSource,
    needs_wide_decode,
)
from app.services.worker_thread import PooledPollingWorker

if TYPE_CHECKING:
    from app.services.fingerprinter import Fingerprinter
    from app.services.waiting_work import WaitingWork

log = logging.getLogger(__name__)

_ZIP_MAGIC = (b"PK\x03\x04", b"PK\x05\x06")
# The operator's one line when a file check's failure waits for the full database.
_UNRECORDED_CHECK_LINE = (
    "An upload's file check could not be recorded now (the disk is full); it is tried again later."
)
# The same when a later try met a database still busy.
_UNRECORDED_CHECK_BUSY_LINE = (
    "An upload's file check could not be recorded now (the database was busy); "
    "it is tried again later."
)

PROBE_TIMEOUT_S = 30
# The library probe's bound for the same file: a large tag block is no reason to refuse it.
PROBE_MAX_STDOUT_BYTES = METADATA_PROBE_MAX_STDOUT_BYTES

# (ffprobe format_name, codec_name) -> MIME. The server's probe is the only
# authority: the filename and the client's content type are never consulted.
_MP4_FORMAT = "mov,mp4,m4a,3gp,3g2,mj2"
_SUPPORTED_MIME: dict[tuple[str | None, str | None], str] = {
    ("flac", "flac"): "audio/flac",
    ("mp3", "mp3"): "audio/mpeg",
    ("wav", "pcm_s16le"): "audio/wav",
    ("wav", "pcm_s24le"): "audio/wav",
    ("wav", "pcm_f32le"): "audio/wav",
    (_MP4_FORMAT, "aac"): "audio/mp4",
    (_MP4_FORMAT, "alac"): "audio/mp4",
}


class ValidationFailed(Exception):
    """The item fails validation with ``error`` (an UploadError)."""

    def __init__(self, error: upload_errors.UploadError) -> None:
        super().__init__(error.code)
        self.error = error


class ValidationInterrupted(Exception):
    """A process step was killed (stop or cancel): no verdict, write nothing."""


class CheckOutcome(StrEnum):
    """What one checker step returns."""

    IDLE = "idle"
    BUSY = "busy"
    STALE = "stale"
    FAILED = "failed"
    ERROR = "error"
    CANCELLED = "cancelled"
    INTERRUPTED = "interrupted"
    REVIEW_READY = "review_ready"
    EXPANDED = "expanded"
    DUPLICATE = "duplicate"
    COMMITTING = "committing"


class ZipHandler(Protocol):
    def __call__(
        self, claimed: dict, *, token: CancelToken, stopping: Callable[[], bool]
    ) -> CheckOutcome: ...


_Decide = Callable[[Sequence[ExactMatchTags], str], FastDecision]
_CommitFields = Callable[[dict, str, str], dict]
_Check = Callable[[sqlite3.Connection, sqlite3.Row, list[sqlite3.Row]], str]
_ReadRows = Callable[[], list[sqlite3.Row]]
_Outside = tuple[AudioIdentity, DuplicateReport]


# Outcomes of a step that wrote no finish and no failure.
_NOT_WORK_DONE = frozenset(
    {
        CheckOutcome.IDLE,
        CheckOutcome.BUSY,
        CheckOutcome.STALE,
        CheckOutcome.CANCELLED,
        CheckOutcome.INTERRUPTED,
        CheckOutcome.ERROR,
    }
)


def validation_token_key(owner_id: int, item_uuid: str) -> tuple[str, int, str]:
    """The cancel-token key of a validation step. Distinct from the receipt's
    ``(owner_id, item_uuid)`` so the two never share (or discard) a token."""
    return ("upload-validation", owner_id, item_uuid)


def _fail_for_reason(reason: str) -> NoReturn:
    if reason == REASON_KILLED:
        raise ValidationInterrupted()
    if reason == REASON_TIMEOUT:
        raise ValidationFailed(upload_errors.probe_timeout())
    if reason == REASON_TOOL_MISSING:
        raise ValidationFailed(upload_errors.probe_unavailable())
    if reason == REASON_INTERNAL_ERROR:
        raise ValidationFailed(upload_errors.upload_validation_failed())
    raise ValidationFailed(upload_errors.upload_invalid_audio())


def probe_upload(
    path: Path,
    *,
    timeout_s: float = PROBE_TIMEOUT_S,
    options: ToolOptions = NO_OPTIONS,
    run: Callable[..., CaptureResult] = run_capture,
) -> dict:
    """Probe ``path`` and return the detected-metadata JSON v1 dict; unknown is null. Raises
    ValidationFailed (typed item error) or ValidationInterrupted. The probe of staged bytes always
    runs at low priority, whatever ``options`` say. The command restricts its own input
    (``UPLOAD_PROBE_ARGS``): it never reads ``options.input_format``."""
    options = replace(options, low_priority=True)
    cmd = [
        "ffprobe",
        "-v",
        "error",
        "-hide_banner",
        "-show_streams",
        "-show_format",
        "-of",
        "json",
        *UPLOAD_PROBE_ARGS,
        str(path),
    ]
    try:
        result = run(
            cmd, timeout_s=timeout_s, max_stdout_bytes=PROBE_MAX_STDOUT_BYTES, options=options
        )
    # Reason: Any capture failure is mapped to its reason and raised as a validation failure.
    except Exception as e:  # noqa: BLE001
        _fail_for_reason(reason_for_capture_exception(e)[0])
    if result.returncode != 0:
        reason = reason_for_exit(result.returncode)
        if result.returncode < 0 and reason != REASON_KILLED:
            # Another signal (a service stop, a crash) says nothing about the file:
            # retryable, and the source is kept.
            raise ValidationFailed(upload_errors.upload_validation_failed())
        _fail_for_reason(reason)

    try:
        data = json.loads(result.stdout)
    except ValueError:
        data = None
    if not isinstance(data, dict):
        raise ValidationFailed(upload_errors.upload_invalid_audio())
    try:
        meta = build_track_metadata(data)
    except (AttributeError, TypeError):
        meta = None
    if meta is None:
        raise ValidationFailed(upload_errors.upload_invalid_audio())

    fmt = data.get("format")
    container = fmt.get("format_name") if isinstance(fmt, dict) else None
    mime = _SUPPORTED_MIME.get((container, meta.codec))
    if mime is None:
        raise ValidationFailed(upload_errors.upload_unsupported_audio())

    return {
        "v": 1,
        "container": container,
        "codec": meta.codec,
        "mime": mime,
        "duration_s": meta.duration,
        "bitrate_kbps": meta.bitrate_kbps,
        "sample_rate_hz": meta.sample_rate_hz,
        "channels": meta.channels,
        "has_album_art": bool(meta.has_album_art),
        "tags": {
            "title": meta.title,
            "artist": meta.artist,
            "album": meta.album,
            "album_artist": meta.album_artist,
            "date": meta.date,
            "year": meta.year,
            "genre": meta.genre,
            "track_number": meta.track_number,
            "disc_number": meta.disc_number,
        },
    }


def staged_identity_columns(identity: AudioIdentity) -> dict:
    """The audio identity columns plus the writer-owned fingerprint state: a
    print that was not computed is stored ``unavailable`` (or ``failed`` with
    its reason); every column is present, unknown is None."""
    stored = identity_to_columns(identity)
    columns = dict.fromkeys((*IDENTITY_COLUMNS, *FINGERPRINT_COLUMNS, "fp_failure_reason"))
    columns.update(stored)
    if "fp_state" not in stored:
        if isinstance(identity.fingerprint, FingerprintUnavailable):
            columns["fp_state"] = "failed"
            columns["fp_failure_reason"] = identity.fingerprint.reason
        else:
            columns["fp_state"] = "unavailable"
    return columns


def staged_identity_from_row(row: Mapping[str, Any]) -> AudioIdentity:
    """Read a stored identity back through ``identity_from_columns``. A stored
    ``failed`` print reads as FingerprintUnavailable(reason); a malformed print
    is rewritten as a failed ``output_error`` print (never an item failure). A
    malformed exact layer raises ValueError."""
    try:
        identity = identity_from_columns(row)
    except ValueError:
        # Raises again if the exact layer is the malformed part.
        identity = identity_from_columns({**row, "fp_state": None})
        return replace(identity, fingerprint=FingerprintUnavailable(REASON_OUTPUT_ERROR))
    if row.get("fp_state") == "failed":
        return replace(
            identity,
            fingerprint=FingerprintUnavailable(row.get("fp_failure_reason") or REASON_OUTPUT_ERROR),
        )
    return identity


_REPORT_VERSION = 1
_LAYER_KEYS = ("subject_state", "library_pending", "library_failed", "library_not_comparable")


def _layer_to_json(layer: LayerCoverage) -> dict:
    return {
        "subject_state": layer.subject_state,
        "library_pending": layer.library_pending,
        "library_failed": layer.library_failed,
        "library_not_comparable": layer.library_not_comparable,
    }


def _layer_from_json(data: object) -> LayerCoverage:
    if not isinstance(data, dict) or set(data) != set(_LAYER_KEYS):
        raise ValueError("malformed duplicate report layer")
    values = [data[k] for k in _LAYER_KEYS]
    counts_ok = all(v is None or type(v) is int for v in values[1:])
    if not isinstance(values[0], str) or not counts_ok:
        raise ValueError("malformed duplicate report layer")
    return LayerCoverage(*values)


def duplicate_report_to_json(report: DuplicateReport | None) -> str:
    """Refs only. ``None`` (a finder error) is stored as the failed report."""
    if report is None:
        return json.dumps(
            {
                "v": _REPORT_VERSION,
                "status": "failed",
                "exact": None,
                "fingerprint": None,
                "matches": [],
            }
        )
    matches = []
    for m in report.matches:
        if isinstance(m.subject, TrackRef):
            ref, ref_id = "library_track", m.subject.uuid_id
        else:
            ref, ref_id = "staged_item", m.subject.item_uuid
        matches.append({"ref": ref, "id": ref_id, "kind": m.kind, "band": m.band, "score": m.score})
    return json.dumps(
        {
            "v": _REPORT_VERSION,
            "status": "complete",
            "exact": _layer_to_json(report.exact),
            "fingerprint": _layer_to_json(report.fingerprint),
            "matches": matches,
        }
    )


def duplicate_report_from_json(text: str) -> DuplicateReport | None:
    """Inverse of ``duplicate_report_to_json``; None for a failed report.
    Raises ValueError for anything in an unknown version or shape."""
    data = json.loads(text)  # JSONDecodeError is a ValueError
    if not isinstance(data, dict) or data.get("v") != _REPORT_VERSION:
        raise ValueError("unknown duplicate report version")
    status = data.get("status")
    if status == "failed":
        return None
    if status != "complete":
        raise ValueError("unknown duplicate report status")
    raw_matches = data.get("matches")
    if not isinstance(raw_matches, list):
        raise ValueError("malformed duplicate report matches")
    matches = []
    for m in raw_matches:
        if not isinstance(m, dict):
            raise ValueError("malformed duplicate report match")
        ref_id = m.get("id")
        if not isinstance(ref_id, str):
            raise ValueError("malformed duplicate report ref id")
        if m.get("ref") == "library_track":
            subject = TrackRef(ref_id)
        elif m.get("ref") == "staged_item":
            subject = StagedRef(ref_id)
        else:
            raise ValueError("unknown duplicate report ref")
        if not {"kind", "band", "score"} <= set(m):
            raise ValueError("malformed duplicate report match")
        matches.append(DuplicateMatch(subject, m["kind"], m["band"], m["score"]))
    return DuplicateReport(
        exact=_layer_from_json(data.get("exact")),
        fingerprint=_layer_from_json(data.get("fingerprint")),
        matches=tuple(matches),
    )


def _staged_subjects(rows: Iterable[sqlite3.Row]) -> list[StagedIdentity]:
    """The waiting items' identity rows as finder subjects; an unreadable row is skipped."""
    subjects = []
    for row in rows:
        try:
            subjects.append(
                StagedIdentity(StagedRef(row["item_uuid"]), staged_identity_from_row(dict(row)))
            )
        except ValueError as e:
            log.warning("staged identity unreadable, skipped: %s", type(e).__name__)
    return subjects


def _fingerprint_second_look(
    identity: AudioIdentity, newer: Sequence[StagedIdentity], params: MatcherParams
) -> list[DuplicateMatch]:
    """The item's own print compared with the waiting items that finished while
    its report was computed, by the finder's one rule."""
    subject = identity.fingerprint
    if not isinstance(subject, FingerprintIdentity) or subject.state != "current" or not newer:
        return []
    prepared = prepare_fingerprint(subject.items)
    found = []
    for staged in newer:
        other = staged.identity.fingerprint
        if not isinstance(other, FingerprintIdentity) or other.state != "current":
            continue
        other_s = not_none(other.duration_s, "a current print's duration")
        hit = _compare_prints(subject, prepared, other.algorithm, other_s, other.items, params)
        if hit is not None:
            found.append(DuplicateMatch(staged.ref, "fingerprint", hit[0], hit[1]))
    return found


def decide_fast_upload(
    *,
    exact_matches: Sequence[ExactMatchTags],
    detected_tags: Mapping[str, Any] | None,
    exact_state: str,
    report_ok: bool,
    extension: str | None,
) -> FastDecision:
    """What to do with a checked file of an Import without review upload; pure, so a Retry
    meets the same rules. A library track with the same audio and the same title, artist and
    album skips it; same audio with other tags, missing tags or an incomplete check holds it
    (``HoldReason``); anything else is imported."""
    tags = detected_tags or {}
    file_key = tuple(tag_match_key(tags.get(name)) for name in ("title", "artist", "album"))
    for match in exact_matches:
        if (
            tuple(tag_match_key(value) for value in (match.title, match.artist, match.album))
            == file_key
        ):
            return FastDecision("skip", track_uuid=match.track_uuid)
    if exact_matches:
        return FastDecision("hold", hold_reason=HoldReason.SAME_AUDIO_OTHER_TAGS)
    if file_key[0] is None or (
        file_key[1] is None and tag_match_key(tags.get("album_artist")) is None
    ):
        return FastDecision("hold", hold_reason=HoldReason.NEEDS_TAGS)
    if exact_state != "current" or not report_ok or extension is None:
        return FastDecision("hold", hold_reason=HoldReason.CHECK_INCOMPLETE)
    return FastDecision("commit")


def upload_check_level(database: Database, *, boot_id: str) -> str | None:
    """The check queue's level as the checkers' claim sees it: the ZIPs waiting
    for an unpack slot are passed over."""
    from app.services import upload_zip  # upload_zip imports this module

    return database.check_queue_level(boot_id=boot_id, exclude=upload_zip.unpack_slots.waiting())


class UploadValidationWorker(PooledPollingWorker[dict]):
    """One upload checker. Each step takes a pool slot at the level of the
    ``upload_check`` source, claims an item at that level, probes it, computes
    its identity and finishes it in one transaction; then, after the slot is
    released, it refreshes the source. ``process_one()`` alone claims at any
    level with no slot. With a pool, ``sources`` (the one dict of upload
    sources) and ``turns`` (the checkers' one shared ``UserTurns``) are
    required."""

    thread_name = "upload-validation-worker"
    job_kind = "upload-validation"

    def __init__(
        self,
        database: Database,
        *,
        uploads_root: Path,
        boot_id: str,
        tokens: CancelTokens,
        registry: FfmpegProcessRegistry,
        fingerprinter: "Fingerprinter | None",
        params: MatcherParams | None = None,
        clock: Callable[[], float] = time.time,
        probe: Callable[..., dict] = probe_upload,
        compute_identity: Callable[..., AudioIdentity] = audio_identity.compute_identity,
        zip_handler: ZipHandler | None = None,
        idle_poll_s: float = 5.0,
        settings: Settings,
        pool: WorkPool | None = None,
        instance: int = 0,
        sources: Mapping[str, SourceLevel] | None = None,
        turns: UserTurns | None = None,
        matching_helper: MatchingHelper | None = None,
        identity_worker_enabled: bool = True,
        waiting_work: "WaitingWork | None" = None,
    ) -> None:
        if pool is None:
            level = WorkLevel.BULK
        elif sources is None or turns is None:
            raise ValueError("a pooled upload checker needs the shared sources and turns")
        else:
            level = sources["upload_check"]
        super().__init__(
            pool=pool,
            source=WorkSource.UPLOAD_CHECK,
            instance=instance,
            level=level,
            idle_poll_s=idle_poll_s,
            kill_registry=registry,
        )
        # The application's list of waiting work (None: an outcome the database
        # refused to record is given back, and the item is checked again).
        self.waiting_work = waiting_work
        # Failures the full database did not let this worker record, by list key:
        # (claimed, error, path). Only this worker's thread reads or changes it.
        self._unrecorded: dict[Hashable, tuple[dict, upload_errors.UploadError, Path | None]] = {}
        self._outcome_waits = False  # this step's failure waits on the list
        self._sources = sources
        self._turns = turns
        # None only for a worker built directly by a test: it then compares
        # prints in this process. A worker given a helper sends its library
        # lookup to the helper; its second look, inside the write transaction,
        # still compares in this process, against the few waiting prints that
        # finished during this check.
        self._matching_helper = matching_helper
        self._database = database
        self._uploads_root = uploads_root
        self._boot_id = boot_id
        self._tokens = tokens
        self._registry = registry
        self._fingerprinter = fingerprinter
        # With the identity worker off nothing would compute a fast item's print later.
        self._identity_worker_enabled = identity_worker_enabled
        self._params = params or MatcherParams.from_settings(settings)
        self._clock = clock
        self._probe = probe
        self._compute_identity = compute_identity
        self._zip_handler = zip_handler
        self._steps = itertools.count(1)
        self._step_token = None  # the cancel token of the item this step checks

    def _check_under_lock(self, claimed: dict, outside: _Outside | None) -> _Check:
        """Built outside, run inside ``finish_upload_validation``: redoes the
        exact lookups and compares the prints that finished meanwhile; the
        outside report (None: the finder failed) supplies the rest."""
        owner, item = claimed["owner_id"], claimed["item_uuid"]

        def check(
            conn: sqlite3.Connection, own_row: sqlite3.Row, newer_rows: list[sqlite3.Row]
        ) -> str:
            if outside is None:
                return duplicate_report_to_json(None)
            identity, report = outside
            try:
                exact = exact_upload_matches(conn, identity, owner, item)
                newer = []
                if report.fingerprint.subject_state != "failed":
                    # A layer that could not be compared holds no fingerprint match.
                    newer = _fingerprint_second_look(
                        identity, _staged_subjects(newer_rows), self._params
                    )
                merged = merge_duplicate_report(report, exact, newer)
            # Reason: The duplicate finder is advisory: the item stays reviewable.
            except Exception as e:
                if is_sqlite_busy(e):
                    raise
                log.warning("duplicate finder failed: %s", type(e).__name__)
                merged = None
            return duplicate_report_to_json(merged)

        return check

    def _fast_upload(
        self, claimed: dict, detected_json: str, stored: Mapping[str, Any]
    ) -> tuple[_Decide, _CommitFields]:
        """The ``decide`` and ``commit_fields`` handed to
        ``finish_upload_validation`` for an item of an Import without review
        upload: ``decide`` runs ``decide_fast_upload`` on the library copies and
        the report found under the lock, with the file's tags, its exact state
        and its extension; ``commit_fields`` freezes a server-made commit: empty
        edits, no tags written, nothing acknowledged."""
        detected = json.loads(detected_json)

        def decide(exact_matches: Sequence[ExactMatchTags], report_json: str) -> FastDecision:
            return decide_fast_upload(
                exact_matches=exact_matches,
                detected_tags=detected.get("tags"),
                exact_state=stored["exact_state"],
                report_ok=json.loads(report_json)["status"] == "complete",
                extension=validated_extension(detected),
            )

        def commit_fields(row: dict, operation_uuid: str, new_uuid: str) -> dict:
            return commit_journal_fields(
                row,
                owner_id=claimed["owner_id"],
                uploads_root=self._uploads_root,
                operation_uuid=operation_uuid,
                edits={},
                write_tags=False,
                acknowledged={},
                new_uuid=new_uuid,
            )

        return decide, commit_fields

    def _outside_report(
        self,
        conn: sqlite3.Connection,
        claimed: dict,
        identity: AudioIdentity,
        *,
        extra_subjects: Callable[[], Sequence[StagedIdentity]],
    ) -> DuplicateReport:
        """The duplicate report computed before ``finish_upload_validation``, on
        a read connection: both exact lookups, the fingerprint layer and the
        coverage counts. ``extra_subjects`` reads the waiting items' identities
        and is called only by the finder that compares them itself."""
        owner, item = claimed["owner_id"], claimed["item_uuid"]
        exact = identity.exact
        exact_matches = exact_upload_matches(conn, identity, owner, item)
        seen = {m.subject for m in exact_matches}
        if self._exact_layer_only(claimed):
            # The exact layer only: no fingerprint lookup and no coverage scan.
            # What was not computed is unknown, never zero.
            exact_state = "current" if isinstance(exact, ExactAudioHash) else exact.state
            return DuplicateReport(
                exact=LayerCoverage(exact_state, None, None, None),
                fingerprint=LayerCoverage("not_run", None, None, None),
                matches=tuple(sorted(exact_matches, key=_rank_key)),
            )
        # One comparison loop at a time: the matcher token, taken under the slot.
        token = self.live_pool().matcher_token if self.slot is not None else None
        if token is not None and not token.take(self._token_wait_stops):
            raise ValidationInterrupted("stopped while waiting for the matcher token")
        unavailable = False
        try:
            if self._matching_helper is None:
                found = _fingerprint_matches(
                    conn, identity.fingerprint, owner, frozenset(), extra_subjects(), self._params
                )
            else:
                found, unavailable = self._matches_from_helper(
                    self._matching_helper, owner, item, identity
                )
            fp_matches = [m for m in found if m.subject not in seen]
        finally:
            if token is not None:
                token.release()
        exact_cov, fp_cov = coverage(conn, identity, owner, frozenset())
        if unavailable:
            # The layer could not be compared: never "no duplicates found".
            fp_cov = replace(fp_cov, subject_state="failed")
        return DuplicateReport(
            exact=exact_cov,
            fingerprint=fp_cov,
            matches=tuple(sorted(exact_matches + fp_matches, key=_rank_key)),
        )

    def _matches_from_helper(
        self, helper: MatchingHelper, owner: int, item: str, identity: AudioIdentity
    ) -> tuple[list[DuplicateMatch], bool]:
        """The fingerprint matches from the helper, and whether the request
        failed. The caller holds the matcher token. The helper reads the owner's
        waiting prints itself, so only this item's print is sent."""
        subject = identity.fingerprint
        if not isinstance(subject, FingerprintIdentity) or subject.state != "current":
            return [], False
        try:
            return helper.match(
                owner_id=owner,
                subject_print=subject,
                params=self._params,
                exclude=frozenset(),
                staged=item,
            ), False
        except MatchingUnavailable as e:
            # A stop closes the helper: the item is checked again, nothing written.
            if self._stop.is_set() or self._stop_hit_step:
                raise ValidationInterrupted("stopped during the fingerprint comparison") from e
            if isinstance(e.__cause__, sqlite3.OperationalError) and is_sqlite_busy(e.__cause__):
                raise e.__cause__ from None
            return [], True

    def _exact_layer_only(self, claimed: dict) -> bool:
        """A fast item is checked on its exact layer only, when the identity
        worker will compute its print later."""
        return bool(claimed["auto_import"]) and self._identity_worker_enabled

    def _identity_columns(self, identity: AudioIdentity) -> dict:
        columns = staged_identity_columns(identity)
        # Store only what reads back: a print that would not is kept as failed.
        return staged_identity_columns(staged_identity_from_row(columns))

    def _probe_step(self, path: Path, *, job_id: Hashable, slot: Slot | None = None) -> dict:
        return self._probe(
            path,
            options=ToolOptions(
                registry=self._registry, job_id=job_id, low_priority=True, held=slot
            ),
        )

    def _compute(
        self,
        path: Path,
        detected: dict,
        job_id: Hashable,
        *,
        fast: bool = False,
        slot: Slot | None = None,
    ) -> AudioIdentity:
        # A fast item's print is computed later, by the identity worker.
        fingerprinter = None if fast else self._fingerprinter
        try:
            return self._compute_identity(
                path,
                detected["codec"],
                fingerprinter=fingerprinter,
                known_duration_s=detected["duration_s"],
                params=self._params,
                options=ToolOptions(
                    registry=self._registry,
                    job_id=job_id,
                    low_priority=True,
                    input_format=demuxer_for(detected["container"]),
                    held=slot,
                ),
            )
        except ValidationInterrupted:
            raise
        # Reason: The identity is advisory: the item stays reviewable.
        except Exception as e:  # noqa: BLE001
            log.warning("identity computation failed: %s", type(e).__name__)
            return AudioIdentity(
                exact=ExactUnavailable("failed", REASON_INTERNAL_ERROR),
                tool_versions=None,
                computed_at=int(self._clock()),
                fingerprint=(
                    FingerprintUnavailable(REASON_INTERNAL_ERROR)
                    if fingerprinter is not None
                    else None
                ),
            )

    def _fail(
        self, claimed: dict, error: upload_errors.UploadError, *, path: Path | None = None
    ) -> CheckOutcome:
        """End the item as failed (guarded, source and quota row kept). A
        non-retryable failure then gives the source back: remove the file and,
        only once it is verifiably gone, clear the path and release the quota
        row. A stale step (guard failed) never touches the file."""
        owner, item = claimed["owner_id"], claimed["item_uuid"]
        dropped = self._database.fail_upload_validation(
            owner_id=owner,
            item_uuid=item,
            boot_id=self._boot_id,
            review_version=claimed["review_version"],
            error_code=error.code,
            error_message=error.message,
            error_retryable=error.retryable,
            now=int(self._clock()),
        )
        if dropped is None:
            return CheckOutcome.STALE
        for child in dropped:  # the failed archive's staged children are not published
            try:
                if child["source_path"] is None:
                    # Its row is gone: a file left now waits for its batch folder to be pruned.
                    if not discard_child_files(ReceiptFiles(), self._uploads_root, owner, child):
                        operator_logger.warning(
                            "a failed archive's unpacked file could not be removed; "
                            "it is removed when its upload is pruned"
                        )
                else:  # published: its path and quota row go only once the file is gone
                    release_staged_source(
                        self._database,
                        item_uuid=child["item_uuid"],
                        path=Path(child["source_path"]),
                        files=ReceiptFiles(),
                        within=owner_dir(self._uploads_root, owner),
                        now=int(self._clock()),
                        from_states=("failed", "cancelled"),
                        owner_id=owner,
                        remove=remove_verified,
                    )
            # Reason: The failure is recorded either way; files left behind are only logged.
            except Exception as e:  # noqa: BLE001
                log.warning("failed archive child files not removed: %s", type(e).__name__)
        if not error.retryable and path is not None:
            try:  # the path was checked inside the owner's stage when the step read it
                release_staged_source(
                    self._database,
                    item_uuid=item,
                    path=path,
                    files=ReceiptFiles(),
                    within=owner_dir(self._uploads_root, owner),
                    now=int(self._clock()),
                    from_states=("failed",),
                    owner_id=owner,
                    remove=remove_verified,
                )
            # Reason: The failure is recorded either way; a source not released is only logged.
            except Exception as e:  # noqa: BLE001
                log.warning("failed upload source not released: %s", type(e).__name__)
        return CheckOutcome.FAILED

    def claim(self, level: WorkLevel | None) -> dict | None:
        """The next item at ``level`` (None: any level), users in turn."""
        from app.services import upload_zip  # upload_zip imports this module

        turns = self._turns
        return self._database.claim_upload_validation(
            boot_id=self._boot_id,
            level=None if level is None else WorkLevel(level).value,
            turns=None if turns is None else turns.order,
            served=None if turns is None else turns.served,
            exclude=upload_zip.unpack_slots.waiting(),
        )

    def give_back(self, claimed: dict) -> None:
        self._database.release_upload_validation_lease(
            owner_id=claimed["owner_id"], item_uuid=claimed["item_uuid"], boot_id=self._boot_id
        )

    def fail(self, claimed: dict, error: BaseException) -> CheckOutcome:
        return self._safe_fail(claimed, upload_errors.upload_validation_failed(), None)

    def process_one(self, *, level: WorkLevel | None = None, slot: Slot | None = None) -> object:
        outcome = super().process_one(level=level, slot=slot)
        self._job_ended = outcome not in _NOT_WORK_DONE
        self._step_ran = outcome not in (CheckOutcome.IDLE, CheckOutcome.BUSY)
        return outcome

    def run_step(self) -> None:
        self._job_ended = False
        self._step_ran = False
        self._zip_given_back = False
        wait_s = super().run_step()
        # After a step that claimed an item, once the slot is released and a ZIP
        # with no free unpack slot was given back: what is left to check.
        if (self._step_ran or self._zip_given_back) and self._sources is not None:
            self._refresh_own(self._sources["upload_check"])
        return wait_s

    def run(self, claimed: dict, slot: Slot | None) -> CheckOutcome:
        """One claimed item; raises only a busy database error (the base gives
        the lease back). Returns review_ready, duplicate, committing, failed,
        stale, interrupted, cancelled, error, or busy (a ZIP given back while
        no unpack slot is free)."""
        key = validation_token_key(claimed["owner_id"], claimed["item_uuid"])
        job_id = self.job_id(next(self._steps))
        outcome = CheckOutcome.ERROR
        self._outcome_waits = False
        try:
            token = self._tokens.register(key)
            token.on_cancel(lambda: self._registry.kill(job_id))
            self._stop_hit_step = False
            self._step_token = token
            outcome = self._run(claimed, job_id, token, slot)
        except Exception as e:
            if is_sqlite_busy(e):
                raise  # the base gives the lease back and tries again later
            log.warning("upload validation step failed: %s", type(e).__name__)
        finally:
            self._step_token = None
            self._tokens.discard(key)
        if self._outcome_waits:
            return outcome  # its failure waits on the list: the lease is kept
        if outcome in (
            CheckOutcome.STALE,
            CheckOutcome.CANCELLED,
            CheckOutcome.INTERRUPTED,
            CheckOutcome.ERROR,
            CheckOutcome.BUSY,
        ):
            # No result was written: give the lease back (a still-validating item
            # is queued again; a cancelled one carries no stale lease) through the
            # base's give-back, tried again while the database is busy; with a
            # slot, once it is released.
            self._give_back_after(claimed, slot)
        return outcome

    def _unfinished(self, token: CancelToken) -> CheckOutcome | None:
        """Why this step must write nothing, or None."""
        if token.cancelled:
            return CheckOutcome.CANCELLED
        if self._stop.is_set() or self._stop_hit_step:
            return CheckOutcome.INTERRUPTED
        return None

    def _token_wait_stops(self) -> bool:
        """The wait for the matcher token ends: the worker stops or the item
        being checked is cancelled."""
        step_token = self._step_token
        return self._stop.is_set() or (step_token is not None and step_token.cancelled)

    def _reweigh_stops(self, token: CancelToken) -> bool:
        """A wide re-weigh's wait ends: the worker stops or the item is
        cancelled (a closed pool ends the re-weigh by its own answer)."""
        return self._stop.is_set() or token.cancelled

    def _run(
        self, claimed: dict, job_id: Hashable, token: CancelToken, slot: Slot | None = None
    ) -> CheckOutcome:
        path = None
        try:
            source = Path(claimed["source_path"])
            assert_within(source, owner_dir(self._uploads_root, claimed["owner_id"]))
            path = source
            if not os.path.isfile(path):
                return self._safe_fail(
                    claimed,
                    upload_errors.upload_source_missing(
                        from_archive=claimed["parent_item_uuid"] is not None
                    ),
                    path=path,
                )
            now = int(self._clock())
            if claimed["detected_metadata"] is not None and claimed["has_identity"]:
                detected_json, columns = claimed["detected_metadata"], None
            else:
                found = self._identity_for(claimed, path, job_id, token, slot)
                if not isinstance(found, tuple):
                    return found
                detected_json, columns = found
            if (why := self._unfinished(token)) is not None:
                return why
            watermark = self._database.upload_identity_watermark()
            stored = (
                columns
                if columns is not None
                else self._database.upload_item_identity_row(
                    owner_id=claimed["owner_id"], item_uuid=claimed["item_uuid"]
                )
            )
            if stored is None:
                raise ValueError("stored upload identity missing")
            # An identity that does not read back raises.
            identity = staged_identity_from_row(stored)

            def report(conn: sqlite3.Connection, read_rows: _ReadRows) -> _Outside | None:
                # (identity, report), or None when the finder failed (advisory).
                try:
                    return identity, self._outside_report(
                        conn,
                        claimed,
                        identity,
                        extra_subjects=lambda: _staged_subjects(read_rows()),
                    )
                # Reason: The duplicate finder is advisory: the item stays reviewable.
                except Exception as e:
                    if isinstance(e, ValidationInterrupted) or is_sqlite_busy(e):
                        raise  # a stop or a busy database: write nothing
                    log.warning("duplicate finder failed: %s", type(e).__name__)
                    return None

            outside = self._database.upload_report_read(
                owner_id=claimed["owner_id"], item_uuid=claimed["item_uuid"], report=report
            )
            if (why := self._unfinished(token)) is not None:
                return why
            decide, commit_fields = (
                self._fast_upload(claimed, detected_json, stored)
                if claimed["auto_import"]
                else (None, None)
            )
            done = self._database.finish_upload_validation(
                owner_id=claimed["owner_id"],
                item_uuid=claimed["item_uuid"],
                boot_id=self._boot_id,
                review_version=claimed["review_version"],
                detected_metadata=detected_json,
                identity_columns=columns,
                check=self._check_under_lock(claimed, outside),
                watermark=watermark,
                now=now,
                decide=decide,
                commit_fields=commit_fields,
            )
            return self._after_finish(claimed, path, decide, done)
        except ValidationInterrupted:
            # A stop or a cancel killed the process; anything else killed it from
            # outside and is a retryable failure of the item.
            if (why := self._unfinished(token)) is not None:
                return why
            return self._safe_fail(claimed, upload_errors.upload_validation_failed(), None)
        except ValidationFailed as e:
            return self._safe_fail(claimed, e.error, path)
        except Exception as e:
            if is_sqlite_busy(e):
                raise  # a busy database is a retry, never the item's failure
            log.warning("upload validation step failed: %s", type(e).__name__)
            return self._safe_fail(claimed, upload_errors.upload_validation_failed(), None)

    def _identity_for(
        self, claimed: dict, path: Path, job_id: Hashable, token: CancelToken, slot: Slot | None
    ) -> tuple[str, dict] | CheckOutcome:
        """``(detected_json, identity columns)`` from the probe and the identity
        computation, or the step's outcome when it ends here."""
        with open(path, "rb") as handle:
            magic = handle.read(4)
        if magic in _ZIP_MAGIC:
            if self._zip_handler is not None:
                return self._expand(claimed, token, slot, self._zip_handler)
            return self._safe_fail(claimed, upload_errors.upload_archive_unsupported(), path)
        detected = self._process_step(self._probe_step, path, job_id=job_id, slot=slot)
        if (why := self._unfinished(token)) is not None:
            return why
        # A wide decode is ahead: ask again for more slots, keeping the claim.
        if (
            slot is not None
            and needs_wide_decode(detected.get("codec"))
            and not slot.reweigh(WIDE_DECODE_SLOTS, should_stop=lambda: self._reweigh_stops(token))
        ):
            return self._unfinished(token) or CheckOutcome.INTERRUPTED
        fast = self._exact_layer_only(claimed)
        columns = self._identity_columns(
            self._process_step(self._compute, path, detected, job_id=job_id, fast=fast, slot=slot)
        )
        return json.dumps(detected), columns

    def _after_finish(
        self,
        claimed: dict,
        path: Path,
        decide: _Decide | None,
        done: bool | FastDecision | None,
    ) -> CheckOutcome:
        if not done:
            return CheckOutcome.STALE
        if decide is not None and isinstance(done, FastDecision) and done.outcome == "skip":
            self._release_skipped(claimed, path)
            return CheckOutcome.DUPLICATE
        if decide is not None and isinstance(done, FastDecision) and done.outcome == "commit":
            # The server-made commit waits for an importer: tell the import source.
            source = self._sources.get("upload_import") if self._sources is not None else None
            if source is not None:
                source.refresh()
            return CheckOutcome.COMMITTING
        return CheckOutcome.REVIEW_READY

    def _expand(
        self, claimed: dict, token: CancelToken, slot: Slot | None, zip_handler: ZipHandler
    ) -> CheckOutcome:
        """A claimed ZIP: take an unpack slot without waiting and without a pool slot. With
        none free the step ends ``busy`` (not work done): the item stays ``validating`` and
        the check queue passes it over until a slot is released. With one, unpack at bulk
        level under one pool slot. The unpack slot is released on every path."""
        from app.services import upload_zip  # upload_zip imports this module

        taken: upload_zip.UnpackSlots | None = None
        refused = False
        source = self._sources.get("upload_check") if self._sources is not None else None

        def between(should_stop: Callable[[], bool]) -> bool:
            nonlocal taken, refused
            slots = upload_zip.unpack_slots
            if slots.take(
                claimed["owner_id"],
                claimed["item_uuid"],
                on_free=None if source is None else source.refresh,
            ):
                taken = slots
                return True
            refused = True
            return False

        stops = functools.partial(self._reweigh_stops, token)
        if slot is not None:
            granted = slot.reweigh(1, should_stop=stops, between=between, level=WorkLevel.BULK)
        else:
            granted = between(stops)
        if not granted:
            if taken is not None:  # the stop came while waiting for the pool slot
                taken.release()
            if refused:
                unfinished = self._unfinished(token)
                if unfinished is None:
                    self._zip_given_back = True
                return unfinished or CheckOutcome.BUSY
            return self._unfinished(token) or CheckOutcome.INTERRUPTED
        # Granted: ``between`` took an unpack slot.
        taken = not_none(taken, "the unpack slot")
        try:
            return zip_handler(claimed, token=token, stopping=self._stop.is_set)
        finally:
            taken.release()

    def _release_skipped(self, claimed: dict, path: Path) -> None:
        """After the transaction that ended the item as a duplicate: give its
        staged source back at once, from ``duplicate`` only. A release that
        raises leaves the item ``duplicate`` with its source recorded; the
        janitor's next pass removes it."""
        owner = claimed["owner_id"]
        try:  # the path was checked inside the owner's stage when the step read it
            release_staged_source(
                self._database,
                item_uuid=claimed["item_uuid"],
                path=path,
                files=ReceiptFiles(),
                within=owner_dir(self._uploads_root, owner),
                now=int(self._clock()),
                from_states=("duplicate",),
                owner_id=owner,
                remove=remove_verified,
            )
        # Reason: The item is already skipped; a source not released is only logged.
        except Exception as e:  # noqa: BLE001
            log.warning("skipped upload source not released: %s", type(e).__name__)

    def _safe_fail(
        self, claimed: dict, error: upload_errors.UploadError, path: Path | None
    ) -> CheckOutcome:
        """Writes the failure. One the full database refused keeps this boot's
        lease and waits on the list until the database lets it (the same
        failure again, never a new check), and so does a late write the busy
        database refused; the wait ends once it is written or is no longer
        this boot's to write."""
        key = ("upload check failure", claimed["owner_id"], claimed["item_uuid"])
        late = key in self._unrecorded
        try:
            outcome = self._fail(claimed, error, path=path)
        except Exception as e:
            if self.waiting_work is not None and (is_disk_full(e) or (late and is_sqlite_busy(e))):
                self._unrecorded[key] = (claimed, error, path)
                self._outcome_waits = True
                line = _UNRECORDED_CHECK_LINE if is_disk_full(e) else _UNRECORDED_CHECK_BUSY_LINE
                self._wait_on_list(key, line, functools.partial(self._record_late, key))
                return CheckOutcome.ERROR
            if is_sqlite_busy(e):
                raise  # a busy failure write is a retry: the base gives the lease back
            log.warning("upload validation failure not recorded: %s", type(e).__name__)
            outcome = CheckOutcome.ERROR
        if self._unrecorded.pop(key, None) is not None:
            self._waiting().forget(key)
        return outcome

    def _record_late(self, key: Hashable) -> None:
        """Handed back by the list: the failure is written again; one no longer
        this boot's to write (cancelled, changed) gives the lease back."""
        entry = self._unrecorded.get(key)
        if entry is None:
            return
        claimed, error, path = entry
        self._outcome_waits = False
        if (
            self._safe_fail(claimed, error, path) in (CheckOutcome.STALE, CheckOutcome.ERROR)
            and not self._outcome_waits
        ):
            self._give_back_until_done(claimed)


def reconcile_upload_validation(database: Database, *, boot_id: str) -> int:
    """Startup step: items a dead process was validating go back to the queue."""
    return database.reconcile_upload_validation(boot_id=boot_id)
