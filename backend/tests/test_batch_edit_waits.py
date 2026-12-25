"""An accepted batch edit whose tracks are in use, or whose names change, while it runs: it
waits or is planned again, and is not refused as busy."""

import threading
from collections.abc import Callable, Iterator
from pathlib import Path

import pytest

from app.models.track import Track
from tests.batch_edit_rig import Body
from tests.conftest import AppClient, OpenAppClient, on_own_thread
from tests.test_batch_edit_jobs import WAIT_S
from tests.test_batch_edit_turns import NOTHING, ONE_SLOT, TurnRig


class _HeldLock:
    """A track's lock that another job holds. ``on_wait`` is called each time someone waits
    for it, instead of the wait; one who only looks whether it is free is not waiting."""

    def __init__(self, lock: threading.Lock, on_wait: Callable[[], object]) -> None:
        self._lock = lock
        self._on_wait = on_wait
        assert on_own_thread(lambda: lock.acquire(blocking=False))

    def acquire(self, blocking: bool = True, timeout: float = -1) -> bool:
        if self._lock.acquire(blocking=False):
            return True
        if timeout > 0:
            self._on_wait()
        return False

    def release(self) -> None:
        self._lock.release()

    def locked(self) -> bool:
        return self._lock.locked()


class WaitRig(TurnRig):
    def __init__(self, client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
        super().__init__(client, tmp_path, monkeypatch)
        self.worker = self.make_worker(lock_wait_s=5.0)

    def in_use(self, track: Track, during: Callable[[], object], *, waits: int = 1) -> None:
        """Another job has ``track`` from now until a batch has waited ``waits`` times for
        it. ``during`` runs in each of the waits."""
        waited: list[object] = []

        def wait() -> None:
            waited.append(during())
            if len(waited) == waits:
                held.release()

        held = _HeldLock(self.locks.lock_for(track.uuid_id), wait)
        real = self.locks.lock_for
        self.patch.setattr(
            self.locks, "lock_for", lambda key: held if key == track.uuid_id else real(key)
        )

    def at(self, step: str, do: Callable[[], object]) -> None:
        """``do`` runs right before a batch of three files takes the lock of the second one
        for this step."""
        if step == "look":
            do()
            return
        prepared_before = {"copy": 1, "save": 3}[step]
        self.after_each_file(lambda prepared: prepared == prepared_before and do())


@pytest.fixture
def jobs(
    open_app_client: OpenAppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> Iterator[WaitRig]:
    with open_app_client(env=ONE_SLOT) as client:
        yield WaitRig(client, tmp_path, monkeypatch)


def test_a_batch_waits_for_a_track_in_use_at_every_step_and_holds_nothing_else(
    jobs: WaitRig,
) -> None:
    album = jobs.album()
    waits: list[tuple[str, list[int], int, int]] = []

    def use(step: str) -> None:
        jobs.in_use(
            album[1],
            lambda: waits.append((step, jobs.locked(album), jobs.pool.running, len(jobs.staged()))),
            waits=3,
        )

    for step in ("look", "copy", "save"):
        jobs.at(step, lambda step=step: use(step))
    body = jobs.file_body(album, genre="Rock")
    jobs.accept(body)

    assert jobs.worker.process_one() == "done"

    # Only the lock of the track in use, no slot, and every copy made so far.
    assert waits == [
        *[("look", [1], 0, 0)] * 3,
        *[("copy", [1], 0, 1)] * 3,
        *[("save", [1], 0, 3)] * 3,
    ]
    assert jobs.status(body)["status"] == "saved"
    assert [jobs.tags(t)["genre"] for t in album] == ["Rock"] * 3
    assert jobs.writer.sources == [t.file_path for t in album]
    assert (jobs.locked(album), jobs.left_over()) == ([], NOTHING)


def test_another_track_of_a_batch_that_waits_can_be_edited_and_is_then_its_conflict(
    jobs: WaitRig,
) -> None:
    album = jobs.album()
    answers: list[int] = []

    def edit() -> None:
        answers.append(jobs.edit(album[0], title="Mine").status_code)

    jobs.at("save", lambda: jobs.in_use(album[1], edit))
    body = jobs.file_body(album, genre="Rock")
    jobs.accept(body)

    jobs.worker.process_one()

    assert answers == [200]
    current = jobs.track(album[0].uuid_id)
    assert current.metadata.title == "Mine"
    conflicts = [{"uuid_id": album[0].uuid_id, "current_revision": current.revision}]
    assert jobs.refusal(body) == (409, {"error": "revision_conflict", "conflicts": conflicts})
    assert jobs.left_over() == NOTHING


@pytest.mark.parametrize(
    ("step", "library_only"),
    [("look", False), ("copy", False), ("save", False), ("save", True)],
    ids=["look", "copy", "save", "save_without_files"],
)
def test_a_stop_ends_the_wait_for_a_track_and_the_batch_runs_after_the_next_start(
    open_app_client: OpenAppClient,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    step: str,
    library_only: bool,
) -> None:
    def edit(rig: WaitRig, tracks: list[Track]) -> Body:
        return (rig.body if library_only else rig.file_body)(tracks, genre="Rock")

    with open_app_client(env=ONE_SLOT) as client:
        jobs = WaitRig(client, tmp_path, monkeypatch)
        jobs.worker = jobs.make_worker(lock_wait_s=5.0, library_only=library_only)
        album = jobs.album()
        before = jobs.library()
        body = edit(jobs, album)
        # The track is not free again before the server has stopped.
        jobs.at(step, lambda: jobs.in_use(album[1], jobs.worker.request_stop, waits=100))
        jobs.accept(body)

        jobs.worker.start()

        assert jobs.worker.join(WAIT_S)
        assert jobs.status(body)["status"] == "running"
        assert (jobs.library(), jobs.left_over()) == (before, NOTHING)

    with open_app_client(env=ONE_SLOT) as client:
        jobs = WaitRig(client, tmp_path, monkeypatch)
        assert jobs.status(body)["status"] == "waiting"

        assert jobs.worker.process_one() == "done"

        assert jobs.status(body)["status"] == "saved"
        assert jobs.genres(album) == ["Rock"] * 3


def _merge(jobs: WaitRig, change: Callable[[], object]) -> tuple[list[Track], Body, list[int]]:
    """An accepted merge of the artist Old into New that writes three files, the first in an
    album of its own. ``change`` runs during its first copy. Also how many tracks were
    prepared at each copy."""
    jobs.add_file("There", artist="New", album="Other")
    names = (("One", "Demos"), ("Two", "Live"), ("Three", "Live"))
    old = [jobs.add_file(name, artist="Old", album=album) for name, album in names]
    body = jobs.rename(old, "New", write_mode="db_and_master")
    prepared: list[int] = []

    def during(_source: Path) -> None:
        prepared.append(jobs.status(body)["tracks_prepared"])
        if len(prepared) == 1:
            change()

    jobs.during_each_copy(during)
    jobs.accept(body)
    return old, body, prepared


def test_a_merge_whose_names_change_during_the_copies_is_planned_again_and_saved(
    jobs: WaitRig,
) -> None:
    # Both artists have an album Demos from then on.
    old, body, prepared = _merge(jobs, lambda: jobs.add("Extra", artist="New", album="Demos"))

    assert jobs.worker.process_one() == "done"

    assert jobs.status(body)["status"] == "saved"
    now = [t.metadata for t in jobs.now(old)]
    assert [(t.artist, t.album) for t in now] == [
        ("New", "Demos (Old)"),
        ("New", "Live"),
        ("New", "Live"),
    ]
    assert [jobs.tags(t)["album"] for t in old] == ["Demos (Old)", "Live", "Live"]
    assert prepared == [0, 0, 1, 2]
    assert jobs.left_over() == NOTHING


def test_a_merge_that_would_be_with_another_artist_by_then_is_refused(jobs: WaitRig) -> None:
    def replace_new() -> None:
        jobs.add("Last", artist="Zed", album="Zed")  # so that no id is given twice
        [(there,)] = jobs.sql("SELECT uuid_id FROM trackmetadata WHERE title = 'There'")
        assert jobs.edit(jobs.track(there), artist="Elsewhere").status_code == 200
        jobs.add("Fresh", artist="New", album="Fresh")

    old, body, _ = _merge(jobs, replace_new)

    assert jobs.worker.process_one() == "done"

    code, detail = jobs.refusal(body)
    other = jobs.other_artist("New", None)
    assert other != body["expected_merge_artist_id"]
    assert (code, detail["error"], detail["artist_id"]) == (409, "unexpected_artist_merge", other)
    assert jobs.now(old) == old
    assert jobs.left_over() == NOTHING
