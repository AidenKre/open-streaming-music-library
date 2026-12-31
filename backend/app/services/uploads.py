"""Upload rules layer.

Lives here: allocation with its limit checks, the DTO builders (item_out,
_batch_out; every route that returns a batch or an item builds it with them),
the read services over the shared keyset cursors (app.core.keyset_cursor), and
cancel.
Routes stay thin and turn UploadError into HTTP; the database only stores.
"""

import json
import logging
import os
import uuid
from collections.abc import Callable, Hashable
from dataclasses import asdict
from pathlib import Path
from typing import TYPE_CHECKING, BinaryIO, Protocol

from app.core.api_errors import operation_conflict
from app.core.byte_sizes import format_bytes, over_by
from app.core.invariant import not_none
from app.core.keyset_cursor import (
    MAX_CURSOR_CHARS,
    decode_cursor,
    encode_cursor,
    invalid_cursor,
    page_rows,
)
from app.core.sqlite_busy import is_sqlite_busy
from app.core.upload_states import CANCELLABLE, STAGED_MATCH_STATES, tally
from app.database.core import AllocationTotals, OwnerUsage
from app.database.operation_receipts import OperationConflict
from app.database.uploads import UploadItemsInUse
from app.models.api_return_models import UploadLimitsInfo
from app.models.uploads import (
    AllocationRequest,
    AllocationResponse,
    CommitRequest,
    DuplicateCheckOut,
    DuplicateCoverageOut,
    DuplicateMatchOut,
    DuplicateStagedSummary,
    DuplicateTrackSummary,
    ResolveDuplicateOperation,
    ResolveDuplicateRequest,
    UploadBatchOut,
    UploadBatchPage,
    UploadItemError,
    UploadItemOut,
    UploadItemPage,
    UploadTallyOut,
    UploadUsageOut,
)
from app.services import upload_commit, upload_journal, upload_zip
from app.services.duplicate_detection import DuplicateReport, TrackRef
from app.services.lost_tracks import gone_among, gone_tracks
from app.services.path_sanitize import assert_within
from app.services.storage_ledger import InsufficientStorage
from app.services.upload_errors import (
    UploadError,
    upload_archive_children_held,
    upload_batch_expired,
    upload_batch_not_found,
    upload_duplicate_match_unavailable,
    upload_item_not_cancellable,
    upload_item_not_found,
    upload_item_not_resolvable,
    upload_item_not_retryable,
    upload_limit_exceeded,
    upload_review_version_conflict,
    upload_storage_refused,
)
from app.services.upload_receipt import (
    ReceiptFiles,
    owner_dir,
    release_staged_source,
    remove_verified,
)
from app.services.upload_validation import duplicate_report_from_json, validation_token_key

if TYPE_CHECKING:
    from app.library import Library

logger = logging.getLogger(__name__)


class _Tokens(Protocol):
    def cancel(self, key: Hashable, /) -> object: ...


class _UsageFigures(Protocol):
    def upload_usage_figures(
        self, *, default_limit_bytes: int | None
    ) -> tuple[OwnerUsage, int, int]: ...


def _stored_report(stored: str) -> DuplicateReport | None:
    """The stored report; None when it is the failed report or corrupt."""
    try:
        return duplicate_report_from_json(stored)
    # Reason: A corrupted stored report of any shape reads as a failed check.
    except Exception as exc:  # noqa: BLE001
        logger.warning("stored duplicate report unreadable: %s", type(exc).__name__)
        return None


def _stored_conflicts(row: dict) -> list[str] | None:
    """The retained track UUIDs of a ``duplicate_conflict`` item; None when it has none or
    the stored list is corrupt."""
    stored = row["conflict_track_uuids"]
    if row["state"] != "duplicate_conflict" or stored is None:
        return None
    try:
        uuids = json.loads(stored)
        if not isinstance(uuids, list) or not all(isinstance(u, str) for u in uuids):
            raise ValueError("not a list of uuids")
        return uuids
    # Reason: A corrupted stored list of any shape reads as no conflicts.
    except Exception as exc:  # noqa: BLE001
        logger.warning("stored conflict matches unreadable: %s", type(exc).__name__)
        return None


def _staged_key(item_uuid: str) -> str:
    """A staged reference as the database stores it; ValueError when it is not a UUID."""
    return str(uuid.UUID(str(item_uuid)))


class _PageLookups:
    """What the matches of a page of items name, read from the caller's library in two queries
    for the whole page (the staged items with their batch, then the tracks by UUID), so a ref the
    caller cannot see reads as unavailable and the queries do not grow with the matches."""

    def __init__(self, library: "Library", rows: list[dict]) -> None:
        self.reports: dict[str, DuplicateReport | None] = {}
        self.conflicts: dict[str, list[str] | None] = {}
        track_uuids: set[str] = set()
        staged_uuids: set[str] = set()
        for row in rows:
            key = row["item_uuid"]
            if row["duplicate_report"] is not None:
                report = self.reports[key] = _stored_report(row["duplicate_report"])
                tracks: set[str] = set()
                staged: set[str] = set()
                try:
                    for m in () if report is None else report.matches:
                        if isinstance(m.subject, TrackRef):
                            tracks.add(m.subject.uuid_id)
                        else:
                            staged.add(_staged_key(m.subject.item_uuid))
                # Reason: A corrupted stored report of any shape reads as a failed check.
                except Exception as exc:  # noqa: BLE001
                    logger.warning("stored duplicate report unreadable: %s", type(exc).__name__)
                    self.reports[key] = None
                else:
                    track_uuids.update(tracks)
                    staged_uuids.update(staged)
            conflicts = self.conflicts[key] = _stored_conflicts(row)
            if conflicts is not None:
                track_uuids.update(conflicts)
        self.staged = library.upload_page_staged_items(sorted(staged_uuids)) if staged_uuids else {}
        # An item imported since reads as a library match of its track: that track is looked up too.
        track_uuids.update(
            s["result_track_uuid"]
            for s in self.staged.values()
            if s["state"] == "imported" and s["result_track_uuid"] is not None
        )
        self.tracks = library.upload_page_tracks(sorted(track_uuids)) if track_uuids else {}
        self.gone = gone_among(library, {u: t["file_path"] for u, t in self.tracks.items()})


def _duplicate_check(lookups: _PageLookups, row: dict) -> DuplicateCheckOut | None:
    """Built at read time from the stored refs; every lookup goes through
    the caller's library, so a ref the caller cannot see reads as unavailable."""
    if row["duplicate_report"] is None:
        return None
    failed = DuplicateCheckOut(
        version=1,
        status="failed",
        no_duplicates_found=False,
        exact=None,
        fingerprint=None,
        matches=[],
    )
    report = lookups.reports[row["item_uuid"]]
    if report is None:
        return failed
    try:
        return _build_check(lookups, report)
    # Reason: A corrupted stored report of any shape reads as a failed check.
    except Exception as exc:  # noqa: BLE001
        logger.warning("stored duplicate report unreadable: %s", type(exc).__name__)
        return failed


def _library_track_match(lookups: _PageLookups, uuid_id: str, **base: object) -> DuplicateMatchOut:
    """One library-track match entry, enriched through the caller's library (a
    track the caller cannot see reads ``available: false``)."""
    found = lookups.tracks.get(uuid_id)
    if found is not None and (found["pending_deletion"] or uuid_id in lookups.gone):
        found = None  # a track being deleted or without its file reads like a deleted one
    summary = None
    if found is not None:
        summary = DuplicateTrackSummary(
            title=found["title"],
            artist=found["artist"],
            album=found["album"],
            codec=found["codec"],
            bitrate_kbps=found["bitrate_kbps"],
            sample_rate_hz=found["sample_rate_hz"],
            duration_s=found["duration_s"],
        )
    return DuplicateMatchOut(
        **{
            **base,
            "subject_kind": "library_track",
            "track_uuid": uuid_id,
            "available": found is not None,
            "track": summary,
        }
    )


def _conflict_matches(lookups: _PageLookups, row: dict) -> list[DuplicateMatchOut] | None:
    """The retained matches of a ``duplicate_conflict`` item, in stored order."""
    uuids = lookups.conflicts[row["item_uuid"]]
    if uuids is None:
        return None
    try:
        return [
            _library_track_match(
                lookups,
                u,
                kind="exact",
                band="exact",
                score=None,
                item_uuid=None,
                track=None,
                staged_item=None,
            )
            for u in uuids
        ]
    # Reason: A corrupted stored list of any shape reads as no conflicts.
    except Exception as exc:  # noqa: BLE001
        logger.warning("stored conflict matches unreadable: %s", type(exc).__name__)
        return None


def _build_check(lookups: _PageLookups, report: DuplicateReport) -> DuplicateCheckOut:
    matches = []
    for m in report.matches:
        base = {
            "kind": m.kind,
            "band": m.band,
            "score": m.score,
            "track_uuid": None,
            "item_uuid": None,
            "track": None,
            "staged_item": None,
        }
        if isinstance(m.subject, TrackRef):
            matches.append(_library_track_match(lookups, m.subject.uuid_id, **base))
        else:
            item = lookups.staged.get(_staged_key(m.subject.item_uuid))
            if item is not None and item["state"] == "imported":
                # The matched upload has become a track in the library since:
                # the duplicate now lives there, so report that track.
                matches.append(_library_track_match(lookups, item["result_track_uuid"], **base))
                continue
            if item is not None and item["state"] not in STAGED_MATCH_STATES:
                item = None
            summary = None
            if item is not None:
                summary = DuplicateStagedSummary(
                    filename=item["filename"],
                    batch_uuid=item["batch_uuid"],
                    batch_created_at=item["batch_created_at"],
                )
            matches.append(
                DuplicateMatchOut(
                    **{
                        **base,
                        "subject_kind": "staged_item",
                        "item_uuid": m.subject.item_uuid,
                        "available": item is not None,
                        "staged_item": summary,
                    }
                )
            )
    return DuplicateCheckOut(
        version=1,
        status="complete",
        no_duplicates_found=report.no_duplicates_found(layers=("exact", "fingerprint")),
        exact=DuplicateCoverageOut(**asdict(report.exact)),
        fingerprint=DuplicateCoverageOut(**asdict(report.fingerprint)),
        matches=matches,
    )


def _item_out_from(row: dict, lookups: _PageLookups) -> UploadItemOut:
    error = None
    if row["error_code"] is not None:
        retryable = row["error_retryable"]
        error = UploadItemError(
            code=row["error_code"],
            message=row["error_message"],
            retryable=None if retryable is None else bool(retryable),
        )
    detected = None
    if row["detected_metadata"] is not None:
        try:
            detected = json.loads(row["detected_metadata"])
        # Reason: Corrupt stored metadata of any shape is shown as none.
        except Exception as exc:  # noqa: BLE001
            logger.warning("stored detected metadata unreadable: %s", type(exc).__name__)
        else:
            if not isinstance(detected, dict):
                logger.warning("stored detected metadata is not an object")
                detected = None
    return UploadItemOut(
        **{
            key: row[key]
            for key in UploadItemOut.model_fields
            if key
            not in (
                "error",
                "detected_metadata",
                "tag_write_supported",
                "duplicate_check",
                "conflict_matches",
            )
        },
        error=error,
        detected_metadata=detected,
        tag_write_supported=upload_journal.tag_write_supported(detected),
        duplicate_check=_duplicate_check(lookups, row),
        conflict_matches=_conflict_matches(lookups, row),
    )


def item_out(row: dict, library: "Library") -> UploadItemOut:
    return _item_out_from(row, _PageLookups(library, [row]))


def items_out(rows: list[dict], library: "Library") -> list[UploadItemOut]:
    """The answers for a page of items: every match of the page is looked up once."""
    lookups = _PageLookups(library, rows)
    return [_item_out_from(row, lookups) for row in rows]


def _batch_out(batch: dict) -> UploadBatchOut:
    return UploadBatchOut(
        batch_uuid=batch["batch_uuid"],
        label=batch["label"],
        created_at=batch["created_at"],
        updated_at=batch["updated_at"],
        item_count=batch["item_count"],
        state_counts=batch["state_counts"],
        auto_import=bool(batch["auto_import"]),
        tally=UploadTallyOut(**tally(batch["state_counts"])),
        failed_imports=batch["failed_imports"],
        items_path=f"/tracks/uploads/{batch['batch_uuid']}/items",
    )


def _check_limits(limits: UploadLimitsInfo, request: AllocationRequest) -> None:
    """Count, per-file and batch byte limits, in that order; no database access."""
    items = request.items
    if len(items) > limits.max_files_per_batch:
        raise upload_limit_exceeded(
            "max_files_per_batch",
            limits.max_files_per_batch,
            f"This upload has {len(items)} files; the limit is {limits.max_files_per_batch}.",
        )
    if limits.max_file_bytes is not None:
        for item in items:
            if item.byte_length > limits.max_file_bytes:
                raise upload_limit_exceeded(
                    "max_file_bytes",
                    limits.max_file_bytes,
                    f"A file is larger than the limit of {format_bytes(limits.max_file_bytes)}.",
                    item_uuid=str(item.item_uuid),
                )
    total = sum(item.byte_length for item in items)
    # A single file of any size is a valid batch; the batch bytes only group files.
    if len(items) > 1 and total > limits.max_batch_bytes:
        raise upload_limit_exceeded(
            "max_batch_bytes",
            limits.max_batch_bytes,
            f"This upload totals {format_bytes(total)}; the limit is "
            f"{format_bytes(limits.max_batch_bytes)}.{over_by(total, limits.max_batch_bytes)}",
        )


# One item is under 2 KiB for ordinary names; JSON escaping can inflate an exotic name to
# 12 bytes a character, so a batch of only such names is answered 413. The cap never falls
# below 256 KiB.
_ALLOCATION_ITEM_BYTES = 2048
_ALLOCATION_BODY_FLOOR = 256 * 1024


def allocation_body_cap(max_files_per_batch: int) -> int:
    """The largest allocation body read for a batch limit of ``max_files_per_batch``."""
    return max(_ALLOCATION_BODY_FLOOR, max_files_per_batch * _ALLOCATION_ITEM_BYTES + 4096)


def allocate(
    library: "Library",
    limits: UploadLimitsInfo,
    request: AllocationRequest,
    *,
    now: int,
    default_limit_bytes: int | None,
) -> tuple[bool, AllocationResponse]:
    """Returns (created, AllocationResponse). A repeated request is answered with the
    stored batch before any limit; a new one is checked inside the allocation's own
    transaction."""

    def admit(totals: AllocationTotals) -> None:
        _check_limits(limits, request)
        usage = totals.usage
        if usage.limit_bytes is None:
            return
        # While sizes are unknown, only the known bytes are checked against the limit.
        known = not_none(usage.library_known, "the known bytes")
        counted = not_none(usage.counted, "the counted bytes")
        used = known + counted + not_none(totals.announced, "the announced bytes")
        needed = sum(item.byte_length for item in request.items)
        if used + needed > usage.limit_bytes:
            raise upload_storage_refused(
                InsufficientStorage(
                    "storage_limit_exceeded",
                    "This upload would take your library past its storage limit.",
                    needed=needed,
                    available=max(0, usage.limit_bytes - used),
                    limit=usage.limit_bytes,
                    used=used,
                    sizes_unknown=usage.sizes_unknown,
                )
            )

    try:
        created = library.allocate_upload_batch(
            request, now=now, admit=admit, default_limit_bytes=default_limit_bytes
        )
    except OperationConflict as exc:
        raise operation_conflict(
            UploadError, "This upload batch ID was already used for a different request."
        ) from exc
    except UploadItemsInUse as exc:
        raise UploadError(
            409,
            "upload_item_conflict",
            "Some item IDs are already used by another of your uploads.",
            retryable=False,
            conflicting_item_uuids=exc.item_uuids,
        ) from exc
    batch_uuid = str(request.batch_uuid)
    batch = library.get_upload_batch(batch_uuid)
    if batch is None:  # the receipt replays but retention pruned the batch
        raise upload_batch_expired()
    items = library.list_upload_items(batch_uuid, top_level_only=True)
    return created, AllocationResponse(
        batch=_batch_out(batch),
        items=items_out(items, library),
        limits=limits,
    )


def get_batch(library: "Library", batch_uuid: str) -> UploadBatchOut:
    batch = library.get_upload_batch(batch_uuid)
    if batch is None:
        raise upload_batch_not_found()
    return _batch_out(batch)


def get_item(library: "Library", item_uuid: str) -> UploadItemOut:
    row = library.get_upload_item(item_uuid)
    if row is None:
        raise upload_item_not_found()
    return item_out(row, library)


def list_batches(library: "Library", after: str | None, limit: int) -> UploadBatchPage:
    cursor = None if after is None else decode_cursor(after, ("int", "uuid"))
    rows = library.list_upload_batches(after=cursor, limit=limit + 1)
    page, next_after = page_rows(rows, limit, lambda r: [r["created_at"], r["batch_uuid"]])
    return UploadBatchPage(batches=[_batch_out(r) for r in page], next_after=next_after)


def _item_cursor_key(row: dict) -> list:
    """The keyset key of an item row; a member key too long for a bounded cursor
    is left null and read back from the item itself."""
    key = [row["selection_index"], row["member_order_key"], row["item_uuid"]]
    if len(encode_cursor(key)) > MAX_CURSOR_CHARS:
        key[1] = None
    return key


def list_items(
    library: "Library", batch_uuid: str, after: str | None, limit: int
) -> UploadItemPage:
    cursor = None if after is None else decode_cursor(after, ("int", "str?", "uuid"))
    if not library.upload_batch_exists(batch_uuid):
        raise upload_batch_not_found()
    if cursor is not None and cursor[1] is None:
        # The key was too long to carry: it is the cursor item's own member key.
        own = library.get_upload_item(cursor[2])
        if own is None or own["batch_uuid"] != batch_uuid or own["selection_index"] != cursor[0]:
            raise invalid_cursor()
        cursor = (cursor[0], own["member_order_key"], cursor[2])
    rows = library.list_upload_items(batch_uuid, after=cursor, limit=limit + 1)
    page, next_after = page_rows(rows, limit, _item_cursor_key)
    return UploadItemPage(items=items_out(page, library), next_after=next_after)


def _release_cancelled_source(
    library: "Library",
    item_uuid: str,
    uploads_root: Path,
    now: int,
    from_states: tuple[str, ...] = ("cancelled", "expanded"),
) -> None:
    """A cancelled item that still records a validated source gives it back:
    remove the file, and only once it is gone clear the path and release its
    quota row together. Anything else stays recorded (logged by type only); the
    cancel itself still succeeds. A receiving item records no source path."""
    try:
        recorded = library.get_upload_item_source_path(item_uuid)
        if recorded is None:
            return
        release_staged_source(
            library,
            item_uuid=item_uuid,
            path=Path(recorded),
            files=ReceiptFiles(),
            within=owner_dir(uploads_root, library.owner_id),
            now=now,
            from_states=tuple(from_states),
            remove=remove_verified,
        )
    # Reason: The item is cancelled either way; a source not released is only logged.
    except Exception as exc:  # noqa: BLE001
        logger.warning("cancelled upload source not released: %s", type(exc).__name__)


def cancel(
    library: "Library",
    item_uuid: str,
    *,
    now: int,
    tokens: _Tokens | None = None,
    uploads_root: Path | None = None,
    wake_janitor: Callable[[], None] | None = None,
) -> UploadItemOut:
    """Cancel an item; never waits for a transfer. ``tokens`` (the shared
    CancelTokens) signals a running receipt right after the durable write.
    ``wake_janitor`` (the janitor thread's wake, None when it is off) is called
    once when children were cancelled, so their sources are given back now."""
    changed, row, children = library.cancel_upload_item(
        item_uuid, from_states=sorted(CANCELLABLE), now=now
    )
    if row is None:
        raise upload_item_not_found()
    if changed or row["state"] in ("cancelled", "expanded"):
        owner = library.owner_id
        for uid in [item_uuid, *children]:
            if tokens is not None:
                tokens.cancel((owner, uid))  # the receipt's token
                tokens.cancel(validation_token_key(owner, uid))
        # Only the item's own source here; an archive's children give theirs
        # back through the janitor, which releases every cancelled item's recorded source.
        if uploads_root is not None:
            _release_cancelled_source(library, item_uuid, uploads_root, now)
            # Members a busy run of the archive kept for its retry: no retry comes now.
            upload_zip.kept_members.release(uploads_root, owner, row)
        if children and wake_janitor is not None:
            wake_janitor()  # ends the janitor's wait; its pass runs on its own thread
        return item_out(row, library)
    raise upload_item_not_cancellable(row["state"])


def resolve_duplicate(
    library: "Library",
    request: ResolveDuplicateRequest,
    item_uuid: str,
    *,
    now: int,
    uploads_root: Path,
) -> UploadItemOut:
    """Close a review_ready or duplicate_conflict item as a duplicate of one of
    its live library matches (reported, or retained by the conflict)."""
    chosen = str(request.existing_track_uuid)
    gone = gone_tracks(library, [chosen])

    def decide(
        row: dict, is_live: Callable[[str], bool], imported_track_of: Callable[[str], str | None]
    ) -> tuple[str, str]:
        if row["review_version"] != request.expected_review_version:
            raise upload_review_version_conflict(row["review_version"])
        if row["state"] not in ("review_ready", "duplicate_conflict"):
            raise upload_item_not_resolvable(row["state"])
        kinds: dict[str, str] = {}
        # A stored report or conflict list that cannot be read has no matches to use.
        report = (
            _stored_report(row["duplicate_report"]) if row["duplicate_report"] is not None else None
        )
        if report is not None:
            for m in report.matches:
                if m.kind not in ("exact", "fingerprint"):
                    continue
                if isinstance(m.subject, TrackRef):
                    track = m.subject.uuid_id
                else:
                    # A staged match imported since reads as a library match of its track.
                    try:
                        track = imported_track_of(_staged_key(m.subject.item_uuid))
                    except ValueError:
                        track = None
                    if track is None:
                        continue
                if kinds.get(track) != "exact":
                    kinds[track] = m.kind
        retained = _stored_conflicts(row)
        if retained is not None:
            kinds.update(dict.fromkeys(retained, "exact"))  # exact wins
        if chosen not in kinds or chosen in gone or not is_live(chosen):
            raise upload_duplicate_match_unavailable()
        return chosen, kinds[chosen]

    try:
        outcome, row = library.resolve_upload_duplicate(
            item_uuid,
            request_model=ResolveDuplicateOperation.model_validate(
                {"item_uuid": item_uuid, "request": request}
            ),
            decide=decide,
            now=now,
        )
    except OperationConflict as exc:
        raise operation_conflict(UploadError) from exc
    if outcome == "not_found":
        raise upload_item_not_found()
    if outcome == "resolved":
        _release_cancelled_source(library, item_uuid, uploads_root, now, from_states=("duplicate",))
    return item_out(row, library)


def _release_failed_children(
    library: "Library", item_uuid: str, uploads_root: Path, now: int
) -> None:
    """Before a Retry of a failed archive, its failed or cancelled children that
    still record a source give it back (a failure that could not remove a file
    leaves it recorded). A file that stays is logged by type only; the Retry is
    then refused, because the new run could not unpack while it is held."""
    for child in library.list_upload_children_holding_sources(item_uuid=item_uuid):
        try:
            release_staged_source(
                library,
                item_uuid=child["item_uuid"],
                path=Path(child["source_path"]),
                files=ReceiptFiles(),
                within=owner_dir(uploads_root, library.owner_id),
                now=now,
                from_states=("failed", "cancelled"),
                remove=remove_verified,
            )
        except Exception as exc:
            if is_sqlite_busy(exc):
                raise
            logger.warning(
                "archive child source not released before a retry: %s", type(exc).__name__
            )


def retry(
    library: "Library",
    item_uuid: str,
    expected_review_version: int,
    *,
    now: int,
    uploads_root: Path,
) -> UploadItemOut:
    """Retry a duplicate_conflict or retryable failed item. Returns the item DTO."""

    def source_present(recorded: str) -> bool:
        # Gone only when verifiably so; anything else the worker will type.
        try:
            assert_within(Path(recorded), owner_dir(uploads_root, library.owner_id))
        # Reason: A path not proven inside this owner's folder is not its source.
        except Exception:  # noqa: BLE001
            return False  # not inside this owner's folder: not its source
        try:
            os.lstat(recorded)
        except FileNotFoundError:
            return not uploads_root.is_dir()  # with the folder away nothing is known of the file
        # Reason: Gone only when verifiably so; any other failure counts as present.
        except Exception:  # noqa: BLE001
            return True
        return True

    # Looked at before any transaction: a hung mount must not hold the write
    # lock. The transaction answers a conflict if the recorded path moved since.
    # Only a retry that can be due looks at the disk at all.
    row = library.get_upload_item(item_uuid)
    source_checked = None
    if (
        row is not None
        and row["state"] == "failed"
        and row["error_retryable"] == 1
        and row["review_version"] == expected_review_version
    ):
        _release_failed_children(library, item_uuid, uploads_root, now)
        recorded = library.get_upload_item_source_path(item_uuid)
        present = recorded is not None and source_present(recorded)
        source_checked = (recorded, present)
    outcome, row = library.retry_upload_item(
        item_uuid,
        expected_review_version=expected_review_version,
        source_checked=source_checked,
        now=now,
    )
    if outcome == "not_found":
        raise upload_item_not_found()
    if outcome == "version_conflict":
        raise upload_review_version_conflict(row["review_version"])
    if outcome == "not_retryable":
        raise upload_item_not_retryable(row["state"])
    if outcome == "children_held":
        raise upload_archive_children_held(row["state"])
    return item_out(row, library)


def commit(
    library: "Library", request: CommitRequest, item_uuid: str, *, uploads_root: Path, now: int
) -> tuple[int, UploadItemOut]:
    """Accept a commit; returns ``(status, item DTO)``."""
    status, row = upload_commit.accept(
        library, request, item_uuid, uploads_root=uploads_root, now=now
    )
    return status, item_out(row, library)


def review_source(library: "Library", item_uuid: str, uploads_root: Path) -> tuple[Path, dict]:
    """The staged source of the caller's own review_ready item and its detected
    metadata, with a usable ``mime``. Everything that is not servable (no such item,
    another state, a path outside the tree, a missing file, unreadable metadata) is
    the same ``upload_item_not_found``: never a path."""
    stored = library.get_upload_preview(item_uuid)
    if stored is None or stored["source_path"] is None or stored["detected_metadata"] is None:
        raise upload_item_not_found()
    try:
        detected = json.loads(stored["detected_metadata"])
        mime = detected["mime"]
        if not isinstance(mime, str) or not mime:
            raise ValueError("no mime")
        path = Path(stored["source_path"])
        assert_within(path, owner_dir(uploads_root, library.owner_id))
        if not path.is_file():
            raise FileNotFoundError
        return path, detected
    # Reason: Any failure to find the source is answered as not found, with no detail.
    except Exception as exc:  # noqa: BLE001
        raise _source_unavailable(exc) from None


def _source_unavailable(error: Exception) -> UploadError:
    logger.warning("upload source unavailable: %s", type(error).__name__)
    return upload_item_not_found()


def open_preview(library: "Library", item_uuid: str, uploads_root: Path) -> tuple[BinaryIO, str]:
    """``(handle, mime)`` of the caller's own review_ready item. A file that cannot be
    opened is not servable either."""
    path, detected = review_source(library, item_uuid, uploads_root)
    try:
        return open(path, "rb"), detected["mime"]
    except OSError as exc:
        raise _source_unavailable(exc) from None


def upload_usage(
    library: "Library | _UsageFigures",
    *,
    default_limit_bytes: int | None,
    background_paused: bool = False,
) -> UploadUsageOut:
    """The caller's usage, limit and count waiting to be checked, from one read."""
    usage, waiting_to_check, queued_bytes = library.upload_usage_figures(
        default_limit_bytes=default_limit_bytes
    )
    return UploadUsageOut(
        library_bytes=not_none(usage.library_known, "the known bytes"),
        library_sizes_unknown=not_none(usage.sizes_unknown, "the unknown sizes"),
        waiting_bytes=not_none(usage.counted, "the counted bytes"),
        queued_bytes=queued_bytes,
        limit_bytes=usage.limit_bytes,
        waiting_to_check=waiting_to_check,
        background_paused=background_paused,
    )
