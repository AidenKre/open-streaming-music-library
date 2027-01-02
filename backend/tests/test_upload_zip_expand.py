"""The validation worker's zip handler expands a received ZIP. It creates a
durable ordered child manifest with stable item UUIDs once, extracts to opaque
per-child files (not archive-provided paths), and stages all members before
marking children review_ready, so no watcher sees partial archive members. The
`expanded` ZIP parent is in a terminal transfer state and its children have
independent review/import statuses; expanding reserves the worst-case bounded
output before starting."""

import hashlib
import uuid
from collections.abc import Callable
from pathlib import Path
from typing import NotRequired, TypedDict, Unpack

import pytest

from app.core import disk_blocks
from app.services import import_archive, upload_zip
from app.services.import_archive import ArchiveUnpacker
from app.services.upload_validation import UploadValidationWorker, ValidationFailed
from app.services.upload_zip import Member, copy_declared_member
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_worker_fixtures import sql
from tests.import_stand_ins import unpack_as_seen
from tests.owned_database import add_test_user
from tests.upload_validation_fixtures import FakeProbe, item_row, source_rows
from tests.upload_zip_fixtures import (
    Entry,
    LedgerSpy,
    build_zip,
    children_of,
    files_under,
    make_expander,
    make_ledger,
    stage_zip,
    tiny_limits,
    zip_worker,
)


class _CopyCaps(TypedDict):
    reserved: int
    written: int
    ratio: int
    chunk_size: int
    between: NotRequired[Callable[[], None] | None]


type _Expanded = tuple[dict, UploadValidationWorker, LedgerSpy, FakeProbe, object]

B, A = b"B" * 30, bytes(range(40))
NAMES = ("disc1/02.flac", "disc2/01.flac")
PARTS = {"disc1", "disc2", "01.flac", "02.flac", "cover.jpg", "notes.txt"}


@pytest.fixture
def root(uploads_root: Path) -> Path:
    return uploads_root


def album(a: bytes = A, b: bytes = B) -> list[Entry]:
    return [
        Entry("disc2/01.flac", b),
        Entry("disc1/02.flac", a),
        Entry("cover.jpg", b"jpg"),
        Entry("notes.txt", b"txt"),
        Entry("disc1", is_dir=True),
    ]


@pytest.fixture
def expanded(db: OwnedTestDatabase, root: Path, tmp_path: Path) -> _Expanded:
    staged = stage_zip(db, root, tmp_path, album())
    spy = LedgerSpy(make_ledger(db, tmp_path))
    probe = FakeProbe()
    worker = zip_worker(
        db, root, tmp_path, expander=make_expander(db, root, tmp_path, ledger=spy), probe=probe
    )
    result = worker.process_one()
    return staged, worker, spy, probe, result


def test_parent_is_expanded_and_archive_gone(db: OwnedTestDatabase, expanded: _Expanded) -> None:
    staged, _, _, _, result = expanded
    assert result == "expanded"
    row = item_row(db, staged)
    assert (row["state"], row["kind"], row["skipped_members"]) == ("expanded", "zip", 2)
    assert row["lease_boot_id"] is None and row["error_code"] is None and row["source_path"] is None
    assert not staged["source"].exists()
    assert (
        sql(db, "SELECT * FROM storage_reservations WHERE subject_ref = ?", (staged["item_uuid"],))
        == []
    )
    assert sql(db, "SELECT * FROM storage_reservations WHERE purpose = 'upload_expand'") == []


def test_children_manifest(db: OwnedTestDatabase, expanded: _Expanded) -> None:
    staged, *_ = expanded
    parent = item_row(db, staged)
    kids = children_of(db, staged)
    assert [k["member_order_key"] for k in kids] == list(NAMES)
    assert [k["filename"] for k in kids] == list(NAMES)
    sizes = {"disc1/02.flac": A, "disc2/01.flac": B}
    for k in kids:
        data = sizes[k["member_order_key"]]
        assert (
            k["parent_item_uuid"] == staged["item_uuid"] and k["batch_uuid"] == staged["batch_uuid"]
        )
        assert k["selection_index"] == parent["selection_index"]
        assert k["expected_bytes"] == k["received_bytes"] == len(data)
        assert k["expected_sha256"] is None
        assert k["received_sha256"] == hashlib.sha256(data).hexdigest()
        assert k["state"] == "validating" and k["lease_boot_id"] is None and k["kind"] is None
        assert (
            str(uuid.UUID(k["item_uuid"])) == k["item_uuid"]
            and k["item_uuid"] != staged["item_uuid"]
        )


def test_child_sources_and_reservations(
    db: OwnedTestDatabase, root: Path, expanded: _Expanded
) -> None:
    staged, *_ = expanded
    data = {"disc1/02.flac": A, "disc2/01.flac": B}
    for k in children_of(db, staged):
        expect = root / str(staged["owner_id"]) / staged["batch_uuid"] / k["item_uuid"] / "source"
        assert k["source_path"] == str(expect)
        assert expect.read_bytes() == data[k["member_order_key"]]
        [r] = source_rows(db, {"owner_id": staged["owner_id"], "item_uuid": k["item_uuid"]})
        assert (r["purpose"], r["bytes"]) == ("upload_source", len(data[k["member_order_key"]]))
        rows = sql(
            db,
            "SELECT lease_boot_id FROM storage_reservations WHERE subject_ref = ?",
            (k["item_uuid"],),
        )
        assert rows == [{"lease_boot_id": None}]


def test_tree_has_only_child_sources_and_opaque_names(
    db: OwnedTestDatabase, root: Path, expanded: _Expanded
) -> None:
    staged, *_ = expanded
    sources = {Path(k["source_path"]) for k in children_of(db, staged)}
    assert files_under(root) == sources
    for p in root.rglob("*"):
        assert not (set(p.relative_to(root).parts) & PARTS)


def test_worst_case_reserved_first(root: Path, expanded: _Expanded) -> None:
    staged, _, spy, _, _ = expanded
    [r] = [r for r in spy.reserves if r["purpose"] == "upload_expand"]
    [o] = [r for r in spy.reserves if r["purpose"] == "import_unpack"]
    block = disk_blocks.block_size(root)
    assert r["nbytes"] + o["nbytes"] == disk_blocks.disk_cost(
        len(A), block
    ) + disk_blocks.disk_cost(len(B), block)
    assert r["owner_id"] == staged["owner_id"]


def test_a_second_zip_in_the_batch_is_not_refused_for_what_the_first_unpacked(
    db: OwnedTestDatabase, root: Path, tmp_path: Path
) -> None:
    batch = "c4000000-0000-4000-8000-000000000001"
    first = stage_zip(
        db,
        root,
        tmp_path,
        [Entry(f"a{i}.flac", bytes([i]) * 900) for i in range(3)],
        batch_uuid=batch,
    )
    second = stage_zip(
        db,
        root,
        tmp_path,
        [Entry(f"b{i}.flac", bytes([9 - i]) * 900) for i in range(3)],
        batch_uuid=batch,
    )
    worker = zip_worker(db, root, tmp_path, expander=make_expander(db, root, tmp_path))
    assert worker.process_one() == "expanded"
    assert worker.process_one() == "expanded"
    assert len(children_of(db, first)) == len(children_of(db, second)) == 3


def test_the_database_keeps_no_count_of_a_batchs_archive_children(db: OwnedTestDatabase) -> None:
    assert not hasattr(db, "upload_child_usage")


def test_children_then_validate_one_by_one(db: OwnedTestDatabase, expanded: _Expanded) -> None:
    staged, worker, _, probe, _ = expanded
    kids = children_of(db, staged)
    for _ in kids:
        worker.process_one()
    after = children_of(db, staged)
    assert all(k["state"] == "review_ready" and k["kind"] == "audio" for k in after)
    assert item_row(db, staged)["state"] == "expanded"
    assert {c["path"] for c in probe.calls} == {Path(k["source_path"]) for k in kids}
    assert staged["source"] not in {c["path"] for c in probe.calls}


def test_two_users_same_ids(db: OwnedTestDatabase, root: Path, tmp_path: Path) -> None:
    sam = add_test_user(db, "sam")
    batch, item = str(uuid.uuid4()), str(uuid.uuid4())
    mine = stage_zip(
        db,
        root,
        tmp_path,
        album(b"a" * 40, b"b" * 30),
        batch_uuid=batch,
        item_uuid=item,
        progress_at=1,
    )
    theirs = stage_zip(
        db,
        root,
        tmp_path,
        album(b"s" * 40, b"t" * 30),
        owner_id=sam,
        batch_uuid=batch,
        item_uuid=item,
        progress_at=2,
    )
    probe = FakeProbe()
    worker = zip_worker(db, root, tmp_path, probe=probe)
    outcomes = []
    for _ in range(10):  # bounded: two expansions and at most four child checks
        if all(item_row(db, s)["state"] == "expanded" for s in (mine, theirs)):
            break
        outcomes.append(worker.process_one())
    # item_row reads by owner_id and item uuid, so each parent is expanded under its own owner
    assert all(item_row(db, s)["state"] == "expanded" for s in (mine, theirs)), (
        f"the bound of ten calls was reached before both ZIPs were expanded: {outcomes}"
    )
    # whatever order the levelled claim serves the two users in: exactly two expansions, one per
    # owner's ZIP, every other call a review_ready check of a file of one of the two ZIPs
    assert outcomes.count("expanded") == 2
    assert [o for o in outcomes if o != "expanded"] == ["review_ready"] * (len(outcomes) - 2)
    checked = {c["path"] for c in probe.calls}
    children = {Path(k["source_path"]) for s in (mine, theirs) for k in children_of(db, s)}
    assert len(probe.calls) == len(outcomes) - 2 and checked <= children
    for staged, first in ((mine, b"a"), (theirs, b"s")):
        kids = children_of(db, staged)
        assert len(kids) == 2
        mine_root = root / str(staged["owner_id"])
        for k in kids:
            assert Path(k["source_path"]).is_relative_to(mine_root)
        assert Path(kids[0]["source_path"]).read_bytes() == first * 40
    assert len(files_under(root)) == 4


def test_archive_without_audio(db: OwnedTestDatabase, root: Path, tmp_path: Path) -> None:
    staged = stage_zip(db, root, tmp_path, [Entry("notes.txt", b"n")])
    assert zip_worker(db, root, tmp_path).process_one() == "expanded"
    row = item_row(db, staged)
    assert (row["state"], row["skipped_members"]) == ("expanded", 1)
    assert children_of(db, staged) == [] and not staged["source"].exists()
    assert files_under(root) == set()


# --- the copy's two caps: one function for an uploaded ZIP and an import-folder archive ---


def _member(declared: int, compressed: int = 10**6) -> Member:
    return Member(index=0, name="a.flac", declared_bytes=declared, compressed_bytes=compressed)


class _Reader:
    """Serves ``total`` bytes however the member declared its size."""

    def __init__(self, total: int) -> None:
        self.left = total

    def __call__(self, n: int) -> bytes:
        n = min(n, self.left)
        self.left -= n
        return b"x" * n


def test_a_member_that_inflates_past_its_declared_size_is_corrupt() -> None:
    blocks = []
    with pytest.raises(ValidationFailed) as raised:
        copy_declared_member(
            _Reader(21),
            blocks.append,
            _member(20),
            reserved=10**6,
            written=0,
            ratio=10**6,
            chunk_size=4,
        )
    assert raised.value.error.code == "upload_archive_corrupt"
    assert sum(map(len, blocks)) <= 20  # nothing past the declared size is written


def test_a_copy_past_what_is_left_of_the_reservation_is_refused() -> None:
    blocks = []
    with pytest.raises(ValidationFailed):
        copy_declared_member(
            _Reader(20),
            blocks.append,
            _member(20),
            reserved=30,
            written=15,
            ratio=10**6,
            chunk_size=4,
        )
    assert sum(map(len, blocks)) <= 15  # the remainder of the reservation, no more


def test_a_member_of_exactly_its_declared_size_within_the_reservation_is_copied() -> None:
    blocks = []
    total, _ = copy_declared_member(
        _Reader(20), blocks.append, _member(20), reserved=35, written=15, ratio=10**6, chunk_size=4
    )
    assert total == 20


def test_both_kinds_reach_the_copy_through_the_one_function_that_computes_the_caps(
    db: OwnedTestDatabase, root: Path, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    seen = {"upload": [], "import": []}

    def spy(kind: str) -> Callable[..., tuple[int, str]]:
        def call(
            read: Callable[[int], bytes],
            write: Callable[[bytes], object],
            member: Member,
            **kw: Unpack[_CopyCaps],
        ) -> tuple[int, str]:
            seen[kind].append((member.name, kw["reserved"], kw["written"]))
            return copy_declared_member(read, write, member, **kw)

        return call

    monkeypatch.setattr(upload_zip, "copy_declared_member", spy("upload"))
    monkeypatch.setattr(import_archive, "copy_declared_member", spy("import"))

    stage_zip(db, root, tmp_path, album())
    zip_worker(db, root, tmp_path, probe=FakeProbe()).process_one()
    assert [name for name, _, _ in seen["upload"]] == ["disc1/02.flac", "disc2/01.flac"]
    assert [written for _, _, written in seen["upload"]] == [0, len(A)]
    block = disk_blocks.block_size(root)
    assert {reserved for _, reserved, _ in seen["upload"]} == {
        disk_blocks.disk_cost(len(A), block) + disk_blocks.disk_cost(len(B), block)
    }

    (tmp_path / "in").mkdir()
    archive = build_zip(tmp_path / "in" / "album.zip", album())
    unpacker = ArchiveUnpacker(owner_id=None, ledger=None, limits=tiny_limits, chunk_size=7)
    with unpack_as_seen(unpacker, archive, tmp_path / "workspace", should_stop=lambda: False):
        pass
    assert [name for name, _, _ in seen["import"]] == ["disc2/01.flac", "disc1/02.flac"]
    assert [written for _, _, written in seen["import"]] == [0, len(B)]
