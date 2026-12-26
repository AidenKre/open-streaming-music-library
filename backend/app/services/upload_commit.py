"""Upload commit: acceptance and the commit worker."""

import functools
import hashlib
import itertools
import json
import logging
import os
import threading
import time
import uuid
from collections.abc import Callable, Iterator, Mapping
from dataclasses import dataclass, field, replace
from pathlib import Path, PurePath
from typing import TYPE_CHECKING, NamedTuple, Protocol

from app.core.api_errors import operation_conflict
from app.core.disk_full import is_disk_full
from app.core.durable_fs import fsync_file
from app.core.internal_dirs import is_internal_path
from app.core.invariant import not_none
from app.core.operator_log import operator_logger
from app.core.permission_refusal import ENTER_FOLDER, report_permission_refusal
from app.core.sqlite_busy import is_sqlite_busy
from app.database import Database
from app.database.operation_receipts import OperationConflict
from app.library import folder_entry_refusal, is_plain_folder_name
from app.models.edit_fields import EDIT_FIELD_SPECS
from app.models.track_meta_data import TrackMetaData
from app.models.uploads import CommitOperation, CommitRequest
from app.services import (
    audio_identity,
    metadata,
    organizer,
    upload_placement,
    upload_recovery,
    upload_validation,
)
from app.services.audio_identity import AudioIdentity, ExactAudioHash, identity_to_columns
from app.services.ffmpeg_runner import FfmpegProcessRegistry, ToolOptions
from app.services.media_input import demuxer_for
from app.services.path_sanitize import (
    PathEscapesRoot,
    UnsafePathComponent,
    assert_within,
    cut_to_bytes,
    sanitize_path_component,
    utf8_len,
)
from app.services.storage_ledger import UPLOAD_WORK_RESERVE, InsufficientStorage, StorageLedger
from app.services.upload_errors import (
    UploadError,
    commit_disk_full,
    tag_write_failed,
    tag_write_unsupported,
    upload_commit_failed,
    upload_digest_mismatch,
    upload_item_not_committable,
    upload_item_not_found,
    upload_library_changed,
    upload_library_unusable,
    upload_permission_refused,
    upload_prepared_unreadable,
    upload_review_version_conflict,
    upload_source_missing,
    upload_storage_refused,
)
from app.services.upload_journal import (
    commit_journal_fields,
    reviewed_fields,
    tag_write_supported,
    validated_extension,
)
from app.services.upload_receipt import ReceiptFiles, owner_dir, remove_verified
from app.services.upload_validation import staged_identity_from_row
from app.services.waiting_work import WaitingWork
from app.services.work_pool import (
    BUSY_RETRY_S,
    WIDE_DECODE_SLOTS,
    Slot,
    SourceLevel,
    UserTurns,
    WorkLevel,
    WorkPool,
    WorkSource,
    needs_wide_decode,
)
from app.services.worker_thread import PooledPollingWorker, StepOutcome

if TYPE_CHECKING:
    from app.library import Library
    from app.services.cover_art_manager import CoverArtAddResult

log = logging.getLogger(__name__)
SEAM_POINTS = (
    "after_work_fsync",
    "after_art_registered",
    "before_prepared_journal",
    "after_prepared_journal",
)

_ACTIVE_JOURNAL_STATES = ("committing", "prepared", "moved")


def accept(
    library: "Library",
    request: CommitRequest,
    item_uuid: str,
    *,
    uploads_root: Path,
    now: int,
    new_uuid: Callable[[], str] = lambda: str(uuid.uuid4()),
) -> tuple[int, dict]:
    """Accept a commit: ``(status, item row)``. 202 for a running operation,
    200 for a repeated terminal one."""

    def decide(row: dict) -> dict:
        if row["review_version"] != request.base_review_version:
            raise upload_review_version_conflict(row["review_version"])
        if row["state"] != "review_ready":
            raise upload_item_not_committable(row["state"])
        detected = (
            None if row["detected_metadata"] is None else json.loads(row["detected_metadata"])
        )
        extension = validated_extension(detected)
        if extension is None:
            raise upload_item_not_committable(row["state"])
        if request.write_tags and not tag_write_supported(detected):
            raise tag_write_unsupported()
        ack = request.acknowledged_duplicates
        return commit_journal_fields(
            row,
            owner_id=library.owner_id,
            uploads_root=uploads_root,
            operation_uuid=str(request.operation_uuid),
            edits=request.edits.edit_fields(),
            write_tags=request.write_tags,
            acknowledged={"library_tracks": ack.library_tracks, "staged_items": ack.staged_items},
            new_uuid=new_uuid(),
        )

    try:
        outcome, row = library.accept_upload_commit(
            item_uuid,
            request_model=CommitOperation.model_validate(
                {"item_uuid": item_uuid, "request": request}
            ),
            decide=decide,
            now=now,
        )
    except OperationConflict as exc:
        raise operation_conflict(UploadError) from exc
    if outcome == "not_found":
        raise upload_item_not_found()
    if outcome == "replay":
        state = row.pop("journal_state")
        return (202 if state in _ACTIVE_JOURNAL_STATES else 200), row
    return 202, row


class _SourceMissing(Exception):
    """The staged source is no longer a file."""


def _copy_needs_no_decode(claimed: dict) -> bool:
    """An import that writes no tags, whose staged exact hash is current and
    whose received SHA-256 is known: comparing its byte copy with that is enough."""
    staged_row = claimed["identity"]
    return (
        not (claimed["write_tags"] and json.loads(claimed["edits"]))
        and (staged_row["exact_state"] if staged_row is not None else None) == "current"
        and claimed["received_sha256"] is not None
    )


class _DigestMismatch(Exception):
    """The staged file's SHA-256 is not the received bytes'."""


# Guards the set of owners already named, which all upload workers share.
_UNUSABLE_NAMED_LOCK = threading.Lock()


class LibraryPathUnreadable(PathEscapesRoot):
    """The owner's library folder itself could not be examined: a link to
    nothing or a link loop. Every retry meets the same refusal until the folder
    can be read again; the other refusals of a path (the staging folder, a final
    name outside the root or a link at it) are not this."""


class LibraryFolderRefused(LibraryPathUnreadable):
    """The system refused the server entry to the owner's library folder, or
    to a folder inside it on the way to the final name (``path``, looked at as
    ``attempt``)."""

    def __init__(
        self,
        root: Path,
        refusal: PermissionError,
        *,
        path: PurePath | None = None,
        attempt: str = ENTER_FOLDER,
    ) -> None:
        super().__init__(str(refusal))
        self.root = root
        self.refusal = refusal
        self.path = root if path is None else path
        self.attempt = attempt


def _library_path_unreadable(root: Path) -> bool:
    """Whether the library folder ``root`` is a link to nothing or a loop, or
    cannot be read. A folder not made yet is neither."""
    try:
        os.lstat(root)
    except FileNotFoundError:
        return False
    except OSError:
        return True
    try:
        os.path.realpath(root, strict=True)
    except (OSError, RuntimeError):
        return True
    # The folder's own entry and its resolution only need the parent's rights;
    # a name inside it needs the folder's own search right.
    try:
        os.lstat(os.path.join(os.fspath(root), "."))
    except FileNotFoundError:
        return False
    except OSError:
        return True
    return False


def _failure_for(exc: BaseException) -> tuple[UploadError, str]:
    """The item error of a failed step and the item state it ends in."""
    if isinstance(exc, LibraryFolderRefused):
        return upload_permission_refused(), "review_ready"
    if isinstance(exc, LibraryPathUnreadable):
        return upload_library_unusable(), "review_ready"
    if isinstance(exc, _SourceMissing):
        return upload_source_missing(), "failed"
    if isinstance(exc, _DigestMismatch):
        return upload_digest_mismatch(), "failed"
    if isinstance(exc, upload_placement.LibraryChanged):
        return upload_library_changed(), "review_ready"
    if isinstance(exc, InsufficientStorage):
        return upload_storage_refused(exc), "review_ready"
    if is_disk_full(exc):
        return commit_disk_full(), "review_ready"
    if isinstance(exc, metadata.TagWriteError):
        return tag_write_failed(), "review_ready"
    if isinstance(exc, upload_validation.ValidationFailed):
        if exc.error.code == "upload_invalid_audio":
            # The upload passed its check; only the prepared copy is unreadable.
            return upload_prepared_unreadable(), "review_ready"
        return exc.error, "review_ready"
    return upload_commit_failed(), "review_ready"


_MAX_FILE_NAME = 200
# The operator's one line when a failed import's record waits for the full database.
_UNRECORDED_FAILURE_LINE = (
    "An upload's failed import could not be recorded now (the disk is full); "
    "it is tried again later."
)
# The operator's one line when an import's outcome could
# not be recorded; formatted with the owner's number.
_UNFINISHED_IMPORT_LINE = (
    "An upload's import of user {} could not be finished now; it is tried again later."
)
IMPORT_TAG_WRITE_HEADROOM_BYTES = 1024 * 1024  # a tag write may grow the file
_COPY_CHUNK_BYTES = 1024 * 1024


def _final_stem(display_name: str, track_uuid: str, extension: str) -> str:
    """The sanitized stem of the display filename (never trusted), capped so
    ``<stem>-<track_uuid><ext>`` stays within the file-name cap."""
    name = display_name.replace("\\", "/").rsplit("/", 1)[-1]
    if "." in name:
        name = name.rpartition(".")[0]
    name = name.lstrip(".")
    try:
        stem = sanitize_path_component(name)
    except UnsafePathComponent:
        stem = "upload"
    room = _MAX_FILE_NAME - utf8_len(f"-{track_uuid}{extension}")  # UTF-8 bytes
    stem = cut_to_bytes(stem, room).rstrip(" .")
    return stem or "upload"


class _KeptImport(NamedTuple):
    level: WorkLevel
    resume_at: float | None  # None: waits on the list of waiting work


class _UnrecordedFailure(NamedTuple):
    claimed: dict
    exc: BaseException
    error: UploadError
    item_state: str
    removed: bool
    claim_state: "_ClaimState"


class _UnreleasedLease(NamedTuple):
    claimed: dict
    claim_state: "_ClaimState"


_ImportKey = tuple[int, str]  # (owner, operation)
_ListKey = tuple[str, int, str]  # (kind, owner, operation) on the list of waiting work
_Job = tuple[str, int, int]
_ComputeExact = Callable[..., ExactAudioHash | audio_identity.ExactUnavailable]


class _CoverArt(upload_recovery.CoverArt, Protocol):
    def get_album_art(self, cover_art_id: int, /) -> Path | None: ...


class _Art(NamedTuple):
    cover_art_id: int | None = None
    created: bool | None = None


@dataclass
class _ClaimState:
    """What one claim of the commit worker holds while it runs: the claimed
    journal row, the work reservation, the cover art the journal names (id, created by this
    operation), the step counter of its process jobs and, once prepared, the
    prepared journal row (its work reservation is then the journal's own).
    ``resume`` is set instead of ``row`` for the continuation of a kept import
    (one the busy rule gave back after its prepare, or one whose outcome could
    not be recorded): its ``(owner, operation)``."""

    row: dict | None = None
    reservation_id: int | None = None
    prepared: dict | None = None
    art: _Art = field(default_factory=_Art)
    job_n: Iterator[int] = field(default_factory=lambda: itertools.count(1))
    resume: _ImportKey | None = None
    failure: _ListKey | None = None  # a failure or a lease release handed back


class UploadCommitWorker(PooledPollingWorker["_ClaimState"]):
    """The commit worker: it claims an accepted commit, copies the staged
    source to a work file, re-probes it, builds the final catalog metadata,
    re-verifies the exact digest and journals ``prepared``. It never moves or
    inserts.

    ``process_one`` never raises; it returns ``idle``, ``prepared``,
    ``interrupted`` or ``error``, or, when ``after_prepared`` is set, that
    callable's return value. ``after_prepared(journal_row)`` runs steps 3-6
    (move, insert, finish) on the prepared row; the server passes an
    ``upload_publish.UploadPublisher``.

    One importer of several: each step takes a pool slot at the level of the
    ``upload_import`` source (a user's commit is interactive, a server-made one
    bulk), claims a journal at that level, users in turn, and prepares and
    hands it over under the slot. ``process_one()`` alone claims at any level
    with no slot. With a pool, ``sources`` (the one dict of upload sources) and
    ``turns`` (the importers' one ``UserTurns``) are required."""

    thread_name = "upload-commit-worker"
    job_kind = "upload-commit"

    def __init__(
        self,
        database: Database,
        *,
        uploads_root: Path,
        music_library_dir: Path,
        boot_id: str,
        ledger: StorageLedger,
        cover_art: _CoverArt,
        registry: FfmpegProcessRegistry,
        clock: Callable[[], float] = time.time,
        probe: Callable[..., dict] = upload_validation.probe_upload,
        compute_exact: _ComputeExact = audio_identity.compute_exact,
        write_tags: Callable[..., None] = metadata.write_metadata_tags,
        extract_art: Callable[..., bytes | None] = metadata.extract_cover_art_bytes,
        after_prepared: Callable[[dict], str] | None = None,
        idle_poll_s: float = 5.0,
        seam: Callable[[str], None] | None = None,
        pool: WorkPool | None = None,
        instance: int = 0,
        sources: Mapping[str, SourceLevel] | None = None,
        turns: UserTurns | None = None,
        waiting_work: WaitingWork | None = None,
        unusable_named: set[int] | None = None,
    ) -> None:
        if pool is None:
            level = WorkLevel.BULK
        elif sources is None or turns is None:
            raise ValueError("a pooled upload importer needs the shared sources and turns")
        else:
            level = sources["upload_import"]
        super().__init__(
            pool=pool,
            source=WorkSource.UPLOAD_IMPORT,
            instance=instance,
            level=level,
            idle_poll_s=idle_poll_s,
            kill_registry=registry,
        )
        self._sources = sources
        self._turns = turns
        self._step_ran = False
        self._database = database
        self._uploads_root = uploads_root
        self._music_library_dir = music_library_dir
        self._boot_id = boot_id
        self._ledger = ledger
        self._cover_art = cover_art
        self._registry = registry
        self._clock = clock
        self._probe = probe
        self._compute_exact = compute_exact
        self._write_tags = write_tags
        self._extract_art = extract_art
        self._after_prepared = after_prepared
        self._resume_at: dict[_ImportKey, _KeptImport] = {}
        self._seam = seam
        self.waiting_work = waiting_work
        self._failures: dict[_ListKey, _UnrecordedFailure] = {}
        self._releases: dict[_ListKey, _UnreleasedLease] = {}
        self._failures_due: set[_ListKey] = set()
        self._unfinished_due_keys: set[_ImportKey] = set()
        # Guards the three fields above: the list of waiting work's thread adds to them.
        self._failures_lock = threading.Lock()
        # The application passes one set to all its upload workers.
        self._unusable_named: set[int] = unusable_named if unusable_named is not None else set()

    def _interrupted(self) -> bool:
        return self._stop.is_set() or self._stop_hit_step

    def _at(self, name: str) -> None:
        if self._seam is not None:
            self._seam(name)

    def held_work_level(self) -> str | None:
        """The level of the work this instance holds: ``"interactive"`` while it
        keeps a user's import, else ``"bulk"`` while it keeps a server-made one or
        a failure to record was handed back, else None. An import that waits on
        the list of waiting work holds no level until the list hands it back."""
        with self._failures_lock:
            handed = set(self._unfinished_due_keys)
        levels = [
            kept.level
            for key, kept in tuple(self._resume_at.items())
            if kept.resume_at is not None or key in handed
        ]
        if WorkLevel.INTERACTIVE in levels:
            return WorkLevel.INTERACTIVE.value
        return WorkLevel.BULK.value if levels or self._failures_due else None

    @staticmethod
    def _journal_level(claimed: dict) -> WorkLevel:
        return WorkLevel.BULK if claimed["decided_by"] == "server" else WorkLevel.INTERACTIVE

    def claim(self, level: WorkLevel | None) -> "_ClaimState | None":
        """First an import this instance keeps (given back by the busy rule after
        its prepare, or its outcome unrecorded), once its time has come and when
        ``level`` is its journal's (None: any level). Else the next confirmed
        import at ``level``, users in turn; with none, None. A kept import the
        list of waiting work handed back is due from now on."""
        with self._failures_lock:
            handed, self._unfinished_due_keys = self._unfinished_due_keys, set()
            failure = self._failures_due.pop() if self._failures_due else None
        for key in handed:
            if key in self._resume_at and self._resume_at[key].resume_at is None:
                self._resume_at[key] = self._resume_at[key]._replace(resume_at=self._clock())
        if failure is not None:  # a few bytes to write: taken at any level
            return _ClaimState(failure=failure)
        now = self._clock()
        due = [
            (kept.resume_at, key)
            for key, kept in self._resume_at.items()
            if kept.resume_at is not None
            and kept.resume_at <= now
            and (level is None or WorkLevel(level) is kept.level)
        ]
        if due:
            return _ClaimState(resume=min(due)[1])
        turns = None if level is None else self._turns  # unlevelled: the oldest of any owner
        claimed = self._database.claim_upload_commit(
            boot_id=self._boot_id,
            level=None if level is None else WorkLevel(level).value,
            turns=None if turns is None else turns.order,
            served=None if turns is None else turns.served,
        )
        if claimed is None:
            return None
        created = claimed["cover_art_created"]
        return _ClaimState(
            row=claimed,
            art=_Art(claimed["cover_art_id"], None if created is None else bool(created)),
        )

    def give_back(self, state: _ClaimState) -> None:
        """No result was written (a busy database): release the work reservation
        and the lease; the base tries again while the database is busy. A
        prepared journal holds no lease and owns its work storage: nothing is
        written, and it is handed over again from a fresh read of its journal."""
        if state.failure is not None:  # its release was busy: the record is kept until it lands
            with self._failures_lock:
                record = self._failures.get(state.failure)
                release = self._releases.get(state.failure)
            if record is not None:
                self._give_back(record.claimed, record.claim_state)
                self._forget_failure(state.failure)
            elif release is not None:
                self._give_back(*release)
            return
        if state.resume is not None:  # continued again after the retry time
            if state.resume in self._resume_at:
                self._resume_at[state.resume] = self._resume_at[state.resume]._replace(
                    resume_at=self._clock() + BUSY_RETRY_S
                )
            return
        claimed = not_none(state.row, "the claimed journal")
        if state.prepared is not None:
            key = (claimed["owner_id"], claimed["operation_uuid"])
            self._resume_at[key] = _KeptImport(
                self._journal_level(claimed), self._clock() + BUSY_RETRY_S
            )
            return
        if state.reservation_id is not None:
            try:
                self._ledger.release(state.reservation_id)
                state.reservation_id = None
            # Reason: A reservation not released is logged; the lease is still given back.
            except Exception as e:  # noqa: BLE001
                log.warning("commit work reservation not released: %s", type(e).__name__)
        self._database.release_upload_commit_lease(
            owner_id=claimed["owner_id"],
            operation_uuid=claimed["operation_uuid"],
            boot_id=self._boot_id,
        )

    def fail(self, state: _ClaimState, error: BaseException) -> str:
        if state.resume is not None or state.failure is not None:
            log.warning("upload commit retry failed: %s", type(error).__name__)
            return "error"
        return self._fail(not_none(state.row, "the claimed journal"), error, state)

    def _needs_wide_decode(self, claimed: dict) -> bool:
        """Whether this import will decode a wide codec, from the codec the
        check's probe recorded; the one place that says when an import asks for
        more slots."""
        if _copy_needs_no_decode(claimed):
            return False
        return needs_wide_decode(json.loads(claimed["detected_metadata"]).get("codec"))

    def process_one(self, *, level: WorkLevel | None = None, slot: Slot | None = None) -> object:
        outcome = super().process_one(level=level, slot=slot)
        # An import that was interrupted or whose outcome was not written is not work done.
        self._job_ended = self._job_ended and outcome not in (
            "interrupted",
            StepOutcome.ERROR,
            StepOutcome.IDLE,
            StepOutcome.BUSY,
        )
        self._step_ran = outcome not in (StepOutcome.IDLE, StepOutcome.BUSY)
        return outcome

    def run_step(self) -> None:
        self._step_ran = False
        wait_s = super().run_step()
        # After a step that claimed a journal, once the slot is released: what is left to import.
        if self._step_ran and self._sources is not None:
            self._refresh_own(self._sources["upload_import"])
        return wait_s

    def run(self, state: _ClaimState, slot: Slot | None) -> str:
        """One claimed import; raises only a busy database error (the base gives
        the claim back). Returns what ``process_one`` returns."""
        if state.resume is not None:
            return self._retry_unrecorded(only=state.resume)
        if state.failure is not None:
            with self._failures_lock:
                record = self._failures.get(state.failure)
                release = self._releases.get(state.failure)
            if record is not None:
                return self._record_failure(*record)
            if release is not None:  # only the release is owed
                self._give_back(*release)
                return "error"
            return "idle"
        claimed = not_none(state.row, "the claimed journal")
        job_id = self.job_id(next(state.job_n))
        self._stop_hit_step = False
        prepared = None
        outcome = "error"
        failure = None
        try:
            # A wide decode is ahead: ask again for more slots, keeping the claim;
            # the wait holds no slot, and a stop or a closed pool ends it.
            if (
                slot is not None
                and self._needs_wide_decode(claimed)
                and not slot.reweigh(WIDE_DECODE_SLOTS, should_stop=self._stop.is_set)
            ):
                self._give_back_later = state  # given back once the slot is released
                return "interrupted"
            prepared = self._prepare(claimed, job_id, state)
            outcome = (
                "interrupted"
                if prepared is None and self._interrupted()
                else ("prepared" if prepared is not None else "error")
            )
        except Exception as e:
            if self._interrupted():
                operator_logger.info(
                    "upload commit step stopped by the shutdown: %s", type(e).__name__
                )
            elif is_sqlite_busy(e):
                raise  # the base gives the claim back and tries again later
            else:
                log.warning("upload commit step failed: %s", type(e).__name__)
                failure = e
        if prepared is None:
            if failure is not None:
                return self._fail(claimed, failure, state)
            if slot is not None:  # given back once the slot is released
                self._give_back_later = state
            else:
                self._give_back(claimed, state)
            return outcome
        state.prepared = prepared
        self._at("after_prepared_journal")
        if self._after_prepared is None:
            return "prepared"
        outcome = self._hand_over(prepared)  # a busy database: the base gives the claim back
        if outcome == "error":  # its outcome could not be recorded: kept at its journal's level
            key = (prepared["owner_id"], prepared["operation_uuid"])
            self._keep_unfinished(key, self._journal_level(claimed))
        return outcome

    def _hand_over(self, prepared: dict) -> str:
        try:
            # The publisher re-reads the cover art; it runs registered in this
            # worker's registry so that shutdown ends it.
            with metadata.tool_options(ToolOptions(registry=self._registry, held=self.slot)):
                return not_none(self._after_prepared, "the hand-over")(prepared)
        except Exception as e:
            if is_sqlite_busy(e):
                raise
            log.warning("upload commit hand-over failed: %s", type(e).__name__)
            return "error"

    def _retry_unrecorded(self, *, only: _ImportKey) -> str:
        """Continue the kept import ``only`` (given back by the busy rule after
        its prepare, or its outcome unrecorded), once its time has come: hand it
        back to the publisher from a fresh read of its journal. An outcome that
        is again unrecorded, or a lookup that fails, keeps it at its own level:
        tried once more one ``idle_poll_s`` of the clock later, or with a list of
        waiting work when the list hands it back; it is never given up."""
        key = only
        owner, _operation = key
        try:
            row = next(
                (
                    r
                    for r in self._database.list_upload_commit_journals_to_resume()
                    if (r["owner_id"], r["operation_uuid"]) == key
                ),
                None,
            )
            item = (
                None
                if row is None
                else self._database.get_upload_item(row["item_uuid"], owner_id=owner)
            )
        except Exception as e:
            if is_sqlite_busy(e):
                raise  # the base gives it back: its time is set a retry time ahead again
            log.warning("upload commit retry lookup failed: %s", type(e).__name__)
            self._keep_unfinished(
                key, self._resume_at[key].level
            )  # waits: no loop while the read fails
            return "error"
        if row is None or item is None or item["state"] != "committing":
            self._forget(key)
            return "idle"
        level = self._resume_at[key].level
        try:  # the same first step startup recovery takes: a placed final file is ours
            row = upload_recovery.advance_if_placed(
                self._database,
                row,
                uploads_root=self._uploads_root,
                music_library_dir=self._music_library_dir,
            )
            outcome = self._hand_over(row)
        except Exception as e:
            if is_sqlite_busy(e):
                raise
            self._keep_unfinished(key, level)
            log.warning("upload commit retry could not record a placement: %s", type(e).__name__)
            return "error"
        if outcome != "error":
            self._forget(key)
        else:
            self._keep_unfinished(key, level)
        return outcome

    def _keep_unfinished(self, key: _ImportKey, level: WorkLevel) -> None:
        """An import whose outcome could not be recorded is kept at ``level``.
        Without a list of waiting work it is tried again one ``idle_poll_s`` of
        the clock later; with one it waits on the list, which names it to the
        operator once and hands it back."""
        if self.waiting_work is None:
            self._resume_at[key] = _KeptImport(level, self._clock() + self._idle_poll_s)
            return
        owner, operation = key
        self._resume_at[key] = _KeptImport(level, None)
        self.waiting_work.wait(
            ("upload commit hand-over", owner, operation),
            None,
            _UNFINISHED_IMPORT_LINE.format(owner),
            functools.partial(self._unfinished_due, key),
        )

    def _unfinished_due(self, key: _ImportKey) -> None:
        """The list's hand-back of a kept import (on the list's own thread): it is
        due at its level from the next claim; a stop hands nothing back."""
        if self._stop.is_set():
            return
        with self._failures_lock:
            self._unfinished_due_keys.add(key)
        if self._sources is not None:
            self._sources[
                "upload_import"
            ].refresh()  # reads the held level again and wakes the importers
        else:
            self.wake()

    def _forget(self, key: _ImportKey) -> None:
        self._resume_at.pop(key, None)
        with self._failures_lock:
            self._unfinished_due_keys.discard(key)
        if self.waiting_work is not None:
            owner, operation = key
            self.waiting_work.forget(("upload commit hand-over", owner, operation))

    def _fail(self, claimed: dict, exc: BaseException, state: _ClaimState) -> str:
        """The one failure handler of steps 1-2: remove this operation's own work
        file (only a journaled path proven inside the owner's stage), end the
        journal ``failed`` and the item back at review (or ``failed`` when the
        staged source is gone), give the reservation back, then release art this
        operation created. The staged source is never touched."""
        error, item_state = _failure_for(exc)
        removed = False
        try:
            work = Path(claimed["work_path"])
            assert_within(work, owner_dir(self._uploads_root, claimed["owner_id"]))
            removed = remove_verified(ReceiptFiles(), work)
            if not removed:
                log.warning("commit work copy not removed")
        # Reason: A work copy not removed is logged and its reservation kept with the failure.
        except Exception as e:  # noqa: BLE001
            log.warning("commit work copy not removed: %s", type(e).__name__)
        return self._record_failure(claimed, exc, error, item_state, removed, state)

    def _record_failure(
        self,
        claimed: dict,
        exc: BaseException,
        error: UploadError,
        item_state: str,
        removed: bool,
        state: _ClaimState,
    ) -> str:
        """Writes the failure ``_fail`` decided. A write the full database refused
        keeps this boot's lease and the reservation, and waits on the list until
        the database lets it (the same failure again, never a new prepare), and
        so does a late write the busy database refused; any other failure to
        write it gives the claim back, and the record is forgotten once the
        give-back landed."""
        key = ("upload commit failure", claimed["owner_id"], claimed["operation_uuid"])
        with self._failures_lock:
            late = key in self._failures
        try:
            done = self._database.fail_upload_commit(
                owner_id=claimed["owner_id"],
                operation_uuid=claimed["operation_uuid"],
                boot_id=self._boot_id,
                error_code=error.code,
                error_message=error.message,
                item_state=item_state,
                reservation_id=state.reservation_id,
                keep_reservation=not removed,
                retryable=error.retryable,
                now=int(self._clock()),
            )
        # Reason: Any failed write is sorted below: waited on, or logged and given back.
        except Exception as e:  # noqa: BLE001
            if self.waiting_work is not None and (is_disk_full(e) or (late and is_sqlite_busy(e))):
                with self._failures_lock:
                    self._failures[key] = _UnrecordedFailure(
                        claimed, exc, error, item_state, removed, state
                    )
                    self._failures_due.discard(key)
                self.waiting_work.wait(
                    key, None, _UNRECORDED_FAILURE_LINE, functools.partial(self._failure_due, key)
                )
                return "error"
            log.warning("upload commit failure not recorded: %s", type(e).__name__)
            done = False
        if not done:
            self._give_back(claimed, state)
            self._forget_failure(key)
            return "error"
        self._forget_failure(key)
        if isinstance(exc, upload_placement.LibraryChanged):
            upload_placement.log_library_changed(claimed["owner_id"], exc)
        elif isinstance(exc, LibraryFolderRefused):
            report_permission_refusal(
                user_id=claimed["owner_id"],
                root=exc.root,
                path=exc.path,
                attempt=exc.attempt,
                exc=exc.refusal,
            )
        elif isinstance(exc, LibraryPathUnreadable):
            self._name_unusable_library(claimed["owner_id"])
        elif isinstance(exc, _DigestMismatch):
            operator_logger.warning(
                "A staged upload file of user %s changed on the server's disk after it was"
                " received, so it was not imported. Check the disk and anything else that"
                " writes to the uploads folder.",
                claimed["owner_id"],
            )
        if state.art.created == 1 and state.art.cover_art_id is not None:
            try:
                self._cover_art.release_for_commit(
                    state.art.cover_art_id,
                    owner_id=claimed["owner_id"],
                    operation_uuid=claimed["operation_uuid"],
                )
            # Reason: Artwork not released is logged; the failure is already recorded.
            except Exception as e:  # noqa: BLE001
                log.warning("commit artwork not released: %s", type(e).__name__)
        return "failed"

    def _name_unusable_library(self, owner_id: int) -> None:
        """The operator's one line per owner per start when the owner's library
        folder could not be examined (a link to nothing, a link loop): the
        person is told the admin must fix it, and every try
        fails until the folder can be read again. Names the folder relative to
        the music folder, never an absolute path."""
        with _UNUSABLE_NAMED_LOCK:
            if owner_id in self._unusable_named:
                return
            self._unusable_named.add(owner_id)
        try:
            folder = not_none(self._database.get_user(owner_id), "the user")["library_folder"]
        # Reason: A failed owner lookup only names the folder by a placeholder in the log line.
        except Exception:  # noqa: BLE001
            folder = None
        shown = (
            folder
            if isinstance(folder, str) and is_plain_folder_name(folder)
            else "(library folder)"
        )
        operator_logger.warning(
            "An upload of user %s could not be placed in the music library folder %s: the folder"
            " cannot be read or leads nowhere. Uploads of this user fail until the folder can be"
            " read again.",
            owner_id,
            shown,
        )

    def _failure_due(self, key: _ListKey) -> None:
        """The list's hand-back (on the list's own thread): the failure is the
        next claim of this worker; a stop hands nothing back."""
        if self._stop.is_set():
            return
        with self._failures_lock:
            if key in self._failures or key in self._releases:
                self._failures_due.add(key)
        self.wake()

    def _forget_failure(self, key: _ListKey) -> None:
        with self._failures_lock:
            known = (self._failures.pop(key, None) is not None) | (
                self._releases.pop(key, None) is not None
            )
            self._failures_due.discard(key)
        if known:
            not_none(self.waiting_work, "the list of waiting work").forget(key)

    def _give_back(self, claimed: dict, state: _ClaimState) -> None:
        """No result was written: release the work reservation and the leases.
        A busy release is raised: the base keeps the claim and gives it back
        again after ``BUSY_RETRY_S`` until the lease is released. A release the
        full database refused waits on the list (no line of its own) until it
        lands."""
        if state.reservation_id is not None:
            try:
                self._ledger.release(state.reservation_id)
            # Reason: A reservation not released is logged; the leases are still given back.
            except Exception as e:  # noqa: BLE001
                log.warning("commit work reservation not released: %s", type(e).__name__)
        key = ("upload commit lease", claimed["owner_id"], claimed["operation_uuid"])
        try:
            self._database.release_upload_commit_lease(
                owner_id=claimed["owner_id"],
                operation_uuid=claimed["operation_uuid"],
                boot_id=self._boot_id,
            )
        except Exception as e:
            if is_sqlite_busy(e):
                raise
            with self._failures_lock:
                owed = key in self._releases
            if not owed:  # once per wait, not at each look
                log.warning("commit lease not released: %s", type(e).__name__)
            if self.waiting_work is not None and is_disk_full(e):
                with self._failures_lock:
                    self._releases[key] = _UnreleasedLease(claimed, state)
                    self._failures_due.discard(key)
                self.waiting_work.wait(key, None, (), functools.partial(self._failure_due, key))
                return
        self._forget_failure(key)

    def _prepare(self, claimed: dict, job_id: _Job, state: _ClaimState) -> dict | None:
        """Steps 1-2. Returns the prepared journal row, or None when stopped."""
        owner = claimed["owner_id"]
        stage = owner_dir(self._uploads_root, owner)
        source = Path(claimed["source_path"])
        work = Path(claimed["work_path"])
        assert_within(source, stage)
        assert_within(work, stage)
        if not os.path.isfile(source):
            raise _SourceMissing()
        detected = json.loads(claimed["detected_metadata"])
        extension = validated_extension(detected)
        if extension is None:
            raise ValueError("no validated extension")
        track_uuid = claimed["reserved_track_uuid"]
        root = upload_placement.owner_library_root(
            self._music_library_dir, self._database.get_user(owner)
        )

        # Step 1: the planned name (only journaled, never created here).
        stem = _final_stem(claimed["filename"], track_uuid, extension)
        edits = reviewed_fields(claimed["edits"])

        # Step 2: the work copy.
        source_hash = self._make_work_copy(claimed, source, work, edits, job_id, state)
        self._at("after_work_fsync")
        if self._interrupted():
            return None
        if claimed["received_sha256"] not in (None, source_hash):
            raise _DigestMismatch()

        probed = self._process_step(
            self._tool_step, self._probe, work, job_id=job_id, low_priority=True
        )
        if self._interrupted():
            return None
        cover = None
        if probed["has_album_art"]:
            cover = self._register_art(claimed, work, state)
            if self._interrupted():
                return None
        final = self._final_metadata(probed, cover, edits)
        final_path = self._final_path(final, f"{stem}-{track_uuid}{extension}", root)

        identity, digest_check = self._verify_digest(claimed, work, probed, job_id)
        if self._interrupted():
            return None
        self._at("before_prepared_journal")
        return self._database.prepare_upload_commit(
            owner_id=owner,
            operation_uuid=claimed["operation_uuid"],
            boot_id=self._boot_id,
            final_path=str(final_path),
            final_metadata=json.dumps(final),
            identity_columns=identity_to_columns(identity),
            digest_check=digest_check,
            reservation_id=not_none(state.reservation_id, "the work reservation"),
            now=int(self._clock()),
        )

    @staticmethod
    def _final_metadata(probed: dict, cover_art_id: int | None, edits: dict) -> dict:
        """Text in NFC before the path is built, so the folder and the published row agree."""
        tags = probed["tags"]
        final = {
            "v": 1,
            **{spec.key: tags.get(spec.key) for spec in EDIT_FIELD_SPECS},
            "codec": probed["codec"],
            "duration": probed["duration_s"],
            "bitrate_kbps": probed["bitrate_kbps"],
            "sample_rate_hz": probed["sample_rate_hz"],
            "channels": probed["channels"],
            "has_album_art": bool(probed["has_album_art"]),
            "cover_art_id": cover_art_id,
        }
        final.update(edits)
        for key in organizer.NFC_TEXT_FIELDS:
            if key in final:
                final[key] = organizer.nfc_text(final[key])
        return final

    def _make_work_copy(
        self, claimed: dict, source: Path, work: Path, edits: dict, job_id: _Job, state: _ClaimState
    ) -> str:
        """Reserves, then writes the work file; returns the source's SHA-256."""
        if os.path.lexists(work) and not remove_verified(ReceiptFiles(), work):
            raise OSError("stale work copy not removable")
        will_tag = bool(claimed["write_tags"] and edits)
        reserve = os.path.getsize(source)
        if will_tag:
            reserve += IMPORT_TAG_WRITE_HEADROOM_BYTES + 2 * len(claimed["edits"].encode())
        state.reservation_id = self._ledger.reserve(
            owner_id=claimed["owner_id"],
            purpose=UPLOAD_WORK_RESERVE,
            nbytes=reserve,
            subject_ref=claimed["operation_uuid"],
        )
        if will_tag:
            # First: on a damaged file ffmpeg can fail, which is no fault of the tags.
            with open(source, "rb") as src:
                source_hash = hashlib.file_digest(src, "sha256")
            if claimed["received_sha256"] not in (None, source_hash.hexdigest()):
                raise _DigestMismatch()
            self._process_step(
                self._tool_step,
                self._write_tags,
                source,
                work,
                metadata.build_ffmpeg_tags(edits),
                job_id=job_id,
                input_format=self._input_format(claimed),
            )
            fsync_file(work)
            if os.path.getsize(work) > reserve:
                raise metadata.TagWriteError("tag-written work file larger than its reservation")
        else:
            # Hashes the bytes it writes, so a byte copy needs no second decode.
            source_hash = hashlib.sha256()
            fd = os.open(work, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o666)
            with os.fdopen(fd, "wb") as out, open(source, "rb") as src:
                while chunk := src.read(_COPY_CHUNK_BYTES):
                    source_hash.update(chunk)
                    out.write(chunk)
                out.flush()
            fsync_file(work)
        ReceiptFiles().sync_dir(work.parent)
        return source_hash.hexdigest()

    def _final_path(self, final: dict, name: str, root: Path) -> Path:
        """Checked: a refusal on the way is the owner's folder's, never a generic failure."""
        final_path = organizer.sanitized_destination_path(
            name, TrackMetaData(**{k: v for k, v in final.items() if k != "v"}), root
        )
        try:
            upload_placement.assert_final_within(final_path, root)
        except upload_placement.LibraryChanged:
            raise
        except upload_placement.DestinationRefused as e:
            raise LibraryFolderRefused(root, e.refusal, path=e.path, attempt=e.attempt) from e
        except PathEscapesRoot as e:
            refusal = folder_entry_refusal(root)
            if refusal is not None:
                raise LibraryFolderRefused(root, refusal) from e
            if _library_path_unreadable(root):
                raise LibraryPathUnreadable(str(e)) from e
            raise
        if is_internal_path(final_path, self._music_library_dir):
            raise ValueError("final path is internal")
        return final_path

    def _tool_step[T](
        self,
        fn: Callable[..., T],
        *args: object,
        job_id: _Job,
        low_priority: bool = False,
        input_format: str | None = None,
    ) -> T:
        """``fn(*args, options=...)`` as one process step: killable through this
        worker's registry under the step's job id."""
        return fn(
            *args,
            options=ToolOptions(
                registry=self._registry,
                job_id=job_id,
                low_priority=low_priority,
                input_format=input_format,
                held=self.slot,
            ),
        )

    @staticmethod
    def _input_format(claimed: dict) -> str | None:
        """The demuxer the probe detected: staged bytes and the work copy open only their input."""
        return demuxer_for(json.loads(claimed["detected_metadata"]).get("container"))

    def _register_art(self, claimed: dict, work: Path, state: _ClaimState) -> int | None:
        """Register the work file's embedded art and journal it at once. Returns the cover art
        id, or None (no data, or not an image).

        A rerun first releases the art an earlier run created and clears it in the journal,
        then registers again: a crash in between leaves art the journal still names, or that
        start-up adopts, never art nothing names. Art the release refuses (a track or another
        commit's journal names it) is kept as ours. An image created here is released at once
        if journaling it fails."""
        owner, operation = claimed["owner_id"], claimed["operation_uuid"]
        old = claimed["cover_art_id"]
        kept = None  # earlier art of ours the release refused
        if claimed["cover_art_created"] == 1 and old is not None:
            if (
                self._cover_art.release_for_commit(old, owner_id=owner, operation_uuid=operation)
                or self._cover_art.get_album_art(old) is None
            ):
                if not self._database.record_upload_commit_art(
                    owner_id=owner,
                    operation_uuid=operation,
                    boot_id=self._boot_id,
                    cover_art_id=None,
                    cover_art_created=False,
                    now=int(self._clock()),
                ):
                    raise RuntimeError("commit lease lost while recording artwork")
                state.art = _Art()
            else:
                kept = old
        # Registered in this worker's registry so that shutdown ends the extraction.
        try:
            with metadata.tool_options(ToolOptions(registry=self._registry, held=self.slot)):
                data = self._extract_art(work, input_format=self._input_format(claimed))
        except metadata.CoverArtTooLarge:
            data = None
        if not data:
            return None
        try:
            result = self._cover_art.add_album_art_with_status(data, owner_id=owner)
        except ValueError as e:
            log.warning("embedded artwork not usable: %s", type(e).__name__)
            return None
        self._at("after_art_registered")
        created = result.was_created or result.cover_art_id == kept
        try:
            recorded = self._database.record_upload_commit_art(
                owner_id=owner,
                operation_uuid=operation,
                boot_id=self._boot_id,
                cover_art_id=result.cover_art_id,
                cover_art_created=created,
                now=int(self._clock()),
            )
        except Exception:
            self._give_back_unrecorded_art(result, owner, operation)
            raise
        if not recorded:
            self._give_back_unrecorded_art(result, owner, operation)
            raise RuntimeError("commit lease lost while recording artwork")
        state.art = _Art(result.cover_art_id, bool(created))
        return result.cover_art_id

    def _give_back_unrecorded_art(
        self, result: "CoverArtAddResult", owner: int, operation: str
    ) -> None:
        """An image this call created that the journal could not name: nothing
        else would ever give it back. Kept while another commit's journal
        names it (another importer found the same image meanwhile)."""
        if not result.was_created:
            return
        try:
            self._cover_art.release_for_commit(
                result.cover_art_id, owner_id=owner, operation_uuid=operation
            )
        # Reason: Artwork not released is logged and must not change the commit outcome.
        except Exception as e:  # noqa: BLE001
            log.warning("unrecorded commit artwork not released: %s", type(e).__name__)

    def _verify_digest(
        self, claimed: dict, work: Path, probed: dict, job_id: _Job
    ) -> tuple[AudioIdentity, str]:
        """The prepared work file against the staged identity. Returns
        ``(identity to insert, digest_check)``. A byte copy whose SHA-256 equals
        the received bytes' carries the staged identity without a decode. An
        item without an identity row has no staged identity: its copy is decoded."""
        staged_row = claimed["identity"]
        staged = staged_identity_from_row(staged_row) if staged_row is not None else None
        if _copy_needs_no_decode(claimed):
            # A copy needs no decode only with a current staged hash.
            return not_none(staged, "the staged identity"), "verified"
        work_hash = self._process_step(
            self._tool_step,
            self._compute_exact,
            work,
            probed["codec"],
            job_id=job_id,
            low_priority=True,
            input_format=self._input_format(claimed),
        )
        if staged is None:
            computed = AudioIdentity(
                exact=work_hash, tool_versions=None, computed_at=int(self._clock())
            )
            return computed, ("computed" if isinstance(work_hash, ExactAudioHash) else "unverified")
        if not isinstance(work_hash, ExactAudioHash):
            return staged, "unverified"
        if not isinstance(staged.exact, ExactAudioHash):
            return replace(staged, exact=work_hash), "computed"
        if audio_identity.exact_match(staged.exact, work_hash):
            return staged, "verified"
        log.warning("upload commit: exact audio digest changed in the work copy")
        return replace(staged, exact=work_hash, fingerprint=None), "changed"
