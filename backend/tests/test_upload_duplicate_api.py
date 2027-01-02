"""The upload item's ``duplicate_check``: a ``DuplicateReport`` with per-layer
``LayerCoverage`` and ranked matches with track summaries (title, artist,
album, codec, bitrate, sample rate, duration) or the staged item UUID/filename.
It is null until validation finishes, and an empty list means "none found"
only under the coverage rule. The paged items endpoint returns the same field.
Refs are stored and summaries are looked up when read; a track deleted
meanwhile shows as unavailable."""

import json
from pathlib import Path

import pytest
from fastapi.testclient import TestClient

from app.library import Library
from app.models import Track, TrackMetaData
from app.services.fingerprinter import Fingerprinter
from tests.fingerprint_fixtures import random_print
from tests.identity_worker_fixtures import sql
from tests.owned_database import add_test_user
from tests.pending_deletion import mark_pending_deletion
from tests.track_removal import delete_track
from tests.upload_commit_fixtures import make_commit_worker
from tests.upload_publish_fixtures import make_publisher
from tests.upload_test_fixtures import ApiClient, UploadApi
from tests.upload_validation_fixtures import (
    FINGERPRINTER,
    FakeCompute,
    detected,
    exact_for,
    make_worker,
    print_of,
    stage_item,
)

EMPTY = {"library_pending": 0, "library_failed": 0, "library_not_comparable": 0}


class Env(UploadApi):
    def __init__(self, client: ApiClient, tmp_path: Path) -> None:
        super().__init__(client)
        self.tmp_path = tmp_path
        self.compute = FakeCompute()

    def validate(self, *, fingerprinter: Fingerprinter | None = None, runs: int = 1) -> None:
        worker = make_worker(self.db, self.root, compute=self.compute, fingerprinter=fingerprinter)
        for _ in range(runs):
            worker.process_one()

    def track(self, content: bytes, *, owner_id: int | None = None, title: str = "Airbag") -> str:
        """A library track whose exact identity equals the staged ``content``'s."""
        owner = owner_id or self.admin
        path = self.tmp_path / "music" / f"{title}-{owner}.flac"
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(b"x")
        track = Track(
            file_path=path,
            metadata=TrackMetaData(
                title=title,
                artist="Radiohead",
                album="OK Computer",
                codec="flac",
                duration=287.5,
                bitrate_kbps=920.0,
                sample_rate_hz=48000,
                channels=2,
            ),
        )
        assert Library(self.db, owner).add_track(track)
        exact = exact_for(content)
        sql(self.db, "DELETE FROM track_audio_identity WHERE uuid_id = ?", (track.uuid_id,))
        sql(
            self.db,
            "INSERT INTO track_audio_identity (uuid_id, generation, exact_state, exact_kind, "
            "exact_digest, sample_rate_hz, channels, bits_per_sample, fp_state, "
            "match_state, priority) VALUES (?, 1, 'current', ?, ?, ?, ?, ?, "
            "'unavailable', 'current', 1)",
            (
                track.uuid_id,
                exact.kind,
                exact.digest,
                exact.sample_rate_hz,
                exact.channels,
                exact.bits_per_sample,
            ),
        )
        return track.uuid_id


@pytest.fixture
def env(client: TestClient, tmp_path: Path) -> Env:
    return Env(client, tmp_path)


def test_before_validation_both_fields_are_null(env: Env) -> None:
    staged = env.stage()

    item = env.get(staged)

    assert item["state"] == "validating"
    assert (item["detected_metadata"], item["duplicate_check"]) == (None, None)


def test_after_validation_the_item_carries_its_detected_metadata(env: Env) -> None:
    staged = env.stage()
    env.validate()

    assert env.get(staged)["detected_metadata"] == detected()


def test_a_library_match_carries_the_tracks_summary(env: Env) -> None:
    track = env.track(b"audio-A")
    staged = env.stage(content=b"audio-A")
    env.validate()

    check = env.get(staged)["duplicate_check"]

    assert check == {
        "version": 1,
        "status": "complete",
        "no_duplicates_found": False,
        "exact": {"subject_state": "current", **EMPTY},
        # The track was never fingerprinted: unknown on that layer, counted.
        "fingerprint": {"subject_state": "unavailable", **EMPTY, "library_pending": 1},
        "matches": [
            {
                "subject_kind": "library_track",
                "track_uuid": track,
                "item_uuid": None,
                "kind": "exact",
                "band": "exact",
                "score": None,
                "available": True,
                "track": {
                    "title": "Airbag",
                    "artist": "Radiohead",
                    "album": "OK Computer",
                    "codec": "flac",
                    "bitrate_kbps": 920.0,
                    "sample_rate_hz": 48000,
                    "duration_s": 287.5,
                },
                "staged_item": None,
            }
        ],
    }


def test_a_staged_match_carries_the_other_items_name_and_batch(env: Env) -> None:
    first = env.stage(content=b"same", filename="other.flac", batch_created_at=1234, progress_at=1)
    later = env.stage(content=b"same", progress_at=2)
    env.validate(runs=2)

    [match] = env.get(later)["duplicate_check"]["matches"]

    assert match == {
        "subject_kind": "staged_item",
        "track_uuid": None,
        "item_uuid": first["item_uuid"],
        "kind": "exact",
        "band": "exact",
        "score": None,
        "available": True,
        "track": None,
        "staged_item": {
            "filename": "other.flac",
            "batch_uuid": first["batch_uuid"],
            "batch_created_at": 1234,
        },
    }


def test_no_duplicates_is_claimed_only_when_both_layers_were_fully_checked(env: Env) -> None:
    staged = env.stage(content=b"a")
    env.compute.prints[b"a"] = print_of(random_print(3), 200.0)
    env.validate(fingerprinter=FINGERPRINTER)

    check = env.get(staged)["duplicate_check"]

    assert check["matches"] == []
    assert check["no_duplicates_found"] is True
    assert check["exact"]["subject_state"] == check["fingerprint"]["subject_state"] == "current"


def test_without_the_fingerprint_layer_an_empty_list_is_not_a_claim(env: Env) -> None:
    staged = env.stage()
    env.validate(fingerprinter=None)

    check = env.get(staged)["duplicate_check"]

    assert check["matches"] == []
    assert check["no_duplicates_found"] is False
    assert check["fingerprint"]["subject_state"] == "unavailable"


def test_partial_library_coverage_is_counted_and_never_worded_as_none_found(env: Env) -> None:
    pending = env.track(b"unrelated", title="Pending")
    sql(
        env.db,
        "UPDATE track_audio_identity SET exact_state = 'pending', exact_digest = NULL, "
        "exact_kind = NULL, fp_state = 'pending' WHERE uuid_id = ?",
        (pending,),
    )
    staged = env.stage(content=b"a")
    env.compute.prints[b"a"] = print_of(random_print(3), 200.0)
    env.validate(fingerprinter=FINGERPRINTER)

    check = env.get(staged)["duplicate_check"]

    assert check["matches"] == []
    assert check["no_duplicates_found"] is False
    assert check["exact"]["library_pending"] == 1
    assert check["fingerprint"]["library_pending"] == 1


def test_a_track_deleted_after_validation_reads_as_unavailable(env: Env) -> None:
    track = env.track(b"audio-A")
    staged = env.stage(content=b"audio-A")
    env.validate()
    assert delete_track(Library(env.db, env.admin), track)

    [match] = env.get(staged)["duplicate_check"]["matches"]

    assert (match["track_uuid"], match["available"], match["track"]) == (track, False, None)


def test_a_track_pending_deletion_reads_as_unavailable(env: Env) -> None:
    """One liveness definition (live_tracks): a track whose
    deletion is pending is not offered as the library copy to keep."""
    track = env.track(b"audio-A")
    staged = env.stage(content=b"audio-A")
    env.validate()
    mark_pending_deletion(env.db.context.database_path, track)

    [match] = env.get(staged)["duplicate_check"]["matches"]

    assert (match["track_uuid"], match["available"], match["track"]) == (track, False, None)


def test_a_staged_item_gone_after_validation_reads_as_unavailable(env: Env) -> None:
    first = env.stage(content=b"same", progress_at=1)
    later = env.stage(content=b"same", progress_at=2)
    env.validate(runs=2)
    sql(env.db, "DELETE FROM upload_items WHERE item_uuid = ?", (first["item_uuid"],))

    [match] = env.get(later)["duplicate_check"]["matches"]

    assert (match["item_uuid"], match["available"], match["staged_item"]) == (
        first["item_uuid"],
        False,
        None,
    )


def test_a_staged_match_that_was_cancelled_reads_as_unavailable(env: Env) -> None:
    # Nothing can be published from a cancelled upload, so it
    # reads like a gone one, as a deleted library track does.
    first = env.stage(content=b"same", progress_at=1)
    later = env.stage(content=b"same", progress_at=2)
    env.validate(runs=2)
    [match] = env.get(later)["duplicate_check"]["matches"]
    assert (match["item_uuid"], match["available"]) == (first["item_uuid"], True)

    cancelled = env.client.delete(f"/tracks/uploads/items/{first['item_uuid']}")
    assert cancelled.status_code == 200, cancelled.text
    [match] = env.get(later)["duplicate_check"]["matches"]

    assert (match["item_uuid"], match["available"], match["staged_item"]) == (
        first["item_uuid"],
        False,
        None,
    )


@pytest.mark.parametrize(
    ("state", "fields"),
    [
        ("expired", ""),
        ("failed", ", error_code = 'upload_interrupted'"),
    ],
    ids=["expired", "failed"],
)
def test_a_staged_match_that_ended_reads_as_unavailable(env: Env, state: str, fields: str) -> None:
    first = env.stage(content=b"same", progress_at=1)
    later = env.stage(content=b"same", progress_at=2)
    env.validate(runs=2)
    sql(
        env.db,
        f"UPDATE upload_items SET state = ?{fields} WHERE item_uuid = ?",
        (state, first["item_uuid"]),
    )

    [match] = env.get(later)["duplicate_check"]["matches"]

    assert (match["item_uuid"], match["available"], match["staged_item"]) == (
        first["item_uuid"],
        False,
        None,
    )


def _imported_as(env: Env, item: dict, track: str) -> None:
    sql(
        env.db,
        "UPDATE upload_items SET state = 'imported', result_track_uuid = ?, result_revision = 1"
        " WHERE item_uuid = ?",
        (track, item["item_uuid"]),
    )


def test_a_staged_match_since_imported_reads_as_a_library_match_of_its_track(env: Env) -> None:
    """The upload it matched was imported meanwhile: the match is that upload's
    track in the library, with its summary, under the same kind of match."""
    first = env.stage(content=b"same", progress_at=1)
    later = env.stage(content=b"same", progress_at=2)
    env.validate(runs=2)
    track = env.track(b"same", title="Imported")
    _imported_as(env, first, track)

    [match] = env.get(later)["duplicate_check"]["matches"]

    assert (match["subject_kind"], match["track_uuid"], match["available"]) == (
        "library_track",
        track,
        True,
    )
    assert (match["item_uuid"], match["staged_item"]) == (None, None)
    assert (match["kind"], match["track"]["title"]) == ("exact", "Imported")


def test_a_staged_match_imported_into_a_track_since_deleted_reads_as_an_unavailable_library_match(
    env: Env,
) -> None:
    first = env.stage(content=b"same", progress_at=1)
    later = env.stage(content=b"same", progress_at=2)
    env.validate(runs=2)
    track = env.track(b"same", title="Imported")
    _imported_as(env, first, track)
    assert delete_track(Library(env.db, env.admin), track)

    [match] = env.get(later)["duplicate_check"]["matches"]

    assert (match["subject_kind"], match["track_uuid"], match["available"], match["track"]) == (
        "library_track",
        track,
        False,
        None,
    )


@pytest.mark.parametrize("state", ["review_ready", "committing", "duplicate_conflict"])
def test_a_staged_match_still_staged_reads_as_available(env: Env, state: str) -> None:
    first = env.stage(content=b"same", progress_at=1)
    later = env.stage(content=b"same", progress_at=2)
    env.validate(runs=2)
    sql(
        env.db, "UPDATE upload_items SET state = ? WHERE item_uuid = ?", (state, first["item_uuid"])
    )

    [match] = env.get(later)["duplicate_check"]["matches"]

    assert (match["available"], match["staged_item"]["filename"]) == (True, "a.flac")


def test_a_failed_check_is_reported_failed_never_as_none_found(env: Env) -> None:
    staged = env.stage()
    env.validate()
    sql(
        env.db,
        "UPDATE upload_items SET duplicate_report = ? WHERE item_uuid = ?",
        (
            json.dumps(
                {"v": 1, "status": "failed", "exact": None, "fingerprint": None, "matches": []}
            ),
            staged["item_uuid"],
        ),
    )

    check = env.get(staged)["duplicate_check"]

    assert check == {
        "version": 1,
        "status": "failed",
        "no_duplicates_found": False,
        "exact": None,
        "fingerprint": None,
        "matches": [],
    }


def test_a_report_naming_another_users_data_reveals_nothing(env: Env) -> None:
    # Defence in depth: even a stored ref to another user's track or staged
    # item (which the worker never writes) is looked up as the caller's.
    sam = add_test_user(env.db, "sam")
    theirs = env.track(b"audio-A", owner_id=sam, title="Theirs")
    their_item = stage_item(env.db, env.root, owner_id=sam, filename="theirs.flac")
    staged = env.stage()
    env.validate(runs=2)
    report = {
        "v": 1,
        "status": "complete",
        "exact": {"subject_state": "current", **EMPTY},
        "fingerprint": {"subject_state": "unavailable", **EMPTY},
        "matches": [
            {"ref": "library_track", "id": theirs, "kind": "exact", "band": "exact", "score": None},
            {
                "ref": "staged_item",
                "id": their_item["item_uuid"],
                "kind": "exact",
                "band": "exact",
                "score": None,
            },
        ],
    }
    sql(
        env.db,
        "UPDATE upload_items SET duplicate_report = ? WHERE owner_id = ? AND item_uuid = ?",
        (json.dumps(report), env.admin, staged["item_uuid"]),
    )

    body = env.client.get(f"/tracks/uploads/items/{staged['item_uuid']}").text

    assert (
        "Theirs" not in body and "theirs.flac" not in body and their_item["batch_uuid"] not in body
    )
    matches = json.loads(body)["duplicate_check"]["matches"]
    assert [(m["available"], m["track"], m["staged_item"]) for m in matches] == [
        (False, None, None)
    ] * 2


def test_the_items_page_carries_the_same_fields(env: Env) -> None:
    env.track(b"audio-A")
    staged = env.stage(content=b"audio-A")
    env.validate()

    page = env.client.get(f"/tracks/uploads/{staged['batch_uuid']}/items").json()

    [item] = page["items"]
    assert item["duplicate_check"] == env.get(staged)["duplicate_check"]
    assert item["detected_metadata"] == detected()


def _make_auto_import(env: Env, staged: dict) -> None:
    sql(
        env.db,
        "UPDATE upload_batches SET auto_import = 1 WHERE owner_id = ? AND batch_uuid = ?",
        (staged["owner_id"], staged["batch_uuid"]),
    )
    sql(
        env.db,
        "UPDATE upload_items SET auto_import = 1 WHERE owner_id = ? AND item_uuid = ?",
        (staged["owner_id"], staged["item_uuid"]),
    )


UNKNOWN = {"library_pending": None, "library_failed": None, "library_not_comparable": None}


def test_a_held_fast_items_answer_has_unknown_counts_and_a_fingerprint_layer_that_did_not_run(
    env: Env,
) -> None:
    staged = env.stage(content=b"a")
    _make_auto_import(env, staged)
    env.track(b"a", title="Another title")
    env.validate(fingerprinter=FINGERPRINTER)

    item = env.get(staged)

    assert item["state"] == "review_ready"
    check = item["duplicate_check"]
    assert check["exact"] == {"subject_state": "current", **UNKNOWN}
    assert check["fingerprint"] == {"subject_state": "not_run", **UNKNOWN}
    assert check["no_duplicates_found"] is False


def test_an_imported_fast_items_answer_has_unknown_counts_and_a_fingerprint_layer_that_did_not_run(
    env: Env,
) -> None:
    staged = env.stage(content=b"a")
    _make_auto_import(env, staged)
    env.validate(fingerprinter=FINGERPRINTER)
    # The identity row goes when the item is imported: read before the import.
    stored_identity = sql(
        env.db,
        "SELECT * FROM upload_item_audio_identity WHERE item_uuid = ?",
        (staged["item_uuid"],),
    )
    music = env.tmp_path / "music"
    (music / ".uploads").mkdir(parents=True, exist_ok=True)
    importer = make_commit_worker(env.db, music, after_prepared=make_publisher(env.db, music))
    for _ in range(10):
        if importer.process_one() == "idle":
            break

    item = env.get(staged)

    assert item["state"] == "imported"
    [row] = sql(
        env.db,
        "SELECT result_track_uuid FROM upload_items WHERE item_uuid = ?",
        (staged["item_uuid"],),
    )
    assert (
        sql(env.db, "SELECT uuid_id FROM tracks WHERE uuid_id = ?", (row["result_track_uuid"],))
        != []
    )
    assert stored_identity[0]["fp_state"] == "unavailable"
    check = item["duplicate_check"]
    assert check["exact"] == {"subject_state": "current", **UNKNOWN}
    assert check["fingerprint"] == {"subject_state": "not_run", **UNKNOWN}
    assert check["no_duplicates_found"] is False
