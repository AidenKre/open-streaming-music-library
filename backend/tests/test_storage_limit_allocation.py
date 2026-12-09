"""Allocation and the limits: a repeated allocation is answered with the stored batch
before any limit is read, so a batch the server already accepted is never refused for
its own bytes or for a limit lowered since."""

import sqlite3
import uuid
from collections.abc import Iterator
from typing import TypedDict, Unpack

import pytest

from app.config import Settings
from app.library import Library
from app.models.api_return_models import UploadLimitsInfo
from app.models.uploads import AllocationRequest, AllocationResponse
from app.services import uploads as upload_rules
from app.services.upload_errors import UploadError
from app.services.upload_limits import effective_upload_limits
from tests.conftest import AppClient, OpenAppClient
from tests.database_fixtures import OwnedTestDatabase
from tests.generated_rows import fill_user
from tests.identity_worker_fixtures import sql
from tests.owned_database import add_test_user
from tests.rows import set_storage_limit as _set_limit
from tests.upload_validation_fixtures import FakeProbe, detected, make_worker, stage_item

LIMIT = 1_000_000


class _AllocateOptions(TypedDict, total=False):
    limits: UploadLimitsInfo | None
    default_limit_bytes: int | None


def _limits(**overrides: object) -> UploadLimitsInfo:
    return effective_upload_limits(Settings(_env_file=None, **overrides))


def _request(prefix: str, sizes: list[int]) -> AllocationRequest:
    return AllocationRequest.model_validate(
        {
            "batch_uuid": f"{prefix}000000-0000-4000-8000-000000000000",
            "items": [
                {
                    "item_uuid": f"{prefix}000000-0000-4000-8000-{index + 1:012d}",
                    "filename": f"Song {index}.flac",
                    "byte_length": size,
                    "sha256": "ab" * 32,
                }
                for index, size in enumerate(sizes)
            ],
        }
    )


def _allocate(
    library: Library,
    request: AllocationRequest,
    limits: UploadLimitsInfo | None = None,
    *,
    default_limit_bytes: int | None = LIMIT,
) -> tuple[bool, AllocationResponse]:
    return upload_rules.allocate(
        library,
        limits or _limits(),
        request,
        now=1,
        default_limit_bytes=default_limit_bytes,
    )


@pytest.fixture
def library(db: OwnedTestDatabase) -> Library:
    return Library(db, add_test_user(db, "sam"))


def _same_batch(
    first: tuple[bool, AllocationResponse], again: tuple[bool, AllocationResponse]
) -> None:
    created, response = again
    assert created is False
    assert response.batch.batch_uuid == first[1].batch.batch_uuid
    assert [item.item_uuid for item in response.items] == [
        item.item_uuid for item in first[1].items
    ]


def test_a_repeated_allocation_is_answered_after_the_users_limit_was_lowered(
    db: OwnedTestDatabase, library: Library
) -> None:
    request = _request("a1", [600_000])
    first = _allocate(library, request)
    assert first[0] is True

    _set_limit(db, library.owner_id, 1)

    _same_batch(first, _allocate(library, request))


def test_a_repeated_allocation_is_answered_after_another_batch_was_announced(
    library: Library,
) -> None:
    request = _request("a1", [600_000])
    first = _allocate(library, request)
    _allocate(library, _request("b2", [300_000]))

    _same_batch(first, _allocate(library, request))


@pytest.mark.parametrize(
    "lowered",
    [
        {"upload_max_files_per_batch": 1},
        {"upload_max_file_bytes": 100},
        {"upload_max_batch_bytes": 300},
    ],
    ids=["file count", "file bytes", "batch bytes"],
)
def test_a_repeated_allocation_is_answered_after_a_batch_limit_was_lowered(
    library: Library, lowered: dict[str, int]
) -> None:
    request = _request("a1", [200, 200])
    first = _allocate(library, request)
    assert first[0] is True

    _same_batch(first, _allocate(library, request, _limits(**lowered)))


def test_a_new_batch_over_the_lowered_file_count_is_still_refused_and_nothing_allocated(
    library: Library,
) -> None:
    with pytest.raises(UploadError) as caught:
        _allocate(library, _request("c3", [200, 200]), _limits(upload_max_files_per_batch=1))

    assert caught.value.code == "upload_limit_exceeded"
    assert library.get_upload_batch("c3000000-0000-4000-8000-000000000000") is None


# ── the limit ───────────────────────────────────────────────────────────────
# Library 400_000 (two tracks), waiting 100_000 (one received file), announced 100_000
# (one allocated item): 600_000 of 1_000_000 used, so a batch of 400_000 fits exactly.

LIBRARY, WAITING, ANNOUNCED = 400_000, 100_000, 100_000
USED = LIBRARY + WAITING + ANNOUNCED
ROOM = LIMIT - USED


def _fill(db: OwnedTestDatabase, owner_id: int) -> None:
    fill_user(db, owner_id=owner_id, tracks=2, size=LIBRARY // 2)
    fill_user(db, owner_id=owner_id, reservations=1, size=WAITING)
    fill_user(db, owner_id=owner_id, items=1, size=ANNOUNCED)


def _refused(
    library: Library, request: AllocationRequest, **kwargs: Unpack[_AllocateOptions]
) -> UploadError:
    with pytest.raises(UploadError) as caught:
        _allocate(library, request, **kwargs)
    error = caught.value
    batch_uuid = str(request.batch_uuid)
    assert library.get_upload_batch(batch_uuid) is None
    assert (
        sql(
            library.unbound_database,
            "SELECT 1 FROM operation_receipts WHERE operation_uuid = ?",
            (batch_uuid,),
        )
        == []
    )
    return error


def _limit_body(error: UploadError) -> dict[str, object]:
    return {
        "status": error.status,
        "code": error.code,
        "message": error.message,
        "retryable": error.retryable,
        **{key: error.extra[key] for key in sorted(error.extra)},
    }


def test_a_batch_that_fills_the_limit_exactly_is_allocated(
    db: OwnedTestDatabase, library: Library
) -> None:
    _fill(db, library.owner_id)

    created, _ = _allocate(library, _request("d4", [ROOM // 2, ROOM - ROOM // 2]))

    assert created is True


def test_one_byte_over_the_limit_is_refused_with_the_callers_own_numbers(
    db: OwnedTestDatabase, library: Library
) -> None:
    _fill(db, library.owner_id)

    error = _refused(library, _request("d4", [ROOM // 2, ROOM - ROOM // 2 + 1]))

    assert _limit_body(error) == {
        "status": 413,
        "code": "storage_limit_exceeded",
        "message": "This upload would take your library past its storage limit.",
        "retryable": False,
        "limit_bytes": LIMIT,
        "needed_bytes": ROOM + 1,
        "sizes_unknown": 0,
        "used_bytes": USED,
    }


def test_another_announced_batch_of_the_user_counts(library: Library) -> None:
    _allocate(library, _request("b2", [LIMIT // 2]))

    error = _refused(library, _request("d4", [LIMIT // 2 + 1]))

    assert (error.extra["used_bytes"], error.extra["needed_bytes"]) == (LIMIT // 2, LIMIT // 2 + 1)
    assert _allocate(library, _request("e5", [LIMIT // 2]))[0] is True


def test_while_sizes_are_unknown_only_the_known_bytes_are_checked(
    db: OwnedTestDatabase, library: Library
) -> None:
    _fill(db, library.owner_id)
    fill_user(db, owner_id=library.owner_id, tracks=3)
    sql(
        db,
        "UPDATE tracks SET file_size = NULL WHERE owner_id = ? AND file_size = 1000000",
        (library.owner_id,),
    )

    error = _refused(library, _request("d4", [ROOM + 1]))
    assert (error.extra["used_bytes"], error.extra["sizes_unknown"]) == (USED, 3)
    assert _allocate(library, _request("e5", [ROOM]))[0] is True


def test_without_a_limit_nothing_is_refused(db: OwnedTestDatabase, library: Library) -> None:
    _fill(db, library.owner_id)

    created, _ = _allocate(library, _request("d4", [10 * LIMIT]), default_limit_bytes=None)

    assert created is True


def test_the_users_own_limit_replaces_the_default(db: OwnedTestDatabase, library: Library) -> None:
    _set_limit(db, library.owner_id, "none")
    assert _allocate(library, _request("d4", [10 * LIMIT]))[0] is True

    _set_limit(db, library.owner_id, 10 * LIMIT)
    error = _refused(library, _request("e5", [1]))
    assert error.extra["limit_bytes"] == 10 * LIMIT


def test_another_users_tracks_waiting_files_and_announced_items_never_count(
    db: OwnedTestDatabase, library: Library
) -> None:
    other = add_test_user(db, "alex")
    fill_user(db, owner_id=other, tracks=5, reservations=5, items=5, size=LIMIT)

    created, _ = _allocate(library, _request("d4", [LIMIT]))

    assert created is True


def test_two_racing_allocations_do_not_both_pass(
    db: OwnedTestDatabase, library: Library, monkeypatch: pytest.MonkeyPatch
) -> None:
    # Admission runs while the allocation holds the database's write lock: no other
    # connection can begin a write then, so no second batch can be written between
    # this admission's totals and its own batch.
    path = library.unbound_database.context.database_path
    writer = []
    check_limits = upload_rules._check_limits

    def probed_check(limits: UploadLimitsInfo, request: AllocationRequest) -> None:
        other = sqlite3.connect(path, isolation_level=None, timeout=0)
        try:
            other.execute("BEGIN IMMEDIATE")
            other.execute("ROLLBACK")
            writer.append("free")
        except sqlite3.OperationalError as e:
            if e.sqlite_errorcode not in (sqlite3.SQLITE_BUSY, sqlite3.SQLITE_LOCKED):
                raise
            writer.append("locked")
        finally:
            other.close()
        check_limits(limits, request)

    monkeypatch.setattr(upload_rules, "_check_limits", probed_check)
    outcomes = {}

    requests = {prefix: _request(prefix, [LIMIT // 2 + 1]) for prefix in ("f6", "a7")}

    for prefix, request in requests.items():
        try:
            outcomes[prefix] = _allocate(library, request)[0]
        except UploadError as exc:
            outcomes[prefix] = exc.code

    assert writer == ["locked", "locked"]
    assert sorted(map(str, outcomes.values())) == ["True", "storage_limit_exceeded"]
    [passed] = [requests[prefix] for prefix, outcome in outcomes.items() if outcome is True]
    assert sql(
        library.unbound_database,
        "SELECT batch_uuid FROM upload_batches WHERE owner_id = ?",
        (library.owner_id,),
    ) == [{"batch_uuid": str(passed.batch_uuid)}]
    assert sql(
        library.unbound_database,
        "SELECT COALESCE(SUM(expected_bytes), 0) AS announced FROM upload_items"
        " WHERE owner_id = ? AND state = 'allocated'",
        (library.owner_id,),
    ) == [{"announced": sum(item.byte_length for item in passed.items)}]


# ── through the app ─────────────────────────────────────────────────────────

NOW = 1_700_000_000


@pytest.fixture
def small_default_client(open_app_client: OpenAppClient) -> Iterator[AppClient]:
    from app.routers.uploads import upload_clock

    with open_app_client(env={"STORAGE_LIMIT_DEFAULT_BYTES": "1000"}) as client:
        client.app.dependency_overrides[upload_clock] = lambda: NOW
        yield client


def _body(prefix: str, size: int) -> dict[str, object]:
    return {
        "batch_uuid": f"{prefix}000000-0000-4000-8000-000000000000",
        "items": [
            {
                "item_uuid": f"{prefix}000000-0000-4000-8000-000000000001",
                "filename": "Lucky.flac",
                "byte_length": size,
                "sha256": "ab" * 32,
            }
        ],
    }


def test_the_server_default_limits_the_master_admin_too(small_default_client: AppClient) -> None:
    client = small_default_client

    refused = client.post("/tracks/uploads", json=_body("a1", 1001))
    assert refused.status_code == 413, refused.text
    error = refused.json()["detail"]
    assert (error["error"], error["retryable"], error["limit_bytes"], error["needed_bytes"]) == (
        "storage_limit_exceeded",
        False,
        1000,
        1001,
    )

    assert client.post("/tracks/uploads", json=_body("b2", 1000)).status_code == 201


def test_an_import_is_never_refused_for_the_limit(small_default_client: AppClient) -> None:
    client = small_default_client
    db = client.app.state.database
    admin = client.app.state.admin_user_id
    root = client.app.state.upload_receipt.uploads_root
    root.mkdir(parents=True, exist_ok=True)
    client.app.state.upload_commit_worker = []
    try:
        staged = stage_item(db, root, owner_id=admin, content=b"x" * 2000)
        worker = make_worker(db, root, probe=FakeProbe(detected()))
        assert worker.process_one() == "review_ready"

        response = client.post(
            f"/tracks/uploads/items/{staged['item_uuid']}/commit",
            json={
                "operation_uuid": str(uuid.uuid4()),
                "base_review_version": 0,
                "edits": {},
                "write_tags": False,
                "acknowledged_duplicates": {"library_tracks": [], "staged_items": []},
            },
        )
    finally:
        client.app.state.upload_commit_worker = None

    assert response.status_code == 202, response.text
