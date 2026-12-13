"""The upload janitor runs once at startup as the
last, non-fatal recovery step, and then periodically in a background thread
while the server runs (``ENABLE_UPLOAD_JANITOR``, ``UPLOAD_JANITOR_INTERVAL_S``),
stopped at shutdown. Expiry and retention come from configuration."""

import os
import sqlite3
import threading
import time
from collections.abc import Callable
from pathlib import Path
from typing import NotRequired, TypedDict, Unpack

import pytest
from fastapi.testclient import TestClient

from app.database.database import Database
from app.services import upload_janitor
from app.services.upload_janitor import UploadJanitor, UploadJanitorThread
from app.services.upload_recovery import CoverArt
from tests.conftest import ConfigureApp, OpenAppClient
from tests.identity_worker_fixtures import sql
from tests.manual_clock import ManualClock
from tests.rows import must
from tests.sqlite_helpers import sql_rows
from tests.test_upload_publish_app import tool_version_cache  # noqa: F401
from tests.upload_validation_fixtures import stage_item
from tests.upload_zip_fixtures import Entry, stage_zip, zip_worker
from tests.worker_app_fixtures import _lock_is_held

DAY = 86_400


class _JanitorOptions(TypedDict):
    uploads_root: Path
    music_library_dir: Path
    cover_art: CoverArt | None
    clock: NotRequired[Callable[[], float]]
    expiry_s: NotRequired[int]
    retention_s: NotRequired[int]
    journal_grace_s: NotRequired[int]
    interval_s: NotRequired[int]
    continue_from: NotRequired[UploadJanitor | None]
    expire: NotRequired[bool]
    expiry_grace_s: NotRequired[int]


def _seed_idle_item(
    db_path: Path, owner: int, item: str = "7a1f0d2e-1b2c-4d3e-8f4a-5b6c7d8e9f01"
) -> str:
    batch = "8b1f0d2e-1b2c-4d3e-8f4a-5b6c7d8e9f01"
    conn = sqlite3.connect(db_path)
    try:
        with conn:
            conn.execute(
                "INSERT INTO upload_batches (owner_id, batch_uuid, created_at, updated_at)"
                " VALUES (?, ?, 1, 1)",
                (owner, batch),
            )
            conn.execute(
                "INSERT INTO upload_items (owner_id, item_uuid, batch_uuid, "
                "filename, selection_index, expected_bytes, expected_sha256, state, created_at, "
                "updated_at, progress_at) VALUES (?, ?, ?, 'a.flac', 0, 1, ?, "
                "'allocated', 1, 1, 1)",
                (owner, item, batch, "0" * 64),
            )
    finally:
        conn.close()
    return item


def _state(db_path: Path, item: str) -> str:
    [(state,)] = sql_rows(db_path, "SELECT state FROM upload_items WHERE item_uuid = ?", (item,))
    return state


@pytest.fixture
def expiry_clock(monkeypatch: pytest.MonkeyPatch) -> ManualClock:
    clock = ManualClock(now=8 * DAY + 1)
    real_janitor: Callable[..., UploadJanitor] = upload_janitor.UploadJanitor

    def fixed_clock_janitor(database: Database, **kwargs: Unpack[_JanitorOptions]) -> UploadJanitor:
        kwargs["clock"] = clock
        return real_janitor(database, **kwargs)

    monkeypatch.setattr(upload_janitor, "UploadJanitor", fixed_clock_janitor)
    return clock


def test_startup_does_not_expire_an_item_idle_for_seven_days(
    configure_app: ConfigureApp, expiry_clock: ManualClock
) -> None:
    with TestClient(configure_app(encoders=()).app) as client:
        db_path = client.app.state.database.context.database_path
        owner = client.app.state.admin_user_id
    item = _seed_idle_item(db_path, owner)

    with TestClient(configure_app(encoders=()).app):
        pass

    assert _state(db_path, item) == "allocated"


def test_the_expiry_window_and_its_grace_come_from_configuration(
    configure_app: ConfigureApp, expiry_clock: ManualClock
) -> None:
    env = {
        "ENABLE_UPLOAD_JANITOR": "true",
        "UPLOAD_STAGE_EXPIRY_S": "1234",
        "UPLOAD_STAGE_EXPIRY_GRACE_S": "77",
    }
    with TestClient(configure_app(encoders=(), env=env).app) as client:
        janitor = client.app.state.upload_janitor_thread._janitor
        assert janitor._expiry_s == 1234
        assert janitor._expiry_grace_s == 77


def test_the_periodic_janitor_is_off_unless_enabled(configure_app: ConfigureApp) -> None:
    with TestClient(configure_app(encoders=()).app) as client:
        assert client.app.state.upload_janitor_thread is None


def test_the_enabled_periodic_janitor_runs_while_the_app_runs_and_stops_with_it(
    configure_app: ConfigureApp,
) -> None:
    with TestClient(
        configure_app(encoders=(), env={"ENABLE_UPLOAD_JANITOR": "true"}).app
    ) as client:
        thread = client.app.state.upload_janitor_thread
        assert isinstance(thread, UploadJanitorThread)
        assert thread.is_alive()

    assert not thread.is_alive()


# ── the thread itself (no wall clock: interval 0, the fake stops it) ──────


class FakeJanitor:
    def __init__(self, stop_after: int, raise_first: bool = False) -> None:
        self.calls = 0
        self.stop_after = stop_after
        self.raise_first = raise_first
        self.thread: UploadJanitorThread | None = None
        self.done = threading.Event()

    def run_once(self) -> None:
        self.calls += 1
        if self.calls >= self.stop_after:
            must(self.thread).request_stop()
            self.done.set()
        if self.raise_first and self.calls == 1:
            raise RuntimeError("one bad pass")


def test_the_thread_runs_the_janitor_each_interval_until_stopped() -> None:
    janitor = FakeJanitor(stop_after=3)
    thread = janitor.thread = UploadJanitorThread(janitor, interval_s=0)

    thread.start()
    assert thread.join(timeout=5)

    assert janitor.calls == 3


def test_a_failing_pass_does_not_end_the_thread() -> None:
    janitor = FakeJanitor(stop_after=2, raise_first=True)
    thread = janitor.thread = UploadJanitorThread(janitor, interval_s=0)

    thread.start()
    assert thread.join(timeout=5)

    assert janitor.calls == 2


def test_stop_ends_a_waiting_thread_at_once() -> None:
    janitor = FakeJanitor(stop_after=10**9)
    thread = janitor.thread = UploadJanitorThread(janitor, interval_s=10**6)
    thread.start()

    assert thread.stop(timeout=5)
    assert janitor.calls == 0  # the first periodic pass waits one interval (startup already ran)


# ── a wake runs one pass at once (no clock moves: the interval is never reached) ──


class SignallingJanitor:
    """Counts its passes and signals each one's end; ``hold`` keeps the first
    pass running until it is set."""

    def __init__(self, hold: threading.Event | None = None) -> None:
        self.calls = 0
        self.entered = threading.Event()
        self.hold = hold
        self.ended = threading.Semaphore(0)

    def run_once(self) -> None:
        self.calls += 1
        self.entered.set()
        if self.hold is not None and self.calls == 1:
            assert self.hold.wait(5)
        self.ended.release()


class ParkingEvent(threading.Event):
    """The thread's wake-up event: ``parked`` is released each time the thread
    begins a wait with no wake pending, so it would sleep the whole interval."""

    def __init__(self) -> None:
        super().__init__()
        self.parked = threading.Semaphore(0)

    def wait(self, timeout: float | None = None) -> bool:
        if not self.is_set():
            self.parked.release()
        return super().wait(timeout)


def waiting_thread(janitor: SignallingJanitor) -> tuple[UploadJanitorThread, threading.Semaphore]:
    thread = UploadJanitorThread(janitor, interval_s=10**6)
    wake = ParkingEvent()
    thread._wake = wake
    thread.start()
    assert wake.parked.acquire(timeout=5)  # waiting for its interval
    return thread, wake.parked


def test_a_wake_makes_the_waiting_janitor_run_one_pass_at_once() -> None:
    janitor = SignallingJanitor()
    thread, parked = waiting_thread(janitor)

    thread.wake()

    assert janitor.ended.acquire(timeout=5)
    assert parked.acquire(timeout=5)  # back to waiting for the interval
    assert janitor.calls == 1
    assert thread.stop(timeout=5)
    assert janitor.calls == 1


def test_two_wakes_during_a_pass_give_one_more_pass_not_two() -> None:
    hold = threading.Event()
    janitor = SignallingJanitor(hold=hold)
    thread, parked = waiting_thread(janitor)
    thread.wake()
    assert janitor.entered.wait(5)

    thread.wake()
    thread.wake()
    hold.set()

    assert janitor.ended.acquire(timeout=5)
    assert janitor.ended.acquire(timeout=5)
    assert parked.acquire(timeout=5)  # waiting again, nothing pending
    assert janitor.calls == 2
    assert thread.stop(timeout=5)
    assert janitor.calls == 2


def test_a_thread_never_started_stops_cleanly() -> None:
    thread = UploadJanitorThread(FakeJanitor(stop_after=1), interval_s=1)

    assert thread.stop(timeout=1)
    assert not thread.is_alive()


# ── shutdown never releases the instance lock while a pass may still write ──


class BlockingJanitor:
    def __init__(self) -> None:
        self.entered = threading.Event()
        self.release = threading.Event()

    def run_once(self) -> None:
        self.entered.set()
        self.release.wait(10)


def test_done_resolves_only_when_the_thread_has_ended() -> None:
    janitor = BlockingJanitor()
    thread = UploadJanitorThread(janitor, interval_s=0)
    thread.start()
    assert janitor.entered.wait(5)

    assert thread.stop(timeout=0) is False  # mid-pass: not ended
    assert not thread.done.done()

    janitor.release.set()
    thread.done.result(timeout=5)
    assert thread.join(timeout=5)


def test_a_never_started_thread_is_done() -> None:
    thread = UploadJanitorThread(BlockingJanitor(), interval_s=1)

    assert thread.join(timeout=0)
    assert thread.done.done()


def test_shutdown_keeps_the_instance_lock_while_a_janitor_pass_runs(
    configure_app: ConfigureApp, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    main = configure_app(
        encoders=(), env={"ENABLE_UPLOAD_JANITOR": "true", "UPLOAD_JANITOR_INTERVAL_S": "1"}
    )
    janitor = BlockingJanitor()
    real_thread = main.upload_janitor.UploadJanitorThread
    monkeypatch.setattr(
        main.upload_janitor,
        "UploadJanitorThread",
        lambda _real, *, interval_s: real_thread(janitor, interval_s=0),
    )
    monkeypatch.setattr(main, "IDENTITY_JOIN_TIMEOUT_S", 0.01)

    with TestClient(main.app) as client:
        thread = client.app.state.upload_janitor_thread
        assert janitor.entered.wait(5)

    assert _lock_is_held(tmp_path / "data")  # the pass may still write: lock kept

    janitor.release.set()
    assert thread.join(timeout=5)  # the thread resolves done (and its callbacks) before it ends
    assert not _lock_is_held(tmp_path / "data")


# ── cancelling an expanded archive wakes the running janitor ──────────────


def test_cancelling_an_expanded_archive_wakes_the_running_janitor(
    open_app_client: OpenAppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    with open_app_client(encoders=(), env={"ENABLE_UPLOAD_JANITOR": "true"}) as client:
        state = client.app.state
        root = state.upload_receipt.uploads_root
        root.mkdir(parents=True, exist_ok=True)
        staged = stage_zip(
            state.database,
            root,
            tmp_path,
            [Entry("a.flac", b"a"), Entry("b.flac", b"b")],
            owner_id=state.admin_user_id,
        )
        assert zip_worker(state.database, root, tmp_path).process_one() == "expanded"
        wakes = []
        monkeypatch.setattr(state.upload_janitor_thread, "wake", lambda: wakes.append(1))

        response = client.delete(f"/tracks/uploads/items/{staged['item_uuid']}")

        assert response.status_code == 200, response.text
        assert response.json()["state"] == "expanded"
        assert wakes == [1]


# ── the hourly janitor carries on from the start-up pass ──────────────────


def test_the_hourly_janitor_starts_from_the_start_up_pass(
    configure_app: ConfigureApp, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    uploads_root = tmp_path / "music" / ".uploads"
    env = {"ENABLE_UPLOAD_JANITOR": "true"}
    with TestClient(configure_app(encoders=(), env=env).app) as client:
        db = client.app.state.database
        owner = client.app.state.admin_user_id
    # An ended item whose source is gone: its folder is empty, its batch young enough to stay.
    staged = stage_item(
        db, uploads_root, owner_id=owner, state="review_ready", batch_created_at=int(time.time())
    )
    sql(
        db,
        "UPDATE upload_items SET state = 'imported', result_track_uuid = 't', result_revision = 1,"
        " source_path = NULL WHERE owner_id = ? AND item_uuid = ?",
        (owner, staged["item_uuid"]),
    )
    staged["source"].unlink()
    folder = staged["source"].parent
    assert folder.is_dir()

    tried: list[Path] = []
    real_rmdir: Callable[..., None] = os.rmdir

    def rmdir(path: str | os.PathLike[str], *args: object, **kw: object) -> None:
        tried.append(Path(path))
        return real_rmdir(path, *args, **kw)

    with TestClient(configure_app(encoders=(), env=env).app) as client:
        assert not folder.exists()  # the start-up pass removed it
        monkeypatch.setattr(os, "rmdir", rmdir)
        client.app.state.upload_janitor_thread._janitor.run_once()
        monkeypatch.setattr(os, "rmdir", real_rmdir)

    assert [p for p in tried if uploads_root in p.parents] == []
