"""The accepted batch edits of several people: whose runs next, and which of them pass an
edit that writes files."""

import random
import threading
import uuid
from collections.abc import Callable
from pathlib import Path
from typing import cast

import pytest

from app.database.batch_edit_jobs import BatchEditJob, RefusedBatch
from app.database.batch_edits import SavedBatch
from app.models.batch_edit import TrackBatchEditRequest
from app.services.batch_edit_worker import BatchEditWorker, batch_edit_workers
from app.services.track_editor import TrackEditor
from app.services.work_pool import UserTurns
from tests.batch_edit_rig import Body
from tests.conftest import AppClient, OpenAppClient
from tests.owned_database import OwnedTestDatabase, add_test_user
from tests.test_batch_edit_jobs import WAIT_S, JobRig


class PeopleRig(JobRig):
    """The admin, and Sam, who has a higher id. The server's two workers, with no thread."""

    def __init__(self, client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
        super().__init__(client, tmp_path, monkeypatch)
        self.sam = add_test_user(self.db, "sam")
        self.owners: dict[str, int] = {}
        state = client.app.state
        self.worker, self.library_worker = batch_edit_workers(
            self.db,
            track_editor=state.track_editor,
            track_locks=state.track_locks,
            pool=state.work_pool,
            music_library_dir=self.music,
            boot_id=state.boot_id,
        )

    def accept_edit(self, owner: int, album: str) -> str:
        """An edit without files of a new album of ``owner``; its batch id, which sorts
        before those of the edits accepted earlier."""
        tracks = [self.add(f"{album} {n}", album=album, owner_id=owner) for n in range(3)]
        return self.accept_for(owner, self.body(tracks, genre="Rock"))

    def accept_for(self, owner: int, body: Body) -> str:
        batch_id = f"{0xFFFFFFFF - len(self.owners):08x}{body['batch_id'][8:]}"
        request = TrackBatchEditRequest.model_validate(body | {"batch_id": batch_id})
        assert self.db.accept_batch_edit(request, owner_id=owner) is None
        self.owners[batch_id] = owner
        return batch_id

    def saved(self) -> list[str]:
        """The accepted batches that are saved, in the order they were accepted."""
        return [
            batch_id
            for batch_id, owner in self.owners.items()
            if isinstance(self.db.get_batch_edit(batch_id, owner_id=owner), SavedBatch)
        ]

    def run_all(self, worker: BatchEditWorker) -> list[str]:
        """The batches ``worker`` saves until it finds none, in the order it saves them."""
        before = self.saved()
        order: list[str] = []
        while worker.process_one() == "done":
            order += [batch_id for batch_id in self.saved() if batch_id not in before + order]
        return order


@pytest.fixture
def people(app_client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> PeopleRig:
    return PeopleRig(app_client, tmp_path, monkeypatch)


@pytest.mark.parametrize("first", ["admin", "sam"])
def test_people_take_turns_and_the_edits_of_one_person_run_as_they_came(
    people: PeopleRig, first: str
) -> None:
    a, b = (people.owner, people.sam) if first == "admin" else (people.sam, people.owner)
    a1, a2, a3 = (people.accept_edit(a, album) for album in ("One", "Two", "Three"))
    b1 = people.accept_edit(b, "Four")

    assert people.run_all(people.worker) == [a1, b1, a2, a3]


def test_an_edit_that_the_second_worker_ran_was_the_persons_turn_too(people: PeopleRig) -> None:
    a1, a2 = (people.accept_edit(people.owner, album) for album in ("One", "Two"))
    b1 = people.accept_edit(people.sam, "Three")

    assert people.library_worker.process_one() == "done"

    assert people.saved() == [a1]
    assert people.run_all(people.worker) == [b1, a2]


def test_an_edit_without_files_passes_only_another_persons_edit_that_writes_files(
    people: PeopleRig,
) -> None:
    files = people.accept_for(people.owner, people.file_body(people.album(), genre="Rock"))
    behind = people.accept_edit(people.owner, "Kid A")
    assert people.library_worker.process_one() == "idle"
    sams = people.accept_edit(people.sam, "Amnesiac")
    write = cast("Callable[..., None]", people.writer)
    during: list[object] = []

    def held(*args: object, **kwargs: object) -> None:
        if not during:
            during.extend([people.run_all(people.library_worker), people.saved()])
        write(*args, **kwargs)

    people.patch.setattr("app.services.track_editor.write_metadata_tags", held)

    assert people.worker.process_one() == "done"

    assert during == [[sams], [sams]]
    assert people.saved() == [files, sams]
    assert people.run_all(people.library_worker) == [behind]


def test_the_end_of_an_edit_wakes_the_other_worker_for_the_persons_next_one(
    people: PeopleRig,
) -> None:
    ended = people.accept_edit(people.owner, "Kid A")
    people.accept_for(people.owner, people.file_body(people.album(), genre="Rock"))
    woken: list[tuple[str, list[str]]] = []
    for name, worker in (("all", people.worker), ("library", people.library_worker)):
        people.patch.setattr(worker, "wake", lambda name=name: woken.append((name, people.saved())))

    assert people.library_worker.process_one() == "done"
    assert people.library_worker.process_one() == "idle"

    assert woken == [("all", [ended])]

    assert people.worker.process_one() == "done"

    assert woken[1:] == [("library", people.saved())]


def test_an_accepted_edit_wakes_both_workers(people: PeopleRig) -> None:
    woken: list[str] = []
    for name in ("batch_edit_worker", "library_edit_worker"):
        worker = people.worker if name == "batch_edit_worker" else people.library_worker
        people.patch.setattr(worker, "wake", lambda name=name: woken.append(name))
        people.patch.setattr(people.client.app.state, name, worker)

    people.accept(people.body(people.album(), genre="Rock"))

    assert sorted(woken) == ["batch_edit_worker", "library_edit_worker"]


def test_the_running_server_saves_an_edit_beside_a_held_one_and_a_stop_ends_both_workers(
    open_app_client: OpenAppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    held, go_on, saved = threading.Event(), threading.Event(), threading.Event()
    run = cast("Callable[..., object]", TrackEditor.apply_batch_edit)

    def watched(
        editor: TrackEditor, library: object, request: TrackBatchEditRequest, **kwargs: object
    ) -> object:
        if request.genre == "Held":
            held.set()
            go_on.wait(WAIT_S)
        answer = run(editor, library, request, **kwargs)
        if request.genre != "Held":
            saved.set()
        return answer

    monkeypatch.setattr(TrackEditor, "apply_batch_edit", watched)
    with open_app_client(env={"ENABLE_BATCH_EDIT_WORKER": "true"}) as client:
        state = client.app.state
        workers = [state.batch_edit_worker, state.library_edit_worker]
        people = PeopleRig(client, tmp_path, monkeypatch)
        sams = [people.add(name, owner_id=people.sam) for name in ("Airbag", "Lucky")]
        mine = people.body(people.album(), genre="Rock")
        try:
            people.accept_for(people.sam, people.body(sams, genre="Held"))
            workers[0].wake()
            assert held.wait(WAIT_S)

            people.accept(mine)

            assert saved.wait(WAIT_S)
            assert people.status(mine)["status"] == "saved"
            assert people.saved() == []
            assert all(worker.is_alive() for worker in workers)
        finally:
            go_on.set()
    assert not any(worker.is_alive() for worker in workers)


class _Line:
    """What the queue must hand out: each person's edits in their order and one at a time,
    the person served longest ago first, and of those never served who came first."""

    def __init__(self, db: OwnedTestDatabase, owners: list[int]) -> None:
        self.db = db
        self.turns = UserTurns()
        # (owner, batch id, whether it writes files), in the order they were accepted.
        self.accepted: list[tuple[int, str, bool]] = []
        self.waiting: list[tuple[int, str, bool]] = []
        self.running: list[tuple[int, str, bool]] = []
        self.served: dict[int, int] = dict.fromkeys(owners, 0)
        self.claims = 0

    def accept(self, owner: int, *, writes_files: bool) -> None:
        batch_id = str(uuid.uuid4())
        request = TrackBatchEditRequest.model_validate(
            {
                "batch_id": batch_id,
                "album_id": 1,
                "genre": "Rock",
                "tracks": [{"uuid_id": str(uuid.uuid4()), "base_revision": 1}],
                "write_mode": "db_and_master" if writes_files else "db_only",
            }
        )
        assert self.db.accept_batch_edit(request, owner_id=owner) is None
        self.accepted.append((owner, batch_id, writes_files))
        self.waiting.append((owner, batch_id, writes_files))

    def expected(self, *, library_only: bool) -> tuple[int, str, bool] | None:
        busy = {owner for owner, _, _ in self.running}
        oldest: dict[int, tuple[int, str, bool]] = {}
        for edit in self.waiting:
            oldest.setdefault(edit[0], edit)
        free = [
            edit
            for owner, edit in oldest.items()
            if owner not in busy and not (library_only and edit[2])
        ]
        return min(free, key=lambda edit: self.served[edit[0]], default=None)

    def claim(self, *, library_only: bool) -> None:
        job = self.db.claim_next_batch_edit(
            boot_id="this",
            library_only=library_only,
            turns=lambda ids: self.turns.order(ids, as_given=True),
            served=self.turns.served,
        )
        expected = self.expected(library_only=library_only)
        assert (job and (job.owner_id, job.batch_id)) == (expected and expected[:2])
        if expected is not None:
            self.claims += 1
            self.served[expected[0]] = self.claims
            self.waiting.remove(expected)
            self.running.append(expected)

    def refuse(self, edit: tuple[int, str, bool]) -> None:
        self.db.refuse_batch_edit(
            BatchEditJob(edit[0], edit[1], ""), RefusedBatch(507, "full"), boot_id="this"
        )
        self.running.remove(edit)

    def restart(self) -> None:
        assert self.db.reclaim_batch_edits(boot_id="next") == len(self.running)
        unended = {batch_id for _, batch_id, _ in [*self.waiting, *self.running]}
        self.waiting = [edit for edit in self.accepted if edit[1] in unended]
        self.running = []


@pytest.mark.parametrize("seed", [1, 2, 3])
def test_through_many_claims_ends_and_restarts_each_person_has_one_edit_running_in_turn(
    db: OwnedTestDatabase, seed: int
) -> None:
    pick = random.Random(seed)
    owners = [db.owner_id, add_test_user(db, "sam"), add_test_user(db, "kim")]
    line = _Line(db, owners)

    for _ in range(120):
        step = pick.random()
        if step < 0.4:
            line.accept(pick.choice(owners), writes_files=pick.random() < 0.5)
        elif step < 0.75:
            line.claim(library_only=pick.random() < 0.5)
        elif step < 0.95 and line.running:
            line.refuse(pick.choice(line.running))
        elif step >= 0.95:
            line.restart()

    assert line.claims > 10
