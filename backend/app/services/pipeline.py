"""Per-owner ingest pipeline."""

import functools
import threading
from collections.abc import Callable
from dataclasses import replace
from pathlib import Path

from app.core.invariant import not_none
from app.database import ANY_OWNER
from app.database.database import Database
from app.database.track_writes import JournalRow
from app.library import Library, library_root
from app.models.track import Track
from app.services import audio_identity, metadata
from app.services.audio_identity import AudioIdentity
from app.services.cover_art_manager import CoverArtManager
from app.services.ffmpeg_runner import FfmpegProcessRegistry
from app.services.identity_wakeup import Notifier
from app.services.import_archive import ArchiveUnpacker, default_limits
from app.services.import_outcome import FileSignature
from app.services.ingestion import Ingestor, IngestorContext
from app.services.lost_tracks import LostTracks
from app.services.organizer import Organizer, OrganizerContext, name_attempts
from app.services.storage_ledger import StorageLedger
from app.services.track_locks import TrackLocks
from app.services.upload_zip import ArchiveLimits
from app.services.work_pool import WorkPool

type _OnImported = Callable[[str, int, Path, FileSignature | None], None]


def _imported_hook(
    on_imported: _OnImported | None, user_id: int
) -> Callable[[Track, FileSignature | None], None] | None:
    if on_imported is None:
        return None
    return lambda track, signature: on_imported(
        track.uuid_id, user_id, Path(track.file_path), signature
    )


def _note_move(library: Library, track: Track) -> Callable[[], None]:
    row = JournalRow("relocate", track.uuid_id, new_path=str(track.file_path))
    [entry] = library.insert_journal_entries([row])
    return lambda: library.delete_journal_entry(entry)


def make_pipeline(
    user: dict | None,
    *,
    database: Database,
    cover_art_manager: CoverArtManager,
    music_library_dir: Path,
    workspace_root: Path,
    on_track_added: Callable[[str, int], None] | None = None,
    on_imported: _OnImported | None = None,
    stop_event: threading.Event | None = None,
    fingerprinter_present: bool = False,
    identity_signal: Notifier | None = None,
    identity_registry: FfmpegProcessRegistry | None = None,
    archive_ledger: StorageLedger | None = None,
    archive_limits: Callable[[], ArchiveLimits] | None = None,
    pool: WorkPool | None = None,
    track_locks: TrackLocks | None = None,
) -> tuple[Organizer, Ingestor]:
    """Build the owner's Organizer and Ingestor: files land under the owner's root, tracks are
    added as the owner, and archives unpack under workspace/u<user_id>/ (numeric, so it cannot
    clash with stem directories), reserved on ``archive_ledger`` and checked against
    ``archive_limits`` (default: ``default_limits``). ``track_locks`` are the server's, which
    its edits, conversions and deletions hold too (default: the pipeline's own)."""
    user = not_none(user, "the user")
    root = library_root(music_library_dir, user)
    library = Library(database, user["id"], root=root)

    def add_to_database(track: Track) -> bool:
        added = library.add_track(track, fingerprinter_present=fingerprinter_present)
        if added:
            # After add_track's transaction has committed.
            if identity_signal is not None:
                identity_signal.notify()
            if on_track_added is not None:
                on_track_added(track.uuid_id, user["id"])
        return added

    def compute_identity(path: Path, codec_hint: str | None) -> AudioIdentity:
        # The options the import runs under (its slot's ``held``, ``low_priority``),
        # with this hash's own kill registry and job id.
        job_id = object()  # unique per call: concurrent ingests never share a kill flag
        try:
            with metadata.probe_registration() as current:
                options = replace(current, registry=identity_registry, job_id=job_id)
                return audio_identity.compute_identity(path, codec_hint, options=options)
        finally:
            if identity_registry is not None:
                identity_registry.forget(job_id)

    organizer = Organizer(
        ctx=OrganizerContext(
            music_library_dir=root,
            should_organize_files=True,
            should_copy_files=False,
            add_to_database=add_to_database,
            add_cover_art=lambda data, _owner: cover_art_manager.add_album_art_with_status(
                data, owner_id=user["id"]
            ),
            release_cover_art=cover_art_manager.release_if_unreferenced,
            on_imported=_imported_hook(on_imported, user["id"]),
            compute_identity=compute_identity,
            should_stop=stop_event.is_set if stop_event is not None else None,
            probe_registry=identity_registry,
            folder_tracks=lambda folder: database.track_identities_in_folder(
                str(folder), owner_id=ANY_OWNER
            ),
            lost_tracks=LostTracks(
                library, TrackLocks() if track_locks is None else track_locks, identity_signal
            ),
            owner_id=user["id"],
            note_move=functools.partial(_note_move, library),
            name_attempts=(
                OrganizerContext.name_attempts if pool is None else name_attempts(pool.hard_maximum)
            ),
        )
    )
    workspace = workspace_root / f"u{user['id']}"
    workspace.mkdir(parents=True, exist_ok=True)
    ingestor = Ingestor(
        ctx=IngestorContext(
            workspace_dir=workspace,
            organize_function=organizer.organize,
            archives=ArchiveUnpacker(
                owner_id=user["id"], ledger=archive_ledger, limits=archive_limits or default_limits
            ),
            probe_registry=identity_registry,
            pool=pool,
            **({"should_stop": stop_event.is_set} if stop_event is not None else {}),
        )
    )
    return organizer, ingestor
