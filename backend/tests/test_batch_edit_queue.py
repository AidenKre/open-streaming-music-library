"""The database's side of the batch edits that run in the background: where each batch id
stands after any order of sends, runs, crashes and refusals."""

import random
import uuid

import pytest

from app.database.batch_edit_jobs import RefusedBatch, UnendedBatch
from app.database.batch_edits import SavedBatch
from app.models.batch_edit import TrackBatchEditRequest
from app.models.track import Track
from tests.owned_database import OwnedTestDatabase
from tests.rows import must, track_of


def test_the_tracks_of_the_largest_batch_are_looked_up_at_once(db: OwnedTestDatabase) -> None:
    mine = track_of("/music/owner/Airbag.flac")
    assert db.add_track(mine)
    others = [str(uuid.uuid4()) for _ in range(49_999)]

    assert db.filter_owned_track_uuids([*others, mine.uuid_id]) == [mine.uuid_id]


class _Queue:
    """What the server must say about each batch id after every step of a run."""

    def __init__(self, db: OwnedTestDatabase, batches: int) -> None:
        self.db = db
        self.waiting: list[str] = []
        self.saved: dict[str, int] = {}
        self.refused: set[str] = set()
        self.sent: dict[str, TrackBatchEditRequest] = {}
        self.tracks: dict[str, str] = {}
        for n in range(batches):
            track = track_of(f"/music/owner/{n}.flac", f"Song {n}", album=f"Album {n}")
            assert db.add_track(track)
            self.tracks[str(uuid.uuid4())] = track.uuid_id

    def track(self, batch_id: str) -> Track:
        return must(self.db.get_track_by_uuid(self.tracks[batch_id]))

    def send(self, batch_id: str) -> None:
        if batch_id not in self.waiting and batch_id not in self.saved:
            track = self.track(batch_id)
            self.sent[batch_id] = TrackBatchEditRequest.model_validate(
                {
                    "batch_id": batch_id,
                    "album_id": track.metadata.album_id,
                    "genre": f"Genre {len(self.sent)}",
                    "tracks": [{"uuid_id": track.uuid_id, "base_revision": track.revision}],
                }
            )
            self.refused.discard(batch_id)
            self.waiting.append(batch_id)
        answer = self.db.accept_batch_edit(self.sent[batch_id], owner_id=self.db.owner_id)
        assert (answer is not None) == (batch_id in self.saved)

    def run(self, end: str) -> None:
        job = self.db.claim_next_batch_edit(boot_id="this")
        if not self.waiting:
            assert job is None
            return
        batch_id = must(job).batch_id
        assert batch_id == self.waiting[0]
        if end == "crash":
            assert self.db.reclaim_batch_edits(boot_id="next") == 1
            return
        self.waiting.pop(0)
        if end == "refuse":
            refusal = RefusedBatch(507, {"error": "insufficient_storage"})
            self.db.refuse_batch_edit(must(job), refusal, boot_id="this")
            self.refused.add(batch_id)
            return
        request = TrackBatchEditRequest.model_validate_json(must(job).request_json)
        self.db.apply_batch_metadata_edit(request, owner_id=self.db.owner_id, now=1)
        self.saved[batch_id] = self.track(batch_id).revision

    def check(self) -> None:
        for batch_id in self.tracks:
            found = self.db.get_batch_edit(batch_id, owner_id=self.db.owner_id)
            if batch_id in self.waiting:
                assert found == UnendedBatch("waiting", 1, 0)
            elif batch_id in self.refused:
                assert found == RefusedBatch(507, {"error": "insufficient_storage"})
            elif batch_id in self.saved:
                assert isinstance(found, SavedBatch)
                assert self.track(batch_id).revision == self.saved[batch_id]
            else:
                assert found is None


@pytest.mark.parametrize("seed", [1, 2])
def test_every_batch_is_saved_once_through_many_sends_crashes_and_refusals(
    db: OwnedTestDatabase, seed: int
) -> None:
    pick = random.Random(seed)
    queue = _Queue(db, batches=6)

    for _ in range(60):
        if pick.random() < 0.5:
            queue.send(pick.choice(list(queue.tracks)))
        else:
            queue.run(pick.choice(["save", "crash", "refuse"]))
        queue.check()

    assert queue.saved
