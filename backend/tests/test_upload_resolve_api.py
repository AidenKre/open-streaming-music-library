"""``POST /tracks/uploads/items/{item}/resolve-duplicate``:
`{operation_uuid, expected_review_version, existing_track_uuid}` from
`review_ready` or `duplicate_conflict`, through the operation-receipt helper.
The UUID must be one of the item's reported library matches (exact or
fingerprint) or one of the matches retained by its `duplicate_conflict`, and
still live; both are revalidated under the item lock, then the item closes as
terminal `duplicate` pointing at that track. The existing track is never
edited. Repeats return the receipt. `duplicate` carries the chosen track and
whether the match was exact or fingerprint; the body is bounded; a foreign
item reads as unknown."""

import json
import uuid
from collections.abc import Callable, Sequence
from typing import TypedDict

import pytest
from fastapi.testclient import TestClient
from httpx import Response

from tests.conftest import AppClient
from tests.identity_worker_fixtures import add_track, sql
from tests.owned_database import add_test_user
from tests.rows import must
from tests.upload_commit_fixtures import accept, ready_item, reservations
from tests.upload_test_fixtures import ApiClient, UploadApi
from tests.upload_validation_fixtures import stage_item

NOW = 1_700_000_000
UNKNOWN = "00000000-0000-4000-8000-0000000000ff"
LAYER = {
    "subject_state": "current",
    "library_pending": 0,
    "library_failed": 0,
    "library_not_comparable": 0,
}


def report(*matches: tuple[str, str, str]) -> str:
    """matches: (ref, id, kind) triples."""
    return json.dumps(
        {
            "v": 1,
            "status": "complete",
            "exact": LAYER,
            "fingerprint": LAYER,
            "matches": [
                {
                    "ref": ref,
                    "id": ref_id,
                    "kind": kind,
                    "band": "exact" if kind == "exact" else "strong",
                    "score": None if kind == "exact" else 0.97,
                }
                for ref, ref_id, kind in matches
            ],
        }
    )


class Env(UploadApi):
    def __init__(self, client: ApiClient) -> None:
        super().__init__(client)
        self.n = 0

    def track(self, owner_id: int | None = None) -> str:
        self.n += 1
        return add_track(
            self.db, self.root.parent / f"lib-{self.n}.flac", owner_id=owner_id or self.admin
        )

    def item(
        self,
        matches: Sequence[tuple[str, str, str]] = (),
        state: str = "review_ready",
        *,
        owner_id: int | None = None,
        **columns: object,
    ) -> dict:
        staged = stage_item(
            self.db, self.root, owner_id=owner_id or self.admin, state="review_ready"
        )
        columns = {"duplicate_report": report(*matches), **columns}
        names = ["state", *columns]
        sql(
            self.db,
            "UPDATE upload_items SET "
            + ", ".join(f"{n} = ?" for n in names)
            + " WHERE owner_id = ? AND item_uuid = ?",
            (state, *columns.values(), staged["owner_id"], staged["item_uuid"]),
        )
        return staged

    def resolve(
        self,
        staged_or_uuid: str | dict,
        track: object,
        *,
        op: str | None = None,
        version: int = 0,
        raw: bytes | None = None,
        **extra: object,
    ) -> Response:
        item = staged_or_uuid if isinstance(staged_or_uuid, str) else staged_or_uuid["item_uuid"]
        url = f"/tracks/uploads/items/{item}/resolve-duplicate"
        if raw is not None:
            return self.client.post(url, content=raw, headers={"Content-Type": "application/json"})
        return self.client.post(
            url,
            json={
                "operation_uuid": op or str(uuid.uuid4()),
                "expected_review_version": version,
                "existing_track_uuid": track,
                **extra,
            },
        )

    def library(self) -> dict[str, list[dict]]:
        return {
            t: sql(self.db, f"SELECT * FROM {t} ORDER BY 1")
            for t in ("tracks", "trackmetadata", "track_audio_identity")
        }

    def state(self) -> dict[str, object]:
        return {
            "items": sql(self.db, "SELECT * FROM upload_items ORDER BY item_uuid"),
            "receipts": sql(self.db, "SELECT * FROM operation_receipts ORDER BY operation_uuid"),
            "journal": sql(self.db, "SELECT * FROM upload_commit_journal ORDER BY operation_uuid"),
            "reservations": reservations(self.db, self.admin),
            "library": self.library(),
        }

    def source_rows(self, staged: dict) -> list[dict]:
        return [
            r
            for r in reservations(self.db, staged["owner_id"])
            if r["purpose"] == "upload_source" and r["subject_ref"] == staged["item_uuid"]
        ]


@pytest.fixture
def env(client: TestClient) -> Env:
    return Env(client)


class _Seeded(TypedDict, total=False):
    env: Env
    track: str
    staged: dict


@pytest.fixture(scope="module")
def seeded() -> _Seeded:
    return {}


@pytest.fixture(scope="module")
def module_app_seed(seeded: _Seeded) -> Callable[[ApiClient], None]:
    def seed(client: ApiClient) -> None:
        env = Env(client)
        track = env.track()
        seeded.update(env=env, track=track, staged=env.item([("library_track", track, "exact")]))

    return seed


def _error(response: Response) -> str:
    return response.json()["detail"]["error"]


# ── success ─────────────────────────────────────────────────────────────────


@pytest.mark.parametrize("kind", ["exact", "fingerprint"])
def test_resolving_a_review_ready_item_closes_it_as_duplicate_of_the_track(
    env: Env, kind: str
) -> None:
    track = env.track()
    staged = env.item([("library_track", track, kind)])
    library_before = env.library()

    r = env.resolve(staged, track)

    assert r.status_code == 200, r.text
    body = r.json()
    assert (body["state"], body["result_track_uuid"], body["duplicate_kind"]) == (
        "duplicate",
        track,
        kind,
    )
    assert body["error"] is None and body["result_revision"] is None
    assert env.library() == library_before
    assert not staged["source"].exists()
    assert env.source_rows(staged) == []
    assert env.client.get(f"/tracks/uploads/items/{staged['item_uuid']}").json() == body


def test_use_existing_track_ends_the_item_through_the_one_duplicate_function(env: Env) -> None:
    from unittest.mock import patch

    from app.database.database import Database

    track = env.track()
    staged = env.item([("library_track", track, "exact")])

    with patch.object(
        Database,
        "_end_item_as_duplicate_in",
        autospec=True,
        side_effect=Database._end_item_as_duplicate_in,
    ) as spy:
        r = env.resolve(staged, track)

    assert r.status_code == 200, r.text
    assert (r.json()["state"], r.json()["result_track_uuid"], r.json()["duplicate_kind"]) == (
        "duplicate",
        track,
        "exact",
    )
    assert spy.call_count == 1
    kwargs = spy.call_args.kwargs
    assert (
        kwargs["owner_id"],
        kwargs["item_uuid"],
        kwargs["from_states"],
        kwargs["track_uuid"],
        kwargs["kind"],
        kwargs["now"],
    ) == (
        env.admin,
        staged["item_uuid"],
        ("review_ready", "duplicate_conflict"),
        track,
        "exact",
        NOW,
    )


def _end_directly(
    env: Env, staged: dict, track: str, *, from_states: tuple[str, str] | tuple[str]
) -> bool:
    with env.db._connection(commit=True, immediate=True) as conn:
        return env.db._end_item_as_duplicate_in(
            conn,
            owner_id=env.admin,
            item_uuid=staged["item_uuid"],
            from_states=from_states,
            track_uuid=track,
            kind="exact",
            now=NOW + 5,
        )


def test_the_duplicate_function_returns_false_and_writes_nothing_for_an_item_in_another_state(
    env: Env,
) -> None:
    track = env.track()
    staged = env.item([("library_track", track, "exact")], "cancelled")
    before = env.state()
    batches_before = sql(env.db, "SELECT * FROM upload_batches ORDER BY batch_uuid")

    assert (
        _end_directly(env, staged, track, from_states=("review_ready", "duplicate_conflict"))
        is False
    )

    assert env.state() == before
    assert sql(env.db, "SELECT * FROM upload_batches ORDER BY batch_uuid") == batches_before


def test_the_duplicate_function_ends_a_review_ready_item_and_leaves_no_hold_reason(
    env: Env,
) -> None:
    track = env.track()
    staged = env.item([("library_track", track, "exact")], hold_reason="needs_tags")

    assert _end_directly(env, staged, track, from_states=("review_ready",)) is True

    assert sql(
        env.db,
        "SELECT state, result_track_uuid, duplicate_kind, hold_reason, "
        "conflict_track_uuids, updated_at FROM upload_items WHERE item_uuid = ?",
        (staged["item_uuid"],),
    ) == [
        {
            "state": "duplicate",
            "result_track_uuid": track,
            "duplicate_kind": "exact",
            "hold_reason": None,
            "conflict_track_uuids": None,
            "updated_at": NOW + 5,
        }
    ]


def _remembered(env: Env) -> list[dict]:
    return sql(
        env.db,
        "SELECT owner_id, sha256, byte_length, track_uuid FROM uploaded_files "
        "ORDER BY sha256, byte_length",
    )


def _digest_of(env: Env, staged: dict) -> tuple[str, int]:
    [row] = sql(
        env.db,
        "SELECT expected_sha256, expected_bytes FROM upload_items "
        "WHERE owner_id = ? AND item_uuid = ?",
        (staged["owner_id"], staged["item_uuid"]),
    )
    return row["expected_sha256"], row["expected_bytes"]


def test_use_existing_track_remembers_the_file_by_its_digest_and_length(env: Env) -> None:
    track = env.track()
    staged = env.item([("library_track", track, "exact")])
    sha, length = _digest_of(env, staged)

    assert env.resolve(staged, track).status_code == 200

    assert _remembered(env) == [
        {"owner_id": env.admin, "sha256": sha, "byte_length": length, "track_uuid": track}
    ]


def test_two_items_with_the_same_bytes_ended_as_duplicates_keep_one_row(env: Env) -> None:
    track = env.track()
    first = env.item([("library_track", track, "exact")])
    second = env.item([("library_track", track, "exact")])
    assert _digest_of(env, first) == _digest_of(env, second)

    assert env.resolve(first, track).status_code == 200
    assert env.resolve(second, track).status_code == 200

    assert len(_remembered(env)) == 1


def test_a_zip_member_ended_as_duplicate_writes_no_row(env: Env) -> None:
    track = env.track()
    parent = stage_item(
        env.db, env.root, owner_id=env.admin, state="validating", content=b"zip-bytes"
    )
    sql(
        env.db,
        "UPDATE upload_items SET kind = 'zip', state = 'expanded' WHERE owner_id = "
        "? AND item_uuid = ?",
        (env.admin, parent["item_uuid"]),
    )
    member = stage_item(
        env.db,
        env.root,
        owner_id=env.admin,
        state="review_ready",
        batch_uuid=parent["batch_uuid"],
        content=b"member-bytes",
    )
    sql(
        env.db,
        "UPDATE upload_items SET parent_item_uuid = ?, member_order_key = 'a.flac', "
        "duplicate_report = ? WHERE owner_id = ? AND item_uuid = ?",
        (
            parent["item_uuid"],
            report(("library_track", track, "exact")),
            env.admin,
            member["item_uuid"],
        ),
    )

    assert env.resolve(member, track).status_code == 200

    assert sql(
        env.db, "SELECT state FROM upload_items WHERE item_uuid = ?", (member["item_uuid"],)
    ) == [{"state": "duplicate"}]
    assert _remembered(env) == []


def test_a_call_that_changes_nothing_writes_no_row(env: Env) -> None:
    track = env.track()
    staged = env.item([("library_track", track, "exact")], "cancelled")

    assert (
        _end_directly(env, staged, track, from_states=("review_ready", "duplicate_conflict"))
        is False
    )

    assert _remembered(env) == []


def test_a_match_retained_only_by_the_conflict_is_accepted_as_exact(env: Env) -> None:
    track, other = env.track(), env.track()
    staged = env.item(
        [("library_track", other, "fingerprint")],
        "duplicate_conflict",
        conflict_track_uuids=json.dumps([track]),
    )

    r = env.resolve(staged, track)

    assert r.status_code == 200, r.text
    assert (r.json()["state"], r.json()["result_track_uuid"], r.json()["duplicate_kind"]) == (
        "duplicate",
        track,
        "exact",
    )


@pytest.mark.parametrize("stored", [lambda track: "5", lambda track: json.dumps({track: 1})])
def test_a_conflict_list_that_is_not_a_list_of_track_uuids_leaves_no_match_to_use(
    env: Env, stored: Callable[[str], str]
) -> None:
    track = env.track()
    staged = env.item([], "duplicate_conflict", conflict_track_uuids=stored(track))
    before = env.state()

    r = env.resolve(staged, track)

    assert r.status_code == 409, r.text
    assert _error(r) == "upload_duplicate_match_unavailable"
    assert env.state() == before


def test_resolving_never_touches_the_commit_journal(env: Env) -> None:
    track = env.track()
    staged = ready_item(env.db, env.root, owner_id=env.admin)
    commit = accept(env.db, staged)
    sql(
        env.db,
        "UPDATE upload_commit_journal SET state = 'duplicate_conflict' WHERE operation_uuid = ?",
        (commit["op"],),
    )
    sql(
        env.db,
        "UPDATE upload_items SET state = 'duplicate_conflict', conflict_track_uuids = ?"
        " WHERE item_uuid = ?",
        (json.dumps([track]), staged["item_uuid"]),
    )
    journal = sql(env.db, "SELECT * FROM upload_commit_journal")

    r = env.resolve(staged, track)

    assert r.status_code == 200, r.text
    assert sql(env.db, "SELECT * FROM upload_commit_journal") == journal


# ── repeats ─────────────────────────────────────────────────────────────────


def test_an_exact_replay_returns_the_current_item_and_changes_nothing(env: Env) -> None:
    track = env.track()
    staged = env.item([("library_track", track, "exact")])
    op = str(uuid.uuid4())
    first = env.resolve(staged, track, op=op)
    after = env.state()

    again = env.resolve(staged, track, op=op)

    assert (first.status_code, again.status_code) == (200, 200), again.text
    assert again.json()["state"] == "duplicate"
    assert again.json() == first.json()
    assert env.state() == after
    [receipt] = sql(env.db, "SELECT kind, result FROM operation_receipts")
    assert receipt == {"kind": "upload_resolve_duplicate", "result": staged["item_uuid"]}


@pytest.mark.parametrize("change", ["other_track", "other_version"])
def test_the_same_operation_with_another_body_is_a_conflict(env: Env, change: str) -> None:
    track, other = env.track(), env.track()
    staged = env.item([("library_track", track, "exact"), ("library_track", other, "exact")])
    op = str(uuid.uuid4())
    assert env.resolve(staged, track, op=op).status_code == 200
    after = env.state()

    r = env.resolve(
        staged,
        other if change == "other_track" else track,
        op=op,
        version=0 if change == "other_track" else 1,
    )

    assert (r.status_code, _error(r)) == (409, "operation_conflict"), r.text
    assert r.json()["detail"]["retryable"] is False
    assert env.state() == after


def test_the_same_operation_on_another_item_is_a_conflict(env: Env) -> None:
    track = env.track()
    first = env.item([("library_track", track, "exact")])
    second = env.item([("library_track", track, "exact")])
    op = str(uuid.uuid4())
    assert env.resolve(first, track, op=op).status_code == 200
    after = env.state()

    r = env.resolve(second, track, op=op)

    assert (r.status_code, _error(r)) == (409, "operation_conflict"), r.text
    assert env.state() == after


# ── refusals ────────────────────────────────────────────────────────────────


def test_a_foreign_item_answers_exactly_like_an_unknown_one(env: Env) -> None:
    other = add_test_user(env.db, "bob")
    track = env.track(owner_id=other)
    theirs = env.item([("library_track", track, "exact")], owner_id=other)
    before = env.state()

    foreign = env.resolve(theirs, track)
    unknown = env.resolve(UNKNOWN, track)

    assert (foreign.status_code, unknown.status_code) == (404, 404), foreign.text
    assert foreign.json() == unknown.json()
    assert _error(foreign) == "upload_item_not_found"
    assert env.state() == before


def test_a_stale_review_version_is_refused_and_stores_no_receipt(env: Env) -> None:
    track = env.track()
    staged = env.item([("library_track", track, "exact")], review_version=2)
    before = env.state()
    op = str(uuid.uuid4())

    r = env.resolve(staged, track, op=op, version=1)

    assert (r.status_code, _error(r)) == (409, "upload_review_version_conflict"), r.text
    assert r.json()["detail"]["review_version"] == 2
    assert env.state() == before
    assert env.resolve(staged, track, op=op, version=2).status_code == 200


NOT_RESOLVABLE = {
    "allocated": {},
    "receiving": {},
    "validating": {},
    "committing": {},
    "imported": {"result_track_uuid": UNKNOWN, "result_revision": 1},
    "duplicate": {"result_track_uuid": UNKNOWN, "duplicate_kind": "exact"},
    "failed": {"error_code": "x"},
    "cancelled": {},
    "expired": {},
}


@pytest.mark.parametrize("state", sorted(NOT_RESOLVABLE))
def test_only_review_ready_and_duplicate_conflict_items_can_be_resolved(
    env: Env, state: str
) -> None:
    track = env.track()
    staged = env.item([("library_track", track, "exact")], state, **NOT_RESOLVABLE[state])
    before = env.state()

    r = env.resolve(staged, track)

    assert (r.status_code, _error(r)) == (409, "upload_item_not_resolvable"), r.text
    assert r.json()["detail"]["state"] == state
    assert env.state() == before


def test_a_track_that_is_not_a_live_reported_match_is_unavailable_with_one_body(env: Env) -> None:
    other = add_test_user(env.db, "bob")
    reported, unreported = env.track(), env.track()
    deleted = env.track()
    foreign = env.track(owner_id=other)
    for table in ("track_audio_identity", "trackmetadata", "tracks"):
        sql(env.db, f"DELETE FROM {table} WHERE uuid_id = ?", (deleted,))
    sibling = env.item([])
    staged = env.item(
        [
            ("library_track", reported, "exact"),
            ("library_track", deleted, "exact"),
            ("library_track", foreign, "exact"),
            ("staged_item", sibling["item_uuid"], "exact"),
        ]
    )
    before = env.state()

    responses = [
        env.resolve(staged, t)
        for t in (unreported, deleted, foreign, str(uuid.uuid4()), sibling["item_uuid"])
    ]

    for r in responses:
        assert (r.status_code, _error(r)) == (409, "upload_duplicate_match_unavailable"), r.text
        assert r.json()["detail"]["retryable"] is False
    assert all(r.json() == responses[0].json() for r in responses)
    assert env.state() == before


# ── body handling ───────────────────────────────────────────────────────────


def test_a_body_over_the_bound_is_413(module_app_client: AppClient, seeded: _Seeded) -> None:
    env, staged = must(seeded.get("env")), must(seeded.get("staged"))
    r = env.resolve(staged, None, raw=b" " * (256 * 1024 + 1))
    assert r.status_code == 413


def test_unknown_fields_are_422_without_echoing_the_input(
    module_app_client: AppClient, seeded: _Seeded
) -> None:
    env, track, staged = (
        must(seeded.get("env")),
        must(seeded.get("track")),
        must(seeded.get("staged")),
    )
    before = env.state()

    r = env.resolve(staged, track, secret_field="hunter2-value")

    assert r.status_code == 422
    assert (
        "hunter2-value" not in r.text
    )  # values are never echoed; the field's name is (shared 422 shape)
    assert env.state() == before


def test_a_retained_exact_conflict_match_stays_exact_when_the_report_says_fingerprint(
    env: Env,
) -> None:
    """Exact wins over fingerprint for the same track (finder rule)."""
    track = env.track()
    staged = env.item(
        [("library_track", track, "fingerprint")],
        "duplicate_conflict",
        conflict_track_uuids=json.dumps([track]),
    )

    r = env.resolve(staged, track)

    assert r.status_code == 200, r.text
    assert r.json()["duplicate_kind"] == "exact"


def _imported(env: Env, staged: dict, track: str) -> None:
    sql(
        env.db,
        "UPDATE upload_items SET state = 'imported', result_track_uuid = ?, result_revision = 1"
        " WHERE owner_id = ? AND item_uuid = ?",
        (track, staged["owner_id"], staged["item_uuid"]),
    )


def test_a_staged_match_imported_since_can_be_used_as_the_existing_track(env: Env) -> None:
    """The page reports a staged match that has since been imported as a library match of its
    track; the button that answer enables must be accepted."""
    first = env.item([])
    second = env.item([("staged_item", first["item_uuid"], "exact")])
    track = env.track()
    _imported(env, first, track)

    page = env.client.get(f"/tracks/uploads/items/{second['item_uuid']}").json()
    [match] = page["duplicate_check"]["matches"]
    assert (match["subject_kind"], match["track_uuid"], match["available"]) == (
        "library_track",
        track,
        True,
    )

    r = env.resolve(second, track)

    assert r.status_code == 200, r.text
    body = r.json()
    assert (body["state"], body["result_track_uuid"], body["duplicate_kind"]) == (
        "duplicate",
        track,
        "exact",
    )


def test_a_staged_match_of_another_owner_imported_since_is_unavailable(env: Env) -> None:
    other = add_test_user(env.db, "bob")
    foreign = env.item([], owner_id=other)
    staged = env.item([("staged_item", foreign["item_uuid"], "exact")])
    track = env.track()
    _imported(env, foreign, track)
    before = env.state()

    r = env.resolve(staged, track)

    assert (r.status_code, _error(r)) == (409, "upload_duplicate_match_unavailable"), r.text
    assert env.state() == before
