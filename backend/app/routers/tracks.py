"""One track: its current state, and the metadata edit."""

import threading
from collections.abc import Iterator
from contextlib import contextmanager
from uuid import UUID

from fastapi import APIRouter, Depends, HTTPException, Request

from app.core.bounded_body import JSON_BODY_LIMIT, json_body
from app.core.permission_refusal import permission_refused_error
from app.database import (
    EmptyTrackEdit,
    RevisionConflict,
    TrackNotFound,
    TrackPendingDeletion,
)
from app.library import Library, current_library, permission_folder_error
from app.models import ClientTrack, PatchTrackResponse
from app.routers.batch_edit import router as batch_edit_router
from app.services.conversion import LibraryFolderUnusable
from app.services.deletion_errors import track_pending_deletion_error
from app.services.metadata import TagWriteError
from app.services.storage_ledger import InsufficientStorage
from app.services.track_edit import TrackPatchRequest, WriteMode
from app.services.track_edit_errors import (
    TagEditDiskFull,
    name_in_use,
    server_busy,
    tag_edit_disk_full,
    tag_edit_storage_refused,
)
from app.services.track_editor import (
    MasterFileRefused,
    MasterSwapPending,
    MasterWriteError,
    NameInUse,
    TrackEditor,
)
from app.services.track_locks import TrackLocks
from app.services.work_pool import Slot, WorkPool, WorkSource, acquire_for

router = APIRouter()
router.include_router(batch_edit_router)

# Longest wait of a tag edit that rewrites the file for its pool slot, below the
# app's own time limit per attempt (10 s); then the edit answers server_busy.
TAG_EDIT_SLOT_WAIT_S = 5.0

# Most file-writing tag edits one user has in flight at once: a burst of one user's
# edits cannot hold every interactive slot while another user's edit waits.
TAG_EDITS_PER_USER = 2


class TagEditCounts:
    """How many file-writing tag edits each user has in flight."""

    def __init__(self, cap: int = TAG_EDITS_PER_USER) -> None:
        self._cap = cap
        self._lock = threading.Lock()
        self._held: dict[int, int] = {}

    def take(self, owner_id: int) -> bool:
        """One more edit for ``owner_id``; False (nothing taken) at the cap."""
        with self._lock:
            held = self._held.get(owner_id, 0)
            if held >= self._cap:
                return False
            self._held[owner_id] = held + 1
            return True

    def give_back(self, owner_id: int) -> None:
        with self._lock:
            held = self._held.get(owner_id, 0) - 1
            if held > 0:
                self._held[owner_id] = held
            else:
                self._held.pop(owner_id, None)


@contextmanager
def _tag_edit_slot(
    http_request: Request, library: Library, request: TrackPatchRequest
) -> Iterator[Slot | None]:
    """The pool slot of an edit that writes the file; None for one that writes
    only the database. A file write is an interactive pool job: its slot is
    asked for before the track lock (no thread waits for a slot holding one),
    and the wait is bounded. The slot is released, and the user's count given
    back, however the edit ends."""
    if request.write_mode is not WriteMode.db_and_master:
        yield None
        return
    counts: TagEditCounts = http_request.app.state.tag_edit_counts
    # One user's edits at the cap are refused at once, before the pool is asked.
    if not counts.take(library.owner_id):
        raise server_busy().to_http()
    try:
        pool: WorkPool = http_request.app.state.work_pool
        slot = acquire_for(
            pool,
            WorkSource.TAG_EDIT,
            should_stop=http_request.app.state.import_stop.is_set,
            timeout_s=TAG_EDIT_SLOT_WAIT_S,
        )
        if slot is None:
            raise server_busy().to_http()
        try:
            yield slot
        finally:
            slot.release()
    finally:
        counts.give_back(library.owner_id)


@router.get("/tracks/{uuid_id:uuid}", response_model=ClientTrack)
def get_track(uuid_id: UUID, library: Library = Depends(current_library)) -> ClientTrack:
    """Authoritative current state of a single track. Lets a client reconcile
    one track to server truth without a watermark-driven `/changes` pull — used
    by edit-conflict "take server" resolution, where the watermark may already
    have advanced past the conflicting revision. 404 if the track is gone."""
    track_uuid = str(uuid_id)
    track = library.get_track_by_uuid(track_uuid)
    if track is None:
        raise HTTPException(status_code=404, detail="Track not found")
    return ClientTrack.from_track(track=track)


@router.patch("/tracks/{uuid_id:uuid}", response_model=PatchTrackResponse)
def patch_track(
    uuid_id: UUID,
    http_request: Request,
    library: Library = Depends(current_library),
    request: TrackPatchRequest = Depends(json_body(TrackPatchRequest, JSON_BODY_LIMIT)),
) -> PatchTrackResponse:
    """Partial track metadata edit. Non-allowlisted fields + type/range are
    rejected by ``TrackPatchRequest`` (422). ``db_only`` writes the DB; the
    confirmation-gated ``db_and_master`` also rewrites the file tags and
    relocates the master when artist/album change (WAV / missing master degrade
    to DB-only with ``master_written=False``). Per-uuid serialized; the DB
    layer's typed conflicts map to HTTP status codes. A track pending deletion
    is refused with 409 ``track_pending_deletion``."""
    track_uuid = str(uuid_id)
    track_editor: TrackEditor = http_request.app.state.track_editor
    track_locks: TrackLocks = http_request.app.state.track_locks

    with _tag_edit_slot(http_request, library, request) as slot:
        try:
            with track_locks.lock(track_uuid):
                new_revision, master_written = track_editor.apply_edit(
                    library,
                    uuid_id=track_uuid,
                    fields=request.edit_fields(),
                    base_revision=request.base_revision,
                    write_mode=request.write_mode,
                    slot=slot,
                )
        except TrackNotFound as err:
            raise HTTPException(status_code=404, detail="Track not found") from err
        except TrackPendingDeletion as err:
            raise track_pending_deletion_error(409) from err
        except RevisionConflict as e:
            raise HTTPException(
                status_code=409,
                detail={
                    "error": "revision_conflict",
                    "current_revision": e.current_revision,
                },
            ) from e
        except EmptyTrackEdit as err:
            raise HTTPException(
                status_code=422,
                detail="Edit would leave the track with no title, artist, album, or album artist",
            ) from err
        except NameInUse as err:
            raise name_in_use().to_http() from err
        except InsufficientStorage as e:
            raise tag_edit_storage_refused(e).to_http() from e
        # Saved; the kept journal row finishes the file write later.
        except MasterSwapPending as e:
            return PatchTrackResponse(uuid_id=track_uuid, revision=e.revision, master_written=False)
        except LibraryFolderUnusable as err:
            raise permission_folder_error() from err
        except TagEditDiskFull as err:
            raise tag_edit_disk_full().to_http() from err
        except MasterFileRefused as err:
            raise permission_refused_error(500, "track_file_unreadable") from err
        except (TagWriteError, MasterWriteError) as e:
            raise HTTPException(status_code=500, detail=f"Master file write failed: {e}") from e

    return PatchTrackResponse(
        uuid_id=track_uuid, revision=new_revision, master_written=master_written
    )
