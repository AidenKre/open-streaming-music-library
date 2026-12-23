import logging
import os
import time
import unicodedata
import uuid
from pathlib import Path

from app.core.disk_full import is_disk_full
from app.core.durable_fs import fsync_file
from app.core.invariant import not_none
from app.core.permission_refusal import (
    OPEN_FOR_READING,
    OPEN_FOR_WRITING,
    read_refusal,
    report_permission_refusal,
)
from app.database import DatabaseError, DatabaseRefused
from app.database.core import TrackNotFound
from app.database.errors import TrackPendingDeletion
from app.database.tracks import (
    EDITABLE_METADATA_COLUMNS,
    SIZE_UNCHANGED,
    RevisionConflict,
    normalize_edit_fields,
)
from app.library import Library
from app.models.batch_edit import BatchEditedTrack, BatchEditResponse, TrackBatchEditRequest
from app.models.track import Track
from app.models.track_meta_data import TrackMetaData
from app.models.write_mode import WriteMode
from app.services.audio_identity import snapshot_size, stat_snapshot
from app.services.conversion import TrackFileUnreadable, master_is_there
from app.services.ffmpeg_runner import ToolOptions
from app.services.identity_wakeup import Notifier

# Journal recovery lives in ``journal_recovery`` (runtime) and ``journal_settle``
# (start-up); these names stay importable from here.
from app.services.journal_recovery import (  # noqa: F401
    JournalOwnershipUnproven,
    JournalRecoveryDeferred,
    PendingOldMasters,
    finish_kept_journal_rows,
    finish_track_journal_rows,
    reached_durable_point,
)
from app.services.journal_settle import reconcile_journal  # noqa: F401
from app.services.master_replace import (  # noqa: F401
    MoveRefused,
    flush_journal_row,
    move_to_new_path,
    report_move_refusal,
    settle_old_master,
)
from app.services.metadata import TagWriteError, build_ffmpeg_tags, is_wav, write_metadata_tags
from app.services.organizer import flush_move, sanitized_destination_path
from app.services.path_sanitize import assert_within
from app.services.staged_files import StagedKind, staged_name
from app.services.storage_ledger import TAG_WRITE, StorageLedger
from app.services.track_edit_errors import TagEditDiskFull
from app.services.work_pool import Slot


class MasterWriteError(Exception):
    """A ``db_and_master`` edit could not place the master on disk (staging or
    move failed). The DB is left unchanged so the caller can surface a 5xx."""


class MasterFileRefused(Exception):
    """The track's file could not be examined: permission refused; nothing was written."""


class NameInUse(Exception):
    """A tag edit's new path is another track's: the edit was not made."""


class MasterSwapPending(Exception):
    """An in-place ``db_and_master`` edit committed and kept its journal row,
    but swapping the new master in failed; the kept row finishes the swap
    (the track's next edit, or startup). ``revision`` is the edit's committed
    revision: the edit is saved, so the route answers it as saved."""

    def __init__(
        self, revision: int, message: str = "could not write the new master to disk"
    ) -> None:
        super().__init__(message)
        self.revision = revision


logger = logging.getLogger(__name__)

# Room a tag edit reserves beyond the source's size for its staged copy.
TAG_WRITE_HEADROOM_BYTES = 16 * 1024 * 1024


class TrackEditor:
    """Orchestrates a track metadata edit across the DB and (optionally) the
    master file. File I/O lives here, never in the pure-DB spine. A per-uuid
    ``TrackLocks`` lock (held by the caller) serializes the staging→move→commit
    region; the ``edit_journal`` + ``reconcile_journal`` make the move↔commit
    window crash-safe."""

    def __init__(
        self,
        music_library_dir: Path,
        staging_dir: Path,
        identity_signal: Notifier | None = None,
        pending_old_masters: PendingOldMasters | None = None,
        *,
        storage_ledger: StorageLedger | None = None,
    ) -> None:
        self._library = Path(music_library_dir)
        # Anything with notify() (the app passes the identity worker's wake-up); None = no wake-up.
        self._identity_signal = identity_signal
        self._staging = Path(staging_dir)
        # Old masters kept after a failed durable point (shared with conversion).
        self._pending = (
            pending_old_masters if pending_old_masters is not None else PendingOldMasters()
        )
        # None: no storage check.
        self._ledger = storage_ledger

    def apply_edit(
        self,
        library: Library,
        uuid_id: str,
        fields: dict,
        base_revision: int | None,
        write_mode: WriteMode,
        *,
        slot: Slot | None = None,
    ) -> tuple[int, bool]:
        """Returns ``(new_revision, master_written)``. ``db_only`` never touches
        the file. ``db_and_master`` also rewrites the file's tags and relocates
        it when artist/album change — except for WAV or a missing master, which
        degrade to DB-only with ``master_written=False``. Raises
        ``TrackPendingDeletion`` (writing nothing) for a track whose deletion
        is pending. ``slot`` is the pool slot the caller took for the file write;
        it goes to the tag write and its re-probe."""
        # The caller holds the track lock, and the deletion worker writes its
        # journal row only under that same lock, so this check holds for the
        # whole edit.
        if library.is_pending_deletion(uuid_id):
            raise TrackPendingDeletion(uuid_id)
        # Canonicalize up front (NFC + year/date reconciliation) so the merged
        # state, the destination path, and the file tags are all derived from
        # the same bytes the DB spine will store. The spine normalizes again
        # itself (idempotent) for callers that skip this orchestrator.
        fields = normalize_edit_fields(fields)
        if write_mode is WriteMode.db_only:
            return library.apply_track_metadata_edit(
                uuid_id, fields, base_revision, file_size=SIZE_UNCHANGED
            ).revision, False

        track = library.get_track_by_uuid(uuid_id)
        if track is None:
            raise TrackNotFound(uuid_id)
        # Fail a stale edit fast, before the full-file staging remux (and the
        # relocate path's journal + move). The in-transaction check inside
        # apply_track_metadata_edit stays the authoritative one.
        if base_revision is None or base_revision != track.revision:
            raise RevisionConflict(uuid_id, base_revision, track.revision)
        source = Path(track.file_path)
        # WAV tagging is out of scope: the file is never written, so it is
        # never looked at either.
        if is_wav(source):
            return self._without_master(library, uuid_id, fields, base_revision, slot)

        try:
            master_missing = not master_is_there(source, library.root, owner_id=library.owner_id)
        except TrackFileUnreadable as e:
            # A file that cannot be examined is not a missing one: nothing is
            # written, and the edit does not fall back to DB-only.
            if e.refused:
                raise MasterFileRefused() from e
            raise MasterWriteError("the server can't read this track's file") from e
        if master_missing:
            # A missing master can't be written; degrade to DB-only rather
            # than fail the edit.
            return self._without_master(library, uuid_id, fields, base_revision, slot)

        return self._apply_with_master(library, uuid_id, fields, base_revision, track, source, slot)

    def apply_batch_edit(
        self, library: Library, request: TrackBatchEditRequest, *, slot: Slot | None = None
    ) -> BatchEditResponse:
        """One database-only edit on every track of one album or artist
        (``Database.apply_batch_metadata_edit``, whose errors it lets through).
        No file is read or written. The caller holds the lock of every listed
        track that is the library's."""
        if request.write_mode is WriteMode.db_and_master:
            raise NotImplementedError
        revisions = library.apply_batch_metadata_edit(request, now=int(time.time()))
        return BatchEditResponse(
            batch_id=str(request.batch_id),
            tracks=[
                BatchEditedTrack(uuid_id=uuid_id, revision=revision, master_written=False)
                for uuid_id, revision in sorted(revisions.items())
            ],
        )

    def _without_master(
        self,
        library: Library,
        uuid_id: str,
        fields: dict,
        base_revision: int | None,
        slot: Slot | None,
    ) -> tuple[int, bool]:
        """The DB-only edit of a master that cannot be written. No file is
        written: the slot goes back at once."""
        if slot is not None:
            slot.release()
        rev = library.apply_track_metadata_edit(
            uuid_id, fields, base_revision, file_size=SIZE_UNCHANGED
        ).revision
        return rev, False

    def _finish_kept_rows(self, library: Library, uuid_id: str) -> None:
        """Finish this track's kept journal rows (runtime recovery,
        ``journal_recovery.reconcile_one``) before staging or writing; refuse
        the edit if any row remains."""
        finish_track_journal_rows(
            library, uuid_id, self._library, self._identity_signal, self._pending
        )
        if library.has_journal_entry_for_uuid(uuid_id):
            raise MasterWriteError("an earlier file operation on this track could not be finished")

    def _apply_with_master(
        self,
        library: Library,
        uuid_id: str,
        fields: dict,
        base_revision: int | None,
        track: Track,
        source: Path,
        slot: Slot | None = None,
    ) -> tuple[int, bool]:
        self._finish_kept_rows(library, uuid_id)
        merged = track.metadata.model_copy(update=fields)
        root = library.root
        if root is None:
            raise RuntimeError("a master write needs the library to have a root")
        dest = sanitized_destination_path(source.name, merged, root)
        # Before anything touches the disk (explicit raises, hold under -O).
        assert_within(root, self._library)
        assert_within(source, root)
        assert_within(dest, root)

        # A file the system refuses to open is refused before any tool starts.
        refused = read_refusal(source)
        if refused is not None:
            report_permission_refusal(
                user_id=library.owner_id,
                root=root,
                path=source,
                attempt=OPEN_FOR_READING,
                exc=refused,
            )
            raise MasterFileRefused() from refused
        # Released however the edit ends; a staged copy
        # a kept journal row owns needs no reservation.
        try:
            reservation = self._reserve(library, uuid_id, source)
        except FileNotFoundError:
            # The master went after apply_edit saw it: the same edit a moment
            # later would find it missing and degrade, so this one does too.
            return self._without_master(library, uuid_id, fields, base_revision, slot)
        try:
            temp = self._stage_edited_copy(uuid_id, source, _reconcile_fields(merged, fields), slot)
            # On a case-insensitive disk a case-only rename builds another spelling
            # of the same file: edit in place, keeping the on-disk spelling (it
            # resolves on both kinds of disk, so the next edit takes this branch).
            if dest == source or _another_spelling_of(dest, source):
                rev = self._inplace(library, uuid_id, fields, base_revision, source, temp)
            else:
                rev = self._relocate(
                    library, uuid_id, fields, base_revision, source, dest, temp, root
                )
            return rev, True
        finally:
            if reservation is not None:
                self._release(reservation)

    def _stage_edited_copy(
        self, uuid_id: str, source: Path, tag_fields: dict, slot: Slot | None
    ) -> Path:
        """A flushed copy of ``source`` with ``tag_fields`` written, in staging
        (outside the watched folders; ``-c copy`` keeps the encoded cache valid)."""
        self._staging.mkdir(parents=True, exist_ok=True)
        # One name per operation, so a later edit of the track never touches a
        # temp a kept journal row still owns.
        temp = self._staging / staged_name(
            uuid_id, uuid.uuid4().hex, StagedKind.EDITED, source.suffix
        )
        try:
            write_metadata_tags(
                source,
                temp,
                build_ffmpeg_tags(tag_fields),
                options=ToolOptions(held=slot),
            )
        except TagWriteError as e:
            if is_disk_full(e):
                raise TagEditDiskFull() from e
            raise
        try:
            fsync_file(temp)
        except OSError as e:
            temp.unlink(missing_ok=True)
            logger.warning("could not flush the staged master of %s", uuid_id)
            if is_disk_full(e):
                raise TagEditDiskFull() from e
            raise MasterWriteError("could not write the new master to disk") from e
        return temp

    def _release(self, reservation: int) -> None:
        try:
            not_none(self._ledger, "the storage ledger").release(reservation)
        # Reason: Never replaces the edit's outcome; the next start's reconcile releases the lease.
        except Exception as e:  # noqa: BLE001
            # Never replaces the edit's outcome; the next start's reconcile
            # releases the lease of this server run.
            logger.warning("tag edit storage release failed (%s)", type(e).__name__)

    def _reserve(self, library: Library, uuid_id: str, source: Path) -> int | None:
        if self._ledger is None:
            return None
        return self._ledger.reserve(
            owner_id=library.owner_id,
            purpose=TAG_WRITE,
            nbytes=source.stat().st_size + TAG_WRITE_HEADROOM_BYTES,
            subject_ref=uuid_id,
        )

    def _inplace(
        self,
        library: Library,
        uuid_id: str,
        fields: dict,
        base_revision: int | None,
        source: Path,
        temp: Path,
    ) -> int:
        journaled = False
        try:
            # The journal row is saved in the edit's own commit, before the replace
            # (file old, database new is harmless). From then on the journal owns
            # `temp`: reconcile_journal finishes the swap, so the error paths below
            # must not delete it.
            try:
                rev, entry = library.apply_track_metadata_edit(
                    uuid_id,
                    fields,
                    base_revision,
                    file_size=snapshot_size(stat_snapshot(temp)),
                    journal=(str(source), str(temp)),
                )
            except DatabaseRefused as e:
                # The edit and its row are one transaction: neither was saved.
                if is_disk_full(e):
                    raise TagEditDiskFull() from e
                raise
            journaled = True
            try:
                os.replace(temp, source)
            except OSError as e:
                if isinstance(e, PermissionError):
                    report_permission_refusal(
                        user_id=library.owner_id,
                        root=library.root,
                        path=source,
                        attempt=OPEN_FOR_WRITING,
                        exc=e,
                    )
                else:
                    logger.warning(
                        "could not swap in the new master of %s: %s",
                        uuid_id,
                        type(e).__name__,
                    )
                raise MasterSwapPending(rev) from e
            flush_move(source, temp)
            # The new bytes are in place: mark the audio identity stale in its own
            # short txn (the edit committed before the replace).
            try:
                library.mark_audio_identity_stale(uuid_id, "tag_write")
            # Reason: The edit is complete; the kept journal row is settled later.
            except Exception as e:  # noqa: BLE001
                # Complete; the kept journal row is settled
                # later by the identity worker or start-up.
                logger.warning(
                    "identity mark failed after tag write for %s: %s",
                    uuid_id,
                    type(e).__name__,
                )
                return rev
            try:
                library.delete_journal_entry(entry)
            except DatabaseError as e:
                # Complete; the row is kept (busy or full database alike).
                logger.warning(
                    "journal row kept after tag write for %s: %s",
                    uuid_id,
                    type(e).__name__,
                )
                return rev
            self._notify_identity()
            return rev
        except BaseException:
            if not journaled:
                # DB commit or journal insert failed — nothing references `temp`.
                temp.unlink(missing_ok=True)
            raise

    def _notify_identity(self) -> None:
        """Wake the identity worker; call only after the marking txn committed."""
        if self._identity_signal is not None:
            self._identity_signal.notify()

    def _relocate(
        self,
        library: Library,
        uuid_id: str,
        fields: dict,
        base_revision: int | None,
        source: Path,
        dest: Path,
        temp: Path,
        root: Path,
    ) -> int:
        # The shared moving sequence journals the move before doing it and
        # undoes it when the commit raises. The staged temp is dropped here,
        # at once, whenever the sequence releases it (no row names it then).
        commit_errors = []

        def commit() -> int:
            try:
                return library.apply_track_metadata_edit(
                    uuid_id,
                    fields,
                    base_revision,
                    new_file_path=str(dest),
                    master_rewritten=True,
                    file_size=snapshot_size(stat_snapshot(dest)),
                ).revision
            except BaseException as e:
                commit_errors.append(e)
                raise

        try:
            rev = move_to_new_path(
                library,
                uuid_id,
                intent="relocate",
                source=source,
                dest=dest,
                staged=temp,
                root=root,
                pending_old_masters=self._pending,
                commit=commit,
                release_staged=lambda: temp.unlink(missing_ok=True),
            )
        except MoveRefused as refused:
            raise self._placement_error(library, uuid_id, root, dest, refused) from None
        except DatabaseRefused as e:
            # The commit's own error comes back only once the copy was moved
            # back and the row removed: then nothing was changed.
            if is_disk_full(e) and any(e is c for c in commit_errors):
                raise TagEditDiskFull() from e
            raise
        self._notify_identity()
        return rev

    @staticmethod
    def _placement_error(
        library: Library, uuid_id: str, root: Path, dest: Path, refused: MoveRefused
    ) -> Exception:
        """The edit's error when the master could not be placed at ``dest``."""
        if refused.reason == MoveRefused.PATH_RECORDED:
            return NameInUse()
        if refused.refusal is not None:
            report_move_refusal(library, root, dest, refused.refusal)
            return MasterFileRefused()
        logger.warning("could not place the master of %s at its new location", uuid_id)
        return MasterWriteError("could not place the master at its new location")


def _reconcile_fields(merged: TrackMetaData, fields: dict) -> dict:
    """What the file's tags are written from: every edited field (None clears
    it) and every field the database holds. An untouched empty column is left
    out: the database cannot tell "cleared" from "never read", so the file's
    tag is kept."""
    return {
        col: getattr(merged, col)
        for col in EDITABLE_METADATA_COLUMNS
        if col in fields or getattr(merged, col) is not None
    }


def _another_spelling_of(dest: Path, source: Path) -> bool:
    """Whether ``dest`` is a different spelling (case/Unicode form) of ``source``."""
    if str(dest) == str(source):
        return False

    def fold(p: Path) -> str:
        return unicodedata.normalize("NFC", str(p)).casefold()

    if fold(dest) != fold(source):
        return False
    try:
        return os.path.samefile(dest, source)
    except OSError:
        return False
