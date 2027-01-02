"""The settle check.

A loose file whose copy paused for longer than the quiet window was imported
from the partial file; the copy then kept writing into the moved library file.
After a file is organized into the library, the import records the size and
modification time it was read at. A deferred check re-reads them after a
settle window much longer than the quiet window; if they changed, the track is
refreshed (row fields re-read, caches dropped, the admin's re-warmed) and the
check repeats until one full window passes with no change. It uses the
injected clock, is stopped by the stop flag and holds no lock while waiting.
"""

import errno
import logging
import os
import threading
from collections.abc import Callable, Iterator
from pathlib import Path
from types import SimpleNamespace
from typing import NotRequired, TypedDict, Unpack
from unittest.mock import MagicMock, patch

import pytest

from app.library import Library
from app.models import TrackMetaData
from app.services import audio_identity
from app.services.audio_identity import KIND_PCM, ExactAudioHash
from app.services.cover_art_manager import CoverArtContext, CoverArtManager
from app.services.file_watcher import STABILITY_QUIET_WINDOW_S
from app.services.import_outcome import FileSignature, ImportOutcome, file_signature
from app.services.metadata import probe_registration
from app.services.organizer import Organizer
from app.services.pipeline import make_pipeline
from app.services.settle_check import (
    _POLL_S,
    SETTLE_WINDOW_S,
    Refresh,
    SettleCheck,
    make_settle_refresh,
)
from app.services.track_locks import TrackLocks
from app.services.waiting_work import LOOK_INTERVAL_S, WaitingWork
from app.services.work_pool import Slot, WorkLevel, WorkPool
from app.services.worker_thread import WorkerThread
from tests.database_fixtures import OwnedTestDatabase
from tests.manual_clock import ManualClock
from tests.owned_database import add_test_user
from tests.pool_rig import spy_pool_condition
from tests.rows import stored_tracks
from tests.sqlite_helpers import sqlite_error
from tests.tool_call_capture import bound_to
from tests.track_editor_fixtures import _add_track, _db


def _file(tmp_path: Path, data: bytes = b"partial") -> Path:
    path = tmp_path / "music" / "song.flac"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)
    return path


def _grow(path: Path, data: bytes = b" more") -> None:
    with open(path, "ab") as f:
        f.write(data)


@pytest.fixture
def setup(tmp_path: Path) -> tuple[SettleCheck, MagicMock, ManualClock, Path]:
    clock = ManualClock()
    refresh = MagicMock(return_value=Refresh.KEEP_CHECKING)
    check = SettleCheck(refresh=refresh, clock=clock, stop_event=threading.Event())
    return check, refresh, clock, tmp_path


def test_the_settle_window_is_one_constant_much_longer_than_the_quiet_window() -> None:
    assert 20 <= SETTLE_WINDOW_S <= 60
    assert SETTLE_WINDOW_S >= 10 * STABILITY_QUIET_WINDOW_S


def test_an_unchanged_file_is_dropped_after_one_window_without_a_refresh(
    setup: tuple[SettleCheck, MagicMock, ManualClock, Path],
) -> None:
    check, refresh, clock, tmp = setup
    path = _file(tmp)
    check.schedule("u1", 7, path, file_signature(path))

    clock.advance(SETTLE_WINDOW_S - 0.1)
    check.run_due()
    assert check.pending() == ["u1"]  # not due yet

    clock.advance(0.2)
    check.run_due()
    refresh.assert_not_called()
    assert check.pending() == []


def test_a_file_that_changed_is_refreshed_and_checked_again_until_quiet(
    setup: tuple[SettleCheck, MagicMock, ManualClock, Path],
) -> None:
    check, refresh, clock, tmp = setup
    path = _file(tmp)
    check.schedule("u1", 7, path, file_signature(path))

    _grow(path)  # the copy resumed into the library file
    clock.advance(SETTLE_WINDOW_S)
    check.run_due()
    refresh.assert_called_once_with("u1", 7, path)
    assert check.pending() == ["u1"]

    _grow(path)  # still writing one window later
    clock.advance(SETTLE_WINDOW_S)
    check.run_due()
    assert refresh.call_count == 2
    assert check.pending() == ["u1"]

    clock.advance(SETTLE_WINDOW_S)  # one full window with no change
    check.run_due()
    assert refresh.call_count == 2
    assert check.pending() == []


def test_a_change_is_measured_against_the_signature_the_import_read(
    setup: tuple[SettleCheck, MagicMock, ManualClock, Path],
) -> None:
    """The file grew between the read and the schedule: still a change."""
    check, refresh, clock, tmp = setup
    path = _file(tmp)
    read_at = file_signature(path)
    _grow(path)
    check.schedule("u1", 7, path, read_at)

    clock.advance(SETTLE_WINDOW_S)
    check.run_due()
    refresh.assert_called_once_with("u1", 7, path)


def test_a_modification_time_change_alone_counts(
    setup: tuple[SettleCheck, MagicMock, ManualClock, Path],
) -> None:
    check, refresh, clock, tmp = setup
    path = _file(tmp)
    check.schedule("u1", 7, path, file_signature(path))
    st = os.stat(path)
    os.utime(path, ns=(st.st_atime_ns, st.st_mtime_ns + 1_000_000))

    clock.advance(SETTLE_WINDOW_S)
    check.run_due()
    refresh.assert_called_once()


def test_a_file_gone_from_its_path_is_dropped_without_a_refresh(
    setup: tuple[SettleCheck, MagicMock, ManualClock, Path],
) -> None:
    """Deleted or re-organized (moved) meanwhile."""
    check, refresh, clock, tmp = setup
    path = _file(tmp)
    check.schedule("u1", 7, path, file_signature(path))
    path.rename(path.with_name("moved.flac"))

    clock.advance(SETTLE_WINDOW_S)
    check.run_due()
    refresh.assert_not_called()
    assert check.pending() == []


def test_a_track_the_refresh_no_longer_finds_is_dropped(
    setup: tuple[SettleCheck, MagicMock, ManualClock, Path],
) -> None:
    check, refresh, clock, tmp = setup
    refresh.return_value = Refresh.DONE  # the row is gone or points elsewhere
    path = _file(tmp)
    check.schedule("u1", 7, path, file_signature(path))
    _grow(path)

    clock.advance(SETTLE_WINDOW_S)
    check.run_due()
    refresh.assert_called_once()
    assert check.pending() == []


def test_a_refresh_that_raises_is_logged_and_the_check_goes_on(
    setup: tuple[SettleCheck, MagicMock, ManualClock, Path], caplog: pytest.LogCaptureFixture
) -> None:
    check, refresh, clock, tmp = setup
    refresh.side_effect = [OSError("disk"), Refresh.KEEP_CHECKING]
    a, b = _file(tmp), _file(tmp / "b")
    check.schedule("ua", 7, a, file_signature(a))
    check.schedule("ub", 7, b, file_signature(b))
    _grow(a)
    _grow(b)

    clock.advance(SETTLE_WINDOW_S)
    check.run_due()
    assert refresh.call_count == 2
    assert "ua" in caplog.text


def test_refresh_exception_keeps_the_entry_and_retries(
    setup: tuple[SettleCheck, MagicMock, ManualClock, Path],
) -> None:
    """A refresh that raised (a busy database, a probe failure) refreshed
    nothing: the entry stays with its scheduled signature and is tried again
    after a back-off, so the track does not keep its half-written size."""
    check, refresh, clock, tmp = setup
    refresh.side_effect = [sqlite_error("database is locked"), Refresh.DONE]
    path = _file(tmp)
    check.schedule("u1", 7, path, file_signature(path))
    _grow(path)

    clock.advance(SETTLE_WINDOW_S)
    check.run_due()
    assert check.pending() == ["u1"]

    clock.advance(SETTLE_WINDOW_S)
    check.run_due()
    assert refresh.call_count == 2
    assert check.pending() == []


def test_a_refresh_that_always_raises_is_dropped_after_a_bounded_number_of_tries(
    setup: tuple[SettleCheck, MagicMock, ManualClock, Path],
) -> None:
    check, refresh, clock, tmp = setup
    refresh.side_effect = OSError("disk")
    path = _file(tmp)
    check.schedule("u1", 7, path, file_signature(path))
    _grow(path)

    for _ in range(100):
        if not check.pending():
            break
        clock.advance(SETTLE_WINDOW_S * 2**10)
        check.run_due()

    assert check.pending() == []
    assert 1 < refresh.call_count < 100


# SQLite's own answer when the disk of the database is full.
_FULL = sqlite_error("database or disk is full")
_FULL_LINE = (
    "A track whose file changed after its import was not refreshed now"
    " (the disk is full); it is tried again later."
)


@pytest.fixture
def waiting(tmp_path: Path) -> tuple[SettleCheck, WaitingWork, MagicMock, ManualClock, Path]:
    clock = ManualClock()
    refresh = MagicMock(return_value=Refresh.KEEP_CHECKING)
    work = WaitingWork(clock=clock)
    check = SettleCheck(
        refresh=refresh, clock=clock, stop_event=threading.Event(), waiting_work=work
    )
    return check, work, refresh, clock, tmp_path


def _full_lines(caplog: pytest.LogCaptureFixture) -> list[logging.LogRecord]:
    return [r for r in caplog.records if r.name == "uvicorn.error" and r.getMessage() == _FULL_LINE]


def test_full_database_keeps_the_changed_import_due_for_a_room_check(
    waiting: tuple[SettleCheck, WaitingWork, MagicMock, ManualClock, Path],
    caplog: pytest.LogCaptureFixture,
) -> None:
    """A refresh the database refused (full) refreshed nothing: the entry keeps
    the signature the import read and waits on the list of waiting work, not on
    the check's own back-off. The list's look hands it back and the check's next
    pass tries it again; a refusal of that try waits again with no second line,
    and the try that commits refreshes once."""
    check, work, refresh, clock, tmp = waiting
    refresh.side_effect = [_FULL, _FULL, Refresh.KEEP_CHECKING]
    path = _file(tmp)
    check.schedule("u1", 7, path, file_signature(path))
    _grow(path)

    with caplog.at_level(logging.INFO, logger="uvicorn.error"):
        clock.advance(SETTLE_WINDOW_S)
        check.run_due()
        assert refresh.call_count == 1
        assert check.pending() == ["u1"]

        # Before the list's look the check's own passes leave it alone.
        clock.advance(LOOK_INTERVAL_S - 1)
        check.run_due()
        work.pass_due(clock())
        check.run_due()
        assert refresh.call_count == 1

        clock.advance(1)
        work.pass_due(clock())
        check.run_due()
        assert refresh.call_count == 2  # refused once more: waits again
        assert check.pending() == ["u1"]
        work.pass_due(clock())
        check.run_due()
        assert refresh.call_count == 2

        clock.advance(LOOK_INTERVAL_S)
        work.pass_due(clock())
        check.run_due()
        assert refresh.call_count == 3

    assert [c.args for c in refresh.call_args_list] == [("u1", 7, path)] * 3
    assert len(_full_lines(caplog)) == 1
    # The refreshed entry is checked again until quiet, then ends; the list hands nothing back.
    clock.advance(LOOK_INTERVAL_S)
    work.pass_due(clock())
    check.run_due()
    assert refresh.call_count == 3
    assert check.pending() == []


def test_a_full_disk_error_of_the_refresh_waits_on_the_list_too(
    waiting: tuple[SettleCheck, WaitingWork, MagicMock, ManualClock, Path],
    caplog: pytest.LogCaptureFixture,
) -> None:
    check, work, refresh, clock, tmp = waiting
    refresh.side_effect = [OSError(errno.ENOSPC, "No space left on device"), Refresh.KEEP_CHECKING]
    path = _file(tmp)
    check.schedule("u1", 7, path, file_signature(path))
    _grow(path)

    with caplog.at_level(logging.INFO, logger="uvicorn.error"):
        clock.advance(SETTLE_WINDOW_S)
        check.run_due()
        clock.advance(SETTLE_WINDOW_S * 4)
        check.run_due()
        assert refresh.call_count == 1
        clock.advance(LOOK_INTERVAL_S)
        work.pass_due(clock())
        check.run_due()
    assert refresh.call_count == 2
    assert len(_full_lines(caplog)) == 1


def test_a_newer_import_of_the_track_before_the_retry_ends_the_old_wait(
    waiting: tuple[SettleCheck, WaitingWork, MagicMock, ManualClock, Path],
) -> None:
    """The track was imported again while its refresh waited: the newer entry,
    with what that import read, stands; the old wait's hand-back does not bring
    back the old signature."""
    check, work, refresh, clock, tmp = waiting
    refresh.side_effect = [_FULL, Refresh.KEEP_CHECKING]
    path = _file(tmp)
    check.schedule("u1", 7, path, file_signature(path))
    _grow(path)
    clock.advance(SETTLE_WINDOW_S)
    check.run_due()
    assert refresh.call_count == 1

    check.schedule("u1", 7, path, file_signature(path))
    clock.advance(LOOK_INTERVAL_S)
    work.pass_due(clock())
    check.run_due()
    # Unchanged since the newer import: dropped without a refresh.
    assert refresh.call_count == 1
    assert check.pending() == []


def test_entries_are_independent_and_rescheduling_replaces(
    setup: tuple[SettleCheck, MagicMock, ManualClock, Path],
) -> None:
    check, _refresh, clock, tmp = setup
    a, b = _file(tmp), _file(tmp / "b")
    check.schedule("ua", 7, a, file_signature(a))
    clock.advance(SETTLE_WINDOW_S / 2)
    check.schedule("ub", 8, b, file_signature(b))
    check.schedule("ub", 8, b, file_signature(b))  # imported again: one entry

    clock.advance(SETTLE_WINDOW_S / 2)
    check.run_due()
    assert check.pending() == ["ub"]


def _moved_while_refreshing(
    check: SettleCheck, uuid_id: str, moved_to: Path, result: Refresh
) -> Callable[[str, int, Path], Refresh]:
    """A refresh during which the track is moved and scheduled again with no
    signature, as the size pass does."""

    def refresh(u: str, owner_id: int, path: Path) -> Refresh:
        if u == uuid_id and path != moved_to:
            check.schedule(uuid_id, owner_id, moved_to, None)
        return result

    return refresh


@pytest.mark.parametrize(
    "result", [Refresh.KEEP_CHECKING, Refresh.DONE, Refresh.DEFER, Refresh.FAILED]
)
def test_a_track_rescheduled_with_the_same_signature_during_its_refresh_keeps_the_new_entry(
    setup: tuple[SettleCheck, MagicMock, ManualClock, Path], result: Refresh
) -> None:
    check, refresh, clock, tmp = setup
    old, new = _file(tmp), _file(tmp / "moved")
    refresh.side_effect = _moved_while_refreshing(check, "u1", new, result)
    check.schedule("u1", 7, old, None)

    clock.advance(SETTLE_WINDOW_S)
    check.run_due()
    assert check.pending() == ["u1"]

    clock.advance(SETTLE_WINDOW_S)
    check.run_due()
    assert refresh.call_args.args == ("u1", 7, new)


def test_a_track_rescheduled_with_the_same_signature_before_its_drop_keeps_the_new_entry(
    setup: tuple[SettleCheck, MagicMock, ManualClock, Path],
) -> None:
    check, refresh, clock, tmp = setup
    gone, new = tmp / "gone.flac", _file(tmp / "moved")
    check.schedule("u1", 7, gone, None)

    def signature_then_reschedule(path: Path) -> FileSignature | None:
        if path == gone:
            check.schedule("u1", 7, new, None)
        return file_signature(path)

    clock.advance(SETTLE_WINDOW_S)
    with patch("app.services.settle_check.file_signature", signature_then_reschedule):
        check.run_due()
    assert check.pending() == ["u1"]
    refresh.assert_not_called()

    clock.advance(SETTLE_WINDOW_S)
    check.run_due()
    assert refresh.call_args.args == ("u1", 7, new)


def test_scheduling_never_waits_for_a_running_check(
    setup: tuple[SettleCheck, MagicMock, ManualClock, Path],
) -> None:
    """No lock is held while a refresh runs or while waiting."""
    check, refresh, clock, tmp = setup
    a, b = _file(tmp), _file(tmp / "b")
    entered, release = threading.Event(), threading.Event()

    def slow_refresh(uuid_id: str, owner_id: int, path: Path) -> Refresh:
        entered.set()
        release.wait(5)
        return Refresh.KEEP_CHECKING

    refresh.side_effect = slow_refresh
    check.schedule("ua", 7, a, file_signature(a))
    _grow(a)
    clock.advance(SETTLE_WINDOW_S)
    runner = threading.Thread(target=check.run_due)
    runner.start()
    assert entered.wait(5)

    scheduled = threading.Thread(target=check.schedule, args=("ub", 7, b, file_signature(b)))
    scheduled.start()
    scheduled.join(2)
    alive = scheduled.is_alive()
    release.set()
    runner.join(5)
    assert not alive
    assert sorted(check.pending()) == ["ua", "ub"]


def test_the_stop_flag_ends_the_background_check(tmp_path: Path) -> None:
    stop = threading.Event()
    refresh = MagicMock(return_value=Refresh.KEEP_CHECKING)
    check = SettleCheck(refresh=refresh, clock=ManualClock(), stop_event=stop)
    path = _file(tmp_path)
    check.schedule("u1", 7, path, file_signature(path))
    check.start()

    stop.set()
    check.join(timeout=5)

    assert not check.is_running()
    refresh.assert_not_called()  # an entry pending at stop is lost, not run


def test_the_settle_check_is_a_worker_thread_on_the_shared_stop_flag() -> None:
    stop = threading.Event()
    check = SettleCheck(
        refresh=MagicMock(return_value=Refresh.KEEP_CHECKING), clock=ManualClock(), stop_event=stop
    )

    assert isinstance(check, WorkerThread)
    assert check.thread_name == "settle-check"
    assert check._stop is stop


def test_a_set_stop_flag_ends_the_wait_of_the_worker_at_once(tmp_path: Path) -> None:
    stop = threading.Event()
    check = SettleCheck(
        refresh=MagicMock(return_value=Refresh.KEEP_CHECKING), clock=ManualClock(), stop_event=stop
    )
    check.start()
    assert check.is_running()

    stop.set()

    assert check.join(timeout=5)
    assert not check.is_running()


def test_run_step_runs_the_due_entries_and_returns_the_wait(
    setup: tuple[SettleCheck, MagicMock, ManualClock, Path],
) -> None:
    check, refresh, clock, tmp_path = setup
    path = _file(tmp_path)
    check.schedule("u1", 7, path, file_signature(path))
    _grow(path)

    assert check.run_step() == _POLL_S  # nothing is due yet
    refresh.assert_not_called()

    clock.advance(SETTLE_WINDOW_S)
    wait = check.run_step()

    refresh.assert_called_once_with("u1", 7, path)
    assert (
        wait == check._wait_s() == _POLL_S
    )  # the kept entry is due a window later: capped by the poll


def test_run_step_waits_only_until_the_soonest_entry_is_due(
    setup: tuple[SettleCheck, MagicMock, ManualClock, Path],
) -> None:
    check, _refresh, clock, tmp_path = setup
    path = _file(tmp_path)
    check.schedule("u1", 7, path, file_signature(path))
    clock.advance(SETTLE_WINDOW_S - 0.25)

    assert check.run_step() == pytest.approx(0.25)


def test_the_entries_are_cleared_after_a_stop(tmp_path: Path) -> None:
    stop = threading.Event()
    check = SettleCheck(
        refresh=MagicMock(return_value=Refresh.KEEP_CHECKING), clock=ManualClock(), stop_event=stop
    )
    path = _file(tmp_path)
    check.schedule("u1", 7, path, file_signature(path))
    check.start()
    check.start()  # idempotent while it runs

    check.stop()

    assert check.pending() == []


# ── The import reports what it read ──────────────────────────────────────────


# The import's exact hash, as a test answer: no tool decodes the stand-in file.
_EXACT = ExactAudioHash(KIND_PCM, "ab" * 32, 44100, 2, 16)


@pytest.fixture
def pipeline_env(
    tmp_path: Path, db: OwnedTestDatabase, monkeypatch: pytest.MonkeyPatch
) -> tuple[OwnedTestDatabase, int, Organizer, MagicMock, Path]:
    monkeypatch.setattr(
        audio_identity,
        "compute_exact",
        bound_to(audio_identity.compute_exact)(lambda path, codec_hint, **kw: _EXACT),
    )
    monkeypatch.setattr(audio_identity, "_tool_versions_cache", "ffmpeg test")
    manager = CoverArtManager(CoverArtContext(cover_art_dir=tmp_path / "art", database=db))
    sam = add_test_user(db, "Sam")
    on_imported = MagicMock()
    organizer, _ = make_pipeline(
        db.get_user(sam),
        database=db,
        cover_art_manager=manager,
        music_library_dir=tmp_path / "music",
        workspace_root=tmp_path / "data" / "workspace",
        on_imported=on_imported,
    )
    return db, sam, organizer, on_imported, tmp_path


_META = TrackMetaData(
    title="Lucky", artist="Radiohead", album="OK Computer", codec="flac", duration=30.0
)


def test_an_organized_file_reports_its_track_owner_library_path_and_read_signature(
    pipeline_env: tuple[OwnedTestDatabase, int, Organizer, MagicMock, Path],
) -> None:
    db, sam, organizer, on_imported, tmp = pipeline_env
    source = tmp / "import" / "lucky.flac"
    source.parent.mkdir(parents=True)
    source.write_bytes(b"partial flac")
    read_at = file_signature(source)

    with patch("app.services.organizer.get_track_metadata", return_value=_META):
        assert organizer.organize(source) is ImportOutcome.IMPORTED

    (track,) = stored_tracks(db, owner_id=sam)
    on_imported.assert_called_once()
    uuid_id, owner_id, path, signature = on_imported.call_args.args
    assert (uuid_id, owner_id) == (track.uuid_id, sam)
    assert Path(path) == Path(track.file_path) and Path(path).exists()
    assert signature == read_at


def test_a_file_that_is_not_imported_reports_nothing(
    pipeline_env: tuple[OwnedTestDatabase, int, Organizer, MagicMock, Path],
) -> None:
    _, _sam, organizer, on_imported, tmp = pipeline_env
    source = tmp / "import" / "lucky.flac"
    source.parent.mkdir(parents=True)
    source.write_bytes(b"x")

    with patch("app.services.organizer.get_track_metadata", return_value=None):
        assert organizer.organize(source) is ImportOutcome.FAILS_CHECK

    on_imported.assert_not_called()


# ── The refresh's bulk slot ──────────────────────────────────────────────────


class _RecordingLocks(TrackLocks):
    """Track locks that record each time a track lock is taken."""

    def __init__(self, events: list[str]) -> None:
        super().__init__()
        self.events = events

    def lock_for(self, key: str) -> threading.Lock:
        self.events.append("track lock")
        return super().lock_for(key)


class _AcquireOptions(TypedDict):
    source: str
    should_stop: Callable[[], bool]
    slots: NotRequired[int]
    timeout_s: NotRequired[float | None]


class _RecordingPool:
    """The real pool's ``acquire``, with each request recorded and the slot it answered."""

    def __init__(self, acquire: Callable[..., Slot | None], events: list[str]) -> None:
        self.real_acquire = acquire
        self.events = events
        self.requests = []
        self.slots = []

    def acquire(self, level: WorkLevel, **kwargs: Unpack[_AcquireOptions]) -> Slot | None:
        self.events.append("slot")
        self.requests.append((level, kwargs["source"]))
        slot = self.real_acquire(level, **kwargs)
        self.slots.append(slot)
        return slot


_REREAD = TrackMetaData(
    codec="aac",
    duration=2.0,
    bitrate_kbps=256.0,
    sample_rate_hz=48000,
    channels=2,
)


@pytest.fixture
def refresh_env(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Iterator[SimpleNamespace]:
    db = _db(tmp_path)
    path = _file(tmp_path)
    track = _add_track(db, path, "Lucky", "Radiohead")
    events = []
    work_pool = WorkPool(hard_maximum=1, base_budget=1, stop_poll_s=0.01)
    pool = _RecordingPool(work_pool.acquire, events)
    monkeypatch.setattr(work_pool, "acquire", pool.acquire)
    locks = _RecordingLocks(events)
    stop = threading.Event()
    encoder = MagicMock()
    refresh = make_settle_refresh(
        database=db,
        track_locks=locks,
        cache=MagicMock(),
        default_cache=MagicMock(),
        encoder_coordinator=encoder,
        pool=work_pool,
        should_stop=stop.is_set,
    )
    env = SimpleNamespace(
        db=db,
        path=path,
        uuid=track.uuid_id,
        owner=db.owner_id,
        events=events,
        work_pool=work_pool,
        pool=pool,
        locks=locks,
        stop=stop,
        encoder=encoder,
        refresh=refresh,
    )
    yield env
    work_pool.close()


def test_the_refresh_asks_for_its_bulk_slot_before_the_track_lock(
    refresh_env: SimpleNamespace,
) -> None:
    env = refresh_env
    seen = []

    def probe(path: Path) -> TrackMetaData:
        env.events.append("probe")
        with probe_registration() as options:
            seen.append((options.held, options.held.released))
        return _REREAD

    with patch("app.services.settle_check.get_track_metadata", side_effect=probe):
        assert env.refresh(env.uuid, env.owner, env.path) is Refresh.KEEP_CHECKING

    assert env.events == ["slot", "track lock", "probe"]
    assert env.pool.requests == [(WorkLevel.BULK, "settle_check")]
    (slot,) = env.pool.slots
    # The probe runs under the refresh's own slot, still held.
    assert len(seen) == 1 and seen[0][0] is slot and seen[0][1] is False
    assert slot.released
    assert env.work_pool.running == 0


def test_at_budget_zero_the_refresh_waits_holding_no_lock_and_a_stop_defers_it(
    refresh_env: SimpleNamespace,
) -> None:
    env = refresh_env
    env.work_pool.set_budget(0)
    before = Library(env.db, env.owner).get_track_by_uuid(env.uuid)
    probe = MagicMock(return_value=_REREAD)
    answers = []
    spy = spy_pool_condition(env.work_pool)
    waiting = threading.Thread(
        target=lambda: answers.append(env.refresh(env.uuid, env.owner, env.path))
    )
    # An edit of the same track takes its lock while the refresh waits.
    edited = threading.Event()

    def edit_track() -> None:
        with env.locks.lock(env.uuid):
            edited.set()

    edit = threading.Thread(target=edit_track)

    try:
        with (
            patch("app.services.settle_check.get_track_metadata", probe),
            patch.object(env.db, "refresh_track_audio_properties") as refresh_row,
            patch.object(env.db, "mark_audio_identity_stale") as mark_stale,
        ):
            waiting.start()
            assert spy.entered.wait(timeout=5)
            assert env.work_pool.snapshot().waiting.get((WorkLevel.BULK, "settle_check")) == 1

            edit.start()
            assert edited.wait(timeout=5)
            edit.join(timeout=5)

            env.stop.set()
            spy.wake_all()
            waiting.join(timeout=5)

        assert not waiting.is_alive()
        assert answers == [Refresh.DEFER]
        probe.assert_not_called()
        refresh_row.assert_not_called()
        mark_stale.assert_not_called()
        env.encoder.warm_imported.assert_not_called()
        assert Library(env.db, env.owner).get_track_by_uuid(env.uuid) == before
        assert env.work_pool.running == 0
    finally:
        env.stop.set()
        env.work_pool.close()
        for thread in (waiting, edit):
            if thread.is_alive():
                thread.join(timeout=5)


def test_the_slot_is_released_when_the_probe_raises(refresh_env: SimpleNamespace) -> None:
    env = refresh_env

    with (
        patch(
            "app.services.settle_check.get_track_metadata", side_effect=RuntimeError("probe failed")
        ),
        pytest.raises(RuntimeError),
    ):
        env.refresh(env.uuid, env.owner, env.path)

    (slot,) = env.pool.slots
    assert slot.released
    assert env.work_pool.running == 0
