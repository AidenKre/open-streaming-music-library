import contextlib
import logging
import math
import os
import time
import uuid
from collections.abc import Callable, Iterator, Sequence
from contextlib import AbstractContextManager
from pathlib import Path
from time import monotonic
from typing import NamedTuple, Protocol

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
from app.database.batch_edits import PreparedCopy, SavedBatch, batch_answer
from app.database.core import TrackNotFound
from app.database.errors import TrackPendingDeletion
from app.database.tracks import SIZE_UNCHANGED, RevisionConflict, normalize_edit_fields
from app.library import Library
from app.models.batch_edit import BatchEditResponse, TrackBatchEditRequest
from app.models.track import Track
from app.models.write_mode import WriteMode
from app.services.audio_identity import snapshot_size, stat_snapshot
from app.services.conversion import TrackFileUnreadable, master_is_there
from app.services.edit_paths import assert_track_within
from app.services.ffmpeg_runner import ToolOptions
from app.services.file_ops import flush_moves, is_another_spelling_of, is_occupied
from app.services.identity_wakeup import Notifier
from app.services.import_outcome import FileSignature, file_signature, is_replaced

# Journal recovery lives in ``journal_recovery`` (runtime) and ``journal_settle``
# (start-up); these names stay importable from here.
from app.services.journal_recovery import (  # noqa: F401
    EarlierChangeRefused,
    JournalOwnershipUnproven,
    JournalRecoveryDeferred,
    PendingOldMasters,
    finish_track_journal_rows,
    is_current_master,
    reached_durable_point,
    swap_waits_for_start,
)
from app.services.journal_settle import reconcile_journal  # noqa: F401
from app.services.master_replace import (
    Move,
    MoveRefused,
    delete_copies,
    end_rows,
    groups,
    move_all_to_new_paths,
    move_to_new_path,
    refuse_taken_paths,
    report_move_refusal,
)
from app.services.metadata import TagWriteError, is_wav, write_metadata_tags
from app.services.organizer import sanitized_destination_path
from app.services.path_sanitize import assert_within
from app.services.planned_copy import BatchPlan, PlannedCopy, tags_of_edit
from app.services.staged_files import StagedKind, staged_name
from app.services.storage_ledger import TAG_WRITE, StorageLedger
from app.services.track_edit_errors import MasterFileRefused, NewFolderRefused, TagEditDiskFull
from app.services.track_locks import FILE_SWAP_MARGIN_S, FILE_SWAP_WAIT_S
from app.services.work_pool import Slot


class MasterWriteError(Exception):
    """A ``db_and_master`` edit could not place the master on disk (staging or
    move failed). The DB is left unchanged so the caller can surface a 5xx."""


class SwapWaitsForStart(MasterWriteError):
    """An earlier file operation that only the server's next start finishes."""


class NameInUse(Exception):
    """A tag edit's new path is another track's: the edit was not made."""


class NewPathOccupied(Exception):
    """A file no track names is at a tag edit's new path, or in place of a folder above
    it: the edit was not made."""


class TrackStopsBatch(Exception):
    """The file of one track stopped a batch edit: nothing was changed. ``error`` is
    what the single edit of the track would raise, ``title`` the track's own."""

    def __init__(self, uuid_id: str, title: str | None, error: Exception) -> None:
        super().__init__(uuid_id)
        self.uuid_id = uuid_id
        self.title = title
        self.error = error


class MasterSwapPending(Exception):
    """An in-place ``db_and_master`` edit committed and kept its journal row,
    but swapping the new master in failed; the kept row finishes the swap
    (the journal finisher, the track's next edit, or startup). ``revision`` is the
    edit's committed revision: the edit is saved, so the route answers it as saved."""

    def __init__(
        self, revision: int, message: str = "could not write the new master to disk"
    ) -> None:
        super().__init__(message)
        self.revision = revision


logger = logging.getLogger(__name__)

# Room a tag edit reserves beyond the sources' sizes for its staged copies.
TAG_WRITE_HEADROOM_BYTES = 16 * 1024 * 1024

# A batch gives the room of its finished copies back at the latest once they are
# this large: until then they count twice, on the disk and as reserved.
ROOM_GIVEN_BACK_AT_BYTES = 256 * 1024 * 1024

# How often at most a batch looks at all its tracks again while it copies their files.
CHANGE_CHECKS = 100


def _refuse_changed_file(copy: PlannedCopy) -> None:
    """A file put in the master's place since the copy was planned is kept."""
    if file_signature(copy.source) == copy.original_signature:
        return
    # A move onto another spelling of the master has put the copy there already.
    if copy.moves and is_current_master(str(copy.source), str(copy.dest)):
        return
    raise MasterWriteError("the file changed on the server during the edit")


class BatchTurns(Protocol):
    """What a batch edit takes for each of its steps, and gives back after it: a pool
    slot and the locks of its tracks, as far as its caller does not hold them already."""

    def planning(self, uuid_id: str) -> AbstractContextManager[object]:
        """Around the look at one track's file: the track's lock."""
        ...

    def copying(self, uuid_id: str) -> AbstractContextManager[Slot | None]:
        """Around the copy of one track's file: the slot it is made in, and the track's lock."""
        ...

    def saving(self) -> AbstractContextManager[object]:
        """Around the save, and a look none of the tracks may change during: the lock of
        every listed track that is the library's."""
        ...


@contextlib.contextmanager
def _batch_step(uuid_id: str, title: str | None) -> Iterator[None]:
    """What a batch does with the file of one track: a refusal names the track."""
    try:
        yield
    except (
        NameInUse,
        NewPathOccupied,
        MasterFileRefused,
        MasterWriteError,
        NewFolderRefused,
        EarlierChangeRefused,
        TagWriteError,
    ) as error:
        raise TrackStopsBatch(uuid_id, title, error) from error


@contextlib.contextmanager
def _saving_an_edit() -> Iterator[None]:
    """The save of one track's edit: a transaction the full disk stops saves nothing."""
    try:
        yield
    except DatabaseRefused as e:
        if is_disk_full(e):
            raise TagEditDiskFull() from e
        raise


class _Swapped(NamedTuple):
    """A file whose swap is made (or not needed any more) and whose journal row
    ``entry`` is still to be ended."""

    uuid_id: str
    master: Path
    temp: Path
    entry: int
    late: bool
    """Requests may have given up their wait and got the old file."""


@contextlib.contextmanager
def _staged_copies() -> Iterator[dict[str, Path]]:
    """Staged copies by uuid, to be filled in; all are deleted when the block raises."""
    staged: dict[str, Path] = {}
    try:
        yield staged
    except BaseException:
        delete_copies(staged.values())
        raise


class TrackEditor:
    """Orchestrates a track metadata edit across the DB and (optionally) the
    master file. File I/O lives here, never in the pure-DB spine. A per-uuid
    ``TrackLocks`` lock serializes the staging→move→commit region: the caller of
    ``apply_edit`` holds it throughout, a batch edit as its ``BatchTurns`` say, and it
    refuses a track that changed while the lock was free. The ``edit_journal`` +
    ``reconcile_journal`` make the move↔commit window crash-safe."""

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
        # Old masters still to be deleted (shared with conversion).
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
        it goes to the tag write and its probes."""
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
        copy = self._plan_copy(library, track, fields)
        if copy is None:
            return self._without_master(library, uuid_id, fields, base_revision, slot)
        return self._apply_with_master(library, copy, fields, base_revision, slot)

    def apply_batch_edit(
        self,
        library: Library,
        request: TrackBatchEditRequest,
        *,
        turns: BatchTurns,
        on_prepared: Callable[[int], None] = lambda _tracks: None,
    ) -> BatchEditResponse:
        """One edit on every track of one album or artist, in one database save
        (``Database.apply_batch_metadata_edit``, whose errors it lets through).
        ``db_and_master`` prepares the copy of every file first. A file ``apply_edit``
        would refuse is a ``TrackStopsBatch``, and a failure up to the save changes
        nothing. A listed track that changed between two of the ``turns`` refuses the
        batch as the save would: at its own next turn, or when all are looked at again,
        at most ``CHANGE_CHECKS`` times while the files are copied and before the save.
        ``on_prepared`` gets the number of tracks that need nothing more before the
        save, between two turns: all at once for ``db_only``, else after each file.
        What it raises ends the edit like a copy that failed."""
        if request.write_mode is WriteMode.db_only:
            on_prepared(len(request.tracks))
            with turns.saving():
                saved = library.apply_batch_metadata_edit(request, now=int(time.time()))
        else:
            edits = library.plan_batch_edit(request)
            if isinstance(edits, SavedBatch):
                saved = edits
            else:
                plan = BatchPlan(library, request, edits, request.base_revisions())
                saved = self._apply_batch_with_masters(plan, turns, on_prepared)
        return batch_answer(str(request.batch_id), saved, library.unfinished_batch_files(saved))

    def _apply_batch_with_masters(
        self, plan: BatchPlan, turns: BatchTurns, on_prepared: Callable[[int], None]
    ) -> SavedBatch:
        copies = self._plan_copies(plan, turns)
        check_every = math.ceil(len(copies) / CHANGE_CHECKS)
        # Room for all of them, or none is made.
        reservation = self._reserve(plan.library, str(plan.request.batch_id), copies)
        try:
            # Entered while the copies are still to be deleted on a failure, and held until
            # the save, which looks after them itself, has ended.
            with contextlib.ExitStack() as save_turn:
                with _staged_copies() as staged:
                    without_copy = len(plan.edits) - len(copies)
                    on_prepared(without_copy)
                    for group in groups(copies):
                        finished = 0  # bytes of copies whose room is still reserved
                        for copy in group:
                            look = len(staged) % check_every == 0
                            staged[copy.uuid_id] = self._copy_in_turn(plan, turns, copy, look)
                            on_prepared(without_copy + len(staged))
                            finished += copy.original_signature.size
                            last = copy is group[-1]
                            finished = self._give_back_finished(reservation, finished, last)
                    save_turn.enter_context(turns.saving())
                    # Before a copy is placed where a changed track's file may be by now.
                    plan.refuse_if_changed()
                    self._finish_rows_kept_since(plan.library, copies)
                saved = self._save_batch(plan, copies, staged)
        finally:
            if reservation is not None:
                self._release(reservation)
        self._notify_identity()
        return saved

    def _copy_in_turn(
        self, plan: BatchPlan, turns: BatchTurns, copy: PlannedCopy, look_at_all: bool
    ) -> Path:
        """The staged copy of one track's file; ``look_at_all`` first looks whether
        the batch is still the one that was planned."""
        if look_at_all:
            plan.refuse_if_changed()
        with turns.copying(copy.uuid_id) as slot, _batch_step(copy.uuid_id, copy.title):
            plan.unchanged_track(copy.uuid_id)
            _refuse_changed_file(copy)
            return self._stage_edited_copy(copy, slot)

    def _plan_copies(self, plan: BatchPlan, turns: BatchTurns) -> list[PlannedCopy]:
        """The new files the batch makes, once every track's file was looked at and
        nothing lies where one of them would go. When something does, a batch that
        changed meanwhile is refused as changed: it may be a listed track's own file,
        moved there by another edit after the look at it."""
        copies: list[PlannedCopy] = []
        for uuid_id, fields in plan.edits.items():
            with turns.planning(uuid_id):
                track = plan.unchanged_track(uuid_id)
                with _batch_step(uuid_id, track.metadata.title):
                    copy = self._plan_copy(plan.library, track, fields)
            if copy is not None:
                copies.append(copy)
        moving = [copy for copy in copies if copy.moves]
        try:
            refuse_taken_paths(plan.library, ((copy.uuid_id, copy.dest) for copy in moving))
        except MoveRefused as refused:
            plan.refuse_if_changed()
            raise self._stopped_by_a_move(plan.library, copies, refused) from refused
        for copy in moving:
            if is_occupied(copy.dest):
                # The file may be a listed track's, placed by an edit that is not saved yet.
                with turns.saving():
                    plan.refuse_if_changed()
                    if is_occupied(copy.dest):
                        raise TrackStopsBatch(copy.uuid_id, copy.title, NewPathOccupied())
        return copies

    def _stopped_by_a_move(
        self, library: Library, copies: Sequence[PlannedCopy], refused: MoveRefused
    ) -> TrackStopsBatch:
        root = not_none(library.root, "the library's root")
        [copy] = [copy for copy in copies if copy.uuid_id == refused.uuid_id]
        return TrackStopsBatch(
            copy.uuid_id, copy.title, self._placement_error(library, root, refused)
        )

    def _finish_rows_kept_since(self, library: Library, copies: Sequence[PlannedCopy]) -> None:
        """``_finish_kept_rows`` for the tracks a file operation left a row of after
        their copy was planned."""
        kept = {entry["uuid_id"] for entry in library.list_journal_entries()}
        for copy in copies:
            if copy.uuid_id in kept:
                with _batch_step(copy.uuid_id, copy.title):
                    self._finish_kept_rows(library, copy.uuid_id)

    def _save_batch(
        self, plan: BatchPlan, copies: Sequence[PlannedCopy], staged: dict[str, Path]
    ) -> SavedBatch:
        """Place the copies that move, save every track, then swap in the others."""
        library = plan.library
        root = not_none(library.root, "the library's root")
        moves = [
            Move(c.uuid_id, "relocate", c.source, c.dest, staged[c.uuid_id])
            for c in copies
            if c.moves
        ]
        swaps = [(c, staged[c.uuid_id]) for c in copies if not c.moves]
        saved: SavedBatch | None = None
        saved_at = 0.0

        def prepared(copy: PlannedCopy) -> PreparedCopy:
            with _batch_step(copy.uuid_id, copy.title):
                _refuse_changed_file(copy)
            now_at = copy.dest if copy.moves else staged[copy.uuid_id]
            return PreparedCopy(
                path=str(copy.dest),
                file_size=snapshot_size(stat_snapshot(now_at)),
                staged=None if copy.moves else str(now_at),
            )

        def save() -> SavedBatch:
            nonlocal saved, saved_at
            answer: SavedBatch = library.apply_batch_metadata_edit(
                plan.request,
                now=int(time.time()),
                copies={c.uuid_id: prepared(c) for c in copies},
                planned=plan.edits,
            )
            saved, saved_at = answer, monotonic()
            return answer

        def swap_all() -> None:
            tracks = not_none(saved, "the saved batch").tracks
            for group in groups(swaps):
                swapped: list[_Swapped] = []
                for copy, temp in group:
                    entry = not_none(tracks[copy.uuid_id].journal_id, "the swap's journal row")
                    # The row of a refused swap stays: runtime recovery makes the swap.
                    with contextlib.suppress(OSError):
                        swapped.append(self._swap_in(library, copy, temp, entry, saved_at))
                    # A late file is ended at once: until then a request can get the
                    # new file under the version an earlier one got the old file by.
                    if swapped and swapped[-1].late:
                        self._finish_swaps(library, swapped)
                        swapped = []
                self._finish_swaps(library, swapped)

        try:
            return move_all_to_new_paths(
                library,
                moves,
                root=root,
                commit=save,
                release_staged=lambda move: move.staged.unlink(missing_ok=True),
                pending_old_masters=self._pending,
                after_commit=swap_all,
            )
        except MoveRefused as refused:
            raise self._stopped_by_a_move(library, copies, refused) from None
        except DatabaseRefused as e:
            if saved is None and is_disk_full(e):
                raise TagEditDiskFull() from e
            raise
        finally:
            # Nothing was saved, so no journal row names these.
            if saved is None:
                delete_copies(temp for _, temp in swaps)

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
        """Finish this track's kept journal rows; refuse the edit if any remains."""
        refusal = finish_track_journal_rows(
            library, uuid_id, self._library, self._identity_signal, self._pending
        )
        if library.has_journal_entry_for_uuid(uuid_id):
            if refusal is not None:
                raise EarlierChangeRefused() from refusal
            waits = swap_waits_for_start(library, uuid_id)
            kind = SwapWaitsForStart if waits else MasterWriteError
            raise kind("an earlier file operation on this track could not be finished")

    def _plan_copy(self, library: Library, track: Track, fields: dict) -> PlannedCopy | None:
        """The new file ``fields`` make of the track's master, once it is shown that
        it can be read and that no earlier file operation on it is unfinished.
        None for a file an edit never writes: a WAV, or a missing one."""
        source = Path(track.file_path)
        # WAV tagging is out of scope: the file is never written, so it is
        # never looked at either.
        if is_wav(source):
            return None
        try:
            if not master_is_there(source, library.root, owner_id=library.owner_id):
                return None
        except TrackFileUnreadable as e:
            # A file that cannot be examined is not a missing one: nothing is
            # written, and the edit does not fall back to DB-only.
            if e.refused:
                raise MasterFileRefused() from e
            raise MasterWriteError("the server can't read this track's file") from e

        self._finish_kept_rows(library, track.uuid_id)
        merged = track.metadata.model_copy(update=fields)
        root = library.root
        if root is None:
            raise RuntimeError("a master write needs the library to have a root")
        dest = sanitized_destination_path(source.name, merged, root)
        # Before anything touches the disk (explicit raises, hold under -O).
        assert_within(root, self._library)
        assert_track_within(track, source, dest, root)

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
        try:
            st = source.stat()
        except FileNotFoundError:
            # It went after the look above: the same edit a moment later would
            # find it missing.
            return None
        # A case-only rename on a case-insensitive disk builds another spelling of the
        # same file: edit in place, keeping the on-disk spelling (both disks resolve it).
        if is_another_spelling_of(dest, source):
            dest = source
        tags = tags_of_edit(merged, fields)
        signature = FileSignature(st.st_size, st.st_mtime_ns)
        return PlannedCopy(track.uuid_id, track.metadata.title, source, dest, *tags, signature)

    def _apply_with_master(
        self,
        library: Library,
        copy: PlannedCopy,
        fields: dict,
        base_revision: int | None,
        slot: Slot | None = None,
    ) -> tuple[int, bool]:
        # Released however the edit ends; a staged copy
        # a kept journal row owns needs no reservation.
        reservation = self._reserve(library, copy.uuid_id, [copy])
        try:
            temp = self._stage_edited_copy(copy, slot)
            write = self._relocate if copy.moves else self._inplace
            return write(library, copy, fields, base_revision, temp), True
        finally:
            if reservation is not None:
                self._release(reservation)

    def _stage_edited_copy(self, copy: PlannedCopy, slot: Slot | None) -> Path:
        """The planned copy, flushed, in staging (outside the watched folders;
        ``-c copy`` keeps the encoded cache valid)."""
        self._staging.mkdir(parents=True, exist_ok=True)
        # One name per operation: no later edit touches a temp a kept journal row owns.
        temp = self._staging / staged_name(
            copy.uuid_id, uuid.uuid4().hex, StagedKind.EDITED, copy.source.suffix
        )
        try:
            write_metadata_tags(
                copy.source,
                temp,
                copy.tags,
                unedited=copy.unedited_tags,
                check_audio=True,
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
            logger.warning("could not flush the staged master of %s", copy.uuid_id)
            if is_disk_full(e):
                raise TagEditDiskFull() from e
            raise MasterWriteError("could not write the new master to disk") from e
        return temp

    def _release(self, reservation: int) -> None:
        try:
            not_none(self._ledger, "the storage ledger").release(reservation)
        # Reason: Never replaces the edit's outcome; the next start's reconcile releases the lease.
        except Exception as e:  # noqa: BLE001
            logger.warning("tag edit storage release failed (%s)", type(e).__name__)

    def _give_back(self, reservation: int | None, nbytes: int) -> None:
        """``nbytes`` of the reserved room are on the disk now. Room that cannot be
        given back stays held until the edit ends."""
        if reservation is not None:
            with contextlib.suppress(DatabaseError):
                not_none(self._ledger, "the storage ledger").lower(reservation, nbytes)

    def _give_back_finished(self, reservation: int | None, finished: int, last: bool) -> int:
        """``_give_back`` at a group's ``last`` file, or once the bytes are
        ``ROOM_GIVEN_BACK_AT_BYTES``. The bytes still to be given back."""
        if not last and finished < ROOM_GIVEN_BACK_AT_BYTES:
            return finished
        self._give_back(reservation, finished)
        return 0

    def _reserve(
        self, library: Library, subject_ref: str, copies: Sequence[PlannedCopy]
    ) -> int | None:
        if self._ledger is None or not copies:
            return None
        return self._ledger.reserve(
            owner_id=library.owner_id,
            purpose=TAG_WRITE,
            nbytes=sum(copy.original_signature.size for copy in copies) + TAG_WRITE_HEADROOM_BYTES,
            subject_ref=subject_ref,
        )

    def _inplace(
        self,
        library: Library,
        copy: PlannedCopy,
        fields: dict,
        base_revision: int | None,
        temp: Path,
    ) -> int:
        # The journal row is saved in the edit's own commit, before the replace
        # (file old, database new is harmless). From then on the journal owns
        # `temp`: reconcile_journal finishes the swap, so a failing swap must
        # not delete it.
        try:
            with _saving_an_edit():
                _refuse_changed_file(copy)
                rev, entry = library.apply_track_metadata_edit(
                    copy.uuid_id,
                    fields,
                    base_revision,
                    file_size=snapshot_size(stat_snapshot(temp)),
                    journal=(str(copy.source), str(temp)),
                )
        except BaseException:
            # The edit and its row are one transaction: neither was saved, and
            # nothing references `temp`.
            temp.unlink(missing_ok=True)
            raise
        try:
            swapped = self._swap_in(library, copy, temp, entry, monotonic())
        except OSError as e:
            raise MasterSwapPending(rev) from e
        if self._finish_swaps(library, [swapped]):
            self._notify_identity()
        return rev

    @staticmethod
    def _swap_in(
        library: Library, copy: PlannedCopy, temp: Path, entry: int, saved_at: float
    ) -> _Swapped:
        """Replace the master of an edit saved ``saved_at`` (monotonic seconds) by its
        staged copy; ``_finish_swaps`` then ends its journal row ``entry``. Raises the
        OSError of a refused replace, which is logged; the row then stays and runtime
        recovery makes the swap. A master that another file has replaced since the copy
        was planned stays: the copy is dropped, so it never replaces it."""
        if is_replaced(copy.source, copy.original_signature):
            logger.warning("the file of %s changed before its swap: it was kept", copy.uuid_id)
            temp.unlink(missing_ok=True)
        else:
            try:
                os.replace(temp, copy.source)
            except OSError as e:
                if isinstance(e, PermissionError):
                    report_permission_refusal(
                        user_id=library.owner_id,
                        root=library.root,
                        path=copy.source,
                        attempt=OPEN_FOR_WRITING,
                        exc=e,
                    )
                else:
                    logger.warning(
                        "could not swap in the new master of %s: %s",
                        copy.uuid_id,
                        type(e).__name__,
                    )
                raise
        late = monotonic() - saved_at >= FILE_SWAP_WAIT_S - FILE_SWAP_MARGIN_S
        return _Swapped(copy.uuid_id, copy.source, temp, entry, late)

    @staticmethod
    def _finish_swaps(library: Library, swapped: Sequence[_Swapped]) -> bool:
        """Flush the folders of the swapped files and end their rows, in one commit
        after the edit's own (``end_rows``). False when a row is kept."""
        flush_moves([(s.master, s.temp) for s in swapped])
        stayed = end_rows(
            swapped,
            lambda rows: library.finish_swaps(
                [s.entry for s in rows], late=[s.entry for s in rows if s.late]
            ),
            lambda s, e: logger.warning(
                "journal row kept after tag write for %s: %s", s.uuid_id, type(e).__name__
            ),
        )
        return not stayed

    def _notify_identity(self) -> None:
        """Wake the identity worker; call only after the marking txn committed."""
        if self._identity_signal is not None:
            self._identity_signal.notify()

    def _relocate(
        self,
        library: Library,
        copy: PlannedCopy,
        fields: dict,
        base_revision: int | None,
        temp: Path,
    ) -> int:
        # The shared moving sequence journals the move before doing it and
        # undoes it when the commit raises. The staged temp is dropped here,
        # at once, whenever the sequence releases it (no row names it then).
        root = not_none(library.root, "the library's root")

        def commit() -> int:
            # The error comes back only once the copy was moved back and the row
            # removed: then nothing was changed.
            with _saving_an_edit():
                _refuse_changed_file(copy)
                return library.apply_track_metadata_edit(
                    copy.uuid_id,
                    fields,
                    base_revision,
                    new_file_path=str(copy.dest),
                    master_rewritten=True,
                    file_size=snapshot_size(stat_snapshot(copy.dest)),
                ).revision

        try:
            rev = move_to_new_path(
                library,
                Move(copy.uuid_id, "relocate", copy.source, copy.dest, temp),
                root=root,
                pending_old_masters=self._pending,
                commit=commit,
                release_staged=lambda: temp.unlink(missing_ok=True),
            )
        except MoveRefused as refused:
            raise self._placement_error(library, root, refused) from None
        self._notify_identity()
        return rev

    @staticmethod
    def _placement_error(library: Library, root: Path, refused: MoveRefused) -> Exception:
        """The edit's error when a master could not be placed at its new path."""
        if refused.reason == MoveRefused.PATH_RECORDED:
            return NameInUse()
        if refused.reason == MoveRefused.OCCUPIED:
            return NewPathOccupied()
        move = not_none(refused.move, "the move that was refused")
        if refused.refusal is not None:
            report_move_refusal(library, root, move.dest, refused.refusal)
            return NewFolderRefused()
        logger.warning("could not place the master of %s at its new location", move.uuid_id)
        return MasterWriteError("could not place the master at its new location")
