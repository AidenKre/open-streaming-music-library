"""A background batch edit that writes files, on a server with one work slot: it takes
the slot and one track's lock for each file, and every lock for its save."""

import random
import threading
from collections.abc import Callable, Iterator
from pathlib import Path
from typing import cast

import httpx
import pytest

from app.database.track_writes import AudioColumns, ConversionResult, JournalRow
from app.models.track import Track
from app.routers import batch_edit as batch_edit_router
from app.routers import tracks as tracks_router
from app.services import track_editor
from app.services.work_pool import Slot, WorkLevel
from tests.conftest import AppClient, OpenAppClient, on_own_thread
from tests.pending_deletion import clear_pending_deletion, mark_pending_deletion
from tests.pool_rig import spy_pool_condition
from tests.rows import must
from tests.test_batch_edit_jobs import WAIT_S, JobRig, error_of

ONE_SLOT = {"WORK_POOL_MAX_SLOTS": "1", "WORK_POOL_SLOTS": "1", "WORK_POOL_ADAPTIVE": "false"}


class TurnRig(JobRig):
    """The batch worker of ``JobRig``, with tag edits that never wait for a slot or a lock."""

    def __init__(
        self,
        client: AppClient,
        tmp_path: Path,
        monkeypatch: pytest.MonkeyPatch,
        *,
        inline_limit: int | None = 2,
    ) -> None:
        super().__init__(client, tmp_path, monkeypatch, inline_limit=inline_limit)
        monkeypatch.setattr(tracks_router, "TAG_EDIT_WAIT_S", 0.0)
        monkeypatch.setattr(batch_edit_router, "TAG_EDIT_WAIT_S", 0.0)
        self.pool = client.app.state.work_pool
        self.locks = client.app.state.track_locks

    def edit(self, track: Track, **fields: object) -> httpx.Response:
        """An edit of the one track as it is now."""
        body = {"base_revision": self.track(track.uuid_id).revision, **fields}
        return self.client.patch(f"/tracks/{track.uuid_id}", json=body)

    def after_each_file(self, hook: Callable[[int], object]) -> None:
        """``hook`` runs with the number of prepared tracks each time a batch reports it."""
        record = cast("Callable[..., None]", self.db.record_batch_edit_progress)

        def recorded(job: object, prepared: int, **kwargs: object) -> None:
            record(job, prepared, **kwargs)
            hook(prepared)

        self.patch.setattr(self.db, "record_batch_edit_progress", recorded)

    def during_each_copy(self, hook: Callable[[Path], object]) -> None:
        """``hook`` runs with the path of each file while its copy is made."""
        write = cast("Callable[..., None]", self.writer)

        def followed(source: Path, *args: object, **kwargs: object) -> None:
            write(source, *args, **kwargs)
            hook(source)

        self.patch.setattr(track_editor, "write_metadata_tags", followed)

    def during_each_look(self, hook: Callable[[Path], object]) -> None:
        """``hook`` runs with the path of each file while a batch looks at it."""
        readable = track_editor.read_refusal

        def looked(path: Path) -> PermissionError | None:
            hook(path)
            return readable(path)

        self.patch.setattr(track_editor, "read_refusal", looked)

    def locked(self, tracks: list[Track]) -> list[int]:
        """The places in ``tracks`` of those whose lock is held."""
        return [n for n, t in enumerate(tracks) if self.locks.lock_for(t.uuid_id).locked()]

    def library(self) -> tuple[object, ...]:
        """What an edit changes: the tracks, their files and the unfinished file operations."""
        files = {name: data for name, data in self.files().items() if name not in self.staged()}
        tables = ("tracks", "trackmetadata", "edit_journal")
        return files, *(self.sql(f"SELECT * FROM {table} ORDER BY 1, 2") for table in tables)

    def left_over(self) -> tuple[list[str], list[tuple[object, ...]], int]:
        """The staged copies, the reserved room and the slots that are still there."""
        return self.staged(), self.sql("SELECT * FROM storage_reservations"), self.pool.running


NOTHING = ([], [], 0)


@pytest.fixture
def jobs(
    open_app_client: OpenAppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> Iterator[TurnRig]:
    with open_app_client(env=ONE_SLOT) as client:
        yield TurnRig(client, tmp_path, monkeypatch)


# --- what a batch holds, and who goes first -----------------------------------------------


def test_another_tracks_file_is_written_while_a_batch_prepares_its_own(jobs: TurnRig) -> None:
    album = jobs.album()
    during, between = (jobs.add_file(name, album="Pablo Honey") for name in ("Creep", "You"))
    body = jobs.file_body(album, genre="Rock")
    answers: list[tuple[int, str, int]] = []

    def edit(track: Track) -> None:
        answer = jobs.edit(track, genre="Grunge", write_mode="db_and_master")
        status = jobs.status(body)
        answers.append((answer.status_code, status["status"], status["tracks_prepared"]))

    jobs.during_each_copy(lambda source: source == album[0].file_path and edit(during))
    jobs.after_each_file(lambda prepared: prepared == 1 and edit(between))
    jobs.accept(body)

    jobs.worker.process_one()

    assert answers == [(200, "running", 0), (200, "running", 1)]
    assert jobs.writer.sources == [
        t.file_path for t in (album[0], during, between, album[1], album[2])
    ]
    assert [jobs.tags(t)["genre"] for t in (during, between)] == ["Grunge"] * 2
    assert jobs.status(body)["status"] == "saved"
    assert [jobs.tags(t)["genre"] for t in album] == ["Rock"] * 3


def test_a_batch_holds_one_slot_and_one_lock_per_file_and_every_lock_only_to_save(
    jobs: TurnRig,
) -> None:
    album = jobs.album()
    held: list[tuple[str, int, list[int]]] = []

    def look(step: str) -> None:
        held.append((step, jobs.pool.running, jobs.locked(album)))

    jobs.during_each_look(lambda _path: look("plan"))
    jobs.during_each_copy(lambda _source: look("copy"))
    jobs.after_each_file(lambda _prepared: look("between"))
    jobs.before_the_save(lambda: look("save"))
    jobs.accept(jobs.file_body(album, genre="Rock"))

    jobs.worker.process_one()

    assert held == [
        ("plan", 0, [0]),
        ("plan", 0, [1]),
        ("plan", 0, [2]),
        ("copy", 1, [0]),
        ("between", 0, []),
        ("copy", 1, [1]),
        ("between", 0, []),
        ("copy", 1, [2]),
        ("between", 0, []),
        ("save", 0, [0, 1, 2]),
    ]
    slots = cast("list[Slot]", jobs.writer.slots)
    assert [(s.source, s.level) for s in slots] == [("batch_edit", WorkLevel.BULK)] * 3
    assert (jobs.locked(album), jobs.left_over()) == ([], NOTHING)


# --- a listed track that changes meanwhile ------------------------------------------------


def _edited(jobs: TurnRig, album: list[Track]) -> None:
    jobs.edit(album[0], title="Moved on")


def _moved_to_the_batchs_own_path(jobs: TurnRig, album: list[Track]) -> None:
    jobs.edit(album[0], album="OKNOTOK", write_mode="db_and_master")


def _converted(jobs: TurnRig, album: list[Track]) -> None:
    track, owner = album[0], jobs.owner
    new = Path(track.file_path).with_suffix(".m4a")
    with jobs.locks.lock_all([track.uuid_id], 0.0):
        job = jobs.db.insert_conversion_job(track.uuid_id, "aac", "m4a", 256, owner_id=owner)
        assert jobs.db.mark_conversion_job_running(job, owner_id=owner)
        Path(track.file_path).rename(new)
        result = ConversionResult(AudioColumns("aac", 256.0, 44100, 2), file_path=str(new))
        jobs.db.complete_conversion_job(
            job, track.uuid_id, result=result, owner_id=owner, file_size=None
        )


def _moved_before_its_copy(jobs: TurnRig, album: list[Track]) -> None:
    jobs.edit(album[1], album="Elsewhere", write_mode="db_and_master")


def _deleting_before_its_copy(jobs: TurnRig, album: list[Track]) -> None:
    track = album[1]
    with jobs.locks.lock_all([track.uuid_id], 0.0):
        mark_pending_deletion(jobs.db.context.database_path, track.uuid_id)
        Path(track.file_path).rename(jobs.music.parent / "quarantined")


def _file_operation_unfinished(jobs: TurnRig, album: list[Track]) -> None:
    # Its old file is still there, and only the next start may delete it.
    track, old = album[0], jobs.folder / "old.flac"
    with jobs.locks.lock_all([track.uuid_id], 0.0):
        old.write_bytes(b"old|{}")
        jobs.db.insert_journal_entries(
            [JournalRow("convert", track.uuid_id, str(old), str(track.file_path))],
            owner_id=jobs.owner,
        )


@pytest.mark.parametrize(
    ("change", "copies", "code", "error"),
    [
        (_edited, 1, 409, "revision_conflict"),
        (_moved_to_the_batchs_own_path, 1, 409, "revision_conflict"),
        (_converted, 1, 409, "revision_conflict"),
        (_moved_before_its_copy, 1, 409, "revision_conflict"),
        (_deleting_before_its_copy, 1, 409, "track_pending_deletion"),
        (_file_operation_unfinished, 3, 500, "master_write_failed"),
    ],
    ids=["edited", "same_path", "converted", "moved", "deleting", "unfinished"],
)
def test_a_track_changed_between_two_files_refuses_the_batch_as_the_inline_route_does(
    jobs: TurnRig,
    change: Callable[[TurnRig, list[Track]], None],
    copies: int,
    code: int,
    error: str,
) -> None:
    album = jobs.album()
    body = jobs.file_body(album, album="OKNOTOK")
    after_the_change: list[object] = []

    def change_once(prepared: int) -> None:
        if prepared == 1:
            change(jobs, album)
            after_the_change.append(jobs.library())

    jobs.after_each_file(change_once)
    jobs.accept(body)

    assert jobs.worker.process_one() == "done"

    refused_with, detail = jobs.refusal(body)
    assert (refused_with, error_of(detail)) == (code, error)
    if error == "revision_conflict":
        changed = album[1] if change is _moved_before_its_copy else album[0]
        assert detail["conflicts"] == [
            {"uuid_id": changed.uuid_id, "current_revision": jobs.track(changed.uuid_id).revision}
        ]
    assert [slot.source for slot in jobs.writer.slots].count("batch_edit") == copies
    assert [jobs.library()] == after_the_change
    assert jobs.left_over() == NOTHING
    jobs.limit_inline(3)
    inline = jobs.post(body)
    assert (inline.status_code, inline.json()["detail"]) == (code, detail)


def test_a_deletion_taken_back_before_the_save_leaves_no_file_without_the_new_tags(
    jobs: TurnRig,
) -> None:
    album = jobs.album()
    began: list[Path] = []

    def begin_once(path: Path) -> None:
        if not began:
            began.append(path)
            _deleting_before_its_copy(jobs, album)

    def take_back(prepared: int) -> None:
        if prepared == len(album):
            (jobs.music.parent / "quarantined").rename(album[1].file_path)
            clear_pending_deletion(jobs.db.context.database_path, album[1].uuid_id)

    jobs.during_each_look(begin_once)
    jobs.after_each_file(take_back)
    body = jobs.file_body(album, genre="Rock")
    jobs.accept(body)

    jobs.worker.process_one()

    code, detail = jobs.refusal(body)
    assert (code, detail["error"]) == (409, "track_pending_deletion")
    assert began == [album[0].file_path]
    assert jobs.genres(album) == [None] * 3
    assert (jobs.writer.sources, jobs.left_over()) == ([], NOTHING)


@pytest.mark.parametrize(
    ("during", "edited", "looks"), [(0, 1, 1), (2, 1, 3)], ids=["before_its_look", "after_its_look"]
)
def test_a_track_edited_while_the_files_are_looked_at_refuses_the_batch_before_any_copy(
    jobs: TurnRig, during: int, edited: int, looks: int
) -> None:
    album = jobs.album()
    looked: list[Path] = []

    def edit_once(path: Path) -> None:
        looked.append(path)
        if path == album[during].file_path:
            assert jobs.edit(album[edited], title="Moved on").status_code == 200

    jobs.during_each_look(edit_once)
    body = jobs.file_body(album, album="OKNOTOK")
    jobs.accept(body)

    assert jobs.worker.process_one() == "done"

    code, detail = jobs.refusal(body)
    assert code == 409
    assert detail == {
        "error": "revision_conflict",
        "conflicts": [
            {
                "uuid_id": album[edited].uuid_id,
                "current_revision": jobs.track(album[edited].uuid_id).revision,
            }
        ],
    }
    assert looked == [t.file_path for t in album[:looks]]
    assert (jobs.writer.sources, jobs.left_over()) == ([], NOTHING)


def _namesake_moved_there(jobs: TurnRig, album: list[Track]) -> None:
    # A track the batch does not list takes the new path of one that changed as well.
    namesake = jobs.add_file(must(album[0].metadata.title), album="Pablo Honey")
    jobs.edit(namesake, album="OKNOTOK", write_mode="db_and_master")
    _edited(jobs, album)


@pytest.mark.parametrize(
    "change",
    [_moved_to_the_batchs_own_path, _namesake_moved_there],
    ids=["by_its_own_file", "by_another_track"],
)
def test_a_changed_track_whose_new_path_was_taken_during_the_looks_is_a_conflict(
    jobs: TurnRig, change: Callable[[TurnRig, list[Track]], None]
) -> None:
    album = jobs.album()
    after_the_change: list[object] = []

    def change_at_the_last_look(path: Path) -> None:
        if path == album[-1].file_path:
            change(jobs, album)
            after_the_change.append(jobs.library())

    jobs.during_each_look(change_at_the_last_look)
    body = jobs.file_body(album, album="OKNOTOK")
    jobs.accept(body)

    assert jobs.worker.process_one() == "done"

    code, detail = jobs.refusal(body)
    assert code == 409
    assert detail == {
        "error": "revision_conflict",
        "conflicts": [
            {
                "uuid_id": album[0].uuid_id,
                "current_revision": jobs.track(album[0].uuid_id).revision,
            }
        ],
    }
    assert jobs.track(album[0].uuid_id).revision > must(album[0].revision)
    assert [jobs.library()] == after_the_change
    assert "batch_edit" not in [slot.source for slot in jobs.writer.slots]
    assert jobs.left_over() == NOTHING


def test_a_long_batch_looks_at_all_its_tracks_again_from_time_to_time(jobs: TurnRig) -> None:
    # Seven copies and at most two checks among them: before the first and the fifth.
    jobs.patch.setattr(track_editor, "CHANGE_CHECKS", 2, raising=False)
    names = ("Airbag", "Lucky", "Let Down", "Exit Music", "Climbing Up", "No Surprises", "Fitter")
    album = sorted((jobs.add_file(name) for name in names), key=lambda track: track.uuid_id)
    plan = cast("Callable[..., object]", jobs.db.plan_batch_edit)
    checked_after: list[int] = []

    def planned(*args: object, **kwargs: object) -> object:
        checked_after.append(len(jobs.writer.sources))
        return plan(*args, **kwargs)

    jobs.patch.setattr(jobs.db, "plan_batch_edit", planned)
    jobs.after_each_file(lambda prepared: prepared == 1 and _edited(jobs, album))
    body = jobs.file_body(album, genre="Rock")
    jobs.accept(body)

    jobs.worker.process_one()

    code, detail = jobs.refusal(body)
    assert (code, detail["error"]) == (409, "revision_conflict")
    assert checked_after == [0, 0, 4]  # the plan itself, then the two checks
    assert jobs.writer.sources == [t.file_path for t in album[:4]]
    assert jobs.genres(album) == [None] * 7
    assert jobs.left_over() == NOTHING


@pytest.mark.parametrize("seed", [1, 2, 7])
def test_a_batch_is_saved_whole_unless_one_of_its_tracks_was_edited_meanwhile(
    jobs: TurnRig, seed: int
) -> None:
    pick = random.Random(seed)
    names = ("Airbag", "Lucky", "Karma Police", "Let Down", "No Surprises", "Electioneering")
    listed = [jobs.add_file(name) for name in names]
    others = [jobs.add_file(name, album="Pablo Honey") for name in ("Creep", "You")]
    genres = {t.uuid_id: "Rock" for t in listed}
    edited: set[str] = set()
    answers: list[int] = []

    def edit_one(prepared: int) -> None:
        track = pick.choice(listed if pick.random() < 0.1 else others)
        fields = {"genre": f"Take {prepared}"} | pick.choice([{}, {"album": "Elsewhere"}])
        answers.append(jobs.edit(track, write_mode="db_and_master", **fields).status_code)
        edited.add(track.uuid_id)
        genres[track.uuid_id] = f"Take {prepared}"

    jobs.after_each_file(edit_one)
    body = jobs.file_body(listed, genre="Rock")
    jobs.accept(body)

    jobs.worker.process_one()

    assert answers and set(answers) == {200}
    conflicts = sorted(edited & {t.uuid_id for t in listed})
    if conflicts:
        assert [c["uuid_id"] for c in jobs.refusal(body)[1]["conflicts"]] == conflicts
        genres |= {t.uuid_id: None for t in listed if t.uuid_id not in conflicts}
    else:
        assert jobs.status(body)["status"] == "saved"
    for track in [*listed, *others]:
        if track.uuid_id in genres:
            assert jobs.track(track.uuid_id).metadata.genre == genres[track.uuid_id]
            assert jobs.tags(track).get("genre") == genres[track.uuid_id]
    assert jobs.left_over() == NOTHING
    assert jobs.sql("SELECT * FROM edit_journal") == []


def test_a_batch_in_the_background_keeps_a_file_that_changed_after_its_copy(
    jobs: TurnRig,
) -> None:
    album = jobs.album()
    changed = album[0]
    better = f'{changed.metadata.title}|{{"comment": "better"}}'.encode()
    before = jobs.library()
    replaced: list[bytes] = []

    def replace_once(prepared: int) -> None:
        if prepared == 1 and not replaced:
            Path(changed.file_path).write_bytes(better)
            replaced.append(better)

    jobs.after_each_file(replace_once)
    body = jobs.file_body(album, genre="Rock")
    jobs.accept(body)

    assert jobs.worker.process_one() == "done"

    assert jobs.refusal(body) == (
        500,
        {
            "error": "master_write_failed",
            "message": f'The file of "{changed.metadata.title}" could not be written: '
            "the file changed on the server during the edit. Nothing was changed.",
            "retryable": True,
            "uuid_id": changed.uuid_id,
        },
    )
    assert len(jobs.writer.sources) == 3
    name = Path(changed.file_path).relative_to(jobs.music).as_posix()
    files, *rows = before
    assert jobs.library() == (cast("dict[str, bytes]", files) | {name: better}, *rows)
    assert jobs.left_over() == NOTHING


# --- a stop -------------------------------------------------------------------------------


def test_a_stop_while_a_batch_waits_for_its_next_file_leaves_it_to_the_next_start(
    open_app_client: OpenAppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    with open_app_client(env=ONE_SLOT) as client:
        jobs = TurnRig(client, tmp_path, monkeypatch)
        album = jobs.album()
        before = jobs.library()
        body = jobs.file_body(album, genre="Rock")
        jobs.accept(body)
        pool_wait = spy_pool_condition(jobs.pool)
        taken: list[Slot] = []

        def take_the_slot(_prepared: int) -> None:
            slot = on_own_thread(
                lambda: jobs.pool.acquire(
                    WorkLevel.BULK, source="import_folder", should_stop=lambda: False, timeout_s=0
                )
            )
            taken.append(must(cast("Slot | None", slot)))

        jobs.after_each_file(take_the_slot)
        batch = threading.Thread(target=jobs.worker.process_one, daemon=True)
        batch.start()
        assert pool_wait.entered.wait(WAIT_S)
        assert len(jobs.staged()) == 1

        jobs.worker.request_stop()
        pool_wait.wake_all()
        batch.join(WAIT_S)

        assert not batch.is_alive()
        [slot] = taken
        slot.release()
        assert (jobs.library(), jobs.left_over()) == (before, NOTHING)
        assert jobs.status(body)["status"] == "running"

    with open_app_client(env=ONE_SLOT) as client:
        jobs = TurnRig(client, tmp_path, monkeypatch)
        assert jobs.status(body)["status"] == "waiting"

        assert jobs.worker.process_one() == "done"

        assert jobs.status(body)["status"] == "saved"
        assert [jobs.tags(t)["genre"] for t in album] == ["Rock"] * 3
        assert jobs.left_over() == NOTHING


def test_a_stop_while_a_batch_looks_at_its_files_leaves_it_to_the_next_start(
    open_app_client: OpenAppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    looked: list[Path] = []
    with open_app_client(env=ONE_SLOT) as client:
        jobs = TurnRig(client, tmp_path, monkeypatch)
        album = jobs.album()
        before = jobs.library()
        body = jobs.file_body(album, genre="Rock")
        jobs.accept(body)

        def stop(path: Path) -> None:
            looked.append(path)
            jobs.worker.request_stop()

        with monkeypatch.context() as stopping:
            jobs.patch = stopping
            jobs.during_each_look(stop)
            jobs.worker.process_one()

        assert looked == [album[0].file_path]
        assert jobs.writer.sources == []
        assert (jobs.library(), jobs.left_over()) == (before, NOTHING)
        assert jobs.status(body)["status"] == "running"

    with open_app_client(env=ONE_SLOT) as client:
        jobs = TurnRig(client, tmp_path, monkeypatch)
        assert jobs.status(body)["status"] == "waiting"

        assert jobs.worker.process_one() == "done"

        assert jobs.status(body)["status"] == "saved"
        assert [jobs.tags(t)["genre"] for t in album] == ["Rock"] * 3
