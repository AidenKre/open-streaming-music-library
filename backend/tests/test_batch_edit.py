"""``POST /tracks/batch-edit``: one edit on every track of one album or one
artist, saved all or nothing, once per batch id. Database only: the tracks'
files are never made."""

import json
import sqlite3
import uuid
from collections.abc import Callable
from pathlib import Path

import httpx
import pytest

from app.database.batch_edits import SavedBatch
from app.database.operation_receipts import OperationConflict
from app.models.batch_edit import TrackBatchEditRequest
from app.models.deletions import DeletionJobRequest
from app.models.track import Track
from app.routers.batch_edit import BATCH_EDIT_BODY_LIMIT
from tests.batch_edit_rig import URL, Body, Rig
from tests.conftest import AppClient
from tests.owned_database import add_test_user
from tests.pending_deletion import mark_pending_deletion


@pytest.fixture
def rig(app_client: AppClient, tmp_path: Path) -> Rig:
    return Rig(app_client, tmp_path)


def _answer(rig: Rig, tracks: list[Track]) -> list[Body]:
    """The ``tracks`` of the answer: each listed track at its stored revision."""
    return [
        {"uuid_id": uuid_id, "revision": rig.track(uuid_id).revision, "master_written": False}
        for uuid_id in sorted(t.uuid_id for t in tracks)
    ]


def test_an_album_edit_changes_every_track_of_the_album_under_their_locks(
    rig: Rig, monkeypatch: pytest.MonkeyPatch
) -> None:
    album = [rig.add("Airbag"), rig.add("Lucky"), rig.add("Electioneering")]
    other = rig.add("Creep", album="Pablo Honey")
    locks = rig.client.app.state.track_locks
    real = rig.db.apply_batch_metadata_edit
    held: list[bool] = []

    def spy(
        request: TrackBatchEditRequest, *, owner_id: int, now: int, timeout: float = 5
    ) -> SavedBatch:
        held.extend(locks.lock_for(t.uuid_id).locked() for t in album)
        return real(request, owner_id=owner_id, now=now, timeout=timeout)

    monkeypatch.setattr(rig.db, "apply_batch_metadata_edit", spy)
    body = rig.body(album, genre="Rock", date="1997-05-21")

    response = rig.post(body)

    assert response.status_code == 200, response.text
    assert response.json() == {
        "batch_id": body["batch_id"],
        "changed_count": 3,
        "files_pending": 0,
        "renamed_albums": [],
        "tracks": _answer(rig, album),
    }
    for before in album:
        after = rig.track(before.uuid_id)
        assert (after.metadata.genre, after.metadata.date, after.metadata.year) == (
            "Rock",
            "1997-05-21",
            1997,
        )
        assert after.metadata.title == before.metadata.title
        assert after.revision > before.revision
    assert rig.track(other.uuid_id) == other
    assert held == [True, True, True]
    assert not any(locks.lock_for(t.uuid_id).locked() for t in album)


def test_an_artist_edit_changes_every_live_track_of_the_artist_and_no_one_elses(
    rig: Rig,
) -> None:
    listed = [rig.add("Airbag"), rig.add("Creep", album="Pablo Honey")]
    pending = rig.add("Lucky")
    other_artist = rig.add("Roads", artist="Portishead", album="Dummy")
    sam = add_test_user(rig.db, "sam")
    sams = rig.add("Airbag", owner_id=sam)
    mark_pending_deletion(rig.db.context.database_path, pending.uuid_id)

    response = rig.post(
        rig.body(listed, artist_id=listed[0].metadata.artist_id, artist="On a Friday")
    )

    assert response.status_code == 200, response.text
    assert response.json()["tracks"] == _answer(rig, listed)
    assert {rig.track(t.uuid_id).metadata.artist for t in listed} == {"On a Friday"}
    assert len({rig.track(t.uuid_id).metadata.artist_id for t in listed}) == 1
    assert rig.track(pending.uuid_id).revision == pending.revision
    assert rig.track(other_artist.uuid_id) == other_artist
    assert rig.track(sams.uuid_id, sam) == sams


def test_a_failure_on_the_last_track_leaves_every_track_unchanged(rig: Rig) -> None:
    album = [rig.add("Airbag"), rig.add("Lucky"), rig.add("Electioneering")]
    body = rig.body(album, album="OKNOTOK", genre="Jazz")
    # Fails the update of whichever track comes third: two are already written.
    rig.sql(
        "CREATE TRIGGER forced_failure BEFORE UPDATE ON trackmetadata"
        " WHEN NEW.genre = 'Jazz' AND"
        " (SELECT COUNT(*) FROM trackmetadata WHERE genre = 'Jazz') >= 2"
        " BEGIN SELECT RAISE(ABORT, 'forced failure'); END"
    )
    before = rig.snapshot()

    with pytest.raises(sqlite3.IntegrityError, match="forced failure"):
        rig.post(body)

    assert rig.snapshot() == before
    rig.sql("DROP TRIGGER forced_failure")
    response = rig.post(body)
    assert response.status_code == 200, response.text
    assert {rig.track(t.uuid_id).metadata.genre for t in album} == {"Jazz"}


def test_a_resend_returns_the_first_result_and_changes_nothing(rig: Rig) -> None:
    album = [rig.add("Airbag"), rig.add("Lucky")]
    old_album_id = album[0].metadata.album_id
    rig.add("I Promise", album="OKNOTOK")
    # The edit removes the album the request names; the resend still answers.
    body = rig.body(album, album="OKNOTOK")
    first = rig.post(body)
    assert first.status_code == 200, first.text
    assert rig.track(album[0].uuid_id).metadata.album_id != old_album_id
    later = rig.client.patch(
        f"/tracks/{album[0].uuid_id}",
        json={"base_revision": rig.track(album[0].uuid_id).revision, "title": "Later"},
    )
    assert later.status_code == 200, later.text
    before = rig.snapshot()

    for resend in (body, body | {"tracks": body["tracks"][::-1]}):
        response = rig.post(resend)

        assert response.status_code == 200, response.text
        assert response.json() == first.json()
        assert rig.snapshot() == before


def test_the_receipt_keeps_the_new_revisions_as_its_result(rig: Rig) -> None:
    album = [rig.add("Airbag"), rig.add("Lucky")]
    response = rig.post(rig.body(album, album="OKNOTOK"))
    assert response.status_code == 200, response.text

    [(stored,)] = rig.sql("SELECT result FROM operation_receipts")
    assert json.loads(stored) == {
        "tracks": {
            t.uuid_id: {"revision": rig.track(t.uuid_id).revision, "copied": False} for t in album
        },
        "renamed_albums": [
            {
                "album_id": album[0].metadata.album_id,
                "old_name": "OK Computer",
                "new_name": "OKNOTOK",
            }
        ],
    }


def _other_value(body: Body) -> Body:
    return body | {"genre": "Pop"}


def _other_base(body: Body) -> Body:
    first, *rest = body["tracks"]
    return body | {"tracks": [first | {"base_revision": first["base_revision"] + 1}, *rest]}


def _fewer_tracks(body: Body) -> Body:
    return body | {"tracks": body["tracks"][:1]}


@pytest.mark.parametrize(
    "change", [_other_value, _other_base, _fewer_tracks], ids=["value", "base", "tracks"]
)
def test_the_same_batch_id_with_a_different_request_is_an_operation_conflict(
    rig: Rig, change: Callable[[Body], Body]
) -> None:
    album = [rig.add("Airbag"), rig.add("Lucky")]
    body = rig.body(album, genre="Rock")
    assert rig.post(body).status_code == 200
    before = rig.snapshot()

    response = rig.post(change(body))

    assert response.status_code == 409, response.text
    assert response.json()["detail"] == {
        "error": "operation_conflict",
        "message": "This operation ID was already used for a different request.",
        "retryable": False,
    }
    assert rig.snapshot() == before


def test_the_batch_id_is_an_operation_receipt_of_its_own_kind(rig: Rig) -> None:
    album = [rig.add("Airbag"), rig.add("Lucky")]
    body = rig.body(album, genre="Rock")

    assert rig.post(body).status_code == 200

    [(owner, operation, kind, result)] = rig.sql(
        "SELECT owner_id, operation_uuid, kind, result FROM operation_receipts"
    )
    assert (owner, operation, kind) == (rig.owner, body["batch_id"], "track_batch_edit")
    assert result is not None
    assert rig.sql(
        "SELECT name FROM sqlite_master WHERE type = 'table' AND name LIKE '%batch%' ORDER BY name"
    ) == [("batch_edit_jobs",), ("upload_batches",)]
    # One id space with the other kinds: a deletion cannot reuse the batch's.
    target = rig.track(album[0].uuid_id)
    deletion = DeletionJobRequest.model_validate(
        {
            "operation_uuid": body["batch_id"],
            "targets": [{"uuid_id": target.uuid_id, "base_revision": target.revision}],
            "confirmed_count": 1,
        }
    )
    with pytest.raises(OperationConflict):
        rig.db.create_deletion_job(deletion, owner_id=rig.owner, now=1)


def test_a_batch_id_already_used_by_an_upload_is_an_operation_conflict(rig: Rig) -> None:
    body = rig.body([rig.add("Airbag")], genre="Rock")
    rig.sql(
        "INSERT INTO operation_receipts"
        " (owner_id, operation_uuid, kind, request_hash, created_at, result)"
        f" VALUES ({rig.owner}, '{body['batch_id']}', 'upload_commit', '{'a' * 64}', 1, 'x')"
    )
    before = rig.snapshot()

    response = rig.post(body)

    assert response.status_code == 409, response.text
    assert response.json()["detail"]["error"] == "operation_conflict"
    assert rig.snapshot() == before


def test_stale_revisions_are_reported_per_track_and_nothing_is_saved(rig: Rig) -> None:
    fresh, stale, unknown = rig.add("Airbag"), rig.add("Lucky"), rig.add("Electioneering")
    rig.db.apply_track_metadata_edit(
        stale.uuid_id, {"title": "Moved on"}, stale.revision, owner_id=rig.owner, file_size=None
    )
    body = rig.body([fresh, stale, unknown], genre="Rock")
    body["tracks"][2]["base_revision"] = None
    before = rig.snapshot()

    response = rig.post(body)

    assert response.status_code == 409, response.text
    assert response.json()["detail"] == {
        "error": "revision_conflict",
        "conflicts": [
            {"uuid_id": uuid_id, "current_revision": rig.track(uuid_id).revision}
            for uuid_id in sorted([stale.uuid_id, unknown.uuid_id])
        ],
    }
    assert rig.snapshot() == before
    # A conflict keeps no receipt: the same batch id goes through once corrected.
    current = [rig.track(t.uuid_id) for t in (fresh, stale, unknown)]
    retry = rig.body(current, genre="Rock") | {"batch_id": body["batch_id"]}
    assert rig.post(retry).status_code == 200


def test_a_track_of_the_album_that_the_batch_leaves_out_is_a_conflict(rig: Rig) -> None:
    listed, unlisted = rig.add("Airbag"), rig.add("Lucky")
    before = rig.snapshot()

    response = rig.post(rig.body([listed], genre="Rock"))

    assert response.status_code == 409, response.text
    assert response.json()["detail"]["conflicts"] == [
        {"uuid_id": unlisted.uuid_id, "current_revision": unlisted.revision}
    ]
    assert rig.snapshot() == before


def _outside_the_album(rig: Rig, album: list[Track]) -> Body:
    return rig.body([*album, rig.add("Creep", album="Pablo Honey")], genre="Rock")


def _unknown_track(rig: Rig, album: list[Track]) -> Body:
    body = rig.body(album, genre="Rock")
    body["tracks"].append({"uuid_id": str(uuid.uuid4()), "base_revision": 1})
    return body


def _unknown_album(rig: Rig, album: list[Track]) -> Body:
    return rig.body(album, album_id=999_999, genre="Rock")


def _unknown_artist(rig: Rig, album: list[Track]) -> Body:
    return rig.body(album, artist_id=999_999, genre="Rock")


def _being_deleted(rig: Rig, album: list[Track]) -> Body:
    body = rig.body(album, genre="Rock")
    mark_pending_deletion(rig.db.context.database_path, album[1].uuid_id)
    return body


def _blanked(rig: Rig, album: list[Track]) -> Body:
    # Only the second track has no title to keep.
    edit = {"title": None, "base_revision": rig.track(album[1].uuid_id).revision}
    assert rig.client.patch(f"/tracks/{album[1].uuid_id}", json=edit).status_code == 200
    tracks = [rig.track(track.uuid_id) for track in album]
    return rig.body(tracks, artist=None, album=None)


def _error(response: httpx.Response) -> object:
    detail = response.json()["detail"]
    return detail["error"] if isinstance(detail, dict) else detail


@pytest.mark.parametrize(
    ("make", "status", "error"),
    [
        (
            _outside_the_album,
            422,
            "A listed track is not under the edited album or artist",
        ),
        (_unknown_track, 404, "Track not found"),
        (_unknown_album, 404, "Album not found"),
        (_unknown_artist, 404, "Artist not found"),
        (_being_deleted, 409, "track_pending_deletion"),
        (_blanked, 422, "Edit would leave the track with no title, artist, album, or album artist"),
    ],
    ids=["outside", "track", "album", "artist", "deleting", "blanked"],
)
def test_a_refused_batch_saves_nothing(
    rig: Rig,
    make: Callable[[Rig, list[Track]], Body],
    status: int,
    error: str,
) -> None:
    body = make(rig, [rig.add("Airbag"), rig.add("Lucky")])
    before = rig.snapshot()

    response = rig.post(body)

    assert response.status_code == status, response.text
    assert _error(response) == error
    assert rig.snapshot() == before


@pytest.mark.parametrize(
    ("edit", "message"),
    [
        ({"title": "Fitter Happier"}, "Title can be edited on one track only"),
        ({"title": None}, "Title can be edited on one track only"),
        ({"track_number": 7}, "Track number can be edited on one track only"),
        (
            {"genre": "Rock", "title": "Fitter Happier", "track_number": 7},
            "Title and Track number can be edited on one track only",
        ),
    ],
    ids=["title", "title_cleared", "track_number", "both_among_others"],
)
def test_a_title_or_a_track_number_is_saved_for_one_track_and_refused_for_two(
    rig: Rig, edit: Body, message: str
) -> None:
    single = rig.add("Creep", album="Pablo Honey")
    album = [rig.add("Airbag"), rig.add("Lucky")]
    before = rig.snapshot()

    refused = rig.post(rig.body(album, **edit))

    assert refused.status_code == 422, refused.text
    assert refused.json()["detail"] == [
        {"type": "value_error", "loc": ["body"], "msg": f"Value error, {message}"}
    ]
    assert rig.snapshot() == before
    # What an album's tracks do share is still edited on all of them.
    assert rig.post(rig.body(album, disc_number=2, date="1997-05-21")).status_code == 200
    assert rig.post(rig.body([single], **edit)).status_code == 200
    saved = rig.track(single.uuid_id).metadata
    assert {field: getattr(saved, field) for field in edit} == edit


@pytest.mark.parametrize(
    "change",
    [
        lambda body: body | {"artist_id": 1},
        lambda body: {k: v for k, v in body.items() if k != "album_id"},
        lambda body: body | {"tracks": body["tracks"] * 2},
        lambda body: body | {"tracks": []},
        lambda body: body | {"tracks": [{"uuid_id": body["tracks"][0]["uuid_id"]}]},
        lambda body: body | {"write_mode": "master_only"},
        lambda body: {k: v for k, v in body.items() if k != "batch_id"},
    ],
    ids=["two_targets", "no_target", "twice", "no_tracks", "no_base", "write_mode", "no_batch_id"],
)
def test_a_malformed_batch_is_refused(rig: Rig, change: Callable[[Body], Body]) -> None:
    good = rig.body([rig.add("Airbag")], genre="Rock")
    body = change(good)
    before = rig.snapshot()

    response = rig.post(body)

    assert response.status_code == 422, response.text
    assert rig.snapshot() == before
    assert rig.post(good).status_code == 200


def test_a_body_over_4_mib_is_refused_before_it_is_read_as_json(rig: Rig) -> None:
    limit = 4 * 1024 * 1024

    at_the_limit = rig.client.post(URL, content=b"x" * limit)
    over = rig.client.post(URL, content=b"x" * (limit + 1))

    assert at_the_limit.status_code == 422
    assert (over.status_code, _error(over)) == (413, "request_too_large")


def test_a_batch_may_list_50_000_tracks_and_they_fit_its_body(rig: Rig) -> None:
    body = rig.body([rig.add("Airbag")], genre="Rock")
    listed = [{"uuid_id": str(uuid.UUID(int=n)), "base_revision": 2**31} for n in range(50_001)]
    body["tracks"] = listed[:50_000]
    assert len(json.dumps(body)) < BATCH_EDIT_BODY_LIMIT

    response = rig.post(body | {"tracks": listed})

    assert response.status_code == 422, response.text
    assert [(e["loc"], e["type"]) for e in response.json()["detail"]] == [
        (["body", "tracks"], "too_long")
    ]


def test_of_a_batch_edit_and_a_deletion_sent_twice_only_the_edit_stores_an_answer(
    rig: Rig,
) -> None:
    album = [rig.add("Airbag"), rig.add("Lucky")]
    body = rig.body(album, genre="Rock")
    edited = rig.post(body)
    assert edited.status_code == 200, edited.text
    target = rig.track(album[0].uuid_id)
    operation = str(uuid.UUID(int=7))

    def deletion(base_revision: int) -> DeletionJobRequest:
        return DeletionJobRequest.model_validate(
            {
                "operation_uuid": operation,
                "targets": [{"uuid_id": target.uuid_id, "base_revision": base_revision}],
                "confirmed_count": 1,
            }
        )

    assert rig.db.create_deletion_job(deletion(target.revision), owner_id=rig.owner, now=1)
    answers = rig.sql("SELECT kind, result IS NULL FROM operation_receipts ORDER BY kind")
    assert answers == [("track_batch_edit", 0), ("track_deletion", 1)]
    before = rig.snapshot()

    again = rig.post(body)
    assert (again.status_code, again.json()) == (200, edited.json())
    assert not rig.db.create_deletion_job(deletion(target.revision), owner_id=rig.owner, now=2)
    with pytest.raises(OperationConflict):
        rig.db.create_deletion_job(deletion(target.revision + 1), owner_id=rig.owner, now=3)
    assert rig.snapshot() == before
