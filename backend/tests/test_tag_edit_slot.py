"""A tag edit that rewrites the file is an interactive pool job.

``PATCH /tracks/{uuid}`` with ``write_mode`` ``db_and_master`` asks for an
interactive slot before it takes the track lock, and waits at most
``TAG_EDIT_WAIT_S``; then it answers 503 ``server_busy`` with
``Retry-After: 5`` and nothing was changed. One interactive job runs even at
budget zero. A ``db_only`` edit takes no slot, an edit that turns out to be
database-only gives its slot back at once, and every path releases it.
"""

import json
import threading
import uuid
from collections.abc import Callable
from concurrent.futures import ThreadPoolExecutor
from concurrent.futures import wait as wait_for
from pathlib import Path
from typing import NoReturn

import httpx
import pytest

from app.database import RevisionConflict, TrackNotFound, TrackPendingDeletion
from app.library import Library
from app.models import Track
from app.models.write_mode import WriteMode
from app.routers import tracks as tracks_router
from app.services import track_editor as track_editor_module
from app.services.storage_ledger import InsufficientStorage
from app.services.track_edit_errors import TagEditDiskFull
from app.services.track_editor import NameInUse, TrackEditor, TrackFileStopsEdit
from app.services.work_pool import Slot, WorkLevel, WorkPool
from tests.conftest import AppClient, OpenAppClient
from tests.manual_clock import ManualClock
from tests.pool_rig import PoolConditionSpy, spy_pool_condition
from tests.rows import MARKER, library_track, must
from tests.upload_commit_fixtures import FakeTagWriter

ANSWER_KEYS_FILE = Path(__file__).parent / "contracts" / "answer_keys.json"


BUSY_BODY = {
    "detail": {
        "error": "server_busy",
        "message": "The server is busy. Nothing was changed.",
        "retryable": True,
        "retry_after_s": 5,
    }
}


def _add_track(
    client: AppClient, path: Path, *, codec: str = "aac", write: bytes | None = None
) -> Track:
    return library_track(
        client.app.state.admin_library,
        path,
        title="Old",
        artist="Art",
        album=None,
        track_number=None,
        disc_number=None,
        codec=codec,
        duration=0.3,
        bitrate_kbps=128.0,
        sample_rate_hz=44100,
        channels=2,
        write=write,
    )


def _add_audio_track(client: AppClient, tmp_path: Path) -> Track:
    path = tmp_path / "music" / "admin" / "Art" / "song.m4a"
    return _add_track(client, path, write=MARKER)


def _master_edit(
    client: AppClient, track_uuid: str, revision: int = 1, title: str = "New"
) -> httpx.Response:
    return client.patch(
        f"/tracks/{track_uuid}",
        json={"base_revision": revision, "write_mode": "db_and_master", "title": title},
    )


def _waiting_edits(pool: WorkPool) -> int:
    return pool.snapshot().waiting.get((WorkLevel.INTERACTIVE, "tag_edit"), 0)


def _record_acquires(monkeypatch: pytest.MonkeyPatch, pool: WorkPool) -> list[object]:
    """Wrap the app's pool: each request is recorded with its source."""
    sources = []
    real: Callable[..., Slot | None] = pool.acquire

    def acquire(level: WorkLevel | Callable[[], WorkLevel | None], **kwargs: object) -> Slot | None:
        sources.append(kwargs["source"])
        return real(level, **kwargs)

    monkeypatch.setattr(pool, "acquire", acquire)
    return sources


def _watch_the_pool_wait(
    monkeypatch: pytest.MonkeyPatch, pool: WorkPool
) -> tuple[ManualClock, PoolConditionSpy, list[float | None]]:
    """The pool's clock stands still at 0 and its condition is spied on: a
    waiting request sets ``entered`` and is woken by a notification only.
    Returns the clock, the spy and the timeouts the pool asked the condition
    to wait."""
    clock = ManualClock(now=0.0)
    monkeypatch.setattr(pool, "_clock", clock)
    spy = spy_pool_condition(pool)
    asked: list[float | None] = []
    spied_wait = spy.wait

    def wait(timeout: float | None = None) -> bool:
        asked.append(timeout)
        return spied_wait(timeout)

    spy.wait = wait
    return clock, spy, asked


def test_an_edit_at_budget_zero_runs(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, open_app_client: OpenAppClient
) -> None:
    with open_app_client() as client:
        track = _add_audio_track(client, tmp_path)
        monkeypatch.setattr(track_editor_module, "write_metadata_tags", FakeTagWriter())
        pool = client.app.state.work_pool
        pool.set_budget(0)
        sources = _record_acquires(monkeypatch, pool)
        seen = {}
        editor = client.app.state.track_editor
        real_apply = editor.apply_edit

        def apply_edit(
            library: Library,
            uuid_id: str,
            fields: dict,
            base_revision: int | None,
            write_mode: WriteMode,
            *,
            slot: Slot | None = None,
        ) -> tuple[int, bool]:
            seen["slot"] = slot
            seen["level"] = None if slot is None else slot.level
            seen["budget"] = pool.budget
            return real_apply(library, uuid_id, fields, base_revision, write_mode, slot=slot)

        monkeypatch.setattr(editor, "apply_edit", apply_edit)

        r = _master_edit(client, track.uuid_id, track.revision)

        assert r.status_code == 200
        assert r.json()["master_written"] is True
        assert pool.running == 0
        assert sources == ["tag_edit"]
        assert seen["slot"] is not None
        assert seen["level"] == WorkLevel.INTERACTIVE
        assert seen["budget"] == 0


def test_behind_a_running_interactive_job_the_edit_answers_server_busy_after_the_bound(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, open_app_client: OpenAppClient
) -> None:
    monkeypatch.setattr(tracks_router, "TAG_EDIT_WAIT_S", 0.2)
    with open_app_client() as client, ThreadPoolExecutor(max_workers=2) as requests:
        track = _add_audio_track(client, tmp_path)
        master_bytes = track.file_path.read_bytes()
        pool = client.app.state.work_pool
        pool.set_budget(0)
        running = pool.acquire(
            WorkLevel.INTERACTIVE, source="upload_check", should_stop=lambda: False
        )
        clock, spy, asked = _watch_the_pool_wait(monkeypatch, pool)
        side = {}
        edit = side_edit = None
        try:
            edit = requests.submit(_master_edit, client, track.uuid_id, track.revision)
            assert spy.entered.wait(5)
            assert _waiting_edits(pool) == 1
            assert not edit.done()
            assert asked[0] == 0.2
            # An edit of the same track, which takes the track lock, completes
            # while this edit waits for its slot.
            side_edit = requests.submit(
                lambda: client.patch(
                    f"/tracks/{track.uuid_id}",
                    json={"base_revision": track.revision, "title": "Side"},
                )
            )
            side["r"] = side_edit.result(timeout=5)
            side["done_while_waiting"] = not edit.done()

            clock.advance(0.2)
            spy.wake_all()
            r = edit.result(timeout=5)
            assert not running.released
        finally:
            # A waiting edit ends at its deadline before the slot is released.
            clock.advance(60.0)
            spy.wake_all()
            wait_for([f for f in (edit, side_edit) if f is not None], timeout=5)
            running.release()
        after = client.app.state.admin_library.get_track_by_uuid(track.uuid_id)

    assert side["done_while_waiting"] is True
    assert side["r"].status_code == 200
    assert r.status_code == 503
    assert r.headers["Retry-After"] == "5"
    assert r.json() == BUSY_BODY
    # Nothing of the busy edit: the row is the side edit's, the file as it was.
    assert after.metadata.title == "Side"
    assert after.revision == side["r"].json()["revision"]
    assert track.file_path.read_bytes() == master_bytes
    assert pool.running == 0


def test_at_a_hard_maximum_of_one_an_edit_behind_a_running_conversion_answers_server_busy(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, open_app_client: OpenAppClient
) -> None:
    monkeypatch.setattr(tracks_router, "TAG_EDIT_WAIT_S", 0.2)
    with (
        open_app_client(env={"WORK_POOL_MAX_SLOTS": "1"}) as client,
        ThreadPoolExecutor(max_workers=1) as requests,
    ):
        track = _add_audio_track(client, tmp_path)
        master_bytes = track.file_path.read_bytes()
        pool = client.app.state.work_pool
        assert pool.hard_maximum == 1
        converting, finish = threading.Event(), threading.Event()

        def conversion(slot: object) -> None:
            converting.set()
            finish.wait(10)

        future = pool.submit(WorkLevel.INTERACTIVE, conversion, source="conversion")
        assert converting.wait(5)
        clock, spy, asked = _watch_the_pool_wait(monkeypatch, pool)
        edit = None
        try:
            edit = requests.submit(_master_edit, client, track.uuid_id, track.revision)
            assert spy.entered.wait(5)
            assert _waiting_edits(pool) == 1
            assert not edit.done()
            assert asked[0] == 0.2

            clock.advance(0.2)
            spy.wake_all()
            r = edit.result(timeout=5)
            assert not future.done()
        finally:
            clock.advance(60.0)
            spy.wake_all()
            wait_for([edit] if edit is not None else [], timeout=5)
            finish.set()
        future.result(timeout=5)
        after = client.app.state.admin_library.get_track_by_uuid(track.uuid_id)

    assert r.status_code == 503
    assert r.headers["Retry-After"] == "5"
    assert r.json() == BUSY_BODY
    assert after.metadata.title == "Old"
    assert after.revision == track.revision
    assert track.file_path.read_bytes() == master_bytes


def test_with_the_watcher_off_the_import_stop_flag_exists_and_ends_a_waiting_edit(
    monkeypatch: pytest.MonkeyPatch, open_app_client: OpenAppClient
) -> None:
    monkeypatch.setattr(tracks_router, "TAG_EDIT_WAIT_S", 60.0)
    with open_app_client(env={"ENABLE_FILE_WATCHER": "false"}) as client:
        stop = client.app.state.import_stop
        assert isinstance(stop, threading.Event)
        assert not stop.is_set()
        pool = client.app.state.work_pool
        pool.set_budget(0)
        running = pool.acquire(
            WorkLevel.INTERACTIVE, source="upload_check", should_stop=lambda: False
        )
        clock, spy, _asked = _watch_the_pool_wait(monkeypatch, pool)
        answers = []
        waiting = None
        with ThreadPoolExecutor(max_workers=1) as requests:
            try:
                waiting = requests.submit(
                    lambda: answers.append(_master_edit(client, str(uuid.uuid4())))
                )
                assert spy.entered.wait(5)
                assert _waiting_edits(pool) == 1
                assert not waiting.done()

                stop.set()
                spy.wake_all()
                done, _ = wait_for([waiting], timeout=5)
                alive = waiting not in done
                assert not running.released
                assert clock.now == 0.0
            finally:
                stop.set()
                spy.wake_all()
                wait_for([waiting] if waiting is not None else [], timeout=5)
                running.release()

    assert not alive
    waiting.result()
    assert answers[0].status_code == 503
    assert answers[0].json() == BUSY_BODY


def test_a_db_only_edit_takes_no_slot(
    monkeypatch: pytest.MonkeyPatch, open_app_client: OpenAppClient, tmp_path: Path
) -> None:
    with open_app_client() as client:
        track = _add_track(client, tmp_path / "music" / "admin" / "Art" / "absent.m4a")
        sources = _record_acquires(monkeypatch, client.app.state.work_pool)

        r = client.patch(
            f"/tracks/{track.uuid_id}", json={"base_revision": track.revision, "title": "New"}
        )

    assert r.status_code == 200
    assert sources == []


@pytest.mark.parametrize("kind", ["wav", "missing"])
def test_an_edit_that_turns_out_database_only_releases_its_slot_at_once(
    kind: str, monkeypatch: pytest.MonkeyPatch, open_app_client: OpenAppClient, tmp_path: Path
) -> None:
    with open_app_client() as client:
        pool = client.app.state.work_pool
        folder = tmp_path / "music" / "admin" / "Art"
        folder.mkdir(parents=True, exist_ok=True)
        if kind == "wav":
            path = folder / "song.wav"
            path.write_bytes(b"RIFF-not-really")
        else:
            path = folder / "gone.m4a"
        track = _add_track(client, path, codec="pcm_s16le" if kind == "wav" else "aac")
        sources = _record_acquires(monkeypatch, pool)
        running_at_write = []
        database = client.app.state.database
        real_write = database.apply_track_metadata_edit

        def write(*args: object, **kwargs: object) -> object:
            running_at_write.append(pool.running)
            return real_write(*args, **kwargs)

        monkeypatch.setattr(database, "apply_track_metadata_edit", write)

        r = _master_edit(client, track.uuid_id, track.revision)

        assert r.status_code == 200
        assert r.json()["master_written"] is False
        assert sources == ["tag_edit"]
        assert running_at_write == [0]
        assert pool.running == 0


_SOME = "00000000-0000-4000-8000-000000000001"


@pytest.mark.parametrize(
    ("raised", "status"),
    [
        (RevisionConflict(_SOME, 1, 7), 409),
        (
            InsufficientStorage(
                "insufficient_storage",
                "The server doesn't have enough free space.",
                needed=2048,
                available=0,
            ),
            507,
        ),
        (TagEditDiskFull(), 507),
        (TrackFileStopsEdit(_SOME, None, NameInUse()), 409),
        (TrackPendingDeletion(_SOME), 409),
        (TrackNotFound(_SOME), 404),
        (RuntimeError("unexpected"), None),
    ],
    ids=[
        "revision-conflict",
        "storage-refused",
        "disk-full",
        "name-in-use",
        "pending-deletion",
        "not-found",
        "unexpected",
    ],
)
def test_every_error_path_releases_the_slot(
    raised: BaseException,
    status: int | None,
    monkeypatch: pytest.MonkeyPatch,
    open_app_client: OpenAppClient,
) -> None:
    with open_app_client() as client:
        pool = client.app.state.work_pool
        handed = []

        def apply_edit(
            self: TrackEditor, *args: object, slot: Slot | None = None, **kwargs: object
        ) -> NoReturn:
            handed.append((slot, must(slot).released, pool.running))
            raise raised

        monkeypatch.setattr(TrackEditor, "apply_edit", apply_edit)

        if status is None:
            with pytest.raises(RuntimeError, match="unexpected"):
                _master_edit(client, _SOME)
        else:
            assert _master_edit(client, _SOME).status_code == status

        assert len(handed) == 1
        slot, released_then, running_then = handed[0]
        assert slot is not None and released_then is False and running_then == 1
        assert slot.released
        assert pool.running == 0


def test_the_busy_body_has_the_keys_of_its_answer_keys_entry(
    monkeypatch: pytest.MonkeyPatch, open_app_client: OpenAppClient
) -> None:
    monkeypatch.setattr(tracks_router, "TAG_EDIT_WAIT_S", 0.05)
    with open_app_client() as client, ThreadPoolExecutor(max_workers=1) as requests:
        pool = client.app.state.work_pool
        pool.set_budget(0)
        running = pool.acquire(
            WorkLevel.INTERACTIVE, source="upload_check", should_stop=lambda: False
        )
        clock, spy, asked = _watch_the_pool_wait(monkeypatch, pool)
        edit = None
        try:
            edit = requests.submit(_master_edit, client, _SOME)
            assert spy.entered.wait(5)
            assert _waiting_edits(pool) == 1
            assert not edit.done()
            assert asked[0] == 0.05

            clock.advance(0.05)
            spy.wake_all()
            r = edit.result(timeout=5)
            assert not running.released
        finally:
            clock.advance(60.0)
            spy.wake_all()
            wait_for([edit] if edit is not None else [], timeout=5)
            running.release()

    assert r.status_code == 503
    entry = json.loads(ANSWER_KEYS_FILE.read_text(encoding="utf-8"))["server_busy"]
    assert sorted(r.json()["detail"]) == entry


@pytest.mark.parametrize(("name", "codec"), [("song.wav", "pcm_s16le"), ("gone.m4a", "aac")])
def test_an_edit_that_cannot_change_the_file_answers_that_it_never_will(
    name: str, codec: str, open_app_client: OpenAppClient, tmp_path: Path
) -> None:
    with open_app_client() as client:
        path = tmp_path / "music" / "admin" / "Art" / name
        path.parent.mkdir(parents=True, exist_ok=True)
        if codec == "pcm_s16le":
            path.write_bytes(b"RIFF-not-really")
        track = _add_track(client, path, codec=codec)

        r = _master_edit(client, track.uuid_id, track.revision)

        assert r.status_code == 200
        assert (r.json()["master_written"], r.json()["master_pending"]) == (False, False)
