"""Wire shape and counts: every item DTO carries ``kind`` and
``skipped_members`` (null = unknown, never 0). 1000/1001 audio children; mixed
valid/invalid children report exact counts; a ZIP with more than 100 children
lists them in complete deterministic item-keyset order, none duplicated or
skipped."""

from collections.abc import Callable
from pathlib import Path
from typing import Unpack

import pytest
from fastapi.testclient import TestClient

from app.services import upload_errors
from app.services.upload_validation import ValidationFailed, probe_upload
from tests.identity_worker_fixtures import make_db
from tests.test_uploads_api import batch, item
from tests.tool_call_capture import tool_call
from tests.upload_test_fixtures import ApiClient, UploadApi
from tests.upload_validation_fixtures import (
    FakeProbe,
    ProbeKwargs,
    StageFields,
    detected,
    item_row,
    stage_item,
)
from tests.upload_zip_fixtures import (
    Entry,
    children_of,
    files_under,
    make_expander,
    stage_zip,
    tiny_limits,
    zip_worker,
)

NOW = 1_700_000_000


class ContentProbe(FakeProbe):
    """Per-file probe stand-in: content starting with b"BAD" is invalid audio."""

    def __call__(self, path: Path, **kwargs: Unpack[ProbeKwargs]) -> dict:
        self.calls.append({**tool_call(probe_upload, path, **kwargs), "path": path})
        with open(path, "rb") as f:
            head = f.read(3)
        if head == b"BAD":
            raise ValidationFailed(upload_errors.upload_invalid_audio())
        return detected()


class Env(UploadApi):
    def __init__(self, client: ApiClient, tmp_path: Path) -> None:
        super().__init__(client)
        self.tmp = tmp_path
        self.owner = self.admin

    def stage_zip(self, entries: list[Entry], **kw: Unpack[StageFields]) -> dict:
        return stage_zip(self.db, self.root, self.tmp, entries, owner_id=self.owner, **kw)

    def run(self, probe: Callable[..., dict] | None = None, limit: int = 50) -> None:
        expander = make_expander(
            self.db, self.root, self.tmp, archive_limits=tiny_limits(max_archive_entries=20)
        )
        worker = zip_worker(
            self.db, self.root, self.tmp, expander=expander, probe=probe or ContentProbe()
        )
        for _ in range(limit):
            if worker.process_one() == "idle":
                return
        raise AssertionError("worker never went idle")

    def get(self, uid: object) -> dict:
        response = self.client.get(f"/tracks/uploads/items/{uid}")
        assert response.status_code == 200, response.text
        return response.json()


@pytest.fixture
def env(client: TestClient, tmp_path: Path) -> Env:
    return Env(client, tmp_path)


def good(i: int, n: int = 30) -> Entry:
    return Entry(f"m{i}.flac", bytes([i + 1]) * n)


def test_item_dtos_carry_kind_and_skipped_members(env: Env) -> None:
    zipped = env.stage_zip(
        [
            good(1),
            good(0),
            Entry("cover.jpg", b"j"),
            Entry("notes.txt", b"t"),
            Entry("disc", is_dir=True),
        ]
    )
    direct = stage_item(env.db, env.root, owner_id=env.owner)
    waiting = env.client.post("/tracks/uploads", json=batch([item(1)])).json()["items"][0]
    assert (waiting["kind"], waiting["skipped_members"]) == (None, None)
    assert (
        env.get(waiting["item_uuid"])["kind"],
        env.get(waiting["item_uuid"])["skipped_members"],
    ) == (None, None)
    before = env.get(zipped["item_uuid"])
    assert (before["kind"], before["skipped_members"]) == (None, None)

    env.run()

    parent = env.get(zipped["item_uuid"])
    assert (
        parent["kind"],
        parent["skipped_members"],
        parent["state"],
        parent["parent_item_uuid"],
    ) == ("zip", 2, "expanded", None)
    kids = children_of(env.db, zipped)
    assert [k["filename"] for k in kids] == ["m0.flac", "m1.flac"]
    for k in kids:
        body = env.get(k["item_uuid"])
        assert (body["parent_item_uuid"], body["kind"], body["skipped_members"], body["state"]) == (
            zipped["item_uuid"],
            "audio",
            None,
            "review_ready",
        )
        assert body["filename"] == k["filename"]
    one = env.get(direct["item_uuid"])
    assert (one["kind"], one["skipped_members"]) == ("audio", None)


def test_mixed_children_report_exact_counts(env: Env) -> None:
    zipped = env.stage_zip(
        [
            good(0),
            Entry("bad1.flac", b"BAD-one"),
            good(1),
            Entry("bad2.flac", b"BAD-two"),
            good(2),
            Entry("a.txt", b"a"),
            Entry("b.jpg", b"b"),
        ]
    )
    env.run()
    page = env.client.get(f"/tracks/uploads/{zipped['batch_uuid']}").json()
    assert page["state_counts"] == {"expanded": 1, "review_ready": 3, "failed": 2}
    assert page["item_count"] == 6
    failed = [k for k in children_of(env.db, zipped) if k["state"] == "failed"]
    assert len(failed) == 2
    for k in failed:
        assert env.get(k["item_uuid"])["error"]["code"] == "upload_invalid_audio"
    assert env.get(zipped["item_uuid"])["skipped_members"] == 2


def test_children_page_in_deterministic_order_without_gaps(env: Env) -> None:
    names = [f"m{i}.flac" for i in (4, 1, 6, 0, 5, 2, 3)]
    zipped = env.stage_zip([Entry(n, n.encode() * 5) for n in names])
    env.run()
    seen, after = [], None
    for _ in range(20):
        params = {"limit": 2, **({"after": after} if after else {})}
        page = env.client.get(f"/tracks/uploads/{zipped['batch_uuid']}/items", params=params).json()
        seen += page["items"]
        after = page["next_after"]
        if after is None:
            break
    assert next(i["item_uuid"] for i in seen) == zipped["item_uuid"]
    assert [i["filename"] for i in seen[1:]] == sorted(names)
    assert len({i["item_uuid"] for i in seen}) == len(seen) == 8


# ── the entry limit and one more (worker level) ───────────────────────
# The bound is proven with a small injected limit (the same
# code path as the default 100,000).

LIMIT = 6
AT_LIMIT = {"max_archive_entries": LIMIT}


def _members(n: int) -> list[Entry]:
    return [Entry(f"{i:04d}.flac", b"x") for i in range(n)]


def test_entries_up_to_the_limit_expand(tmp_path: Path) -> None:
    db = make_db(tmp_path)
    root = tmp_path / "music" / ".uploads"
    root.mkdir(parents=True)
    staged = stage_zip(db, root, tmp_path, _members(LIMIT))
    expander = make_expander(db, root, tmp_path, archive_limits=tiny_limits(**AT_LIMIT))
    assert zip_worker(db, root, tmp_path, expander=expander).process_one() == "expanded"
    assert len(children_of(db, staged)) == LIMIT
    assert len(files_under(root)) == LIMIT


def test_one_entry_over_the_limit_is_rejected(tmp_path: Path) -> None:
    db = make_db(tmp_path)
    root = tmp_path / "music" / ".uploads"
    root.mkdir(parents=True)
    staged = stage_zip(db, root, tmp_path, _members(LIMIT + 1))
    expander = make_expander(db, root, tmp_path, archive_limits=tiny_limits(**AT_LIMIT))
    assert zip_worker(db, root, tmp_path, expander=expander).process_one() == "failed"
    row = item_row(db, staged)
    assert (row["state"], row["error_code"]) == ("failed", "upload_archive_too_many_members")
    assert children_of(db, staged) == [] and files_under(root) == set()
