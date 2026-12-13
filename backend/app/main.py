import functools
import logging
import threading
import time
from collections.abc import AsyncIterator, Callable, Mapping
from concurrent.futures import Future
from contextlib import asynccontextmanager
from pathlib import Path
from typing import Any, Protocol
from uuid import uuid4

from fastapi import FastAPI
from starlette.datastructures import State

from app.auth.middleware import AuthMiddleware
from app.auth.passwords import prepare_dummy_hash
from app.bootstrap import bootstrap_master_admin
from app.config import ENV_FILE, settings
from app.core.access_log import install_access_log_redaction
from app.core.api_errors import database_busy_handler
from app.core.instance_lock import InstanceLock, InstanceLockHeld, acquire_instance_lock
from app.core.internal_dirs import (
    IMPORT_UNPACK_DIR,
    STAGING,
    UPLOADS,
    ensure_internal_dirs,
)
from app.core.internal_dirs import (
    is_or_inside as _is_or_inside,
)
from app.core.invariant import not_none
from app.core.job_runtime import CancelTokens
from app.core.operator_log import operator_logger
from app.database import (
    ANY_OWNER,
    Database,
    DatabaseRefused,
    server_database,
)
from app.library import Library, library_root
from app.library_folders import FolderChoice
from app.routers.app_info import router as app_info_router
from app.routers.auth import router as auth_router
from app.routers.catalog import router as catalog_router
from app.routers.deletions import router as deletions_router
from app.routers.duplicates import router as duplicates_router
from app.routers.history import router as history_router
from app.routers.jobs import router as jobs_router
from app.routers.lastfm import router as lastfm_router
from app.routers.streaming import router as streaming_router
from app.routers.tracks import TagEditCounts
from app.routers.tracks import router as tracks_router
from app.routers.uploads import router as uploads_router
from app.services import (
    CoverArtContext,
    CoverArtManager,
    EncodedCache,
    EncodedCacheContext,
    EncoderCoordinator,
    FileWatcher,
    audio_identity,
    deletion_recovery,
    ffmpeg_runner,
    filesystem_check,
    probe_available_encoders,
    upload_commit,
    upload_janitor,
    upload_publish,
    upload_recovery,
    upload_validation,
    upload_zip,
)
from app.services import file_watcher as file_watcher_module
from app.services import upload_receipt as upload_receipts
from app.services.conversion import (
    ConversionOrchestrator,
    reconcile_conversion_jobs,
)
from app.services.deletion_worker import DeletionExecutor, DeletionWorker
from app.services.duplicate_detection import MatcherParams
from app.services.encoded_cache import evict_track_caches
from app.services.encoder_coordinator import SCRATCH_DIR_NAME
from app.services.ffmpeg_runner import (
    FfmpegProcessRegistry,
    ToolLane,
    ToolOptions,
    kill_orphaned_ffmpeg,
)
from app.services.file_watcher import ImportFolderLook, stop_watchers
from app.services.fingerprinter import Fingerprinter, detect_fingerprinter
from app.services.identity_wakeup import IdentityWakeup
from app.services.identity_worker import (
    JOIN_TIMEOUT_S as IDENTITY_JOIN_TIMEOUT_S,
)
from app.services.identity_worker import (
    AudioIdentityWorker,
    IdentityWorkerShared,
    default_matcher_version,
    reconcile_audio_identity,
)
from app.services.import_archive import sweep_workspace
from app.services.import_folders import (
    ImportDispatcher,
    ensure_user_import_folders,
    prepare_signup_import_folder,
)
from app.services.ingestion import IMPORTED_DIR_NAME
from app.services.lastfm_accounts import build_lastfm_accounts
from app.services.lastfm_client import LastfmClient
from app.services.lastfm_outbox import (
    install_scrobble_outbox,
    uninstall_scrobble_outbox,
)
from app.services.lastfm_sender import ScrobbleSender
from app.services.lastfm_state import start_lastfm
from app.services.load_probe import LoadProbe, read_cpu_max
from app.services.matching_helper import MatchingHelper
from app.services.metadata import tool_options
from app.services.organizer import name_attempts
from app.services.pipeline import make_pipeline
from app.services.settle_check import SettleCheck, make_settle_refresh
from app.services.size_pass import SizePass
from app.services.startup_recovery import StartupStep, run_startup_recovery
from app.services.storage_ledger import StorageLedger
from app.services.track_editor import (
    PendingOldMasters,
    TrackEditor,
    finish_kept_journal_rows,
    reconcile_journal,
)
from app.services.track_locks import TrackLocks
from app.services.track_source import (
    live_source_path,
    live_track_owner,
)
from app.services.transcoder import resolve_default_quality
from app.services.transfer_count import TransferCount
from app.services.upload_receipt import ReceiptRuntime
from app.services.user_delete import (
    RECORDED_ROOT_KEYS,
    DeletePaths,
    resume_user_deletes,
)
from app.services.waiting_work import WaitingWork
from app.services.work_monitor import BacklogThresholds, WorkMonitor
from app.services.work_pool import (
    SourceLevel,
    UserTurns,
    WorkLevel,
    WorkPool,
    WorkSource,
    base_budget,
    hard_maximum,
)
from app.services.worker_thread import PoolClock


@asynccontextmanager
async def lifespan(_app: FastAPI) -> AsyncIterator[None]:
    startup_event()
    try:
        yield
    finally:
        shutdown_event()


class _KillRegistry(Protocol):
    def close(self) -> None: ...


class _BackgroundWorker(Protocol):
    done: Future[None]

    def start(self) -> None: ...
    def request_stop(self) -> None: ...
    def join(self, timeout: float | None = None) -> bool: ...
    def is_alive(self) -> bool: ...


# The POSIX instance lock (taken in startup_event) lets
# one process own the data folder; run with --workers 1.
app = FastAPI(lifespan=lifespan)
app.include_router(uploads_router)
app.include_router(deletions_router)
app.include_router(duplicates_router)
app.include_router(history_router)
app.include_router(auth_router)
app.include_router(lastfm_router)
app.include_router(catalog_router)
app.include_router(streaming_router)
app.include_router(app_info_router)
app.include_router(tracks_router)
app.include_router(jobs_router)
# The auth boundary is the outermost user middleware. Starlette
# wraps the last-added middleware outermost, so add any future middleware
# before this line.
app.add_middleware(AuthMiddleware)
app.add_exception_handler(DatabaseRefused, database_busy_handler)


def _interrupted_conversion_uuids(database: Database) -> set[str]:
    return {
        e["uuid_id"]
        for e in database.list_journal_entries(owner_id=ANY_OWNER)
        if e["intent"] == "convert"
    }


def _startup_recovery_steps(
    *,
    database: Database,
    staging_dir: Path,
    identity_signal: IdentityWakeup,
    encoded_cache: EncodedCache,
    default_cache: EncodedCache,
    matcher_version: str | None,
    fingerprinter: Fingerprinter | None,
    storage_ledger: StorageLedger,
    uploads_root: Path,
    boot_id: str,
    cover_art: CoverArtManager,
    track_locks: TrackLocks,
    publisher: upload_publish.UploadPublisher,
    start_up_janitors: list[upload_janitor.UploadJanitor] | None = None,
) -> list[StartupStep]:
    # A convert journal row outliving a crash means its commit may have landed
    # without the encoded caches being evicted. Read the rows before journal
    # recovery runs; the conversion step evicts for every row read, whether
    # recovery finished it or kept it.
    interrupted_conversion_uuids = _interrupted_conversion_uuids(database)

    def edit_journal() -> None:
        # Finish/revert any edit interrupted by a crash before serving requests.
        reconcile_journal(
            database,
            settings.music_library_dir,
            identity_signal=identity_signal,
            cover_art=cover_art,
        )

    def conversion_jobs() -> None:
        # Journal recovery keeps a convert row it cannot prove: evict for every
        # convert row read before recovery ran, whether it finished or kept the
        # row, even if the reconcile raises; otherwise a later start could never
        # evict the rows it finished.
        try:
            # No worker thread survives a restart -- any conversion job still
            # "running" is orphaned; independent of the journal pass above.
            reconcile_conversion_jobs(database, staging_dir)
        finally:
            for uuid_id in interrupted_conversion_uuids:
                evict_track_caches(uuid_id, encoded_cache, default_cache)

    def audio_identity_reconcile() -> None:
        reconcile_audio_identity(
            database,
            matcher_version=matcher_version,
            tool_versions=audio_identity.tool_versions(
                fingerprinter=fingerprinter,
                options=ToolOptions(held=ToolLane.STARTUP),
            ),
            fingerprinter_present=fingerprinter is not None,
            fingerprint_algorithm=(fingerprinter.algorithm if fingerprinter is not None else None),
            classifier_params=MatcherParams.from_settings(settings),
        )

    def upload_commit_reconcile() -> None:
        # The publisher is built once at start-up, not from the worker's wiring:
        # recovery must run even with the commit worker off.
        upload_recovery.reconcile_upload_commits(
            database,
            publisher=publisher,
            uploads_root=uploads_root,
            music_library_dir=settings.music_library_dir.resolve(),
            cover_art=cover_art,
        )

    def reconcile_reservations() -> None:
        storage_ledger.reconcile()

    def upload_janitor_once() -> None:
        # No worker runs yet, so a finished journal cannot be in use: no grace.
        janitor = upload_janitor.UploadJanitor(
            database,
            uploads_root=uploads_root,
            music_library_dir=settings.music_library_dir.resolve(),
            cover_art=cover_art,
            clock=time.time,
            expiry_s=settings.upload_stage_expiry_s,
            retention_s=settings.upload_retention_s,
            journal_grace_s=0,
            interval_s=settings.upload_janitor_interval_s,
            expire=False,
        )
        if start_up_janitors is not None:
            # The hourly thread's janitor carries on from this pass.
            start_up_janitors.append(janitor)
        janitor.run_once()

    def upload_receipt_reconcile() -> None:
        upload_receipts.reconcile_upload_receipts(database, uploads_root, boot_id=boot_id)

    def upload_validation_reconcile() -> None:
        try:
            upload_validation.reconcile_upload_validation(database, boot_id=boot_id)
        finally:
            upload_zip.reconcile_expanded_archives(database, uploads_root)

    # Unresolved, like the deletion worker's executor: journal quarantine paths
    # are compared as strings built from this root.
    deletion_journal, deletion_jobs, deletion_janitor = deletion_recovery.startup_steps(
        database,
        music_library_dir=settings.music_library_dir,
        track_locks=track_locks,
        cover_art=cover_art,
        cache=encoded_cache,
        default_cache=default_cache,
        boot_id=boot_id,
    )

    return [
        StartupStep("edit journal", edit_journal, fatal=True),
        StartupStep("conversion jobs", conversion_jobs, fatal=True),
        StartupStep("audio identity", audio_identity_reconcile, fatal=True),
        # Prepared/moved commit journals resume before receipts and job reclaim.
        # Non-fatal: the worker claims only committing journals, so a skipped
        # journal is just left for the next start.
        StartupStep("upload commit journal", upload_commit_reconcile),
        # Non-fatal: a failure leaves the journal, so the track stays
        # hidden and mutators keep refusing it.
        deletion_journal,
        # Receipts settle or release their rows first (non-fatal: a failure leaves
        # rows as they were).
        StartupStep("upload receipts", upload_receipt_reconcile),
        # Then items a dead process was validating go back to the queue.
        StartupStep("upload validation", upload_validation_reconcile),
        # Non-fatal: unreclaimed items wait for the next start.
        deletion_jobs,
        # After job reclaim (the conversion step fails jobs left running), before
        # any janitor. Non-fatal: a failure only leaves orphaned reservations
        # counted, which makes admission more conservative, never less.
        StartupStep("storage reservations", reconcile_reservations),
        # Last. Non-fatal: a skipped pass only leaves stages for the next pass.
        StartupStep("upload janitor", upload_janitor_once),
        # Non-fatal: a failed pass leaves the journal for the next one.
        deletion_janitor,
    ]


def _assert_dirs_non_overlapping(
    import_dir: Path,
    user_import_dir: Path,
    library_dir: Path,
    app_data_dir: Path,
) -> None:
    """Fail startup if any two of import_dir, user_import_dir and
    music_library_dir are the same or one is nested in the other — otherwise
    edit staging (under the library) or another tree's files could be
    re-ingested by an import watcher — or if app_data_dir is, or is inside,
    one of them (its caches would be ingested, or adopted as a user folder).
    Other trees inside the data dir are allowed."""
    trees = [
        ("import_dir", import_dir),
        ("user_import_dir", user_import_dir),
        ("music_library_dir", library_dir),
    ]
    pairs = [
        (name_a, a, name_b, b)
        for i, (name_a, a) in enumerate(trees)
        for name_b, b in trees[i + 1 :]
        if _is_or_inside(a, b) or _is_or_inside(b, a)
    ]
    pairs += [
        ("app_data_dir", app_data_dir, name, tree)
        for name, tree in trees
        if _is_or_inside(app_data_dir, tree)
    ]
    for name_a, a, name_b, b in pairs:
        raise RuntimeError(
            f"{name_a} ({a.resolve()}) and {name_b} ({b.resolve()}) must not overlap"
        )


def startup_event() -> None:
    install_access_log_redaction()
    app.state.database = None
    app.state.server_instance_id = None
    app.state.admin_user_id = None
    app.state.admin_library = None
    app.state.cover_art_manager = None
    app.state.organizer = None
    app.state.ingestor = None
    app.state.file_watcher = None
    app.state.user_file_watcher = None
    app.state.encoded_cache = None
    app.state.default_cache = None
    app.state.encoder_coordinator = None
    app.state.work_pool = None
    app.state.matching_helper = None
    for worker, registry in _BACKGROUND_WORKERS:
        setattr(app.state, worker, None)
        if registry is not None:
            setattr(app.state, registry, None)
    app.state.fingerprinter = None
    app.state.boot_id = None
    app.state.storage_ledger = None
    app.state.import_unpack_ledger = None
    app.state.upload_cancel_tokens = None
    app.state.upload_receipt = None
    # The teardown reads these: a failed start-up never acts on an earlier start's objects.
    app.state.import_stop = None
    app.state.settle_check = None
    app.state.identity_registry = None
    app.state.encoder_registry = None
    app.state.conversion_orchestrator = None
    # Per-uuid track lock. Built once here so the paths that serialize on one
    # track (metadata edits, conversions, deletions and the deletion start-up
    # recovery, the settle check, finishing kept journal rows) share the
    # identical instance.
    app.state.track_locks = TrackLocks()
    # How many file-writing tag edits each user has in flight (the cap is the router's).
    app.state.tag_edit_counts = TagEditCounts()
    app.state.settings = settings
    # A wrong Last.fm setting leaves it off or stopped, never stops startup.
    app.state.lastfm = start_lastfm(settings)
    app.state.lastfm_accounts = None

    settings.app_data_dir.mkdir(parents=True, exist_ok=True)
    try:
        app.state.instance_lock = acquire_instance_lock(settings.app_data_dir)
    except InstanceLockHeld:
        operator_logger.error(
            "Startup refused: another OSML process is using this data folder (it holds "
            "osml.lock): a running server, or an admin command that is still working. Stop "
            "it or wait for it to finish, then start the server again."
        )
        raise
    # Identifies this process's job leases; any other boot id on a lease
    # is a dead process (the flock guarantees one process).
    app.state.boot_id = str(uuid4())
    try:
        # Only after the lock is ours (a second server opens no client), and inside
        # the try so a failure building it releases the lock.
        app.state.lastfm_accounts = build_lastfm_accounts(app.state.lastfm)
        _startup_locked()
    except BaseException:
        try:
            _teardown(app.state)
        # Reason: The start-up error stays the one raised.
        except Exception as e:  # noqa: BLE001
            logger.warning("stopping after a failed start-up failed: %s", type(e).__name__)
        raise
    # Registered only once startup succeeded: a failed start-up's teardown has no hook to remove.
    install_scrobble_outbox(app.state.lastfm)


logger = logging.getLogger(__name__)

# How long shutdown waits for running imports before keeping the instance lock.
WATCHER_STOP_TIMEOUT_S = 30.0


def _stored_bitrate_kbps(library: Library, uuid_id: str) -> int | None:
    """The admin track's stored bitrate in kbps, or None when unknown."""
    track = library.get_track_by_uuid(uuid_id)
    if track is None or track.metadata.bitrate_kbps is None:
        return None
    return int(track.metadata.bitrate_kbps)


def _startup_locked() -> None:
    # From here no tool process starts without a pool slot or a lane; the
    # startup lane is open until the end of this function.
    ffmpeg_runner.require_held(True)
    encoded_cache_dir = settings.app_data_dir / "encoded_cache"
    _prepare_folders(encoded_cache_dir)
    uploads_root = settings.music_library_dir.resolve() / UPLOADS
    # Master-file edit orchestration. Staging lives under the library so a
    # staged temp is on the same filesystem as its destination (atomic
    # os.replace / rename) yet off the watched import tree.
    staging_dir = settings.music_library_dir / STAGING
    database = _open_database()
    _build_shared_services(database, uploads_root, staging_dir)
    default_quality = _build_caches(encoded_cache_dir)
    start_up_janitor = _recover(database, uploads_root, staging_dir)

    # Each goes on app.state before it starts: the teardown
    # of a failed start-up stops what app.state holds.
    _start_work_pool(database)
    _start_encoder(database, default_quality)
    _start_conversions(database, staging_dir)
    folders_waiting_for_room = _prepare_user_import_folders(database)
    workspace_root = _prepare_unpack_workspace(database)

    # One flag stops both watchers' waits, every ingestor's next member, the
    # settle check and a tag edit's wait for its slot; built with the watcher off too.
    app.state.import_stop = threading.Event()
    _start_cover_art_pass()
    _start_settle_check(database)
    if settings.enable_file_watcher:
        _start_import_watchers(database, workspace_root, folders_waiting_for_room)
    if settings.enable_upload_validation_worker:
        _start_upload_checkers(database)
    if settings.enable_upload_commit_worker:
        _start_upload_importers(database)
    if settings.enable_upload_janitor:
        _start_upload_janitor(database, uploads_root, start_up_janitor)
    if settings.enable_deletion_worker:
        _start_deletion_worker(database)
    # Last, and outside the watcher block, with its own stop flag.
    _start_identity_workers()
    # The work monitor: last of the sources it counts, after the workers that drain them.
    _start_work_monitor(database)
    # The size pass: runs whenever a size is unknown, takes no pool slot.
    size_pass = SizePass(database, settle_check=app.state.settle_check)
    app.state.size_pass = size_pass
    size_pass.start()
    _start_lastfm_sender(database)
    # Start-up is over: a tool on the startup lane is refused from now on.
    ffmpeg_runner.close_startup_lane()


def _prepare_folders(encoded_cache_dir: Path) -> None:
    settings.music_library_dir.mkdir(parents=True, exist_ok=True)
    settings.import_dir.mkdir(parents=True, exist_ok=True)

    # The watchers ingest anything dropped in import_dir / user_import_dir; edit
    # staging lives under music_library_dir. If any two of these trees
    # overlapped, a staged temp could be re-ingested as a new track. Fail fast
    # rather than corrupt the library.
    _assert_dirs_non_overlapping(
        settings.import_dir,
        settings.user_import_dir,
        settings.music_library_dir,
        settings.app_data_dir,
    )
    internal_dirs = ensure_internal_dirs(
        settings.music_library_dir,
        import_trees=(
            ("IMPORT_DIR", settings.import_dir),
            ("USER_IMPORT_DIR", settings.user_import_dir),
        ),
    )
    # No ffmpeg of this process exists yet, so one writing into these folders is an
    # orphan. This is the start's only process listing; the conversion sweep and the
    # encoder's scratch cleanup rely on it.
    kill_orphaned_ffmpeg(*internal_dirs, encoded_cache_dir / SCRATCH_DIR_NAME)

    operator_logger.info("app data dir: %s", settings.app_data_dir)


def _open_database() -> Database:
    database = server_database(settings.app_data_dir)
    database.context.database_path.parent.mkdir(parents=True, exist_ok=True)
    if database.initialize() is not True:
        raise RuntimeError("Database initialization failed")
    app.state.server_instance_id = database.get_server_instance_id()
    app.state.admin_user_id = bootstrap_master_admin(database, settings, env_file=Path(ENV_FILE))
    for key in RECORDED_ROOT_KEYS:
        database.set_setting(key, str(Path(getattr(settings, key)).resolve()))
    resume_user_deletes(database, DeletePaths.from_settings(settings))
    # Build the dummy hash now so the first unknown-user login is not slower.
    prepare_dummy_hash(settings)
    if settings.osml_insecure_fast_password_hashing:
        operator_logger.warning(
            "OSML_INSECURE_FAST_PASSWORD_HASHING is on: passwords are hashed with "
            "weak settings meant only for tests, so anyone with a copy of the "
            "database can guess them far more easily. Turn it off on a real "
            "server; each password is then hashed again with the normal settings "
            "at its user's next sign-in."
        )
    app.state.admin_library = Library(
        database,
        app.state.admin_user_id,
        root=library_root(settings.music_library_dir, database.get_user(app.state.admin_user_id)),
    )
    app.state.database = database
    # One idle connection for the life of the process, so no call's close is the
    # last one (each would checkpoint the write-ahead log). Opened only once
    # app.state.database is set, because the teardown closes what that name holds.
    database.hold_open()
    return database


def _build_shared_services(database: Database, uploads_root: Path, staging_dir: Path) -> None:
    """What the routes, the recovery and the workers share."""
    # Post-commit wake-up for the audio-identity writers, and the registry that
    # lets shutdown kill the ingest hashes.
    app.state.identity_wakeup = IdentityWakeup()
    app.state.identity_registry = FfmpegProcessRegistry()
    staging_dir.mkdir(parents=True, exist_ok=True)
    app.state.storage_ledger = StorageLedger(
        database,
        path=settings.music_library_dir,
        floor_bytes=settings.storage_free_space_floor_bytes,
        boot_id=app.state.boot_id,
        default_limit_bytes=settings.storage_limit_default_bytes,
    )
    # One token registry for the upload receipt, the validation worker and the
    # cancel route (DELETE).
    app.state.upload_cancel_tokens = CancelTokens()
    app.state.upload_receipt = ReceiptRuntime(
        ledger=app.state.storage_ledger,
        slots=TransferCount(per_sign_in=settings.upload_max_receives_per_device),
        tokens=app.state.upload_cancel_tokens,
        uploads_root=uploads_root,
        boot_id=app.state.boot_id,
    )
    # Old masters kept after a failed durable point; every runtime journal finisher
    # (edit, conversion, idle pass) shares this one registry.
    app.state.pending_old_masters = PendingOldMasters()
    app.state.track_editor = TrackEditor(
        music_library_dir=settings.music_library_dir,
        staging_dir=staging_dir,
        identity_signal=app.state.identity_wakeup,
        pending_old_masters=app.state.pending_old_masters,
        storage_ledger=app.state.storage_ledger,
    )
    # Detected once per startup; the pipeline factory reads it.
    app.state.fingerprinter = detect_fingerprinter(settings)

    cover_art_dir = settings.app_data_dir / "cover_art"
    cover_art_dir.mkdir(parents=True, exist_ok=True)
    cover_art_context = CoverArtContext(
        cover_art_dir=cover_art_dir,
        database=database,
        music_library_dir=settings.music_library_dir,
    )
    app.state.cover_art_manager = CoverArtManager(ctx=cover_art_context)


def _build_caches(encoded_cache_dir: Path) -> str:
    """The two encoded-track caches; answers the server's default streaming quality."""
    encoded_cache_dir.mkdir(parents=True, exist_ok=True)
    max_cache_bytes = int(settings.encoded_cache_size_gb * 1024 * 1024 * 1024)
    encoded_cache = EncodedCache(
        ctx=EncodedCacheContext(
            cache_dir=encoded_cache_dir,
            max_size_bytes=max_cache_bytes,
        )
    )
    # Unlimited cache for the server's default streaming quality — these files
    # are never evicted by on-demand traffic.
    default_cache_dir = settings.app_data_dir / "default_cache"
    default_cache_dir.mkdir(parents=True, exist_ok=True)
    default_cache = EncodedCache(
        ctx=EncodedCacheContext(
            cache_dir=default_cache_dir,
            max_size_bytes=0,  # unlimited
        )
    )
    default_quality = resolve_default_quality(
        app.state.admin_library.get_user_setting("default_streaming_quality"),
        settings.default_streaming_quality,
    )

    app.state.encoded_cache = encoded_cache
    app.state.default_cache = default_cache
    return default_quality


def _recover(
    database: Database, uploads_root: Path, staging_dir: Path
) -> "upload_janitor.UploadJanitor | None":
    """The start-up recovery, the hard-link probe and the cover art backfill; answers the
    upload janitor of the recovery's pass (None when that pass did not run)."""
    # One publisher for the process: recovery and the importer share it.
    app.state.upload_publisher = upload_publish.UploadPublisher(
        database,
        uploads_root=uploads_root,
        music_library_dir=settings.music_library_dir.resolve(),
        cover_art=app.state.cover_art_manager,
        identity_signal=app.state.identity_wakeup,
        fingerprinter_present=app.state.fingerprinter is not None,
        copy_floor_bytes=settings.storage_free_space_floor_bytes,
    )

    # Recovery runs before any worker starts.
    # Its probes run under the start-up lane (the value lives on this thread and
    # is reset afterwards).
    start_up_janitors: list[upload_janitor.UploadJanitor] = []
    with tool_options(ToolOptions(held=ToolLane.STARTUP)):
        run_startup_recovery(
            _startup_recovery_steps(
                database=database,
                staging_dir=staging_dir,
                identity_signal=app.state.identity_wakeup,
                encoded_cache=app.state.encoded_cache,
                default_cache=app.state.default_cache,
                # Independent of the worker flag; a missing tool gives None versions.
                matcher_version=default_matcher_version(),
                fingerprinter=app.state.fingerprinter,
                storage_ledger=app.state.storage_ledger,
                uploads_root=uploads_root,
                boot_id=app.state.boot_id,
                cover_art=app.state.cover_art_manager,
                track_locks=app.state.track_locks,
                publisher=app.state.upload_publisher,
                start_up_janitors=start_up_janitors,
            )
        )

    # Once per start: warn when a library root cannot take hard links (never fatal).
    upload_publish.probe_library_links(
        database,
        uploads_root=uploads_root,
        music_library_dir=settings.music_library_dir,
    )

    # Read the art again for tracks whose picture could not be read or stored at
    # import or by an earlier pass; after recovery, which may fix the track files it reads.
    with tool_options(ToolOptions(held=ToolLane.STARTUP)):
        app.state.cover_art_manager.backfill_cover_art()
    return start_up_janitors[-1] if start_up_janitors else None


def _start_work_pool(database: Database) -> None:
    # One work pool for the process, built after recovery and before anything
    # that takes a slot; closed by the teardown, right after the stop requests.
    pool_hard_maximum = hard_maximum(settings.work_pool_max_slots, cpu_max=read_cpu_max)
    load_probe = LoadProbe()
    app.state.work_pool = WorkPool(
        hard_maximum=pool_hard_maximum,
        base_budget=base_budget(settings.work_pool_slots, pool_hard_maximum),
        load_probe=load_probe,
        adaptive=settings.work_pool_adaptive,
    )
    if not settings.work_pool_adaptive:
        pool_mode = "fixed (WORK_POOL_ADAPTIVE=false)"
    else:
        pool_mode = (
            "adapts to playback and load"
            if load_probe.check()
            else "adapts to playback only (the load probe is not available)"
        )
    operator_logger.info(
        "Work pool: %d slots at most, %d by default; %s",
        pool_hard_maximum,
        app.state.work_pool.snapshot().base_budget,
        pool_mode,
    )
    app.state.waiting_work = WaitingWork()
    app.state.work_pool.register_worker(app.state.waiting_work)
    app.state.waiting_work.start()
    app.state.upload_receipt.waiting_work = app.state.waiting_work
    app.state.work_pool_clock = PoolClock(app.state.work_pool)
    app.state.work_pool_clock.start()
    app.state.upload_sources = {}
    app.state.matching_helper = _build_matching_helper(database, app.state.work_pool)
    app.state.matching_helper.start()


def _start_encoder(database: Database, default_quality: str) -> None:
    # The teardown closes it once every worker was asked to stop.
    app.state.encoder_registry = FfmpegProcessRegistry()
    encoder_coordinator = EncoderCoordinator(
        cache=app.state.encoded_cache,
        source_lookup=lambda uuid_id: live_source_path(database, uuid_id),
        workers=settings.encoded_cache_prefetch_workers or min(4, app.state.work_pool.hard_maximum),
        default_cache=app.state.default_cache,
        default_quality=default_quality,
        all_uuids_fn=app.state.admin_library.get_all_track_uuids,
        admin_owner_id=app.state.admin_user_id,
        owner_lookup=lambda uuid_id: live_track_owner(database, uuid_id),
        pool=app.state.work_pool,
        stored_bitrate_lookup=lambda uuid_id: _stored_bitrate_kbps(
            app.state.admin_library, uuid_id
        ),
        registry=app.state.encoder_registry,
    )
    app.state.encoder_coordinator = encoder_coordinator
    encoder_coordinator.startup()


def _start_conversions(database: Database, staging_dir: Path) -> None:
    # One-time probe of which ffmpeg encoders this build actually has
    # (libmp3lame/alac are build-dependent). Both /app/info's advertised
    # targets and POST /jobs' enqueue guard read it: advertised == accepted.
    app.state.available_encoders = probe_available_encoders()

    # Master-type conversion orchestration. Shares the staging dir
    # and per-uuid TrackLocks with the metadata edit path (``patch_track``),
    # and the streaming encoder pool.
    app.state.conversion_orchestrator = ConversionOrchestrator(
        database=database,
        music_library_dir=settings.music_library_dir,
        staging_dir=staging_dir,
        track_locks=app.state.track_locks,
        encoder_coordinator=app.state.encoder_coordinator,
        cache=app.state.encoded_cache,
        default_cache=app.state.default_cache,
        available_encoders=app.state.available_encoders,
        storage_ledger=app.state.storage_ledger,
        identity_signal=app.state.identity_wakeup,
        pending_old_masters=app.state.pending_old_masters,
        waiting_work=app.state.waiting_work,
    )
    app.state.conversion_orchestrator.resume_queued()


def _prepare_user_import_folders(database: Database) -> list[dict]:
    """Answers the users whose import folder could not be made for want of room."""
    settings.user_import_dir.mkdir(parents=True, exist_ok=True)
    folders_waiting_for_room = ensure_user_import_folders(
        settings.user_import_dir, database.list_user_folders()
    )
    # With the hard-link probe's startup checks: warn when a folder is on
    # another filesystem than the music library (never fatal).
    try:
        filesystem_check.warn_other_filesystems(
            database,
            music_library_dir=settings.music_library_dir,
            import_dir=settings.import_dir,
            user_import_dir=settings.user_import_dir,
        )
    # Reason: The filesystem check is a warning only and never stops the start-up.
    except Exception as e:  # noqa: BLE001
        logger.warning("filesystem check failed: %s", type(e).__name__)
    return folders_waiting_for_room


def _prepare_unpack_workspace(database: Database) -> Path:
    """Answers the folder import-folder archives unpack in."""
    # After the recovery (the ledger reconcile released a dead run's reservations),
    # before any import runs: remove the dead run's unpack folders. The path must
    # exist, or the ledger reads its free space as unknown.
    workspace_root = settings.music_library_dir / IMPORT_UNPACK_DIR
    workspace_root.mkdir(parents=True, exist_ok=True)
    sweep_workspace(workspace_root)
    # The earlier versions' place for the same folders (APP_DATA_DIR/workspace):
    # one a dead run of such a build left is removed too. Never created here.
    sweep_workspace(settings.app_data_dir / "workspace")
    # The unpack folders live on the library disk, so admission reads that disk;
    # reservations on the library disk are subtracted too (conservative).
    app.state.import_unpack_ledger = StorageLedger(
        database,
        path=workspace_root,
        floor_bytes=settings.storage_free_space_floor_bytes,
        boot_id=app.state.boot_id,
        default_limit_bytes=settings.storage_limit_default_bytes,
    )
    return workspace_root


def _start_cover_art_pass() -> None:
    # Cover art a backfill could not store waits in the list and is run again on
    # the pool, until the import stop flag is set; the start-up pass may have left some owed.
    # Its extraction runs under the identity registry, which the teardown closes.
    app.state.cover_art_pass = app.state.cover_art_manager.wait_when_owed(
        waiting_work=app.state.waiting_work,
        pool=app.state.work_pool,
        should_stop=app.state.import_stop.is_set,
        floor=settings.storage_free_space_floor_bytes,
        registry=app.state.identity_registry,
    )


def _start_settle_check(database: Database) -> None:
    import_stop = app.state.import_stop
    app.state.settle_check = settle_check = SettleCheck(
        refresh=make_settle_refresh(
            database=database,
            track_locks=app.state.track_locks,
            cache=app.state.encoded_cache,
            default_cache=app.state.default_cache,
            encoder_coordinator=app.state.encoder_coordinator,
            identity_signal=app.state.identity_wakeup,
            pool=app.state.work_pool,
            should_stop=import_stop.is_set,
        ),
        stop_event=import_stop,
        waiting_work=app.state.waiting_work,
    )
    settle_check.start()


def _start_import_watchers(
    database: Database,
    workspace_root: Path,
    folders_waiting_for_room: list[dict],
) -> None:
    import_stop = app.state.import_stop
    pipeline_factory = functools.partial(
        make_pipeline,
        database=database,
        cover_art_manager=app.state.cover_art_manager,
        music_library_dir=settings.music_library_dir,
        workspace_root=workspace_root,
        archive_ledger=app.state.import_unpack_ledger,
        archive_limits=lambda: upload_zip.archive_limits(settings),
        on_track_added=app.state.encoder_coordinator.warm_imported,
        on_imported=app.state.settle_check.schedule,
        stop_event=import_stop,
        identity_signal=app.state.identity_wakeup,
        identity_registry=app.state.identity_registry,
        fingerprinter_present=app.state.fingerprinter is not None,
        pool=app.state.work_pool,
        name_attempts=name_attempts(app.state.work_pool.hard_maximum),
    )
    dispatcher = ImportDispatcher(
        user_import_dir=settings.user_import_dir,
        database=database,
        make_pipeline=pipeline_factory,
    )
    # The dispatcher is the single place per-owner pipelines are built
    # and cached; IMPORT_DIR feeds the master admin's.
    admin = not_none(database.get_user(app.state.admin_user_id), "the master admin's row")
    organizer, ingestor = dispatcher.pipeline_for(admin)

    app.state.organizer = organizer
    app.state.ingestor = ingestor

    file_watcher = FileWatcher(
        import_dir=settings.import_dir,
        on_file=functools.partial(
            app.state.ingestor.ingest,
            imported_dir=settings.import_dir / IMPORTED_DIR_NAME,
        ),
        stop_event=import_stop,
        pool=app.state.work_pool,
        threads=max(8, app.state.work_pool.hard_maximum),
        quiet_window_s=file_watcher_module.STABILITY_QUIET_WINDOW_S,
        poll_s=0.2,
        waiting_work=app.state.waiting_work,
    )
    user_file_watcher = FileWatcher(
        import_dir=settings.user_import_dir,
        on_file=dispatcher.dispatch,
        stop_event=import_stop,
        pool=app.state.work_pool,
        threads=max(8, app.state.work_pool.hard_maximum),
        quiet_window_s=file_watcher_module.STABILITY_QUIET_WINDOW_S,
        poll_s=0.2,
        waiting_work=app.state.waiting_work,
        follow_folder_links=True,
        owned_folders=dispatcher.owned_folders,
    )

    # Watchers start first, then the scans (after the reconciles), so a
    # file created in between is seen by one of them; _submit_new dedupes.
    app.state.file_watcher = file_watcher
    app.state.user_file_watcher = user_file_watcher
    file_watcher.start_file_watcher()
    user_file_watcher.start_file_watcher()
    app.state.import_folder_look = ImportFolderLook([file_watcher, user_file_watcher])
    app.state.import_folder_look.start()
    file_watcher.scan_existing()
    user_file_watcher.scan_existing()
    # A folder start-up could not make for want of room waits as at sign-up.
    for user in folders_waiting_for_room:
        prepare_signup_import_folder(
            settings.user_import_dir,
            FolderChoice(folder=user["library_folder"], adopted_import_dir=None),
            user_file_watcher,
            owner_id=user["id"],
            database=database,
            waiting_work=app.state.waiting_work,
            floor=settings.storage_free_space_floor_bytes,
        )


def _start_upload_checkers(database: Database) -> None:
    # Own kill registry (never the identity one).
    app.state.upload_validation_registry = FfmpegProcessRegistry()
    state, pool, boot_id = app.state, app.state.work_pool, app.state.boot_id
    check_level = SourceLevel(
        WorkSource.UPLOAD_CHECK,
        lambda: (
            WorkLevel(v)
            if (v := upload_validation.upload_check_level(database, boot_id=boot_id))
            else None
        ),
        pool=pool,
        wake=lambda: [w.wake() for w in (state.upload_validation_worker or ())],
    )
    app.state.upload_sources["upload_check"] = check_level
    pool.register_source_level(check_level)
    turns = UserTurns()
    _start_workers(
        app.state,
        "upload_validation_worker",
        functools.partial(
            _build_upload_checker, app.state, sources=app.state.upload_sources, turns=turns
        ),
        max(2, pool.hard_maximum),
    )


def _start_upload_importers(database: Database) -> None:
    app.state.upload_commit_registry = FfmpegProcessRegistry()
    state, pool, boot_id = app.state, app.state.work_pool, app.state.boot_id

    def import_query() -> WorkLevel | None:
        # The highest of the queue's level and the levels the importers hold.
        held = [database.import_queue_level(boot_id=boot_id)]
        held += [w.held_work_level() for w in (state.upload_commit_worker or ())]
        return next(
            (level for level in (WorkLevel.INTERACTIVE, WorkLevel.BULK) if level in held), None
        )

    import_level = SourceLevel(
        WorkSource.UPLOAD_IMPORT,
        import_query,
        pool=pool,
        wake=lambda: [importer.wake() for importer in (state.upload_commit_worker or ())],
    )
    app.state.upload_sources["upload_import"] = import_level
    pool.register_source_level(import_level)
    turns = UserTurns()
    unusable_named: set[int] = set()  # one operator line per owner per start, for all workers
    _start_workers(
        app.state,
        "upload_commit_worker",
        functools.partial(
            _build_upload_importer,
            app.state,
            sources=app.state.upload_sources,
            turns=turns,
            unusable_named=unusable_named,
        ),
        max(2, pool.hard_maximum),
    )


def _start_upload_janitor(
    database: Database, uploads_root: Path, start_up_janitor: "upload_janitor.UploadJanitor | None"
) -> None:
    janitor_thread = upload_janitor.UploadJanitorThread(
        upload_janitor.UploadJanitor(
            database,
            uploads_root=uploads_root,
            music_library_dir=settings.music_library_dir.resolve(),
            cover_art=app.state.cover_art_manager,
            expiry_s=settings.upload_stage_expiry_s,
            retention_s=settings.upload_retention_s,
            interval_s=settings.upload_janitor_interval_s,
            expiry_grace_s=settings.upload_stage_expiry_grace_s,
            continue_from=start_up_janitor,
        ),
        interval_s=settings.upload_janitor_interval_s,
    )
    app.state.upload_janitor_thread = janitor_thread
    janitor_thread.start()


def _start_deletion_worker(database: Database) -> None:
    deletion_executor = DeletionExecutor(
        database,
        # Unresolved: the path check accepts stored masters under the
        # configured root or under its real path.
        music_library_dir=settings.music_library_dir,
        track_locks=app.state.track_locks,
        cover_art=app.state.cover_art_manager,
        cache=app.state.encoded_cache,
        default_cache=app.state.default_cache,
        boot_id=app.state.boot_id,
        pending_old_masters=app.state.pending_old_masters,
        identity_signal=app.state.identity_wakeup,
    )
    deletion_worker = DeletionWorker(
        deletion_executor,
        idle_poll_s=5.0,
        janitor=deletion_recovery.DeletionJanitor(
            database,
            executor=deletion_executor,
            music_library_dir=settings.music_library_dir,
        ),
        janitor_interval_s=settings.deletion_janitor_interval_s,
    )
    app.state.deletion_worker = deletion_worker
    deletion_worker.start()


def _start_identity_workers() -> None:
    if settings.enable_identity_worker:
        shared = IdentityWorkerShared()
        _start_workers(
            app.state,
            "identity_worker",
            functools.partial(_build_identity_worker, app.state, shared=shared),
            app.state.work_pool.hard_maximum,
        )
    else:
        operator_logger.warning(
            "The identity worker is off: copies of tracks that have no audio hash yet cannot be "
            "found."
        )


def _start_work_monitor(database: Database) -> None:
    work_monitor = WorkMonitor(
        database,
        pool=app.state.work_pool,
        watchers=lambda: [
            w for w in (app.state.file_watcher, app.state.user_file_watcher) if w is not None
        ],
        identity_enabled=settings.enable_identity_worker,
        thresholds=BacklogThresholds(
            interactive_age_s=settings.work_backlog_interactive_age_s,
            bulk_age_s=settings.work_backlog_bulk_age_s,
            maintenance_age_s=settings.work_backlog_maintenance_age_s,
        ),
        boot_id=app.state.boot_id,
    )
    app.state.work_monitor = work_monitor
    work_monitor.start()


def _start_lastfm_sender(database: Database) -> None:
    # Only while Last.fm is running, on the one gate and client the accounts service owns.
    accounts = app.state.lastfm_accounts
    if (
        app.state.lastfm.is_running
        and settings.enable_lastfm_sender
        and accounts is not None
        and accounts.gate is not None
    ):
        sender = ScrobbleSender(
            database,
            app.state.lastfm,
            client=accounts.client,
            gate=accounts.gate,
            notices=accounts.notices,
            settle_delay_s=app.state.lastfm.config.settle_delay_s,
        )
        app.state.lastfm_sender = sender
        sender.start()


def _build_matching_helper(database: Database, pool: WorkPool) -> MatchingHelper:
    return MatchingHelper(database_path=database.context.database_path, token=pool.matcher_token)


def _start_workers(
    state: State, name: str, build: Callable[[int], _BackgroundWorker], count: int
) -> list[_BackgroundWorker]:
    """Build ``count`` instances with ``build(instance)``, put the list on
    ``state`` under ``name`` before the first one starts (so a start that fails
    midway still leaves every built instance for the teardown to stop), then
    start each."""
    workers = [build(instance) for instance in range(count)]
    setattr(state, name, workers)
    for worker in workers:
        worker.start()
    return workers


def _build_upload_checker(
    state: State,
    instance: int,
    *,
    sources: Mapping[str, SourceLevel] | None,
    turns: UserTurns | None,
) -> upload_validation.UploadValidationWorker:
    database = state.database
    return upload_validation.UploadValidationWorker(
        database,
        uploads_root=settings.music_library_dir.resolve() / UPLOADS,
        boot_id=state.boot_id,
        tokens=state.upload_cancel_tokens,
        registry=state.upload_validation_registry,
        fingerprinter=state.fingerprinter,
        settings=settings,
        pool=state.work_pool,
        instance=instance,
        sources=sources,
        turns=turns,
        zip_handler=upload_zip.ZipExpander(
            database,
            uploads_root=settings.music_library_dir.resolve() / UPLOADS,
            boot_id=state.boot_id,
            ledger=state.storage_ledger,
            archive_limits=lambda: upload_zip.archive_limits(settings),
        ),
        matching_helper=state.matching_helper,
        identity_worker_enabled=settings.enable_identity_worker,
        waiting_work=state.waiting_work,
    )


def _build_upload_importer(
    state: State,
    instance: int,
    *,
    sources: Mapping[str, SourceLevel] | None,
    turns: UserTurns | None,
    unusable_named: set[int],
) -> upload_commit.UploadCommitWorker:
    database = state.database
    uploads_root = settings.music_library_dir.resolve() / UPLOADS
    return upload_commit.UploadCommitWorker(
        database,
        uploads_root=uploads_root,
        music_library_dir=settings.music_library_dir.resolve(),
        boot_id=state.boot_id,
        ledger=state.storage_ledger,
        cover_art=state.cover_art_manager,
        registry=state.upload_commit_registry,
        after_prepared=state.upload_publisher,
        pool=state.work_pool,
        instance=instance,
        sources=sources,
        turns=turns,
        waiting_work=state.waiting_work,
        unusable_named=unusable_named,
    )


def _build_identity_worker(
    state: State, instance: int, *, shared: IdentityWorkerShared
) -> AudioIdentityWorker:
    database = state.database
    # The journal finisher runs on one instance only.
    journal_finisher = None
    if instance == 0:
        journal_finisher = functools.partial(
            finish_kept_journal_rows,
            database,
            settings.music_library_dir,
            state.track_locks,
            identity_signal=state.identity_wakeup,
            reported=set(),  # each failing row is logged once per process
            pending_old_masters=state.pending_old_masters,
        )
    return AudioIdentityWorker(
        database,
        shared=shared,
        instance=instance,
        pool=state.work_pool,
        wakeup=state.identity_wakeup,
        registry=state.identity_registry,
        params=MatcherParams.from_settings(settings),
        matcher_version=default_matcher_version(),
        fingerprinter=state.fingerprinter,
        journal_finisher=journal_finisher,
        matching_helper=state.matching_helper,
    )


# The one list of background worker threads, in stop order: each worker's state
# name with the state name of the kill registry it owns (None when it owns
# none). Start-up sets these names to None; the teardown, used by shutdown and
# by a failed start-up, stops exactly these, and the instance lock is kept
# while any of them is alive. A state name may hold one worker or a list of
# instances. A new worker adds one line here.
_BACKGROUND_WORKERS: tuple[tuple[str, str | None], ...] = (
    # Its join comes first; it takes no pool slot of its own and shares the
    # import stop flag.
    ("settle_check", None),
    # The import folders' regular look (both watchers): asked to stop after the import stop
    # flag, joined with the others; a walk hung on a dead mount keeps the instance lock until
    # it returns.
    ("import_folder_look", None),
    # The list of waiting work (its own thread, joined with its own bound): closed
    # before the clock and the workers are drained, so nothing is handed back while
    # the server stops.
    ("waiting_work", None),
    ("work_pool_clock", None),
    # Counts what waits in four sources; it takes no pool slot and owns no kill registry.
    ("work_monitor", None),
    ("lastfm_sender", None),
    ("deletion_worker", None),
    ("upload_janitor_thread", None),
    ("upload_commit_worker", "upload_commit_registry"),
    ("upload_validation_worker", "upload_validation_registry"),
    # Its registry is shared with imports: the teardown closes it with them.
    ("identity_worker", None),
    # Records the sizes that are unknown; it owns no kill registry.
    ("size_pass", None),
    # The cover art backfill run again on the pool: stopped by the import stop
    # flag; its extraction's registry is the identity one, closed with it.
    ("cover_art_pass", None),
)


def _background_workers(state: State) -> list[tuple[_BackgroundWorker, _KillRegistry | None]]:
    """The workers of ``_BACKGROUND_WORKERS`` that exist, in stop order, each
    with its kill registry (None when it owns none)."""
    found = []
    for name, registry_name in _BACKGROUND_WORKERS:
        held = getattr(state, name, None)
        if held is None:
            continue
        registry = getattr(state, registry_name, None) if registry_name else None
        # A state name holds one worker or a list of instances.
        found.extend(
            (worker, registry) for worker in (held if isinstance(held, (list, tuple)) else (held,))
        )
    return found


def _request_stop(workers: list[tuple[_BackgroundWorker, _KillRegistry | None]]) -> None:
    """Ask every worker to stop, and close a kill registry once, when every
    worker that shares it was asked to stop (stop first, so a killed process
    reads as a stop, not a failure, for every instance of a worker list)."""
    for i, (worker, registry) in enumerate(workers):
        try:
            worker.request_stop()
        # Reason: One worker's failed stop request must not keep the others from being asked.
        except Exception as e:  # noqa: BLE001
            logger.warning("background worker stop request failed: %s", type(e).__name__)
        if registry is not None and not any(later is registry for _, later in workers[i + 1 :]):
            try:
                registry.close()
            # Reason: A registry that fails to close must not stop the rest of the shutdown.
            except Exception as e:  # noqa: BLE001
                logger.warning("kill registry close failed: %s", type(e).__name__)


def _join(workers: list[tuple[_BackgroundWorker, _KillRegistry | None]]) -> None:
    # One deadline for all workers: every one was asked to stop first, so each has
    # had the whole time. A worker still running at the deadline is left; the
    # instance lock is kept until it ends.
    deadline = time.monotonic() + IDENTITY_JOIN_TIMEOUT_S
    for worker, _ in workers:
        try:
            worker.join(timeout=max(0.0, deadline - time.monotonic()))
        # Reason: One worker's failed join must not keep the others from being joined.
        except Exception as e:  # noqa: BLE001
            logger.warning("background worker join failed: %s", type(e).__name__)


def _still_running(workers: list[tuple[_BackgroundWorker, _KillRegistry | None]]) -> set:
    return {worker.done for worker, _ in workers if worker.is_alive()}


def _release_instance_lock(instance_lock: InstanceLock, not_done: set[Future[Any]]) -> None:
    if not_done:
        _release_lock_when_done(instance_lock, not_done)  # never while one lives
    else:
        instance_lock.release()


def _close_lastfm_client(client: LastfmClient) -> None:
    """Closes the given Last.fm client; a failure never propagates."""
    try:
        client.close()
    # Reason: A failure of the close never propagates, as the docstring states.
    except Exception as e:  # noqa: BLE001
        logger.warning("Last.fm client close failed: %s", type(e).__name__)


def _close_lastfm_client_when_sender_ends(state: State) -> None:
    """Shutdown's rule, also used by a failed start-up: while the sender still
    runs, a request may be in flight, so the client closes when the sender ends;
    otherwise it closes now. A failure of the direct close propagates. The
    client is the one ``state`` holds now, never one a later start builds."""
    client = getattr(getattr(state, "lastfm_accounts", None), "client", None)
    if client is None:
        return
    sender = getattr(state, "lastfm_sender", None)
    if sender is not None and sender.is_alive():
        sender.done.add_done_callback(lambda _: _close_lastfm_client(client))
    else:
        client.close()


def _teardown(state: State, *, before_lock_release: Callable[[], None] | None = None) -> None:
    """Stops everything a start-up started, in one fixed order; used by shutdown
    and by a failed start-up. A step that raises skips no later step: its error
    is kept, a later step's error is logged by type, and the first error is
    raised once everything was asked to stop. ``before_lock_release`` runs even
    when a step raised."""
    workers = _background_workers(state)
    leftover_imports: set[Future[Any]] = set()
    errors: list[Exception] = []

    def step[**P, R](fn: Callable[P, R], *args: P.args, **kwargs: P.kwargs) -> R | None:
        try:
            return fn(*args, **kwargs)
        # Reason: The rest still stops; the first error is raised at the end.
        except Exception as e:  # noqa: BLE001
            if errors:
                logger.warning("stop step failed: %s", type(e).__name__)
            errors.append(e)
            return None

    try:
        # The encoder pool is asked to stop first (its stop markers sort ahead of
        # the backlog, and the call does not wait), so nothing only queued starts
        # while the server waits for the watchers and workers; a warm or prefetch
        # resumes at the next start and a queued conversion stays queued.
        coordinator = getattr(state, "encoder_coordinator", None)
        if coordinator:
            step(coordinator.shutdown)
        watchers = [
            w
            for w in (
                getattr(state, "file_watcher", None),
                getattr(state, "user_file_watcher", None),
            )
            if w
        ]
        # Order matters: set the import stop flag, ask every worker to stop (each
        # closes its own registry), then close the identity registry. Closing the
        # registry kills every running hash (one that starts later is killed on
        # arrival), so shutdown never waits out a long hash; an import's killed
        # hash is stored pending and the import still lands. A worker is told to
        # stop before the kill so its killed hash reads as a stop, not as a
        # failed attempt.
        import_stop = getattr(state, "import_stop", None)
        if import_stop is not None:
            step(import_stop.set)
        _request_stop(workers)
        # In this order: the pool ends a worker's wait for a slot and leaves nothing
        # leased; the helper ends a worker's wait on a request as unavailable, so no
        # join below waits out its time-out; the encoder's registry kills a running
        # stream's, prefetch's or warm-up's ffmpeg.
        for name in ("work_pool", "matching_helper", "identity_registry", "encoder_registry"):
            held = getattr(state, name, None)
            if held is not None:
                step(held.close)
        leftover_imports = set(step(stop_watchers, watchers, WATCHER_STOP_TIMEOUT_S) or ())
        _join(workers)
        # Closing the conversion registry kills a running conversion's ffmpeg (it
        # runs in its own session and would outlive this process) and kills on
        # arrival one that starts later; the job's own thread then puts that job
        # back to 'queued', and a job that was only queued stays queued for the next
        # start. Every job still 'running' is then put back to 'queued' before the
        # database closes, so the outcome does not depend on which write comes first.
        orchestrator = getattr(state, "conversion_orchestrator", None)
        if orchestrator:
            step(orchestrator.shutdown)
            step(orchestrator.requeue_running)
        step(_close_lastfm_client_when_sender_ends, state)
        # Last of the stop steps, after everything that was asked to stop, so this
        # close is the last one and checkpoints the write-ahead log; a worker that
        # outlived its join only makes a later close the last.
        database = getattr(state, "database", None)
        if database is not None:
            step(database.close)
        if errors:
            raise errors[0]  # reported once everything was asked to stop
    finally:
        # The tool rule off and the startup lane open again, before the lock goes.
        ffmpeg_runner.require_held(False)
        ffmpeg_runner.open_startup_lane()
        try:
            if before_lock_release is not None:
                before_lock_release()
        finally:
            instance_lock = getattr(state, "instance_lock", None)
            if instance_lock is not None:
                # Kept while an import or any worker still runs; released after the last.
                _release_instance_lock(instance_lock, leftover_imports | _still_running(workers))


def shutdown_event() -> None:
    # The history hook is removed even when a shutdown step raised. The global
    # is read here, when shutdown runs.
    _teardown(app.state, before_lock_release=uninstall_scrobble_outbox)


def _release_lock_when_done(instance_lock: InstanceLock, futures: set[Future[Any]]) -> None:
    """Keep the lock while imports or workers outlive the shutdown
    bound; release it once the last of them ends."""
    if len(futures) == 1:
        operator_logger.warning(
            "The data folder's lock is kept until 1 task that is still running ends; "
            "a new start is refused until then."
        )
    else:
        operator_logger.warning(
            "The data folder's lock is kept until %d tasks that are still running end; "
            "a new start is refused until then.",
            len(futures),
        )
    remaining = len(futures)
    guard = threading.Lock()

    def one_done(_future: Future[None]) -> None:
        nonlocal remaining
        with guard:
            remaining -= 1
            last = remaining == 0
        if last:
            instance_lock.release()
            operator_logger.info("The data folder's lock is released.")

    for future in futures:
        future.add_done_callback(one_done)


@app.get("/")
def read_root() -> dict[str, str]:
    return {"message": "Healthy"}
