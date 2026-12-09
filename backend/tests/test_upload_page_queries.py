"""A page of upload items resolves every match it names in two queries.

The page route is counted with a trace on every connection the app opens: the
number of statements does not grow with the matches per item, the two lookups
read through indexes, and every statement the page runs is timed once on a
separate connection (the figures are recorded, not asserted: a millisecond
budget is measured outside the tests). The tests count on a
page of PAGE items; the timing test records its figures on a page of
TIMED_PAGE = 100 items, the route's maximum, which is the size the budget is
measured on.
"""

import contextlib
import json
import os
import sqlite3
import time
from collections.abc import Callable, Iterator
from pathlib import Path
from typing import Unpack

import pytest

from app.database import core
from tests.conftest import _OpenOptions
from tests.generated_rows import upload_page_items
from tests.identity_worker_fixtures import add_track, sql
from tests.owned_database import add_test_user
from tests.shared_app import SharedApp, restored_after, start_shared_app
from tests.upload_test_fixtures import ApiClient, UploadApi, pin_upload_clock
from tests.upload_validation_fixtures import new_uuid, stage_item

NOW = 1_700_000_000
LAYER = {
    "subject_state": "current",
    "library_pending": 0,
    "library_failed": 0,
    "library_not_comparable": 0,
}
PAGE = 16
TIMED_PAGE = 100  # the route's largest page (``limit`` is at most 100)
POOL = 12
TRACK_LOOKUP = "FROM tracks t JOIN trackmetadata tm"
STAGED_LOOKUP = "LEFT JOIN upload_batches"


@pytest.fixture(scope="module")
def page_app(tmp_path_factory: pytest.TempPathFactory) -> Iterator[SharedApp]:
    with contextlib.ExitStack() as stack:
        yield start_shared_app(stack, tmp_path_factory.mktemp("page-app"))


class Env(UploadApi):
    def __init__(self, client: ApiClient, tmp_path: Path) -> None:
        super().__init__(client)
        self.tmp_path = tmp_path

    def track(self, title: object, *, owner_id: int | None = None) -> str:
        uuid_id = add_track(
            self.db, self.tmp_path / "music" / f"{new_uuid()}.flac", owner_id=owner_id or self.admin
        )
        sql(
            self.db,
            "UPDATE trackmetadata SET title = ?, artist = 'A', album = 'B' WHERE uuid_id = ?",
            (title, uuid_id),
        )
        return uuid_id

    def item(
        self,
        *,
        state: object,
        owner_id: int | None = None,
        batch_uuid: str | None = None,
        result_track: object | None = None,
    ) -> dict:
        staged = stage_item(
            self.db, self.root, owner_id=owner_id or self.admin, batch_uuid=batch_uuid
        )
        sql(
            self.db,
            "UPDATE upload_items SET state = ?, result_track_uuid = ?, result_revision = ?"
            " WHERE owner_id = ? AND item_uuid = ?",
            (
                state,
                result_track,
                None if result_track is None else 1,
                staged["owner_id"],
                staged["item_uuid"],
            ),
        )
        return staged

    def pools(self) -> tuple[list[str], list[str], list[str]]:
        """Library tracks, waiting items, items imported into tracks of their own."""
        tracks = [self.track(f"Track {n}") for n in range(POOL)]
        waiting = [self.item(state="review_ready")["item_uuid"] for _ in range(POOL)]
        imported = [
            self.item(state="imported", result_track=self.track(f"Imported {n}"))["item_uuid"]
            for n in range(POOL)
        ]
        return tracks, waiting, imported

    def page_of_items(
        self, per_item: int, pools: tuple[list[str], list[str], list[str]], size: int = PAGE
    ) -> str:
        """A batch of ``size`` items, each naming ``per_item`` matches of every kind; the first
        few are conflicts that retain library tracks."""
        tracks, waiting, imported = pools
        batch = new_uuid()
        entries = []
        for n in range(size):
            matches = []
            for k in range(per_item):
                matches.append(
                    {
                        "ref": "library_track",
                        "id": tracks[(n + k) % POOL],
                        "kind": "exact",
                        "band": "exact",
                        "score": None,
                    }
                )
                matches.append(
                    {
                        "ref": "staged_item",
                        "id": waiting[(n + k) % POOL],
                        "kind": "exact",
                        "band": "exact",
                        "score": None,
                    }
                )
                matches.append(
                    {
                        "ref": "staged_item",
                        "id": imported[(n + k) % POOL],
                        "kind": "exact",
                        "band": "exact",
                        "score": None,
                    }
                )
            report = json.dumps(
                {
                    "v": 1,
                    "status": "complete",
                    "exact": LAYER,
                    "fingerprint": LAYER,
                    "matches": matches,
                }
            )
            conflict = n < 5
            entries.append(
                {
                    "state": "duplicate_conflict" if conflict else "review_ready",
                    "duplicate_report": report,
                    "conflict_track_uuids": json.dumps(tracks[:per_item]) if conflict else None,
                }
            )
        upload_page_items(self.db, owner_id=self.admin, batch_uuid=batch, items=entries)
        return batch

    def run_page(
        self, monkeypatch: pytest.MonkeyPatch, batch: object, limit: int = PAGE
    ) -> tuple[list[dict], list[str]]:
        """The page route's answer and the SELECT statements it ran."""
        statements: list[str] = []
        real_open = core.open_connection

        def tracing(
            path: str | os.PathLike[str], **kwargs: Unpack[_OpenOptions]
        ) -> sqlite3.Connection:
            conn = real_open(path, **kwargs)
            conn.set_trace_callback(statements.append)
            return conn

        monkeypatch.setattr(core, "open_connection", tracing)
        response = self.client.get(f"/tracks/uploads/{batch}/items?limit={limit}")
        monkeypatch.setattr(core, "open_connection", real_open)
        assert response.status_code == 200, response.text
        selects = [s for s in statements if s.lstrip().upper().startswith("SELECT")]
        return response.json()["items"], selects


@pytest.fixture
def env(page_app: SharedApp, tmp_path: Path) -> Iterator[Env]:
    with restored_after(page_app) as client:
        pin_upload_clock(client, NOW)
        yield Env(client, tmp_path)


def test_the_statement_count_of_a_page_does_not_grow_with_its_matches(
    env: Env, monkeypatch: pytest.MonkeyPatch
) -> None:
    pools = env.pools()
    one = env.page_of_items(1, pools)
    ten = env.page_of_items(10, pools)

    items_one, selects_one = env.run_page(monkeypatch, one)
    items_ten, selects_ten = env.run_page(monkeypatch, ten)

    assert (len(items_one), len(items_ten)) == (PAGE, PAGE)
    assert len(items_ten[-1]["duplicate_check"]["matches"]) == 30
    assert len(items_one[-1]["duplicate_check"]["matches"]) == 3
    assert len(selects_one) == len(selects_ten)
    for selects in (selects_one, selects_ten):
        assert sum(TRACK_LOOKUP in s for s in selects) == 1, selects
        assert sum(STAGED_LOOKUP in s for s in selects) == 1, selects


def test_the_page_answers_each_kind_of_match(env: Env, monkeypatch: pytest.MonkeyPatch) -> None:
    pools = env.pools()
    batch = env.page_of_items(1, pools)

    items, _selects = env.run_page(monkeypatch, batch)

    by_kind = {}
    for match in items[-1]["duplicate_check"]["matches"]:
        by_kind.setdefault(match["subject_kind"], []).append(match)
    library = {m["track"]["title"] for m in by_kind["library_track"]}
    [staged] = by_kind["staged_item"]
    assert (staged["available"], staged["staged_item"]["filename"]) == (True, "a.flac")
    assert staged["staged_item"]["batch_created_at"] == 100
    assert library == {"Track 3", "Imported 3"}  # the imported item reads as its track
    conflict = items[0]["conflict_matches"]
    assert [m["track"]["title"] for m in conflict] == ["Track 0"]


def test_the_two_lookups_read_through_indexes(env: Env, monkeypatch: pytest.MonkeyPatch) -> None:
    pools = env.pools()
    batch = env.page_of_items(3, pools)
    _items, selects = env.run_page(monkeypatch, batch)
    lookups = [s for s in selects if TRACK_LOOKUP in s or STAGED_LOOKUP in s]
    assert len(lookups) == 2

    conn = sqlite3.connect(env.db.context.database_path)
    try:
        for statement in lookups:
            plan = [row[3] for row in conn.execute("EXPLAIN QUERY PLAN " + statement)]
            assert any(step.startswith("SEARCH") for step in plan), plan
            assert not any(step.startswith("SCAN") for step in plan), plan
    finally:
        conn.close()


def test_every_query_of_a_page_is_timed(
    env: Env, monkeypatch: pytest.MonkeyPatch, record_property: Callable[[str, object], None]
) -> None:
    pools = env.pools()
    batch = env.page_of_items(10, pools, TIMED_PAGE)
    items, selects = env.run_page(monkeypatch, batch, TIMED_PAGE)
    assert len(items) == TIMED_PAGE

    conn = sqlite3.connect(env.db.context.database_path)
    try:
        for number, statement in enumerate(selects):
            started = time.perf_counter()
            conn.execute(statement).fetchall()
            record_property(
                f"page_query_{number}_ms", round((time.perf_counter() - started) * 1000, 3)
            )
    finally:
        conn.close()
    assert selects


def test_another_users_track_or_item_reads_as_unavailable(
    env: Env, monkeypatch: pytest.MonkeyPatch
) -> None:
    bob = add_test_user(env.db, "bob")
    bobs_track = env.track("Bob's", owner_id=bob)
    bobs_item = env.item(state="review_ready", owner_id=bob)["item_uuid"]
    mine = env.item(state="review_ready")
    report = json.dumps(
        {
            "v": 1,
            "status": "complete",
            "exact": LAYER,
            "fingerprint": LAYER,
            "matches": [
                {
                    "ref": "library_track",
                    "id": bobs_track,
                    "kind": "exact",
                    "band": "exact",
                    "score": None,
                },
                {
                    "ref": "staged_item",
                    "id": bobs_item,
                    "kind": "exact",
                    "band": "exact",
                    "score": None,
                },
            ],
        }
    )
    sql(
        env.db,
        "UPDATE upload_items SET duplicate_report = ? WHERE owner_id = ? AND item_uuid = ?",
        (report, env.admin, mine["item_uuid"]),
    )

    items, _selects = env.run_page(monkeypatch, mine["batch_uuid"])

    [track_match, item_match] = items[0]["duplicate_check"]["matches"]
    assert (track_match["available"], track_match["track"]) == (False, None)
    assert (item_match["available"], item_match["staged_item"]) == (False, None)
    assert env.db.upload_page_tracks([bobs_track], owner_id=env.admin) == {}
    assert env.db.upload_page_staged_items([bobs_item], owner_id=env.admin) == {}
    assert list(env.db.upload_page_tracks([bobs_track], owner_id=bob)) == [bobs_track]
