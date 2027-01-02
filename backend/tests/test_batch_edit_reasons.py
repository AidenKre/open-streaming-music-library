"""What a batch edit that cannot be saved says: whether it can ever be saved, the folder the
server may not write to, and the conflict with an edit that is not saved yet."""

import errno
import os
import threading
from collections.abc import Callable, Iterator
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from typing import cast

import pytest

from app.database.tracks import EditApplied
from app.models.track import Track
from app.services import metadata, track_editor
from app.services.ffmpeg_runner import CaptureResult, CaptureTimeout, FfmpegError
from app.services.metadata import TagReadbackError, TagWriteError, write_metadata_tags
from app.services.worker_thread import StepOutcome
from tests.conftest import OpenAppClient
from tests.sqlite_helpers import sqlite_error
from tests.test_batch_edit_jobs import WAIT_S
from tests.test_batch_edit_turns import NOTHING, ONE_SLOT
from tests.test_batch_edit_waits import WaitRig


@pytest.fixture
def jobs(
    open_app_client: OpenAppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> Iterator[WaitRig]:
    with open_app_client(env=ONE_SLOT) as client:
        yield WaitRig(client, tmp_path, monkeypatch)


def _refused(jobs: WaitRig, tracks: list[Track], **fields: object) -> tuple[int, dict[str, object]]:
    """The code and the detail that an edit of ``tracks`` with their files ends with."""
    body = jobs.file_body(tracks, **fields)
    jobs.accept(body)
    assert jobs.worker.process_one() == "done"
    return jobs.refusal(body)


# --- a file that cannot be written --------------------------------------------------------


type Write = Callable[[str], TagWriteError]


@pytest.fixture
def write(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Write:
    """Writes the tags of ``tmp_path / "in.flac"`` into ``tmp_path / "staging"`` with a tool
    that fails with the category it is given."""
    (tmp_path / "in.flac").write_bytes(b"audio")
    (tmp_path / "staging").mkdir()

    def write(category: str) -> TagWriteError:
        def fail(*args: object, **kwargs: object) -> None:
            raise FfmpegError("ffmpeg failed", category=category)

        monkeypatch.setattr(metadata, "run_ffmpeg", fail)
        with pytest.raises(TagWriteError) as failed:
            write_metadata_tags(
                tmp_path / "in.flac", tmp_path / "staging" / "out.flac", {"title": "B"}
            )
        return failed.value

    return write


def test_only_a_failure_that_comes_from_the_file_is_final(write: Write) -> None:
    # 243 no access, 244 no memory, 251 read error, 254 no such file, 255 told to stop.
    exits = (1, 126, 127, 183, 234, 243, 244, 251, 254, 255)
    others = ("no output", "timed out", "killed", "not found", "could not start", "disk full")
    categories = [*(f"exit {code}" for code in exits), *others]

    assert [category for category in categories if write(category).is_final] == [
        "exit 1",
        "exit 183",
        "exit 234",
        "no output",
    ]
    assert not TagWriteError("tag write failed").is_final


def test_a_failure_is_not_final_once_the_file_has_gone(write: Write, tmp_path: Path) -> None:
    (tmp_path / "in.flac").unlink()

    assert not write("exit 1").is_final


def test_a_failure_is_not_final_once_the_staging_folder_has_gone(
    write: Write, tmp_path: Path
) -> None:
    (tmp_path / "staging").rmdir()

    assert not write("exit 1").is_final


def test_a_copy_the_probe_refuses_is_final_and_one_it_had_no_time_for_is_not(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    source, dest = tmp_path / "in.flac", tmp_path / "out.flac"
    source.write_bytes(b"audio")
    monkeypatch.setattr(metadata, "run_ffmpeg", lambda _cmd, out, **_: out.write_bytes(b"copy"))

    def write(probe: Callable[..., CaptureResult]) -> TagReadbackError:
        monkeypatch.setattr(metadata, "run_capture", probe)
        with pytest.raises(TagReadbackError) as failed:
            write_metadata_tags(source, dest, {"title": "B"})
        assert not dest.exists()
        return failed.value

    def no_time(*args: object, **kwargs: object) -> CaptureResult:
        raise CaptureTimeout("ffprobe did not finish")

    refused = write(lambda *_args, **_kwargs: CaptureResult(1, b"{\n\n}\n", ""))

    assert (refused.is_final, write(no_time).is_final) == (True, False)


def test_a_file_the_tool_refuses_ends_the_batch_for_good_and_a_time_limit_does_not(
    jobs: WaitRig,
) -> None:
    album = [jobs.add_file("Airbag"), jobs.add_file("Lucky"), jobs.add_file("Electioneering")]
    before = jobs.library()

    def refusal(*, is_final: bool) -> tuple[int, dict[str, object]]:
        error = TagWriteError("tag write failed", is_final=is_final)
        jobs.writer.fails[Path(album[1].file_path)] = error
        return _refused(jobs, album, genre="Rock")

    assert refusal(is_final=True) == (
        422,
        {
            "error": "master_write_failed",
            "message": 'The new tags can\'t be written to the file of "Lucky".'
            " Nothing was changed.",
            "retryable": False,
            "uuid_id": album[1].uuid_id,
        },
    )
    code, detail = refusal(is_final=False)
    assert (code, detail["error"], detail["retryable"]) == (500, "master_write_failed", True)
    assert '"Lucky"' in str(detail["message"])
    assert (jobs.library(), jobs.left_over()) == (before, NOTHING)


def test_a_failure_during_a_stop_of_the_server_leaves_the_batch_to_the_next_start(
    jobs: WaitRig,
) -> None:
    album = jobs.album()
    body = jobs.file_body(album, genre="Rock")
    jobs.accept(body)

    def stopped(*args: object, **kwargs: object) -> None:
        jobs.worker.request_stop()
        raise TagWriteError("tag write failed", is_final=True)

    with jobs.patch.context() as during_the_stop:
        during_the_stop.setattr(track_editor, "write_metadata_tags", stopped)
        assert jobs.worker.process_one() is StepOutcome.IDLE

    assert jobs.status(body)["status"] == "running"
    assert jobs.left_over() == NOTHING


# --- a folder the server may not write to -------------------------------------------------


def test_a_batch_in_the_background_names_the_track_behind_a_link(
    jobs: WaitRig, tmp_path: Path
) -> None:
    tracks = jobs.album()
    source = jobs.path(tracks[1])
    (tmp_path / "outside").mkdir()
    source.rename(tmp_path / "outside" / source.name)
    source.symlink_to(tmp_path / "outside" / source.name)

    code, detail = _refused(jobs, tracks, genre="Rock")

    assert (code, detail["error"], detail["uuid_id"]) == (
        422,
        "track_outside_library",
        tracks[1].uuid_id,
    )


def test_a_new_folder_the_server_may_not_write_to_is_named_as_that(jobs: WaitRig) -> None:
    album = jobs.album()
    before = jobs.library()
    replace = Path.replace

    def refuse(source: Path, target: str | os.PathLike[str]) -> Path:
        if Path(target) == jobs.folder / "Radiohead" / "OKNOTOK" / Path(album[1].file_path).name:
            # As the system raises it: the refusal names the staged copy first.
            raise PermissionError(errno.EACCES, "Denied", str(source), None, str(target))
        return replace(source, target)

    jobs.patch.setattr(Path, "replace", refuse)

    assert _refused(jobs, album, album="OKNOTOK") == (
        500,
        {
            "error": "track_folder_not_writable",
            "message": "The server doesn't have permission to write to the folder where the file"
            f' of "{album[1].metadata.title}" would go. The server\'s admin needs to fix it.'
            " Nothing was changed.",
            "retryable": False,
            "uuid_id": album[1].uuid_id,
        },
    )
    assert (jobs.library(), jobs.left_over()) == (before, NOTHING)


# --- a file in the way of a new one -------------------------------------------------------


class _UnsavedEdit:
    """An edit that moves ``track`` to the album OKNOTOK and is held right before its save
    until a batch waits for the track. ``save`` stands in for the save when given."""

    def __init__(
        self, jobs: WaitRig, track: Track, save: Callable[..., EditApplied] | None
    ) -> None:
        self._jobs, self._track = jobs, track
        self._placed, self.go_on = threading.Event(), threading.Event()
        self.thread = ThreadPoolExecutor(max_workers=1)
        real = cast("Callable[..., EditApplied]", jobs.db.apply_track_metadata_edit)
        wait = jobs.locks.wait_until_free

        def held(*args: object, **kwargs: object) -> EditApplied:
            self._placed.set()
            assert self.go_on.wait(WAIT_S)
            return (save or real)(*args, **kwargs)

        def waited(*args: object) -> None:
            self.go_on.set()
            cast("Callable[..., None]", wait)(*args)

        jobs.patch.setattr(jobs.db, "apply_track_metadata_edit", held)
        jobs.patch.setattr(jobs.locks, "wait_until_free", waited)

    def place(self) -> None:
        """Returns once the file is at its new place."""
        self.answer = self.thread.submit(
            self._jobs.edit, self._track, album="OKNOTOK", write_mode="db_and_master"
        )
        assert self._placed.wait(WAIT_S)


def _edit_during_the_last_look(
    jobs: WaitRig, album: list[Track], save: Callable[..., EditApplied] | None = None
) -> tuple[int, dict[str, object]]:
    """The answer to an edit of the first track of ``album``, whose file is placed and not
    saved when a batch has looked at them all, and where that batch stands."""
    edit = _UnsavedEdit(jobs, album[0], save)
    jobs.during_each_look(lambda path: path == album[-1].file_path and edit.place())
    body = jobs.file_body(album, album="OKNOTOK")
    jobs.accept(body)
    try:
        assert jobs.worker.process_one() == "done"
    finally:
        edit.go_on.set()
        edit.thread.shutdown()
    return edit.answer.result().status_code, jobs.status(body)


def test_a_file_placed_by_an_edit_that_is_then_saved_is_a_conflict_with_its_track(
    jobs: WaitRig,
) -> None:
    album = jobs.album()

    code, status = _edit_during_the_last_look(jobs, album)

    assert code == 200
    current = jobs.track(album[0].uuid_id).revision
    assert (status["status_code"], status["detail"]) == (
        409,
        {
            "error": "revision_conflict",
            "conflicts": [{"uuid_id": album[0].uuid_id, "current_revision": current}],
        },
    )
    assert jobs.now(album[1:]) == album[1:]
    assert jobs.left_over() == NOTHING


def test_a_file_placed_by_an_edit_that_is_not_saved_in_the_end_does_not_stop_the_batch(
    jobs: WaitRig,
) -> None:
    album = jobs.album()

    def fail(*args: object, **kwargs: object) -> EditApplied:
        raise sqlite_error("database is locked")

    code, status = _edit_during_the_last_look(jobs, album, fail)

    assert (code, status["status"]) == (503, "saved")
    assert [t.metadata.album for t in jobs.now(album)] == ["OKNOTOK"] * 3
    assert [jobs.tags(t)["album"] for t in album] == ["OKNOTOK"] * 3
    assert jobs.left_over() == NOTHING


def test_a_strangers_file_is_still_in_the_way_after_the_wait_for_a_listed_track(
    jobs: WaitRig,
) -> None:
    album = jobs.album()
    stray = jobs.folder / "Radiohead" / "OKNOTOK" / Path(album[1].file_path).name
    stray.parent.mkdir()
    stray.write_bytes(b"stray")
    waits: list[list[int]] = []

    def use_the_first(path: Path) -> None:
        if path == album[-1].file_path:
            jobs.in_use(album[0], lambda: waits.append(jobs.locked(album)))

    jobs.during_each_look(use_the_first)

    assert _refused(jobs, album, album="OKNOTOK") == (
        409,
        {
            "error": "name_in_use",
            "message": f'A file is already where the file of "{album[1].metadata.title}" would go.'
            " Nothing was changed.",
            "retryable": False,
            "uuid_id": album[1].uuid_id,
        },
    )
    assert waits == [[0]]
    assert stray.read_bytes() == b"stray"
    assert (jobs.writer.sources, jobs.left_over()) == ([], NOTHING)
