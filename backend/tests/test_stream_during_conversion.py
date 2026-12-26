"""A conversion that keeps the track's path is saved before its new file is in
place. A stream in that moment never gets the old audio as the converted one."""

import os
import sqlite3
import threading
from collections.abc import Callable, Iterator
from contextlib import AbstractContextManager, contextmanager
from pathlib import Path
from typing import NoReturn

import httpx
import pytest

from app.models.track import Track
from app.services import conversion, track_source
from app.services.ffmpeg_runner import NO_OPTIONS, ToolOptions
from tests.batch_edit_rig import FileRig
from tests.conftest import AppClient
from tests.jobs_api_fixtures import _hold_worker, _post_job
from tests.lossy_conversion_fixtures import install_lossy_conversion_tools
from tests.replace_matrix_rig import master
from tests.rows import track_of

OLD = b"the lossless original|{}"
NEW = master("A", "Airbag", "Radiohead")


class SwapRig(FileRig):
    """An ALAC track, its conversion to AAC, and the moment before the swap of its file."""

    def __init__(self, client: AppClient, tmp_path: Path, patch: pytest.MonkeyPatch) -> None:
        super().__init__(client, tmp_path, patch)
        self.jobs = _hold_worker(client)
        install_lossy_conversion_tools(patch, client.app.state.conversion_orchestrator)
        patch.setattr(client.app.state.encoder_coordinator, "transcode_fn", _encode)
        self.waits: list[float] = []
        track = track_of(
            self.folder / "Radiohead" / "OK Computer" / "Airbag.m4a",
            codec="alac",
            bitrate_kbps=900.0,
            write=OLD,
        )
        assert self.db.add_track(track, owner_id=self.owner)
        self.before: Track = self.track(track.uuid_id)

    def stream(self, version: int | None = None, quality: str | None = None) -> httpx.Response:
        asked = {"v": version, "quality": quality}
        return self.client.get(
            f"/tracks/{self.before.uuid_id}/stream",
            params={name: value for name, value in asked.items() if value is not None},
        )

    @contextmanager
    def held_swap(self) -> Iterator[Callable[[], None]]:
        """The conversion runs in its own thread and is saved, and its new file is
        held back until the function this gives is called, or the block ends."""
        saved, go = threading.Event(), threading.Event()
        replace = os.replace

        def held(source: str | Path, dest: str | Path) -> None:
            if Path(dest) == self.path(self.before):
                saved.set()
                assert go.wait(30)
            replace(source, dest)

        self.patch.setattr(os, "replace", held)
        posted = _post_job(self.client, self.before.uuid_id, "aac", self.before.revision, 192)
        assert posted.status_code in (200, 202), posted.text
        worker = threading.Thread(target=self.jobs.run_last)
        worker.start()
        try:
            assert saved.wait(30)
            yield go.set
        finally:
            go.set()
            worker.join(30)

    def leave_swap_undone(self) -> None:
        """The conversion is saved, its new file cannot be put in place, and the
        change cannot be taken back: both wait for the next start."""
        replace = os.replace

        def refused(source: str | Path, dest: str | Path) -> None:
            if Path(dest) == self.path(self.before):
                raise OSError("the new file could not be put in place")
            replace(source, dest)

        def busy(*_args: object, **_facts: object) -> NoReturn:
            raise sqlite3.OperationalError("database is locked")

        with self.patch.context() as faults:
            faults.setattr(os, "replace", refused)
            faults.setattr(self.db, "undo_inplace_conversion", busy)
            posted = _post_job(self.client, self.before.uuid_id, "aac", self.before.revision, 192)
            assert posted.status_code in (200, 202), posted.text
            self.jobs.run_last()
        assert self.path(self.before).read_bytes() == OLD
        assert self.db.has_journal_entry_for_uuid(self.before.uuid_id, owner_id=self.owner)

    def on_wait(self, action: Callable[[], None], *, for_real_s: float) -> None:
        """At a request's wait for the track, note its limit and do ``action``; the
        wait then ends after ``for_real_s`` at the latest."""
        locks = self.client.app.state.track_locks
        lock_all = locks.lock_all

        def noted(keys: tuple[str, ...], timeout_s: float) -> AbstractContextManager[None]:
            self.waits.append(timeout_s)
            action()
            return lock_all(keys, for_real_s)

        self.patch.setattr(locks, "lock_all", noted)


def _encode(source: Path, dest: Path, bitrate: int, options: ToolOptions = NO_OPTIONS) -> bool:
    dest.write_bytes(b"encoded:" + source.read_bytes())
    return True


@pytest.fixture
def rig(app_client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> SwapRig:
    return SwapRig(app_client, tmp_path, monkeypatch)


def _assert_told_to_try_again(response: httpx.Response) -> None:
    assert response.status_code == 503
    assert response.headers["Retry-After"] == "1"
    assert response.json()["detail"] == {
        "error": "track_file_changing",
        "message": "The track's file is changing on the server. Try again in a moment.",
        "retryable": True,
        "retry_after_s": 1,
    }


@pytest.mark.parametrize("version", [None, 2], ids=["download", "stream"])
def test_a_request_during_the_swap_waits_for_the_converted_file(
    rig: SwapRig, version: int | None
) -> None:
    with rig.held_swap() as finish:
        rig.on_wait(finish, for_real_s=30)
        response = rig.stream(version)

    assert (response.status_code, response.content) == (200, NEW)
    assert response.headers["X-Audio-Codec"] == "aac"
    assert response.headers["X-Track-Revision"] == str(rig.track(rig.before.uuid_id).revision)
    assert rig.waits == [2.0]


def test_a_request_that_starts_again_after_the_swap_is_not_refused_by_the_clean_up(
    rig: SwapRig,
) -> None:
    orchestrator = rig.client.app.state.conversion_orchestrator
    clean_up = orchestrator._clean_up
    go, cleaned, tries = threading.Event(), threading.Event(), list[int]()

    def held(run: object, reservation: int) -> None:
        assert go.wait(30)
        clean_up(run, reservation)
        cleaned.set()

    def clean_up_during_the_second_try(track: Track) -> None:
        tries.append(track.revision)
        if len(tries) == 2:
            go.set()
            assert cleaned.wait(30)

    rig.patch.setattr(orchestrator, "_clean_up", held)
    rig.patch.setattr(track_source, "_after_row_read", clean_up_during_the_second_try)
    with rig.held_swap() as finish:
        rig.on_wait(finish, for_real_s=30)
        response = rig.stream()

    assert (response.status_code, response.content) == (200, NEW)
    assert len(tries) == 2


@pytest.mark.parametrize("version", [None, 2], ids=["download", "stream"])
def test_a_swap_that_takes_longer_than_the_wait_is_answered_with_try_again(
    rig: SwapRig, version: int | None
) -> None:
    def unwritten(*_args: object, **_facts: object) -> NoReturn:
        raise sqlite3.OperationalError("the identity could not be written")

    rig.patch.setattr(rig.db, "write_conversion_identity", unwritten)
    rig.on_wait(lambda: None, for_real_s=0)
    with rig.held_swap():
        _assert_told_to_try_again(rig.stream(version))
        assert rig.waits == [2.0]
        assert rig.path(rig.before).read_bytes() == OLD

    # The journal row is kept, but the file it names is in place: nothing is changing.
    assert rig.db.has_journal_entry_for_uuid(rig.before.uuid_id, owner_id=rig.owner)
    assert rig.stream(version).content == NEW


def test_a_converted_stream_of_the_new_version_never_gets_the_old_sound(rig: SwapRig) -> None:
    old_sound = b"encoded:" + OLD
    assert rig.stream(1, quality="128").content == old_sound

    with rig.held_swap():
        _assert_told_to_try_again(rig.stream(2, quality="128"))
        unnamed = rig.stream(quality="128")
    saved = rig.track(rig.before.uuid_id).revision

    # A download names no version: it is told that what it got is from before.
    assert unnamed.content == old_sound
    assert int(unnamed.headers["X-Track-Revision"]) < saved
    after = rig.stream(2, quality="128")
    assert (after.content, after.headers["X-Track-Revision"]) == (b"encoded:" + NEW, str(saved))


@contextmanager
def _held_after_the_swap(rig: SwapRig) -> Iterator[Callable[[], None]]:
    """The new file is in place, and the encode of the old one is still kept until
    the function this gives is called, or the block ends."""
    assert rig.stream(1, quality="128").content == b"encoded:" + OLD
    in_place, go = threading.Event(), threading.Event()
    flush = conversion.flush_move

    def held(dest: Path, source: Path) -> None:
        in_place.set()
        assert go.wait(30)
        flush(dest, source)

    rig.patch.setattr(conversion, "flush_move", held)
    with rig.held_swap() as finish:
        finish()
        try:
            assert in_place.wait(30)
            yield go.set
        finally:
            go.set()


def test_a_converted_stream_waits_until_the_old_sound_is_dropped(rig: SwapRig) -> None:
    with _held_after_the_swap(rig) as drop:
        rig.on_wait(drop, for_real_s=30)
        response = rig.stream(2, quality="128")

    assert (response.status_code, response.content) == (200, b"encoded:" + NEW)
    assert rig.waits == [2.0]


def test_a_converted_stream_is_told_to_try_again_while_the_old_sound_is_still_kept(
    rig: SwapRig,
) -> None:
    with _held_after_the_swap(rig):
        rig.on_wait(lambda: None, for_real_s=0)
        _assert_told_to_try_again(rig.stream(2, quality="128"))
        assert rig.waits == [2.0]

    assert rig.stream(2, quality="128").content == b"encoded:" + NEW


@pytest.mark.parametrize("quality", [None, "320"], ids=["original", "a preset above its bitrate"])
@pytest.mark.parametrize("version", [None, 2], ids=["download", "stream"])
def test_a_converted_file_that_nobody_is_about_to_put_in_place_is_sent_from_where_it_is(
    rig: SwapRig, version: int | None, quality: str | None
) -> None:
    rig.leave_swap_undone()
    response = rig.stream(version, quality)

    assert (response.status_code, response.content) == (200, NEW)
    assert response.headers["X-Audio-Codec"] == "aac"
    row = rig.track(rig.before.uuid_id)
    assert response.headers["X-Audio-Bitrate-Kbps"] == f"{row.metadata.bitrate_kbps:.0f}"
    assert response.headers["X-Track-Revision"] == str(row.revision)


def test_a_converted_stream_gets_the_new_sound_when_the_swap_ends_while_it_is_looked_at(
    rig: SwapRig,
) -> None:
    with rig.held_swap() as finish:
        rig.on_wait(finish, for_real_s=30)
        response = rig.stream(2, quality="128")

    assert (response.status_code, response.content) == (200, b"encoded:" + NEW)


def test_while_the_track_is_busy_its_waiting_converted_file_is_not_sent(rig: SwapRig) -> None:
    rig.leave_swap_undone()
    rig.on_wait(lambda: None, for_real_s=0)
    with rig.client.app.state.track_locks.lock(rig.before.uuid_id):
        _assert_told_to_try_again(rig.stream(2))
        _assert_told_to_try_again(rig.stream(2, quality="128"))


def test_a_converted_stream_is_told_that_only_the_next_start_puts_the_new_file_in_place(
    rig: SwapRig,
) -> None:
    rig.leave_swap_undone()
    response = rig.stream(2, quality="128")

    assert response.status_code == 503
    assert "Retry-After" not in response.headers
    assert response.json()["detail"] == {
        "error": "track_file_waits_for_restart",
        "message": "The track's converted file is put in place when the server is next started."
        " Until then it cannot be played in this quality.",
        "retryable": False,
    }

    # A download names no version: it is told that what it got is from before.
    unnamed = rig.stream(quality="128")
    assert unnamed.content == b"encoded:" + OLD
    saved = rig.track(rig.before.uuid_id).revision
    assert int(unnamed.headers["X-Track-Revision"]) < saved
