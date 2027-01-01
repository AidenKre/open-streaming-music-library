"""A batch edit over the inline limit: accepted at once, run by the worker, and
followed by its batch id. The worker's thread does not run here: a test runs one step
of it itself, but for the one test of the running server."""

import errno
import os
import threading
import uuid
from collections.abc import Callable
from pathlib import Path
from typing import Any, NoReturn, cast

import httpx
import pytest

from app.database.batch_edit_jobs import BatchEditJob, UnendedBatch
from app.database.batch_edits import SavedBatch
from app.database.track_writes import JournalRow
from app.library import permission_folder_error
from app.models.batch_edit import TrackBatchEditRequest
from app.models.track import Track
from app.routers import batch_edit as batch_edit_router
from app.routers import tracks as tracks_router
from app.services import track_editor
from app.services.batch_edit_worker import STOP_LOOK_S, BatchEditWorker, LibraryEditWorker
from app.services.conversion import LibraryFolderUnusable
from app.services.track_edit_errors import batch_file_unreadable
from app.services.track_editor import TrackEditor
from app.services.upload_publish import SimulatedCrash
from tests.batch_edit_rig import URL, Body, FileRig
from tests.conftest import AppClient, OpenAppClient
from tests.owned_database import add_test_user
from tests.pending_deletion import clear_pending_deletion, mark_pending_deletion
from tests.sqlite_helpers import sqlite_error

WAIT_S = 10.0  # Only bounds a failure.


class JobRig(FileRig):
    """A running app whose inline limits are 2 (``inline_limit=None``: the server's own),
    and a batch edit worker with no thread."""

    def __init__(
        self,
        client: AppClient,
        tmp_path: Path,
        monkeypatch: pytest.MonkeyPatch,
        *,
        inline_limit: int | None = 2,
    ) -> None:
        super().__init__(client, tmp_path, monkeypatch)
        if inline_limit is not None:
            self.limit_inline(inline_limit)
        self.worker = self.make_worker()

    def limit_inline(self, tracks: int) -> None:
        """A batch of more tracks runs in the background, with files or without."""
        for name in ("BATCH_EDIT_INLINE_LIMIT", "BATCH_EDIT_INLINE_WRITE_LIMIT"):
            self.patch.setattr(batch_edit_router, name, tracks)

    def make_worker(
        self, *, lock_wait_s: float = STOP_LOOK_S, library_only: bool = False
    ) -> BatchEditWorker:
        state = self.client.app.state
        make = LibraryEditWorker if library_only else BatchEditWorker
        return make(
            self.db,
            track_editor=state.track_editor,
            track_locks=state.track_locks,
            pool=state.work_pool,
            music_library_dir=self.music,
            boot_id=state.boot_id,
            lock_wait_s=lock_wait_s,
        )

    def album(self, album: str = "OK Computer") -> list[Track]:
        """Three tracks of one album with their files, in the order a batch takes them."""
        added = [self.add_file(name, album=album) for name in ("Airbag", "Lucky", "Karma Police")]
        return sorted(added, key=lambda track: track.uuid_id)

    def now(self, tracks: list[Track]) -> list[Track]:
        return [self.track(t.uuid_id) for t in tracks]

    def file_body(self, tracks: list[Track], **parts: object) -> Body:
        return self.body(tracks, write_mode="db_and_master", **parts)

    def accept(self, body: Body) -> None:
        response = self.post(body)
        assert response.status_code == 202, response.text
        assert response.json() == {"batch_id": body["batch_id"]}

    def ask(self, body: Body) -> httpx.Response:
        return self.client.get(f"{URL}/{body['batch_id']}")

    def status(self, body: Body) -> dict[str, Any]:
        response = self.ask(body)
        assert response.status_code == 200, response.text
        return response.json()

    def refusal(self, body: Body) -> tuple[int, Any]:
        """The code and the detail of the error a refused batch ended with."""
        status = self.status(body)
        assert (status["batch_id"], status["status"]) == (body["batch_id"], "refused")
        return status["status_code"], status["detail"]

    def rows(self) -> int:
        [(count,)] = self.sql("SELECT COUNT(*) FROM batch_edit_jobs")
        return count

    def genres(self, tracks: list[Track]) -> list[str | None]:
        return [t.metadata.genre for t in self.now(tracks)]

    def before_the_save(self, hook: Callable[[], object]) -> None:
        """``hook`` runs once, when a batch holds its locks and is about to be saved."""
        save = cast("Callable[..., SavedBatch]", self.db.apply_batch_metadata_edit)

        def hooked(*args: object, **kwargs: object) -> SavedBatch:
            self.patch.setattr(self.db, "apply_batch_metadata_edit", save)
            hook()
            return save(*args, **kwargs)

        self.patch.setattr(self.db, "apply_batch_metadata_edit", hooked)


@pytest.fixture
def jobs(app_client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> JobRig:
    return JobRig(app_client, tmp_path, monkeypatch)


def _error(response: httpx.Response) -> object:
    return error_of(response.json()["detail"])


def error_of(detail: object) -> object:
    return detail["error"] if isinstance(detail, dict) else detail


# --- accepted, and followed to the result -----------------------------------------------


def test_a_batch_at_the_limit_is_answered_and_one_track_more_is_accepted(jobs: JobRig) -> None:
    small = jobs.body(
        [jobs.add("Creep", album="Pablo Honey"), jobs.add("You", album="Pablo Honey")]
    )
    album = jobs.album()
    large = jobs.body(album, genre="Rock")
    woken: list[bool] = []
    jobs.patch.setattr(jobs.worker, "wake", lambda: woken.append(jobs.rows() == 1))

    with jobs.patch.context() as running:
        running.setattr(jobs.client.app.state, "batch_edit_worker", [jobs.worker])
        answered = jobs.post(small | {"genre": "Pop"})
        assert (answered.status_code, answered.json()["changed_count"]) == (200, 2)
        assert woken == []

        jobs.accept(large)

    assert jobs.now(album) == album
    assert woken == [True]  # after the job is there to be found


def test_the_status_goes_from_waiting_through_its_progress_to_the_result(jobs: JobRig) -> None:
    flacs = [jobs.add_file("Airbag"), jobs.add_file("Lucky")]
    wav = jobs.add_file("Karma Police", suffix=".wav")
    tracks = sorted([*flacs, wav], key=lambda t: t.uuid_id)
    body = jobs.file_body(tracks, genre="Rock")
    seen: list[dict[str, Any]] = []
    write = cast("Callable[..., None]", jobs.writer)

    def followed(*args: object, **kwargs: object) -> None:
        seen.append(jobs.status(body))
        write(*args, **kwargs)

    jobs.patch.setattr(track_editor, "write_metadata_tags", followed)
    jobs.before_the_save(lambda: seen.append(jobs.status(body)))
    unsaved = {
        "batch_id": body["batch_id"],
        "track_count": 3,
        "result": None,
    }

    jobs.accept(body)
    assert jobs.status(body) == unsaved | {"status": "waiting", "tracks_prepared": 0}
    assert jobs.worker.process_one() == "done"

    # The WAV needs no copy, so it is ready before the first one is made.
    assert seen == [unsaved | {"status": "running", "tracks_prepared": n} for n in (1, 2, 3)]
    result = {
        "batch_id": body["batch_id"],
        "changed_count": 3,
        "files_pending": 0,
        "renamed_albums": [],
        "tracks": [
            {
                "uuid_id": t.uuid_id,
                "revision": jobs.track(t.uuid_id).revision,
                "master_written": t != wav,
            }
            for t in tracks
        ],
    }
    assert jobs.status(body) == {
        "batch_id": body["batch_id"],
        "status": "saved",
        "track_count": 3,
        "tracks_prepared": 3,
        "result": result,
    }
    assert jobs.genres(tracks) == ["Rock"] * 3
    assert jobs.worker.process_one() == "idle"


def test_the_progress_of_a_large_batch_is_written_a_hundred_times(jobs: JobRig) -> None:
    listed = [{"uuid_id": str(uuid.uuid4()), "base_revision": 1} for _ in range(1_005)]
    jobs.accept({"batch_id": str(uuid.uuid4()), "album_id": 1, "genre": "Rock", "tracks": listed})
    written: list[int] = []

    def edit(*args: object, on_prepared: Callable[[int], None], **kwargs: object) -> None:
        for prepared in range(5, 1_006):
            on_prepared(prepared)

    def record(_job: BatchEditJob, tracks_prepared: int, **kwargs: object) -> None:
        written.append(tracks_prepared)

    jobs.patch.setattr(jobs.client.app.state.track_editor, "apply_batch_edit", edit)
    jobs.patch.setattr(jobs.db, "record_batch_edit_progress", record)

    jobs.worker.process_one()

    assert len(written) <= 101
    assert written[-1] == 1_005  # also when the last step is a short one


def test_a_batch_without_files_is_prepared_before_its_save(jobs: JobRig) -> None:
    body = jobs.body(jobs.album(), genre="Rock")
    seen: list[tuple[str, int]] = []

    def look() -> None:
        status = jobs.status(body)
        seen.append((status["status"], status["tracks_prepared"]))

    jobs.accept(body)
    jobs.before_the_save(look)
    jobs.worker.process_one()

    assert seen == [("running", 3)]


def test_a_batch_is_saved_while_its_files_are_still_swapped_in(jobs: JobRig) -> None:
    body = jobs.file_body(jobs.album(), genre="Rock")
    seen: list[tuple[str, int]] = []
    swap = cast("Callable[..., bool]", TrackEditor._swap_in)

    def followed(*args: object) -> bool:
        status = jobs.status(body)
        seen.append((status["status"], status["result"]["files_pending"]))
        return swap(*args)

    jobs.patch.setattr(TrackEditor, "_swap_in", staticmethod(followed))
    jobs.accept(body)

    jobs.worker.process_one()

    assert seen == [("saved", 3), ("saved", 2), ("saved", 1)]
    assert jobs.status(body)["result"]["files_pending"] == 0


@pytest.mark.parametrize("limit", [2, 3], ids=["background", "inline"])
def test_the_status_counts_the_files_the_server_has_still_to_swap_in(
    jobs: JobRig, limit: int
) -> None:
    jobs.limit_inline(limit)
    done, *late = jobs.album()
    replace = cast("Callable[..., None]", os.replace)

    def refuse(source: Path, target: Path, **kwargs: object) -> None:
        if Path(target) in [t.file_path for t in late]:
            raise OSError(errno.EBUSY, "busy")
        replace(source, target, **kwargs)

    jobs.patch.setattr(os, "replace", refuse)
    body = jobs.file_body([done, *late], genre="Rock")
    assert jobs.post(body).status_code == (202 if limit == 2 else 200)
    jobs.worker.process_one()
    # Another operation's row on a track of the batch is no file of the batch.
    converting = jobs.db.insert_journal_entries(
        [JournalRow("convert", done.uuid_id)], owner_id=jobs.owner
    )[0]

    status = jobs.status(body)
    assert (status["status"], status["result"]["files_pending"]) == ("saved", 2)
    assert {t["uuid_id"]: t["master_written"] for t in status["result"]["tracks"]} == {
        done.uuid_id: True,
        late[0].uuid_id: False,
        late[1].uuid_id: False,
    }

    jobs.db.delete_journal_entry(converting, owner_id=jobs.owner)
    jobs.patch.setattr(os, "replace", replace)
    jobs.recover()

    assert jobs.status(body)["result"]["files_pending"] == 0
    assert all(t["master_written"] for t in jobs.status(body)["result"]["tracks"])


# --- refused ----------------------------------------------------------------------------


def _stale(jobs: JobRig, album: list[Track]) -> tuple[Body, object]:
    body = jobs.file_body(album, genre="Rock")
    edit = {"base_revision": album[1].revision, "title": "Moved on"}
    assert jobs.client.patch(f"/tracks/{album[1].uuid_id}", json=edit).status_code == 200
    current = jobs.track(album[1].uuid_id).revision
    conflicts = [{"uuid_id": album[1].uuid_id, "current_revision": current}]
    return body, {"error": "revision_conflict", "conflicts": conflicts}


def _no_room(jobs: JobRig, album: list[Track]) -> tuple[Body, object]:
    jobs.set_free_space(0)
    return jobs.file_body(album, genre="Rock"), {
        "error": "insufficient_storage",
        "message": "Not enough space. Nothing was changed.",
        "retryable": True,
    }


def _no_access_to_a_file(jobs: JobRig, album: list[Track]) -> tuple[Body, object]:
    jobs.patch.setattr(track_editor, "read_refusal", lambda _path: PermissionError(errno.EACCES))
    stopped = batch_file_unreadable(album[0].uuid_id, album[0].metadata.title)
    return jobs.file_body(album, genre="Rock"), stopped.to_http().detail


def _no_library_folder(jobs: JobRig, album: list[Track]) -> tuple[Body, object]:
    def refuse(*args: object, **kwargs: object) -> NoReturn:
        raise LibraryFolderUnusable

    jobs.patch.setattr(track_editor, "master_is_there", refuse)
    return jobs.file_body(album, genre="Rock"), permission_folder_error().detail


@pytest.mark.parametrize(
    ("refuse", "code"),
    [
        (_stale, 409),
        (_no_access_to_a_file, 500),
        (_no_library_folder, 503),
        (_no_room, 507),
    ],
    ids=["conflict", "no_access", "folder", "full_disk"],
)
def test_the_status_of_a_refused_batch_has_the_reason_the_inline_route_gives(
    jobs: JobRig, refuse: Callable[[JobRig, list[Track]], tuple[Body, object]], code: int
) -> None:
    album = jobs.album()
    body, detail = refuse(jobs, album)
    before = jobs.state()
    jobs.limit_inline(3)
    inline = jobs.post(body)
    assert (inline.status_code, inline.json()["detail"]) == (code, detail)
    jobs.limit_inline(2)

    jobs.accept(body)
    assert jobs.worker.process_one() == "done"

    assert jobs.status(body) == {
        "batch_id": body["batch_id"],
        "status": "refused",
        "status_code": code,
        "detail": detail,
    }
    assert jobs.state() == before


def _conflict(jobs: JobRig, album: list[Track]) -> Callable[[], object]:
    edit = {"base_revision": album[1].revision, "title": "Moved on"}
    assert jobs.client.patch(f"/tracks/{album[1].uuid_id}", json=edit).status_code == 200
    return lambda: None


def _pending_deletion(jobs: JobRig, album: list[Track]) -> Callable[[], object]:
    path = jobs.db.context.database_path
    mark_pending_deletion(path, album[0].uuid_id)
    return lambda: clear_pending_deletion(path, album[0].uuid_id)


def _name_in_use(jobs: JobRig, album: list[Track]) -> Callable[[], object]:
    other = jobs.add_file(album[0].metadata.title or "", album="OKNOTOK")

    def move_away() -> None:
        edit = {
            "base_revision": other.revision,
            "album": "Elsewhere",
            "write_mode": "db_and_master",
        }
        assert jobs.client.patch(f"/tracks/{other.uuid_id}", json=edit).status_code == 200

    return move_away


def _full_disk(jobs: JobRig, album: list[Track]) -> Callable[[], object]:
    jobs.set_free_space(0)
    return lambda: jobs.set_free_space(10**12)


@pytest.mark.parametrize(
    ("spoil", "error"),
    [
        (_conflict, "revision_conflict"),
        (_pending_deletion, "track_pending_deletion"),
        (_name_in_use, "name_in_use"),
        (_full_disk, "insufficient_storage"),
    ],
    ids=["conflict", "deleting", "name", "full_disk"],
)
def test_a_refused_batch_leaves_its_id_free_for_new_base_revisions(
    jobs: JobRig, spoil: Callable[[JobRig, list[Track]], Callable[[], object]], error: str
) -> None:
    album = jobs.album()
    body = jobs.file_body(album, album="OKNOTOK")
    repair = spoil(jobs, album)
    jobs.accept(body)
    jobs.worker.process_one()
    assert error_of(jobs.refusal(body)[1]) == error
    receipt = f"SELECT * FROM operation_receipts WHERE operation_uuid = '{body['batch_id']}'"
    assert jobs.sql(receipt) == []

    repair()
    edit = {"base_revision": jobs.track(album[2].uuid_id).revision, "genre": "Pop"}
    assert jobs.client.patch(f"/tracks/{album[2].uuid_id}", json=edit).status_code == 200
    again = jobs.file_body(jobs.now(album), album="OKNOTOK") | {"batch_id": body["batch_id"]}
    jobs.accept(again)
    assert jobs.status(again)["status"] == "waiting"
    jobs.worker.process_one()

    assert jobs.status(again)["status"] == "saved"
    assert [t.metadata.album for t in jobs.now(album)] == ["OKNOTOK"] * 3


def test_an_error_no_one_expected_ends_the_batch_and_the_next_one_runs(jobs: JobRig) -> None:
    broken, fine = jobs.album(), jobs.album("Kid A")
    first, second = jobs.body(broken, genre="Rock"), jobs.body(fine, genre="Rock")
    jobs.accept(first)
    jobs.accept(second)

    def fail() -> NoReturn:
        raise RuntimeError("no such luck")

    jobs.before_the_save(fail)

    assert [jobs.worker.process_one() for _ in range(2)] == ["done", "done"]

    assert jobs.refusal(first) == (500, "Internal Server Error")
    assert jobs.genres(broken) == [None] * 3
    assert jobs.status(second)["status"] == "saved"


def test_an_error_after_the_save_leaves_the_batch_saved(jobs: JobRig) -> None:
    album = jobs.album()
    body = jobs.body(album, genre="Rock")
    jobs.accept(body)
    save = cast("Callable[..., SavedBatch]", jobs.db.apply_batch_metadata_edit)

    def save_and_fail(*args: object, **kwargs: object) -> NoReturn:
        save(*args, **kwargs)
        raise RuntimeError("too late")

    jobs.patch.setattr(jobs.db, "apply_batch_metadata_edit", save_and_fail)

    jobs.worker.process_one()

    assert jobs.status(body)["status"] == "saved"
    assert jobs.genres(album) == ["Rock"] * 3


def _locked(*args: object, **kwargs: object) -> NoReturn:
    raise sqlite_error("database is locked")


def test_a_busy_database_makes_the_batch_wait_and_never_refuses_it(jobs: JobRig) -> None:
    album = jobs.album()
    body = jobs.body(album, genre="Rock")
    jobs.accept(body)
    with jobs.patch.context() as busy:
        busy.setattr(jobs.db, "apply_batch_metadata_edit", _locked)
        assert jobs.worker.process_one() == "error"
    assert jobs.status(body)["status"] == "running"

    assert jobs.worker.process_one() == "done"

    assert jobs.status(body)["status"] == "saved"


def test_a_refusal_the_database_was_too_busy_for_is_kept_and_written_later(jobs: JobRig) -> None:
    album = jobs.album()
    body, _ = _no_room(jobs, album)
    jobs.accept(body)
    with jobs.patch.context() as busy:
        busy.setattr(jobs.db, "refuse_batch_edit", _locked)
        assert jobs.worker.process_one() == "error"
    # There is room by now: a second run of the edit would be saved.
    jobs.set_free_space(10**12)

    assert jobs.worker.process_one() == "done"

    assert jobs.refusal(body)[0] == 507
    assert jobs.genres(album) == [None] * 3


# --- a stop and a restart ---------------------------------------------------------------


def test_a_restart_before_the_save_changes_nothing_and_the_batch_runs_again(
    open_app_client: OpenAppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    def crash() -> NoReturn:
        raise SimulatedCrash

    with open_app_client() as client:
        jobs = JobRig(client, tmp_path, monkeypatch)
        album = jobs.album()
        files = jobs.files()
        body = jobs.file_body(album, genre="Rock")
        jobs.accept(body)
        jobs.before_the_save(crash)
        with pytest.raises(SimulatedCrash):
            jobs.worker.process_one()
        assert jobs.status(body)["status"] == "running"

    with open_app_client() as client:
        jobs = JobRig(client, tmp_path, monkeypatch)
        status = jobs.status(body)
        assert (status["status"], status["tracks_prepared"]) == ("waiting", 0)
        assert jobs.now(album) == album
        assert jobs.files() == files
        jobs.accept(body)
        assert jobs.rows() == 1

        assert jobs.worker.process_one() == "done"

        assert jobs.status(body)["status"] == "saved"
        assert [jobs.tags(t)["genre"] for t in album] == ["Rock"] * 3


def test_a_restart_after_the_save_changes_nothing_twice(
    open_app_client: OpenAppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    def crash(*args: object) -> NoReturn:
        raise SimulatedCrash

    with open_app_client() as client:
        jobs = JobRig(client, tmp_path, monkeypatch)
        album = jobs.album()
        body = jobs.file_body(album, genre="Rock")
        jobs.accept(body)
        with monkeypatch.context() as stopped:
            stopped.setattr(TrackEditor, "_swap_in", staticmethod(crash))
            with pytest.raises(SimulatedCrash):
                jobs.worker.process_one()
        assert jobs.status(body)["result"]["files_pending"] == 3
        saved = jobs.now(album)

    with open_app_client() as client:
        jobs = JobRig(client, tmp_path, monkeypatch)
        assert jobs.worker.process_one() == "idle"

        status = jobs.status(body)
        assert (status["status"], status["result"]["files_pending"]) == ("saved", 0)
        assert [(t["revision"], t["master_written"]) for t in status["result"]["tracks"]] == [
            (t.revision, True) for t in saved
        ]
        assert [t.revision for t in jobs.now(album)] == [t.revision for t in saved]
        assert [jobs.tags(t)["genre"] for t in album] == ["Rock"] * 3
        resent = jobs.post(body)
        assert (resent.status_code, resent.json()) == (200, status["result"])


def test_a_stop_ends_a_batch_between_two_files_and_leaves_it_to_the_next_start(
    jobs: JobRig,
) -> None:
    album = jobs.album()
    body = jobs.file_body(album, genre="Rock")
    before = jobs.files()
    jobs.accept(body)
    write = cast("Callable[..., None]", jobs.writer)

    def stopped(*args: object, **kwargs: object) -> None:
        write(*args, **kwargs)
        jobs.worker.request_stop()

    jobs.patch.setattr(track_editor, "write_metadata_tags", stopped)

    jobs.worker.process_one()

    assert len(jobs.writer.sources) == 1
    assert (jobs.now(album), jobs.files()) == (album, before)
    assert jobs.status(body)["status"] == "running"
    boot_id = jobs.client.app.state.boot_id
    assert jobs.db.reclaim_batch_edits(boot_id=boot_id) == 0  # its own are not lost
    assert jobs.db.reclaim_batch_edits(boot_id="the next start") == 1
    assert jobs.status(body)["status"] == "waiting"


# --- the same id again, and other ids ---------------------------------------------------


def test_the_same_batch_sent_again_stays_one_job_until_it_has_its_result(jobs: JobRig) -> None:
    album = jobs.album()
    body = jobs.body(album, genre="Rock")
    other = body | {"genre": "Pop"}
    # Few enough tracks to run inline, but the id is taken.
    small = body | {"tracks": body["tracks"][:1]}

    def send_again() -> None:
        jobs.accept(body)
        jobs.accept(body | {"tracks": body["tracks"][::-1]})
        for conflicting in (other, small):
            refused = jobs.post(conflicting)
            assert (refused.status_code, _error(refused)) == (409, "operation_conflict")
        assert jobs.rows() == 1

    jobs.accept(body)
    send_again()
    assert jobs.status(body)["status"] == "waiting"
    during: list[str] = []

    def send_while_it_runs() -> None:
        send_again()
        during.append(jobs.status(body)["status"])

    jobs.before_the_save(send_while_it_runs)
    assert jobs.worker.process_one() == "done"
    assert during == ["running"]
    saved = jobs.now(album)

    ended = jobs.post(body)
    assert (ended.status_code, ended.json()) == (200, jobs.status(body)["result"])
    for conflicting in (other, small):
        assert _error(jobs.post(conflicting)) == "operation_conflict"
    assert jobs.worker.process_one() == "idle"
    assert jobs.now(album) == saved
    assert [t.metadata.genre for t in saved] == ["Rock"] * 3


def test_an_id_that_is_no_batch_of_the_account_is_not_found(jobs: JobRig) -> None:
    sam = add_test_user(jobs.db, "sam")
    sams = [jobs.add(name, owner_id=sam) for name in ("Airbag", "Lucky", "Karma Police")]
    body = jobs.body(sams, genre="Rock")
    upload = {"batch_id": str(uuid.uuid4())}
    jobs.sql(
        "INSERT INTO operation_receipts"
        " (owner_id, operation_uuid, kind, request_hash, created_at, result)"
        f" VALUES ({jobs.owner}, '{upload['batch_id']}', 'upload_commit', '{'a' * 64}', 1, 'x')"
    )
    request = TrackBatchEditRequest.model_validate(body)
    assert jobs.db.accept_batch_edit(request, owner_id=sam) is None

    def assert_not_found(asked: Body) -> None:
        response = jobs.ask(asked)
        assert response.status_code == 404, response.text
        assert response.json()["detail"] == {
            "error": "batch_edit_not_found",
            "message": "Batch edit not found.",
            "retryable": False,
        }

    assert_not_found({"batch_id": str(uuid.uuid4())})
    assert_not_found(upload)
    assert_not_found(body)
    assert jobs.worker.process_one() == "done"
    assert isinstance(jobs.db.get_batch_edit(body["batch_id"], owner_id=sam), SavedBatch)
    assert_not_found(body)


def test_the_list_of_conversions_shows_no_batch_edit(jobs: JobRig) -> None:
    body = jobs.body(jobs.album(), genre="Rock")
    jobs.accept(body)

    seen: list[object] = []

    def look() -> None:
        seen.append(jobs.client.get("/jobs").json())

    look()
    jobs.before_the_save(look)
    jobs.worker.process_one()
    look()

    assert seen == [{"data": [], "nextCursor": None}] * 3


# --- the queue, and what the server does meanwhile ----------------------------------------


def test_batches_run_as_they_came_but_for_an_account_that_is_being_deleted(jobs: JobRig) -> None:
    sam = add_test_user(jobs.db, "sam")
    sams = [jobs.add(name, owner_id=sam) for name in ("Airbag", "Lucky", "Karma Police")]
    waiting = jobs.body(sams, genre="Rock")
    jobs.db.accept_batch_edit(TrackBatchEditRequest.model_validate(waiting), owner_id=sam)
    # The ids sort the other way round.
    first = jobs.body(jobs.album(), genre="Rock") | {"batch_id": f"ffffffff{str(uuid.uuid4())[8:]}"}
    second = jobs.body(jobs.album("Kid A"), genre="Rock") | {
        "batch_id": f"00000000{str(uuid.uuid4())[8:]}"
    }
    jobs.accept(first)
    jobs.accept(second)
    jobs.db.mark_user_deleting(sam, 1)

    assert jobs.worker.process_one() == "done"
    assert [jobs.status(b)["status"] for b in (first, second)] == ["saved", "waiting"]
    assert jobs.worker.process_one() == "done"
    assert jobs.worker.process_one() == "idle"

    assert jobs.db.get_batch_edit(waiting["batch_id"], owner_id=sam) == UnendedBatch(
        "waiting", 3, 0
    )
    assert [jobs.track(t.uuid_id, sam) for t in sams] == sams


def test_a_held_batch_keeps_no_read_waiting_and_a_single_edit_only_so_long(jobs: JobRig) -> None:
    album = jobs.album()
    body = jobs.body(album, genre="Rock")
    jobs.accept(body)
    held, go_on = threading.Event(), threading.Event()

    def hold() -> None:
        held.set()
        go_on.wait(WAIT_S)

    jobs.before_the_save(hold)
    jobs.patch.setattr(tracks_router, "TAG_EDIT_WAIT_S", 0.0)
    batch = threading.Thread(target=jobs.worker.process_one)
    batch.start()
    try:
        assert held.wait(WAIT_S)
        path = f"/tracks/{album[0].uuid_id}"

        read = jobs.client.get(path)
        edit = {"base_revision": album[0].revision, "title": "Mine"}
        refused = jobs.client.patch(path, json=edit)

        assert not go_on.is_set() and batch.is_alive()
        assert (read.status_code, read.json()["revision"]) == (200, album[0].revision)
        assert (refused.status_code, _error(refused)) == (503, "server_busy")
        assert refused.headers["Retry-After"] == "5"
    finally:
        go_on.set()
        batch.join(WAIT_S)
    assert jobs.status(body)["status"] == "saved"
    assert [t.metadata.title for t in jobs.now(album)] == [t.metadata.title for t in album]


def test_the_running_server_takes_an_accepted_batch(
    open_app_client: OpenAppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    ended = threading.Event()
    run = cast("Callable[..., object]", TrackEditor.apply_batch_edit)

    def watched(*args: object, **kwargs: object) -> object:
        try:
            return run(*args, **kwargs)
        finally:
            ended.set()

    monkeypatch.setattr(TrackEditor, "apply_batch_edit", watched)
    with open_app_client(env={"ENABLE_BATCH_EDIT_WORKER": "true"}) as client:
        jobs = JobRig(client, tmp_path, monkeypatch)
        workers = client.app.state.batch_edit_worker
        album = jobs.album()
        body = jobs.file_body(album, album="OKNOTOK")

        jobs.accept(body)

        assert ended.wait(WAIT_S)
        assert jobs.status(body)["status"] == "saved"
        assert [jobs.tags(t)["album"] for t in album] == ["OKNOTOK"] * 3
        assert all(worker.is_alive() for worker in workers)
    assert not any(worker.is_alive() for worker in workers)
