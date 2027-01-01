"""At one slot every kind of work advances, with playback starting and ending
in the middle.

One real work pool at a hard maximum of 1, adaptive on the budget tests' load
probe (it reads no other load), on an injected clock; the pool's ticks are the
test's, never a clock thread's. Every tool is a fake. The playback is a
prefetch through the encoder whose transcode runs until the test ends it: the
budget goes 1, 0, and back to 1 after two ticks. "Advances" means the work
reaches its end state within a bounded number of grants; every wait is bounded
and fails with a message, never hangs.
"""

import threading
import time
import zipfile
from collections.abc import Callable, Iterable, Iterator
from pathlib import Path
from types import SimpleNamespace
from typing import Any, TypedDict, Unpack, cast
from unittest.mock import MagicMock
from uuid import UUID

import pytest
from fastapi import HTTPException

from app.library import Library
from app.models.api_return_models import PatchTrackResponse
from app.models.track import Track
from app.models.track_meta_data import TrackMetaData
from app.routers import tracks as tracks_router
from app.routers.tracks import TagEditCounts
from app.services import (
    encoder_coordinator,
    ffmpeg_runner,
    file_watcher,
    import_archive,
    ingestion,
    metadata,
    settle_check,
    track_editor,
    transcoder,
    upload_zip,
)
from app.services.audio_identity import AudioIdentity, ExactAudioHash, ExactUnavailable
from app.services.duplicate_detection import DuplicateMatch
from app.services.ffmpeg_runner import NO_OPTIONS, ToolLane, ToolOptions
from app.services.file_watcher import FileWatcher
from app.services.fingerprinter import Fingerprinter
from app.services.identity_worker import AudioIdentityWorker, IdentityWorkerShared
from app.services.import_outcome import ImportOutcome, file_signature
from app.services.load_probe import LoadProbe
from app.services.settle_check import SETTLE_WINDOW_S, SettleCheck, make_settle_refresh
from app.services.track_edit import TrackPatchRequest
from app.services.track_locks import TrackLocks
from app.services.upload_commit import UploadCommitWorker
from app.services.upload_validation import UploadValidationWorker
from app.services.work_budget import base_budget, hard_maximum
from app.services.work_pool import (
    AGEING_S,
    TICK_S,
    WIDE_DECODE_SLOTS,
    MatcherToken,
    Slot,
    SourceLevel,
    UserTurns,
    WorkLevel,
    WorkPool,
)
from tests import identity_worker_fakes, tool_call_capture
from tests.conftest import LockOrderGuard
from tests.database_fixtures import OwnedTestDatabase
from tests.encoder_pool_fixtures import stop_every_encoder_pool  # noqa: F401  (autouse fixture)
from tests.identity_worker_fakes import FakeClock, FakeFingerprinter
from tests.identity_worker_fakes import FakeCompute as FakeHash
from tests.identity_worker_fakes import make_worker as make_identity_worker
from tests.identity_worker_fixtures import add_track as add_identity_track
from tests.identity_worker_fixtures import identity
from tests.rows import must
from tests.test_encoder_coordinator import ADMIN_OWNER, _make_coordinator
from tests.test_identity_worker_pool import _bulk_holding, _bulk_waiters, _match_only
from tests.test_tag_edit_slot import BUSY_BODY
from tests.test_upload_checkers_pooled import stage_bulk
from tests.test_upload_importers_pooled import LOSSY, NOT_CURRENT, commit_of
from tests.test_work_pool_budget import _Probe as NoOtherLoad
from tests.tool_call_capture import bound_to
from tests.upload_commit_fixtures import make_commit_worker
from tests.upload_publish_fixtures import make_publisher
from tests.upload_validation_fixtures import (
    BOOT,
    FINGERPRINTER,
    FakeCompute,
    FakeProbe,
    ProbeKwargs,
    detected,
    item_row,
    stage_item,
)
from tests.upload_validation_fixtures import make_worker as make_checker
from tests.upload_zip_fixtures import tiny_limits

WAIT_S = 10.0  # an upper bound only; every wait ends on a condition
GRANTS = 8  # the grants a case may make in all before its work must have advanced
ALL_GRANTS = 60  # the same bound for the case with every kind of work at once


# ── the rig ──────────────────────────────────────────────────────────────


_Worker = UploadValidationWorker | UploadCommitWorker | AudioIdentityWorker


class _PoolOptions(TypedDict, total=False):
    hard_maximum: int
    base_budget: int
    clock: Callable[[], float]
    stop_poll_s: float
    load_probe: LoadProbe | None
    adaptive: bool


class _RecordingPool(WorkPool):
    """The work pool; records every request on entry, with the asking thread."""

    matcher_token: "_WatchedToken"

    def __init__(self, events: list[tuple[str, ...]], **kwargs: Unpack[_PoolOptions]) -> None:
        super().__init__(**kwargs)
        self._events = events

    def acquire(
        self,
        level: WorkLevel | Callable[[], WorkLevel | None],
        *,
        source: str,
        should_stop: Callable[[], bool],
        slots: int = 1,
        timeout_s: float | None = None,
    ) -> Slot | None:
        self._events.append(("pool slot", threading.current_thread().name, source))
        return super().acquire(
            level, source=source, should_stop=should_stop, slots=slots, timeout_s=timeout_s
        )


class _TokenOptions(TypedDict, total=False):
    stop_poll_s: float


class _WatchedToken(MatcherToken):
    """The matcher token; counts the takers waiting for it now."""

    def __init__(self, **kwargs: Unpack[_TokenOptions]) -> None:
        super().__init__(**kwargs)
        self._count_lock = threading.Lock()
        self.waiting = 0

    def take(self, should_stop: Callable[[], bool]) -> bool:
        with self._count_lock:
            self.waiting += 1
        try:
            return super().take(should_stop)
        finally:
            with self._count_lock:
                self.waiting -= 1


class _UnpackSlots(threading.BoundedSemaphore):
    """The semaphore of the archive unpack slots; records every slot taken,
    with the taking thread."""

    def __init__(self, value: int, events: list[tuple[str, ...]]) -> None:
        super().__init__(value)
        self._events = events

    def acquire(self, blocking: bool = True, timeout: float | None = None) -> bool:
        taken = super().acquire(blocking, timeout)
        if taken:
            self._events.append(("unpack slot", threading.current_thread().name))
        return taken


class Playback:
    """A prefetch through the encoder, counted as playback while its transcode
    runs; the transcode runs from ``start()`` until ``end()``."""

    def __init__(self, rig: "OneCore", tmp_path: Path) -> None:
        self._rig = rig
        self._began = threading.Event()
        self._end = threading.Event()
        self._thread: threading.Thread | None = None
        self.seen: list[tuple] = []  # (playback, budget, held) inside each transcode

        @bound_to(transcoder.transcode_to_aac_m4a)
        def transcode(
            source: Path, dest: Path, bitrate_kbps: int, options: ToolOptions = NO_OPTIONS
        ) -> bool:
            self.seen.append((rig.pool.playback, rig.pool.budget, options.held))
            self._began.set()
            self._end.wait(WAIT_S)
            Path(dest).parent.mkdir(parents=True, exist_ok=True)
            Path(dest).write_bytes(b"ENCODED" * 10)
            return True

        tmp_path.mkdir(parents=True, exist_ok=True)
        self.coordinator = _make_coordinator(tmp_path, transcode_fn=transcode)
        self.coordinator.pool = rig.pool
        self.coordinator.owner_lookup = lambda uuid_id: ADMIN_OWNER
        # A prefetch starts no probe; a warm-up does.
        known = encoder_coordinator.SourceAudio(None, 1000)
        self.coordinator.stored_audio_lookup = lambda uuid_id: (
            known if uuid_id.startswith("prefetch-") else None
        )

    @property
    def started(self) -> bool:
        return self._thread is not None

    def start(self) -> None:
        """Begin the transcode and return once it runs. May be called from a
        worker's fake tool: it asserts nothing (the test reads ``seen``)."""
        self._began.clear()
        self._end.clear()
        self._thread = threading.Thread(
            target=self.coordinator._prefetch_one,
            args=(f"prefetch-{len(self.seen)}", "320"),
            name="playback",
            daemon=True,
        )
        self._thread.start()
        self._began.wait(WAIT_S)

    def end(self) -> None:
        """End the transcode; the budget rises back to 1 only after two ticks."""
        pool = self._rig.pool
        self._end.set()
        must(self._thread).join(WAIT_S)
        assert not must(self._thread).is_alive(), "the playback transcode did not end"
        assert (pool.playback, pool.budget) == (0, 0), "a rise of the budget waits for two ticks"
        self._rig.tick()
        assert pool.budget == 0, "one tick does not raise the budget"
        self._rig.tick()
        assert pool.budget == 1, "the budget is back to 1 after two ticks"

    def close(self) -> None:
        self._end.set()
        if self._thread is not None:
            self._thread.join(WAIT_S)
        self.coordinator.drain()


class OneCore:
    """One server's background work at a hard maximum of 1, built the way
    start-up builds it: one pool, one ``upload_sources`` dict shared by the
    checkers and the importers, ``max(2, hard maximum)`` checkers and
    importers, one identity worker per slot, one import stop flag, and the
    import-folder watcher with its ingest. Each case asks for the workers it
    needs; the tool rule is on and the startup lane closed, as in a serving
    server."""

    def __init__(
        self, db: OwnedTestDatabase, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        self.db = db
        self.tmp_path = tmp_path
        self.monkeypatch = monkeypatch
        self.music = tmp_path / "music"
        self.uploads_root = self.music / ".uploads"
        self.uploads_root.mkdir(parents=True)
        self.events: list[tuple[str, ...]] = []  # pool requests and unpack slots, in order
        self.clock = FakeClock(1000.0)
        hard_max = hard_maximum(None, affinity=lambda: {0}, cpu_count=lambda: 1)
        self.pool = _RecordingPool(
            self.events,
            hard_maximum=hard_max,
            base_budget=base_budget(None, hard_max),
            clock=self.clock,
            stop_poll_s=0.01,
            load_probe=NoOtherLoad(),
            adaptive=True,
        )
        self.pool.matcher_token = _WatchedToken(stop_poll_s=0.01)
        self.import_stop = threading.Event()
        self.upload_sources: dict[str, SourceLevel] = {}
        self.workers: list[_Worker] = []
        self.watchers: list[FileWatcher] = []
        self.playback = Playback(self, tmp_path / "encoder")
        ffmpeg_runner.require_held(True)
        ffmpeg_runner.close_startup_lane()

    # -- the workers -------------------------------------------------------------------

    def checkers(
        self,
        *,
        probe: Callable[..., dict] | None,
        compute: Callable[..., AudioIdentity] | None,
        fingerprinter: Fingerprinter | None = None,
    ) -> list[UploadValidationWorker]:
        """The upload checkers on the ``upload_check`` source, not started."""
        db, turns, built = self.db, UserTurns(), []
        level = SourceLevel(
            "upload_check",
            lambda: WorkLevel(v) if (v := db.check_queue_level(boot_id=BOOT)) else None,
            pool=self.pool,
            wake=lambda: [w.wake() for w in built],
        )
        self.upload_sources["upload_check"] = level
        self.pool.register_source_level(level)
        built.extend(
            make_checker(
                db,
                self.uploads_root,
                probe=probe,
                compute=compute,
                fingerprinter=fingerprinter,
                pool=self.pool,
                instance=instance,
                sources=self.upload_sources,
                turns=turns,
                idle_poll_s=60,
            )
            for instance in range(max(2, self.pool.hard_maximum))
        )
        self.workers.extend(built)
        return built

    def importers(
        self,
        *,
        probe: Callable[..., dict] | None = None,
        exact: Callable[..., ExactAudioHash | ExactUnavailable] | None = None,
    ) -> list[UploadCommitWorker]:
        """The upload importers on the ``upload_import`` source, publishing, not started."""
        db, turns, built = self.db, UserTurns(), []

        def import_query() -> WorkLevel | None:
            # The highest of the queue's level and the levels the importers hold.
            held = [db.import_queue_level(boot_id=BOOT)] + [w.held_work_level() for w in built]
            return next((lv for lv in (WorkLevel.INTERACTIVE, WorkLevel.BULK) if lv in held), None)

        level = SourceLevel(
            "upload_import", import_query, pool=self.pool, wake=lambda: [w.wake() for w in built]
        )
        self.upload_sources["upload_import"] = level
        self.pool.register_source_level(level)
        built.extend(
            make_commit_worker(
                db,
                self.music,
                probe=probe,
                exact=exact,
                pool=self.pool,
                instance=instance,
                sources=self.upload_sources,
                turns=turns,
                idle_poll_s=60,
                after_prepared=make_publisher(db, self.music),
            )
            for instance in range(max(2, self.pool.hard_maximum))
        )
        self.workers.extend(built)
        return built

    def identity_workers(
        self,
        *,
        compute: Callable[..., ExactAudioHash | ExactUnavailable] | None = None,
        fingerprinter: Fingerprinter | None = None,
    ) -> list[AudioIdentityWorker]:
        """One identity worker per slot, on one shared state object, not started."""
        shared = IdentityWorkerShared()
        built = [
            make_identity_worker(
                self.db,
                compute=compute,
                shared=shared,
                instance=instance,
                pool=self.pool,
                idle_poll_s=60,
                fingerprinter=fingerprinter,
            )
            for instance in range(self.pool.hard_maximum)
        ]
        self.workers.extend(built)
        return built

    def watcher(self, organize: Callable[[Path], ImportOutcome]) -> tuple[FileWatcher, Path]:
        """The import-folder watcher and its ingest on the pool, with ``organize``
        for the organizer; the folder it watches."""
        monkeypatch = self.monkeypatch
        monkeypatch.setattr(
            upload_zip,
            "unpack_slots",
            upload_zip.UnpackSlots(_UnpackSlots(upload_zip.CONCURRENT_UNPACKS, self.events)),
        )
        monkeypatch.setattr(import_archive, "_SLOT_POLL_S", 0.01)
        monkeypatch.setattr(ingestion, "does_music_pass_quick_check", lambda path: True)
        monkeypatch.setattr(
            file_watcher, "wait_until_ready", lambda path, **k: file_watcher.file_signature(path)
        )
        folder = self.tmp_path / "import"
        folder.mkdir(parents=True, exist_ok=True)
        ingestor = ingestion.Ingestor(
            ingestion.IngestorContext(
                workspace_dir=self.tmp_path / "workspace",
                organize_function=organize,
                should_stop=self.import_stop.is_set,
                archives=import_archive.ArchiveUnpacker(
                    owner_id=None, ledger=None, limits=tiny_limits
                ),
                pool=self.pool,
            )
        )
        watcher = FileWatcher(
            folder,
            lambda path: ingestor.ingest(path, imported_dir=folder / ".imported"),
            stop_event=self.import_stop,
            pool=self.pool,
            threads=max(8, self.pool.hard_maximum),
            quiet_window_s=0.0,
            poll_s=0.0,
        )
        self.watchers.append(watcher)
        return watcher, folder

    # -- driving and reading -----------------------------------------------------------

    def tick(self) -> None:
        """One tick of the pool's clock."""
        self.clock.advance(TICK_S)
        self.pool.tick()

    def waiting(self, level: WorkLevel, source: str) -> int:
        return self.pool.snapshot().waiting.get((level, source), 0)

    def until(self, condition: Callable[[], object], what: str, *, grants: int = GRANTS) -> None:
        """Wait until ``condition()`` holds; fail, naming ``what``, once more
        than ``grants`` grants were made or ``WAIT_S`` passed first."""
        gap = threading.Event()
        deadline = time.monotonic() + WAIT_S
        while True:
            # The count judged is taken before the condition is seen false, so a
            # grant made after the event cannot count against the bound.
            made = self.pool._grants
            if condition():
                return
            assert made <= grants, f"{what}: not reached within {grants} grants ({made} made)"
            assert time.monotonic() < deadline, (
                f"{what}: not reached within {WAIT_S} s ({made} grants made)"
            )
            gap.wait(0.005)

    def events_of(self, thread_name: str) -> list[tuple]:
        return [event[:1] + event[2:] for event in self.events if event[1] == thread_name]

    def close(self) -> None:
        for worker in self.workers:
            worker.request_stop()
        self.import_stop.set()
        self.pool.close()
        self.playback.close()
        for worker in self.workers:
            worker.join(WAIT_S)
        for watcher in self.watchers:
            watcher.executor.shutdown(wait=True)
        alive = [type(w).__name__ for w in self.workers if w.is_alive()]
        assert alive == [], f"workers still running after the stop: {alive}"


@pytest.fixture
def one_core(
    db: OwnedTestDatabase, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> Iterator[OneCore]:
    rig = OneCore(db, tmp_path, monkeypatch)
    yield rig
    rig.close()


def start(workers: Iterable[_Worker]) -> None:
    for worker in workers:
        worker.start()


# ── the fake tools of these cases ────────────────────────────────────────


class ByPathProbe(FakeProbe):
    """``probe_upload`` stand-in answering per file; ``mids[path]`` runs once
    inside that file's probe."""

    def __init__(self, results: dict[Path, dict], default: dict | BaseException | None) -> None:
        super().__init__(default)
        self.results = results
        self.mids: dict[Path, Callable[[], object]] = {}

    def __call__(self, path: Path, **kwargs: Unpack[ProbeKwargs]) -> dict:
        mid = self.mids.pop(Path(path), None)
        if mid is not None:
            mid()
        result = super().__call__(path, **kwargs)
        return self.results.get(Path(path), result)


class SeeRunning(FakeCompute):
    """``compute_identity`` stand-in recording the slots the pool held during each file's decode."""

    def __init__(self, pool: WorkPool) -> None:
        super().__init__()
        self._pool = pool
        self.running: dict[Path, int] = {}

    def __call__(self, path: Path, codec_hint: str | None, **kwargs: object) -> AudioIdentity:
        self.running[Path(path)] = self._pool.running
        return super().__call__(path, codec_hint, **kwargs)


class TagEdit:
    """``PATCH /tracks/{uuid}`` with a file write, called as the route on the
    rig's pool, for one track of the rig's database. The tag write is a fake
    that records the slot it was handed, that slot's grant number and the
    budget, and writes the new file."""

    def __init__(self, rig: OneCore, monkeypatch: pytest.MonkeyPatch) -> None:
        self._rig = rig
        root = rig.music / "owner"
        self.library = Library(rig.db, rig.db.owner_id, root=root)
        source = root / "Art" / "song.m4a"
        source.parent.mkdir(parents=True)
        source.write_bytes(b"m4a audio")
        track = Track(
            file_path=source,
            metadata=TrackMetaData(
                codec="aac",
                duration=0.3,
                bitrate_kbps=128.0,
                sample_rate_hz=44100,
                channels=2,
                title="Old",
                artist="Art",
            ),
        )
        assert rig.db.add_track(track)
        self.uuid_id = track.uuid_id
        self.writes: list[tuple] = []  # (held, its grant number, budget)
        self._state = SimpleNamespace(
            track_editor=track_editor.TrackEditor(rig.music, rig.tmp_path / "edit-staging"),
            track_locks=TrackLocks(),
            tag_edit_counts=TagEditCounts(),
            work_pool=rig.pool,
            import_stop=rig.import_stop,
        )

        @bound_to(metadata.write_metadata_tags)
        def write(
            source: Path,
            dest: Path,
            tags: dict[str, str | None],
            *,
            options: ToolOptions = NO_OPTIONS,
            **kwargs: object,
        ) -> None:
            pool = rig.pool
            self.writes.append(
                (options.held, pool._granted_at[WorkLevel.INTERACTIVE].get("tag_edit"), pool.budget)
            )
            Path(dest).write_bytes(Path(source).read_bytes() + b" tagged")

        monkeypatch.setattr(track_editor, "write_metadata_tags", write)

    def track(self) -> Track:
        return must(self._rig.db.get_track_by_uuid(self.uuid_id))

    def send(self, title: str) -> PatchTrackResponse | HTTPException:
        """One edit of the title: the route's answer, or the HTTPException it raised."""
        request = TrackPatchRequest(
            base_revision=self.track().revision, write_mode="db_and_master", title=title
        )
        try:
            return tracks_router.patch_track(
                UUID(self.uuid_id),
                SimpleNamespace(app=SimpleNamespace(state=self._state)),
                library=self.library,
                request=request,
            )
        except HTTPException as e:
            return e

    def in_thread(self, title: str) -> dict:
        """``send`` on its own thread; its answer lands under ``"answer"``."""
        answer: dict = {}
        threading.Thread(
            target=lambda: answer.__setitem__("answer", self.send(title)),
            name="tag-edit",
            daemon=True,
        ).start()
        return answer


def convert(rig: OneCore, ran: list[tuple], gate: threading.Event | None = None) -> None:
    """One conversion call through the encoder's ``submit_conversion``: it
    records its slot and the budget, then runs until ``gate`` is set."""

    def conversion(slot: Slot) -> None:
        ran.append((slot.level, slot.source, slot.count, rig.pool.budget))
        if gate is not None:
            gate.wait(WAIT_S)

    rig.playback.coordinator.submit_conversion(conversion)


def edited(answer: dict) -> bool:
    """The edit answered, with the file written."""
    return getattr(answer.get("answer"), "master_written", None) is True


def tag_edit_slot(held: object) -> bool:
    return isinstance(held, Slot) and (held.level, held.source, held.count) == (
        WorkLevel.INTERACTIVE,
        "tag_edit",
        1,
    )


_REREAD = TrackMetaData(
    codec="flac", duration=2.0, bitrate_kbps=1000.0, sample_rate_hz=48000, channels=2
)


class Settle:
    """The settle check of one library file, with its real refresh on the rig's
    pool and the import stop flag. The probe is a fake that records what it ran
    under: (the probe's held, that slot released, the budget, the track lock taken)."""

    def __init__(self, rig: OneCore, monkeypatch: pytest.MonkeyPatch) -> None:
        self._rig = rig
        self.path = rig.music / "owner" / "Settle" / "settle.flac"
        self.path.parent.mkdir(parents=True)
        self.path.write_bytes(b"flac audio")
        track = Track(
            file_path=self.path,
            metadata=TrackMetaData(
                codec="flac",
                duration=1.0,
                bitrate_kbps=900.0,
                sample_rate_hz=44100,
                channels=2,
                title="Settle",
                artist="Art",
            ),
        )
        assert rig.db.add_track(track)
        self.uuid_id = track.uuid_id
        self.locks = TrackLocks()
        self.probes: list[tuple] = []
        self.check = SettleCheck(
            refresh=make_settle_refresh(
                database=rig.db,
                track_locks=self.locks,
                cache=MagicMock(),
                default_cache=MagicMock(),
                encoder_coordinator=MagicMock(),
                pool=rig.pool,
                should_stop=rig.import_stop.is_set,
            ),
            clock=FakeClock(0.0),
            stop_event=rig.import_stop,
        )

        def probe(file_path: Path, timeout: float | None = None) -> TrackMetaData:
            with metadata.probe_registration() as options:
                held = options.held
                self.probes.append(
                    (held, getattr(held, "released", None), rig.pool.budget, self.locked())
                )
            return _REREAD

        monkeypatch.setattr(settle_check, "get_track_metadata", probe)

    def locked(self) -> bool:
        return self.locks.lock_for(self.uuid_id).locked()

    def changed(self) -> None:
        """The file grows after the import read it, and its settle window passes."""
        self.check.schedule(
            self.uuid_id, self._rig.db.owner_id, self.path, file_signature(self.path)
        )
        with open(self.path, "ab") as f:
            f.write(b" and more")
        self.check.clock.advance(SETTLE_WINDOW_S)

    def in_thread(self) -> threading.Thread:
        """One look at the due entries, on the check's own thread name."""
        thread = threading.Thread(target=self.check.run_due, name="settle-check", daemon=True)
        thread.start()
        return thread

    def refreshed(self) -> bool:
        """The re-read audio properties are written to the track."""
        meta = must(self._rig.db.get_track_by_uuid(self.uuid_id)).metadata
        return (meta.sample_rate_hz, meta.bitrate_kbps) == (48000, 1000.0)


def settle_slot(held: object) -> bool:
    return isinstance(held, Slot) and (held.level, held.source, held.count) == (
        WorkLevel.BULK,
        "settle_check",
        1,
    )


class HeldSeen:
    """What every fake tool of a case was handed, read at the call through the
    one funnel the fakes share (the options' fields): each call's ``held``, and
    the calls the tool rule (switched on, the start-up lane closed) refuses."""

    def __init__(self, monkeypatch: pytest.MonkeyPatch) -> None:
        self.held: list = []
        self.refused: list[ToolOptions] = []
        real = tool_call_capture.option_fields

        def fields(options: ToolOptions) -> dict[str, Any]:
            self.saw(options)
            return real(options)

        monkeypatch.setattr(tool_call_capture, "option_fields", fields)
        monkeypatch.setattr(identity_worker_fakes, "option_fields", fields)

    def saw(self, options: ToolOptions) -> None:
        self.held.append(options.held)
        try:
            ffmpeg_runner._check_held(options)
        except ffmpeg_runner.ToolNotHeld:
            self.refused.append(options)


# ── the cases ────────────────────────────────────────────────────────────


def test_an_interactive_check_and_a_lone_bulk_flac_check_both_finish_around_playback(
    db: OwnedTestDatabase, one_core: OneCore
) -> None:
    rig = one_core
    assert (rig.pool.hard_maximum, rig.pool.budget) == (1, 1)
    bulk = stage_bulk(db, rig.uploads_root, content=b"fast-upload-flac")
    probe = ByPathProbe({}, detected("flac"))
    compute = SeeRunning(rig.pool)
    # The playback begins while the bulk check probes, before its wide decode.
    probe.mids[bulk["source"]] = rig.playback.start
    checkers = rig.checkers(probe=probe, compute=compute)
    rig.upload_sources["upload_check"].refresh()
    start(checkers)

    rig.until(
        lambda: rig.playback.seen and rig.waiting(WorkLevel.BULK, "upload_check") == 2,
        "the bulk check waiting for its wide decode at budget 0",
    )
    assert rig.playback.seen == [(1, 0, ToolLane.PLAYBACK)]
    assert rig.pool.running == 0  # the wide decode waits holding no slot

    reviewed = stage_item(db, rig.uploads_root, content=b"reviewed-mp3")
    probe.results[reviewed["source"]] = detected("mp3", mime="audio/mpeg", container="mp3")
    rig.upload_sources["upload_check"].refresh()
    rig.until(
        lambda: item_row(db, reviewed)["state"] == "review_ready",
        "the interactive check at budget 0",
    )
    assert item_row(db, bulk)["state"] == "validating"
    assert compute.running == {reviewed["source"]: 1}

    rig.playback.end()
    rig.until(
        lambda: item_row(db, bulk)["state"] == "committing",
        "the bulk FLAC check after the playback",
    )
    assert compute.running[bulk["source"]] == WIDE_DECODE_SLOTS  # granted alone
    rig.until(lambda: rig.pool.running == 0, "every slot given back")


def test_a_server_made_and_a_confirmed_import_both_finish_the_confirmed_one_first_around_playback(
    db: OwnedTestDatabase, one_core: OneCore
) -> None:
    rig = one_core
    server_made = commit_of(
        db, rig.music, bulk=True, content=b"server-made-flac", identity=NOT_CURRENT
    )
    real_claim: Callable[..., dict | None] = db.claim_upload_commit

    def claim(**kwargs: object) -> dict | None:
        claimed = real_claim(**kwargs)
        if claimed is not None and not rig.playback.started:
            rig.playback.start()  # the playback begins once the server-made import is claimed
        return claimed

    db.claim_upload_commit = claim
    importers = rig.importers()
    rig.upload_sources["upload_import"].refresh()
    start(importers)

    rig.until(
        lambda: (
            rig.playback.seen
            and rig.waiting(WorkLevel.BULK, "upload_import") >= 1
            and rig.pool.running == 0
        ),
        "the server-made import waiting for its wide decode at budget 0",
    )
    assert rig.playback.seen == [(1, 0, ToolLane.PLAYBACK)]

    confirmed = commit_of(db, rig.music, content=b"confirmed-mp3", meta=LOSSY)
    rig.upload_sources["upload_import"].refresh()
    rig.until(
        lambda: item_row(db, confirmed)["state"] == "imported", "the confirmed import at budget 0"
    )
    assert item_row(db, server_made)["state"] == "committing"

    rig.playback.end()
    rig.until(
        lambda: item_row(db, server_made)["state"] == "imported",
        "the server-made import after the playback",
    )
    rig.until(lambda: rig.pool.running == 0, "every slot given back")


def test_an_import_folder_file_and_an_archive_both_finish_around_playback(
    one_core: OneCore,
) -> None:
    rig = one_core
    organized: list[tuple[str, int]] = []
    in_song, song_go = threading.Event(), threading.Event()

    def organize(path: Path) -> ImportOutcome:
        organized.append((Path(path).name, rig.pool.running))
        if Path(path).name == "song.mp3":
            in_song.set()
            song_go.wait(WAIT_S)
        return ImportOutcome.IMPORTED

    watcher, folder = rig.watcher(organize)
    song = folder / "song.mp3"
    song.write_bytes(b"loose file")
    archive = folder / "album.zip"
    with zipfile.ZipFile(archive, "w") as z:
        for member in ("a.mp3", "b.mp3"):
            z.writestr(member, f"audio of {member}")
    results: dict[str, bool] = {}

    def run(name: str, path: Path) -> threading.Thread:
        thread = threading.Thread(
            target=lambda: results.__setitem__(name, watcher.process_file_after_stable(path)),
            name=name,
            daemon=True,
        )
        thread.start()
        return thread

    threads = [run("loose-file", song)]
    assert in_song.wait(WAIT_S), "the loose file never reached its import"
    rig.playback.start()
    assert rig.playback.seen == [(1, 0, ToolLane.PLAYBACK)]
    threads.append(run("archive", archive))
    rig.until(
        lambda: rig.waiting(WorkLevel.BULK, "import_folder") == 1,
        "the archive asking for its pool slot",
    )
    # Its unpack slot first, holding no pool slot; then its one pool slot.
    assert rig.events_of("archive") == [("unpack slot",), ("pool slot", "import_folder")]

    song_go.set()
    rig.until(lambda: results.get("loose-file") is True, "the loose file")
    assert rig.waiting(WorkLevel.BULK, "import_folder") == 1  # budget 0: the archive still waits
    assert rig.pool.running == 0

    rig.playback.end()
    rig.until(lambda: results.get("archive") is True, "the archive after the playback")
    for thread in threads:
        thread.join(WAIT_S)
    assert sorted(organized) == [("a.mp3", 1), ("b.mp3", 1), ("song.mp3", 1)]
    assert not archive.exists()
    assert rig.pool.running == 0
    assert rig.pool.snapshot().finished["import_folder"] == 2


def test_a_checker_waiting_for_the_token_on_the_only_slot_and_a_match_step_both_finish(
    db: OwnedTestDatabase, tmp_path: Path, one_core: OneCore
) -> None:
    rig = one_core
    token = rig.pool.matcher_token
    assert token.try_take()  # an earlier lookup holds the token
    reviewed = stage_item(db, rig.uploads_root, content=b"reviewed-mp3")
    checkers = rig.checkers(
        probe=FakeProbe(LOSSY), compute=FakeCompute(), fingerprinter=FINGERPRINTER
    )
    rig.upload_sources["upload_check"].refresh()
    start(checkers)
    rig.until(
        lambda: token.waiting == 1 and rig.pool.running == 1,
        "the checker holding the only slot and waiting for the token",
    )

    match_id = _match_only(db, tmp_path)
    start(rig.identity_workers())
    rig.until(
        lambda: rig.waiting(WorkLevel.MAINTENANCE, "identity") == 1,
        "the match step asking for a slot",
    )
    assert rig.pool.running == 1  # the match step waits holding nothing

    rig.playback.start()
    assert rig.playback.seen == [(1, 0, ToolLane.PLAYBACK)]
    token.release()  # the earlier lookup ends
    rig.until(lambda: item_row(db, reviewed)["state"] == "review_ready", "the checker")
    assert (
        must(identity(db, match_id))["match_state"] == "pending"
    )  # budget 0: the match step still waits

    rig.playback.end()
    rig.until(
        lambda: must(identity(db, match_id))["match_state"] == "current",
        "the match step after the playback",
    )
    rig.until(
        lambda: rig.pool.running == 0 and not token.held, "every slot and the token given back"
    )


def test_a_conversion_and_a_tag_edit_with_a_file_write_both_finish_around_playback(
    one_core: OneCore, monkeypatch: pytest.MonkeyPatch
) -> None:
    rig = one_core
    edit = TagEdit(rig, monkeypatch)
    ran: list[tuple] = []
    finish = threading.Event()
    convert(rig, ran, finish)
    rig.until(lambda: len(ran) == 1, "the conversion")
    rig.playback.start()
    assert rig.playback.seen == [(1, 0, ToolLane.PLAYBACK)]

    answer = edit.in_thread("New")
    rig.until(
        lambda: rig.waiting(WorkLevel.INTERACTIVE, "tag_edit") == 1,
        "the tag edit waiting behind the running conversion",
    )
    assert edit.writes == []
    finish.set()
    rig.until(lambda: edited(answer), "the tag edit at budget 0")
    rig.playback.end()

    assert ran == [(WorkLevel.INTERACTIVE, "conversion", 1, 1)]
    [(held, _, budget)] = edit.writes
    assert tag_edit_slot(held) and held.released and budget == 0
    assert rig.events_of("tag-edit") == [("pool slot", "tag_edit")]
    after = edit.track()
    assert (after.metadata.title, after.revision) == ("New", 2)
    assert Path(after.file_path).read_bytes() == b"m4a audio tagged"
    rig.until(lambda: rig.pool.running == 0, "every slot given back")
    assert rig.pool.snapshot().finished["conversion"] == 1


def test_behind_twenty_queued_conversions_a_tag_edit_is_granted_after_at_most_one(
    one_core: OneCore, monkeypatch: pytest.MonkeyPatch
) -> None:
    rig = one_core
    edit = TagEdit(rig, monkeypatch)
    ran: list[tuple] = []
    first = threading.Event()
    queued = 20
    convert(rig, ran, first)
    for _ in range(queued):
        convert(rig, ran)
    rig.until(
        lambda: len(ran) == 1 and rig.waiting(WorkLevel.INTERACTIVE, "conversion") == queued,
        "one conversion running and twenty queued",
    )
    rig.playback.start()
    assert rig.playback.seen == [(1, 0, ToolLane.PLAYBACK)]

    asked_at = rig.pool._grants
    answer = edit.in_thread("New")
    rig.until(
        lambda: rig.waiting(WorkLevel.INTERACTIVE, "tag_edit") == 1,
        "the tag edit asking for its slot",
    )
    assert rig.pool._grants == asked_at
    every_grant = asked_at + queued + 1  # the running conversion, the queued ones and the tag edit
    first.set()
    # The ordering bound is measured on the pool's record of the tag edit's
    # grant: the answer comes only after the route gave its slot back, and the
    # queued conversions go on being granted from then on.
    rig.until(
        lambda: rig.pool._granted_at[WorkLevel.INTERACTIVE].get("tag_edit") is not None,
        "the tag edit behind the conversions",
        grants=asked_at + 2,
    )
    # Not an ordering bound: every grant this case makes.
    rig.until(lambda: edited(answer), "the tag edit's answer", grants=every_grant)
    [(held, granted_at, _)] = edit.writes
    assert tag_edit_slot(held)
    between = granted_at - asked_at - 1
    assert between <= 1, f"{between} grants between the tag edit's request and its grant"

    rig.playback.end()
    rig.until(lambda: len(ran) == 21 and rig.pool.running == 0, "every conversion", grants=22)
    assert {entry[:3] for entry in ran} == {(WorkLevel.INTERACTIVE, "conversion", 1)}
    assert rig.pool.snapshot().finished["conversion"] == 21
    assert edit.track().metadata.title == "New"


def test_a_tag_edit_without_its_slot_in_time_answers_busy_and_changes_nothing_then_succeeds(
    one_core: OneCore, monkeypatch: pytest.MonkeyPatch
) -> None:
    rig = one_core
    edit = TagEdit(rig, monkeypatch)
    before = edit.track()
    ran: list[tuple] = []
    finish = threading.Event()
    convert(rig, ran, finish)
    rig.until(lambda: len(ran) == 1, "the conversion")
    rig.playback.start()
    assert rig.playback.seen == [(1, 0, ToolLane.PLAYBACK)]

    answer = edit.in_thread("New")
    rig.until(
        lambda: rig.waiting(WorkLevel.INTERACTIVE, "tag_edit") == 1,
        "the tag edit asking for its slot",
    )
    rig.clock.advance(tracks_router.TAG_EDIT_WAIT_S)
    rig.until(lambda: "answer" in answer, "the tag edit's answer after its wait")
    busy = answer["answer"]
    assert isinstance(busy, HTTPException), busy
    assert (busy.status_code, busy.headers, busy.detail) == (
        503,
        {"Retry-After": "5"},
        BUSY_BODY["detail"],
    )
    assert edit.writes == []
    after = edit.track()
    assert (after.metadata.title, after.revision, after.file_path) == (
        "Old",
        before.revision,
        before.file_path,
    )
    assert Path(before.file_path).read_bytes() == b"m4a audio"
    assert rig.waiting(WorkLevel.INTERACTIVE, "tag_edit") == 0

    finish.set()
    rig.until(lambda: rig.pool.running == 0, "the conversion giving its slot back")
    rig.playback.end()
    again = edit.send("New")
    assert getattr(again, "master_written", None) is True, again
    [(held, _, _)] = edit.writes
    assert tag_edit_slot(held) and held.released
    assert edit.track().metadata.title == "New"
    assert rig.pool.running == 0


def test_library_warm_up_advances_at_maintenance_and_never_keeps_an_interactive_request_waiting(
    one_core: OneCore, monkeypatch: pytest.MonkeyPatch
) -> None:
    rig = one_core
    coordinator = rig.playback.coordinator
    playback_transcode = coordinator.transcode_fn
    warmed: list[tuple] = []  # (level, source, count, low priority) of each warm-up's encode
    probed: list = []
    warm_go = threading.Event()

    @bound_to(transcoder.transcode_to_aac_m4a)
    def transcode(
        source: Path, dest: Path, bitrate_kbps: int, options: ToolOptions = NO_OPTIONS
    ) -> bool:
        if options.held is ToolLane.PLAYBACK:
            return playback_transcode(source, dest, bitrate_kbps, options=options)
        held = cast("Slot", options.held)
        warmed.append((held.level, held.source, held.count, options.at_low_priority))
        warm_go.wait(WAIT_S)
        Path(dest).parent.mkdir(parents=True, exist_ok=True)
        Path(dest).write_bytes(b"WARMED" * 10)
        return True

    @bound_to(metadata.get_audio_bitrate_kbps)
    def bitrate(
        path: Path, timeout: float | None = None, *, options: ToolOptions = NO_OPTIONS
    ) -> int:
        probed.append(options.held)
        return 1000

    coordinator.transcode_fn = transcode
    monkeypatch.setattr(encoder_coordinator, "get_audio_bitrate_kbps", bitrate)
    edit = TagEdit(rig, monkeypatch)
    for uuid_id in ("w1", "w2", "w3", "w4"):
        coordinator.warm_imported(uuid_id, ADMIN_OWNER)
    rig.until(
        lambda: len(warmed) == 1 and rig.waiting(WorkLevel.MAINTENANCE, "warmup") == 3,
        "one warm-up running and three waiting",
    )

    # An interactive job beside the warm-up, and a tag edit waiting behind it.
    ran: list[tuple] = []
    finish = threading.Event()
    convert(rig, ran, finish)
    rig.until(lambda: len(ran) == 1, "the conversion beside the warm-up")
    answer = edit.in_thread("New")
    rig.until(
        lambda: rig.waiting(WorkLevel.INTERACTIVE, "tag_edit") == 1,
        "the tag edit asking for its slot",
    )
    warm_ups_at_request = len(warmed)

    warm_go.set()
    rig.until(lambda: rig.pool.running == 1, "the running warm-up ending")
    assert rig.waiting(WorkLevel.MAINTENANCE, "warmup") == 3, (
        "a warm-up took the slot an interactive request waits for"
    )
    assert "answer" not in answer

    rig.playback.start()
    assert rig.playback.seen == [(1, 0, ToolLane.PLAYBACK)]
    finish.set()
    rig.until(lambda: edited(answer), "the tag edit after the conversion")
    waited_behind = len(warmed) - warm_ups_at_request
    assert waited_behind <= 1, f"the tag edit waited behind {waited_behind} warm-up tasks"
    assert rig.waiting(WorkLevel.MAINTENANCE, "warmup") == 3  # budget 0: the warm-ups wait

    rig.playback.end()
    rig.until(
        lambda: len(warmed) == 4 and rig.pool.running == 0, "every warm-up after the playback"
    )
    assert warmed == [(WorkLevel.MAINTENANCE, "warmup", 1, True)] * 4
    assert len(probed) == 4
    assert all(isinstance(held, Slot) and held.level is WorkLevel.MAINTENANCE for held in probed)
    assert rig.pool.snapshot().finished["warmup"] == 4
    assert [held for held, _, _ in edit.writes if not tag_edit_slot(held)] == []


def test_under_endless_bulk_work_a_hash_a_fingerprint_and_a_match_each_come_through_the_ageing_turn(
    db: OwnedTestDatabase, tmp_path: Path, one_core: OneCore, monkeypatch: pytest.MonkeyPatch
) -> None:
    rig = one_core
    pool = rig.pool
    file = tmp_path / "identity" / "a.mp3"
    file.parent.mkdir()
    file.write_bytes(b"identity audio")
    uuid_id = add_identity_track(db, file, codec="mp3", identity={"fp_state": "pending"})
    bulk = _bulk_waiters(pool, 1)  # bulk requests without a thread each, granted by the pool
    pool.evaluate()
    assert len(_bulk_holding(bulk)) == 1

    steps: list[tuple] = []  # (step, slots running, bulk jobs holding a slot) inside each step
    in_step, step_go = threading.Event(), threading.Event()

    def holding(step: str) -> Callable[[], None]:
        def mid() -> None:
            steps.append((step, pool.running, len(_bulk_holding(bulk))))
            in_step.set()
            step_go.wait(WAIT_S)

        return mid

    compute, prints = FakeHash(), FakeFingerprinter()
    compute.mid, prints.mid = holding("hash"), holding("fingerprint")
    real_find: Callable[..., tuple[DuplicateMatch, ...]] = db.find_duplicates_for_track

    def find(*args: object, **kwargs: object) -> tuple[DuplicateMatch, ...]:
        holding("match")()
        return real_find(*args, **kwargs)

    monkeypatch.setattr(db, "find_duplicates_for_track", find)
    order: list[str] = []

    def next_grant() -> str:
        """End the bulk job holding the slot, with the next bulk request already
        waiting, so bulk work never leaves a gap; the level granted next."""
        bulk.extend(_bulk_waiters(pool, 1))
        must(_bulk_holding(bulk)[0].slot).release(finished=True)
        level = "B" if _bulk_holding(bulk) else "M"
        order.append(level)
        return level

    def run_step(step: str) -> None:
        assert in_step.wait(WAIT_S), f"the {step} did not start after its grant"
        in_step.clear()
        step_go.set()
        rig.until(
            lambda: len(_bulk_holding(bulk)) == 1,
            f"bulk work taking the slot back after the {step}",
            grants=60,
        )
        order.append("B")
        step_go.clear()

    start(rig.identity_workers(compute=compute, fingerprinter=prints))
    rig.until(
        lambda: rig.waiting(WorkLevel.MAINTENANCE, "identity") == 1, "the hash asking for its slot"
    )
    for _ in range(4):
        next_grant()
    rig.clock.advance(AGEING_S - 1)
    for _ in range(4):
        next_grant()
    assert steps == [], "maintenance was granted before it had waited AGEING_S"
    rig.clock.advance(1)
    for step in ("hash", "fingerprint", "match"):
        for _ in range(4):  # bounded: the ageing turn is due within four background grants
            if next_grant() == "M":
                break
        assert order[-1] == "M", f"the {step} was not granted within four bulk grants: {order}"
        run_step(step)
        if step != "match":
            rig.until(
                lambda: rig.waiting(WorkLevel.MAINTENANCE, "identity") == 1,
                f"the step after the {step} asking for its slot",
                grants=60,
            )
    rig.until(
        lambda: must(identity(db, uuid_id))["match_state"] == "current",
        "the match written",
        grants=60,
    )
    for _ in range(4):
        next_grant()

    assert order == ["B"] * 8 + ["M", "B", "B", "B"] * 2 + ["M", "B"] + ["B"] * 4
    # Each step ran alone on the one slot, none of the bulk jobs holding one.
    assert steps == [("hash", 1, 0), ("fingerprint", 1, 0), ("match", 1, 0)]
    for call in compute.calls + prints.calls:
        held = call["held"]
        assert isinstance(held, Slot) and (held.level, held.source) == (
            WorkLevel.MAINTENANCE,
            "identity",
        )
    row = must(identity(db, uuid_id))
    assert (row["exact_state"], row["fp_state"], row["match_state"]) == (
        "current",
        "current",
        "current",
    )
    must(_bulk_holding(bulk)[0].slot).release(finished=True)
    assert pool.running == 0
    assert pool.snapshot().finished["identity"] == 3


def test_a_settled_file_is_probed_under_a_bulk_slot_and_its_refresh_is_written(
    one_core: OneCore, monkeypatch: pytest.MonkeyPatch
) -> None:
    rig = one_core
    settle = Settle(rig, monkeypatch)
    settle.changed()
    thread = settle.in_thread()
    rig.until(lambda: not thread.is_alive(), "the settle check's look at its due entry")

    [(held, released, budget, locked)] = settle.probes
    # The probe ran under the refresh's own bulk slot, inside the track lock.
    assert settle_slot(held) and (released, budget, locked) == (False, 1, True)
    assert held.released
    assert settle.refreshed()
    assert settle.check.pending() == [settle.uuid_id]  # checked again until a window passes quiet
    assert rig.events_of("settle-check") == [("pool slot", "settle_check")]
    assert rig.pool.running == 0


def test_at_budget_zero_the_settle_check_waits_holding_no_lock_and_no_slot_then_goes_on(
    one_core: OneCore, monkeypatch: pytest.MonkeyPatch, _lock_order_guard: LockOrderGuard
) -> None:
    rig = one_core
    settle = Settle(rig, monkeypatch)
    rig.playback.start()
    assert rig.playback.seen == [(1, 0, ToolLane.PLAYBACK)]
    settle.changed()
    thread = settle.in_thread()
    rig.until(
        lambda: rig.waiting(WorkLevel.BULK, "settle_check") == 1,
        "the settle check asking for its slot",
    )

    assert settle.probes == []
    assert rig.pool.running == 0  # it waits holding no slot
    assert not settle.locked()  # nor the track lock
    assert _lock_order_guard.take_violations() == []
    assert not settle.refreshed()

    rig.playback.end()
    rig.until(lambda: not thread.is_alive(), "the settle check after the playback")
    [(held, released, budget, locked)] = settle.probes
    assert settle_slot(held) and (released, budget, locked) == (False, 1, True)
    assert settle.refreshed()
    assert rig.pool.running == 0


def test_every_kind_of_work_queued_at_once_finishes_around_two_playbacks_with_no_tool_refused(
    db: OwnedTestDatabase, tmp_path: Path, one_core: OneCore, monkeypatch: pytest.MonkeyPatch
) -> None:
    rig = one_core
    seen = HeldSeen(monkeypatch)
    # The first playback runs while everything is queued: the budget is 0.
    rig.playback.start()
    assert rig.playback.seen == [(1, 0, ToolLane.PLAYBACK)]

    # Uploads: an interactive check and a lone bulk FLAC check, inside whose
    # probe the second playback begins; a confirmed and a server-made import.
    bulk = stage_bulk(db, rig.uploads_root, content=b"fast-upload-flac")
    reviewed = stage_item(db, rig.uploads_root, content=b"reviewed-mp3")
    probe = ByPathProbe(
        {reviewed["source"]: detected("mp3", mime="audio/mpeg", container="mp3")}, detected("flac")
    )
    probe.mids[bulk["source"]] = rig.playback.start
    confirmed = commit_of(db, rig.music, content=b"confirmed-mp3", meta=LOSSY)
    server_made = commit_of(
        db, rig.music, bulk=True, content=b"server-made-flac", identity=NOT_CURRENT
    )
    checkers = rig.checkers(probe=probe, compute=FakeCompute())
    importers = rig.importers()

    # The identity worker: a hash, a fingerprint and a match of one track.
    file = tmp_path / "identity" / "a.mp3"
    file.parent.mkdir()
    file.write_bytes(b"identity audio")
    hashed = add_identity_track(db, file, codec="mp3", identity={"fp_state": "pending"})
    identity_workers = rig.identity_workers(compute=FakeHash(), fingerprinter=FakeFingerprinter())

    # The import folder: a loose file and an archive.
    organized: list[str] = []

    def organize(path: Path) -> ImportOutcome:
        with metadata.probe_registration() as options:
            seen.saw(options)
        organized.append(Path(path).name)
        return ImportOutcome.IMPORTED

    watcher, folder = rig.watcher(organize)
    song = folder / "song.mp3"
    song.write_bytes(b"loose file")
    archive = folder / "album.zip"
    with zipfile.ZipFile(archive, "w") as z:
        for member in ("a.mp3", "b.mp3"):
            z.writestr(member, f"audio of {member}")
    watched: dict[str, bool] = {}

    def watch(name: str, path: Path) -> None:
        threading.Thread(
            target=lambda: watched.__setitem__(name, watcher.process_file_after_stable(path)),
            name=name,
            daemon=True,
        ).start()

    # Warm-up, a conversion, a tag edit and the settle check.
    coordinator = rig.playback.coordinator
    playback_transcode = coordinator.transcode_fn
    warmed: list[Slot] = []

    @bound_to(transcoder.transcode_to_aac_m4a)
    def transcode(
        source: Path, dest: Path, bitrate_kbps: int, options: ToolOptions = NO_OPTIONS
    ) -> bool:
        if options.held is ToolLane.PLAYBACK:
            return playback_transcode(source, dest, bitrate_kbps, options=options)
        warmed.append(cast("Slot", options.held))
        Path(dest).parent.mkdir(parents=True, exist_ok=True)
        Path(dest).write_bytes(b"WARMED" * 10)
        return True

    @bound_to(metadata.get_audio_bitrate_kbps)
    def bitrate(
        path: Path, timeout: float | None = None, *, options: ToolOptions = NO_OPTIONS
    ) -> int:
        return 1000

    coordinator.transcode_fn = transcode
    monkeypatch.setattr(encoder_coordinator, "get_audio_bitrate_kbps", bitrate)
    edit = TagEdit(rig, monkeypatch)
    settle = Settle(rig, monkeypatch)
    settle.changed()
    ran: list[tuple] = []

    # Everything at once.
    rig.upload_sources["upload_check"].refresh()
    rig.upload_sources["upload_import"].refresh()
    start(checkers + importers + identity_workers)
    watch("loose-file", song)
    watch("archive", archive)
    settling = settle.in_thread()
    convert(rig, ran)
    for uuid_id in ("w1", "w2"):
        coordinator.warm_imported(uuid_id, ADMIN_OWNER)
    answer = edit.in_thread("New")

    # At budget 0 the interactive work finishes, one job at a time; the rest waits.
    rig.until(
        lambda: (
            edited(answer)
            and len(ran) == 1
            and item_row(db, reviewed)["state"] == "review_ready"
            and item_row(db, confirmed)["state"] == "imported"
        ),
        "the interactive work during the first playback",
        grants=ALL_GRANTS,
    )
    assert item_row(db, bulk)["state"] == "validating"
    assert item_row(db, server_made)["state"] == "committing"
    assert settle.probes == [] and warmed == [] and organized == []
    rig.playback.end()

    rig.until(
        lambda: len(rig.playback.seen) == 2,
        "the second playback, begun inside the bulk check",
        grants=ALL_GRANTS,
    )
    rig.playback.end()

    def finished() -> bool:
        row = must(identity(db, hashed))
        return (
            item_row(db, bulk)["state"] == "imported"
            and item_row(db, server_made)["state"] == "imported"
            and watched == {"loose-file": True, "archive": True}
            and (row["exact_state"], row["fp_state"], row["match_state"]) == ("current",) * 3
            and len(warmed) == 2
            and not settling.is_alive()
        )

    rig.until(finished, "every kind of work", grants=ALL_GRANTS)
    rig.until(
        lambda: rig.pool.running == 0 and not any(rig.pool.snapshot().waiting.values()),
        "nothing running and nothing waiting",
        grants=ALL_GRANTS,
    )

    assert rig.playback.seen == [(1, 0, ToolLane.PLAYBACK)] * 2
    assert sorted(organized) == ["a.mp3", "b.mp3", "song.mp3"]
    [(held, _, _)] = edit.writes
    assert tag_edit_slot(held)
    [(held, released, _, locked)] = settle.probes
    assert settle_slot(held) and (released, locked) == (False, True) and settle.refreshed()
    assert all(isinstance(held, Slot) and held.level is WorkLevel.MAINTENANCE for held in warmed)
    # No tool call was refused: every one was handed a live slot or the playback lane.
    assert seen.refused == []
    assert seen.held and all(
        held is ToolLane.PLAYBACK or isinstance(held, Slot) for held in seen.held
    )
    snapshot = rig.pool.snapshot()
    assert sum(snapshot.running.values()) == 0 and not any(snapshot.waiting.values())
