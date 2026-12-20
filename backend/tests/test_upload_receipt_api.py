"""PUT /tracks/uploads/items/{item}/content, the streamed byte receipt.

Requests are driven through ``tests.upload_stream`` so each test controls the
body's chunks, its Content-Length, stalls and disconnects."""

import errno
import hashlib
import sqlite3
import uuid
from collections.abc import Awaitable, Callable, Hashable, Sequence
from pathlib import Path
from types import SimpleNamespace
from typing import Any, BinaryIO, Literal, NoReturn, Protocol, TypedDict, Unpack, runtime_checkable

import anyio
import pytest
from anyio.abc import TaskGroup
from httpx import Response

from app.core.api_errors import database_busy_error
from app.core.job_runtime import CancelToken
from app.library import Library
from app.models.uploads import UploadItemOut
from app.services.storage_ledger import StorageLedger
from app.services.upload_receipt import ReceiptFiles
from app.services.waiting_work import WaitingWork
from tests.conftest import AppClient, OpenAppClient
from tests.rows import must
from tests.sqlite_helpers import sql_exec, sql_rows
from tests.upload_stream import Sent, put

NOW = 1_700_000_000
DATA = b"hello, upload world"


def uid(n: int, space: int = 7) -> str:
    return str(uuid.UUID(int=(0xFEED << 96) + (space << 64) + n, version=4))


def sha(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


class _SlotLike(Protocol):
    session_hash: str
    release: Callable[[], bool]


class _SlotsLike(Protocol):
    try_acquire: Callable[[str], _SlotLike | None]


class _LedgerLike(Protocol):
    reserve: Callable[..., int]
    release: Callable[[int], bool]


class _TokensLike(Protocol):
    register: Callable[[Hashable], CancelToken]
    cancel: Callable[[Hashable], bool]
    discard: Callable[[Hashable], None]


class _Runtime(Protocol):
    slots: _SlotsLike
    ledger: _LedgerLike
    tokens: _TokensLike
    files: ReceiptFiles
    uploads_root: Path
    sleep: Callable[[float], Awaitable[None]]
    monotonic: Callable[[], float]
    chunk_size: int
    progress_interval_s: float
    late_lines: dict


class _CompleteArgs(TypedDict):
    owner_id: int
    boot_id: str
    part_path: str
    source_path: str
    received_bytes: int
    received_sha256: str
    reservation_id: int
    settled_purpose: str
    now: int


def allocate(
    client: AppClient,
    *contents: bytes,
    headers: dict[str, str] | None = None,
    batch: str | None = None,
    space: int = 7,
) -> tuple[str, list[str]]:
    """Allocate one item per content; returns (batch_uuid, [item_uuid...]).
    Item ids are unique per owner only: give another user's items their own
    ``space`` when a test reads rows of both by item id."""
    batch = batch or uid(0, space=8)
    items = [
        {
            "item_uuid": uid(i + 1, space=space),
            "filename": f"../../etc/{i}.flac",
            "byte_length": len(c),
            "sha256": sha(c),
        }
        for i, c in enumerate(contents)
    ]
    response = client.post(
        "/tracks/uploads", json={"batch_uuid": batch, "items": items}, headers=headers
    )
    assert response.status_code == 201, response.text
    return batch, [i["item_uuid"] for i in items]


def item(client: AppClient, item_uuid: str) -> dict[str, Any]:
    [row] = sql_rows(
        client,
        "SELECT state, received_bytes, received_sha256, part_path, source_path, lease_boot_id, "
        "cancel_requested, error_code, error_retryable FROM upload_items WHERE item_uuid = ?",
        (item_uuid,),
    )
    keys = (
        "state",
        "received_bytes",
        "received_sha256",
        "part_path",
        "source_path",
        "lease_boot_id",
        "cancel_requested",
        "error_code",
        "error_retryable",
    )
    return dict(zip(keys, row, strict=False))


def reservations(client: AppClient) -> list[tuple]:
    return sql_rows(
        client,
        "SELECT owner_id, purpose, subject_ref, bytes, lease_boot_id FROM "
        "storage_reservations ORDER BY id",
    )


def uploads_root(client: AppClient) -> Path:
    return Path(client.app.state.settings.music_library_dir).resolve() / ".uploads"


def files_under_uploads(client: AppClient) -> list[str]:
    root = uploads_root(client)
    return sorted(str(p.relative_to(root)) for p in root.rglob("*") if p.is_file())


def runtime(client: AppClient) -> _Runtime:
    return client.app.state.upload_receipt


@runtime_checkable
class _CountedBySignIn(Protocol):
    _by_sign_in: dict[str, int]


@runtime_checkable
class _Wrapper(Protocol):
    inner: object


def places_held(slots: object, session_hash: str | None = None) -> int:
    """How many transfer places are taken, for one sign-in or all. The product
    only takes and gives back a place, so a test that needs the number reads
    the real count's own table, through any wrapper (each keeps ``inner``)."""
    while not isinstance(slots, _CountedBySignIn):
        assert isinstance(slots, _Wrapper)
        slots = slots.inner
    held = slots._by_sign_in
    if session_hash is None:
        return sum(held.values())
    return held.get(session_hash, 0)


def my_sign_in(client: AppClient) -> str:
    """The session hash of the sign-in the client's token belongs to."""
    from app.auth.sessions import hash_token

    return hash_token(client.headers["Authorization"].removeprefix("Bearer "))


def assert_released(client: AppClient, item_uuid: str) -> None:
    """Nothing of a transfer is left: no slot, no in-flight reservation, no
    partial file, no lease, no cancel token."""
    rt = runtime(client)
    assert places_held(rt.slots) == 0
    assert [r for r in reservations(client) if r[1] == "upload_receive"] == []
    assert not any(f.endswith(".part") for f in files_under_uploads(client))
    row = item(client, item_uuid)
    assert (row["part_path"], row["lease_boot_id"]) == (None, None)
    owner = client.app.state.admin_user_id
    assert rt.tokens.cancel((owner, item_uuid)) is False


def assert_error(sent: Sent, status: int, code: str, retryable: bool) -> None:
    assert sent.status == status, sent.body
    detail = sent.json()["detail"]
    assert (detail["error"], detail["retryable"]) == (code, retryable)
    # Never a path in an error.
    assert "/" not in detail["message"] and ".uploads" not in sent.body.decode()


# ── the happy path ─────────────────────────────────────────────────────


def test_a_complete_body_is_stored_as_the_items_source_and_the_item_moves_to_validating(
    client: AppClient,
) -> None:
    batch, [it] = allocate(client, DATA)

    sent = put(client, it, [DATA[:5], DATA[5:12], DATA[12:]])

    assert sent.status == 200, sent.body
    body = sent.json()
    assert (body["item_uuid"], body["state"], body["received_bytes"], body["error"]) == (
        it,
        "validating",
        len(DATA),
        None,
    )
    # The owned source sits under .uploads/<owner>/<batch>/<item>/ (per owner,
    # since ids are per owner), named by the server.
    owner = client.app.state.admin_user_id
    assert files_under_uploads(client) == [f"{owner}/{batch}/{it}/source"]
    assert not any("etc" in str(p) for p in uploads_root(client).parent.rglob("*"))
    source = uploads_root(client) / str(owner) / batch / it / "source"
    assert source.read_bytes() == DATA
    row = item(client, it)
    assert row == {
        "state": "validating",
        "received_bytes": len(DATA),
        "received_sha256": sha(DATA),
        "part_path": None,
        "source_path": str(source),
        "lease_boot_id": None,
        "cancel_requested": 0,
        "error_code": None,
        "error_retryable": None,
    }
    assert client.get(f"/tracks/uploads/items/{it}").json()["state"] == "validating"


def test_a_received_file_keeps_a_durable_quota_row_and_frees_its_slot_and_token(
    client: AppClient,
) -> None:
    _batch, [it] = allocate(client, DATA)

    assert put(client, it, [DATA]).status == 200

    owner = client.app.state.admin_user_id
    assert reservations(client) == [(owner, "upload_source", it, len(DATA), None)]
    assert_released(client, it)


def test_a_body_without_content_length_is_counted_and_accepted(client: AppClient) -> None:
    _batch, [it] = allocate(client, DATA)

    sent = put(client, it, [DATA[:3], DATA[3:]], content_length=None)

    assert sent.status == 200, sent.body
    assert item(client, it)["state"] == "validating"


def test_two_items_of_one_batch_get_their_own_sources(client: AppClient) -> None:
    other = b"another file"
    batch, [a, b] = allocate(client, DATA, other)

    assert put(client, b, [other]).status == 200
    assert put(client, a, [DATA]).status == 200

    owner = client.app.state.admin_user_id
    assert files_under_uploads(client) == sorted(
        [f"{owner}/{batch}/{a}/source", f"{owner}/{batch}/{b}/source"]
    )
    assert (uploads_root(client) / str(owner) / batch / b / "source").read_bytes() == other


# ── who may send, and when ─────────────────────────────────────────────


def _second_user(client: AppClient) -> tuple[int, dict[str, str]]:
    from tests.auth_helpers import create_session
    from tests.conftest import bearer
    from tests.owned_database import add_test_user

    db = client.app.state.database
    sam = add_test_user(db, "sam")
    return sam, bearer(create_session(db, sam).token)


class _CountingSlots:
    """Wraps the real slots to count acquisitions."""

    def __init__(self, inner: _SlotsLike) -> None:
        self.inner, self.acquired = inner, 0

    def try_acquire(self, session_hash: str) -> _SlotLike | None:
        self.acquired += 1
        return self.inner.try_acquire(session_hash)


def test_a_foreign_item_answers_exactly_like_an_unknown_one_before_reading_or_taking_anything(
    client: AppClient,
) -> None:
    _sam, sam_headers = _second_user(client)
    _batch, [theirs] = allocate(client, DATA, headers=sam_headers)
    rt = runtime(client)
    rt.slots = counting = _CountingSlots(rt.slots)

    foreign = put(client, theirs, [DATA])
    unknown = put(client, uid(99), [DATA])

    assert (foreign.status, unknown.status) == (404, 404)
    assert foreign.json() == unknown.json()
    assert foreign.error == "upload_item_not_found"
    assert (foreign.reads, unknown.reads, counting.acquired) == (0, 0, 0)
    assert item(client, theirs)["state"] == "allocated"
    assert reservations(client) == []
    assert files_under_uploads(client) == []


def test_the_owner_can_still_send_after_a_foreign_attempt(client: AppClient) -> None:
    _sam, sam_headers = _second_user(client)
    _batch, [theirs] = allocate(client, DATA, headers=sam_headers)

    assert put(client, theirs, [DATA]).status == 404
    client.headers.update(sam_headers)
    assert put(client, theirs, [DATA]).status == 200


def _force_state(client: AppClient, item_uuid: object, state: object, **extra: object) -> None:
    sets = ", ".join(["state = ?", *(f"{k} = ?" for k in extra)])
    sql_exec(
        client,
        f"UPDATE upload_items SET {sets} WHERE item_uuid = ?",
        (state, *extra.values(), item_uuid),
    )


@pytest.mark.parametrize(
    "state, extra",
    [
        ("cancelled", {}),
        ("expired", {}),
        ("failed", {"error_code": "upload_digest_mismatch"}),
    ],
)
def test_an_item_that_can_take_no_bytes_answers_409_without_reading(
    client: AppClient, state: str, extra: dict[str, object]
) -> None:
    _batch, [it] = allocate(client, DATA)
    _force_state(client, it, state, **extra)

    sent = put(client, it, [DATA])

    assert_error(sent, 409, "upload_item_not_receivable", False)
    assert sent.json()["detail"]["state"] == state
    assert sent.reads == 0
    assert item(client, it)["state"] == state
    assert (reservations(client), files_under_uploads(client)) == ([], [])
    assert places_held(runtime(client).slots) == 0


# ── refusals before a byte is read ─────────────────────────────────────


class SpySlots:
    """Wraps the real slots; records every release call of every slot handed out."""

    def __init__(self, inner: _SlotsLike) -> None:
        self.inner = inner
        self.calls: list[list[bool]] = []  # one list of release() results per slot

    def try_acquire(self, session_hash: str) -> _SlotLike | None:
        slot = self.inner.try_acquire(session_hash)
        if slot is None:
            return None
        calls: list[bool] = []
        self.calls.append(calls)

        class _Slot:
            session_hash = slot.session_hash

            def release(self) -> bool:
                result = slot.release()
                calls.append(result)
                return result

        return _Slot()


def spy_slots(client: AppClient) -> SpySlots:
    rt = runtime(client)
    rt.slots = spy = SpySlots(rt.slots)
    return spy


def assert_untouched(client: AppClient, item_uuid: str, sent: Sent) -> None:
    """The answer came before any byte was read, and nothing is left behind."""
    assert sent.reads == 0
    row = item(client, item_uuid)
    assert (row["state"], row["received_bytes"], row["part_path"], row["lease_boot_id"]) == (
        "allocated",
        0,
        None,
        None,
    )
    assert reservations(client) == []
    assert files_under_uploads(client) == []
    assert places_held(runtime(client).slots) == 0


@pytest.mark.parametrize(
    "declared, status, code",
    [
        (len(DATA) + 1, 413, "upload_too_large"),
        (len(DATA) * 100, 413, "upload_too_large"),
        (len(DATA) - 1, 422, "upload_length_mismatch"),
        (0, 422, "upload_length_mismatch"),
    ],
)
def test_a_declared_length_other_than_the_allocated_one_is_refused_unread(
    client: AppClient, declared: int, status: int, code: str
) -> None:
    _batch, [it] = allocate(client, DATA)
    slots = spy_slots(client)

    sent = put(client, it, [DATA], content_length=declared)

    assert_error(sent, status, code, False)
    assert_untouched(client, it, sent)
    assert slots.calls == []  # no slot was even taken
    assert item_error(client, it) == ("allocated", None, None)
    assert _announced_bytes(client, client.app.state.admin_user_id) == len(DATA)
    # Nothing was spent: the right body still goes through.
    assert put(client, it, [DATA]).status == 200


def _ledger_with_disk(
    client: AppClient, *, free: int | None = None, error: OSError | None = None
) -> StorageLedger:

    from app.services.storage_ledger import StorageLedger

    def disk_usage(_path: object) -> SimpleNamespace:
        if error is not None:
            raise error
        return SimpleNamespace(total=free, used=0, free=free)

    state = client.app.state
    return StorageLedger(
        state.database,
        path=state.settings.music_library_dir,
        floor_bytes=0,
        boot_id=state.boot_id,
        default_limit_bytes=None,
        disk_usage=disk_usage,
    )


def test_too_little_free_space_is_a_retryable_507_before_reading(client: AppClient) -> None:
    _batch, [it] = allocate(client, DATA)
    runtime(client).ledger = _ledger_with_disk(client, free=len(DATA) - 1)
    slots = spy_slots(client)

    sent = put(client, it, [DATA])

    assert_error(sent, 507, "insufficient_storage", True)
    detail = sent.json()["detail"]
    # Only the caller's own size; the free room moves with others' uploads.
    assert detail["needed"] == len(DATA)
    assert "available" not in detail and "limit" not in detail
    assert not any(ch.isdigit() for ch in detail["message"])
    assert_untouched(client, it, sent)
    assert slots.calls == [[True]]


def test_another_users_reservation_never_changes_a_disk_refusal(client: AppClient) -> None:
    """A user learns their own numbers, never a server-wide one: B's answer is
    the same whether A holds reservations."""
    sam, _ = _second_user(client)
    _batch, [it] = allocate(client, DATA)
    runtime(client).ledger = _ledger_with_disk(client, free=len(DATA) - 1)
    alone = put(client, it, [DATA]).json()["detail"]
    conn = sqlite3.connect(client.app.state.database.context.database_path)
    try:
        with conn:  # A's transfer holds room for bytes still to come
            conn.execute(
                "INSERT INTO storage_reservations (owner_id, purpose, subject_ref, bytes,"
                " lease_boot_id, created_at) VALUES (?, 'upload_receive', 'theirs', 3, ?, 1)",
                (sam, client.app.state.boot_id),
            )
    finally:
        conn.close()

    shared = put(client, it, [DATA]).json()["detail"]

    assert alone == shared


def test_unknown_free_space_is_a_retryable_507_that_says_unknown(client: AppClient) -> None:
    _batch, [it] = allocate(client, DATA)
    runtime(client).ledger = _ledger_with_disk(client, error=OSError("no statvfs"))
    slots = spy_slots(client)

    sent = put(client, it, [DATA])

    assert_error(sent, 507, "free_space_unknown", True)
    assert "available" not in sent.json()["detail"]
    assert_untouched(client, it, sent)
    assert slots.calls == [[True]]


def _staged_row(client: AppClient, owner_id: int, nbytes: int, subject: str = "elsewhere") -> None:
    sql_exec(
        client,
        "INSERT INTO storage_reservations (owner_id, purpose, subject_ref, bytes, "
        "lease_boot_id, created_at) VALUES (?, 'upload_source', ?, ?, NULL, 1)",
        (owner_id, subject, nbytes),
    )


def _own_limit(client: AppClient, owner_id: int, value: int) -> None:
    from app.core.storage_limit import StorageLimitKind

    client.app.state.database.set_storage_limit(StorageLimitKind.BYTES, value, owner_id=owner_id)


def _track_without_size(client: AppClient, owner_id: int) -> None:
    sql_exec(
        client,
        "INSERT INTO tracks (uuid_id, file_path, file_path_fold, file_folder_fold, "
        "file_size, owner_id) VALUES ('nosize', '/n/a.flac', '/n/a.flac', '/n', NULL, ?)",
        (owner_id,),
    )


def _receive_rows(client: AppClient, item_uuid: str) -> int:
    return sql_rows(
        client, "SELECT COUNT(*) FROM storage_reservations WHERE subject_ref = ?", (item_uuid,)
    )[0][0]


def test_content_past_the_users_own_limit_is_a_final_413_before_reading(client: AppClient) -> None:
    _batch, [it] = allocate(client, DATA)
    owner = client.app.state.admin_user_id
    _own_limit(client, owner, 1000)
    _track_without_size(client, owner)
    _staged_row(client, owner, 1000 - len(DATA) + 1)
    slots = spy_slots(client)

    sent = put(client, it, [DATA])

    assert_error(sent, 413, "storage_limit_exceeded", False)
    detail = sent.json()["detail"]
    assert detail["message"] == "This upload would take your library past its storage limit."
    assert (
        detail["used_bytes"],
        detail["sizes_unknown"],
        detail["limit_bytes"],
        detail["needed_bytes"],
    ) == (1000 - len(DATA) + 1, 1, 1000, len(DATA))
    assert sent.reads == 0
    assert item(client, it)["state"] == "allocated"
    assert _receive_rows(client, it) == 0
    assert slots.calls == [[True]]
    assert places_held(runtime(client).slots) == 0


def _announced_bytes(client: AppClient, owner_id: int) -> int:
    [(total,)] = sql_rows(
        client,
        "SELECT COALESCE(SUM(expected_bytes), 0) FROM upload_items "
        "WHERE owner_id = ? AND state = 'allocated'",
        (owner_id,),
    )
    return total


# Reason: the test name alone is over the line limit
def test_a_limit_lowered_after_allocation_refuses_at_content_and_the_cancel_takes_the_bytes_out_of_announced(  # noqa: E501
    client: AppClient,
) -> None:
    _batch, [it] = allocate(client, DATA)
    owner = client.app.state.admin_user_id
    assert _announced_bytes(client, owner) == len(DATA)
    _own_limit(client, owner, 1)

    sent = put(client, it, [DATA])

    assert_error(sent, 413, "storage_limit_exceeded", False)
    assert sent.reads == 0
    row = item(client, it)
    assert (row["state"], row["received_bytes"], row["part_path"], row["lease_boot_id"]) == (
        "allocated",
        0,
        None,
        None,
    )
    assert _receive_rows(client, it) == 0
    assert list(reservations(client)) == []
    assert files_under_uploads(client) == []
    # Still counted as queued: nothing but the cancel takes it out.
    assert _announced_bytes(client, owner) == len(DATA)

    deleted = client.delete(f"/tracks/uploads/items/{it}")

    assert (deleted.status_code, deleted.json()["state"]) == (200, "cancelled")
    assert _announced_bytes(client, owner) == 0


def test_another_users_waiting_bytes_never_refuse_my_content(client: AppClient) -> None:
    sam, _sam_headers = _second_user(client)
    _batch, [it] = allocate(client, DATA)
    _own_limit(client, client.app.state.admin_user_id, len(DATA) + 1)
    _staged_row(client, sam, 10**12)

    sent = put(client, it, [DATA])

    assert sent.status == 200, sent.body
    assert item(client, it)["state"] == "validating"


# ── every way a stream can end goes through the one terminal handler ──

from tests.upload_stream import DISCONNECT, Gate, content_path, request  # noqa: E402


def item_error(client: AppClient, item_uuid: str) -> tuple[str, str | None, int | None]:
    row = item(client, item_uuid)
    return row["state"], row["error_code"], row["error_retryable"]


def assert_ended_once(client: AppClient, item_uuid: str, slots: SpySlots) -> None:
    """The slot went back exactly once and nothing of the transfer remains;
    the item has no received bytes and no source."""
    assert slots.calls == [[True]]
    assert_released(client, item_uuid)
    row = item(client, item_uuid)
    assert (row["received_bytes"], row["source_path"]) == (0, None)
    assert files_under_uploads(client) == []
    assert reservations(client) == []


@pytest.mark.parametrize("declared", [None, len(DATA)], ids=["no-length", "false-length"])
def test_more_bytes_than_allocated_end_the_transfer_at_once_with_413(
    client: AppClient, declared: int | None
) -> None:
    _batch, [it] = allocate(client, DATA)
    slots = spy_slots(client)

    sent = put(client, it, [DATA, b"!", b"never read"], content_length=declared)

    assert_error(sent, 413, "upload_too_large", False)
    assert sent.reads == 2  # refused on the chunk that crossed the bound
    # These bytes are not the allocated file: the allocation cannot take them.
    assert item_error(client, it) == ("failed", "upload_too_large", 0)
    assert_ended_once(client, it, slots)


@pytest.mark.parametrize("declared", [None, len(DATA)], ids=["no-length", "false-length"])
def test_a_body_that_ends_short_returns_the_item_to_allocated(
    client: AppClient, declared: int | None
) -> None:
    _batch, [it] = allocate(client, DATA)
    slots = spy_slots(client)

    sent = put(client, it, [DATA[:4], DATA[4:-1]], content_length=declared)

    assert_error(sent, 422, "upload_incomplete", True)
    assert item_error(client, it) == ("allocated", "upload_incomplete", 1)
    assert_ended_once(client, it, slots)
    # The allocation is intact: a complete resend is accepted and clears the error.
    assert put(client, it, [DATA]).status == 200
    assert item_error(client, it) == ("validating", None, None)


def test_bytes_with_another_digest_fail_the_item_with_422(client: AppClient) -> None:
    _batch, [it] = allocate(client, DATA)
    slots = spy_slots(client)
    forged = bytes(reversed(DATA))

    sent = put(client, it, [forged])

    assert_error(sent, 422, "upload_digest_mismatch", False)
    assert item_error(client, it) == ("failed", "upload_digest_mismatch", 0)
    assert_ended_once(client, it, slots)
    # A failed item takes no more bytes (a differing digest cannot reuse the allocation).
    assert put(client, it, [DATA]).status == 409


def test_a_client_that_disconnects_mid_body_leaves_the_item_allocated(client: AppClient) -> None:
    _batch, [it] = allocate(client, DATA)
    slots = spy_slots(client)

    sent = put(client, it, [DATA[:6], DISCONNECT], content_length=len(DATA))

    assert_error(sent, 400, "upload_interrupted", True)
    assert item_error(client, it) == ("allocated", "upload_interrupted", 1)
    assert_ended_once(client, it, slots)


class FaultyFiles(ReceiptFiles):
    """Raises ``error`` at the named file step (the write seam)."""

    def __init__(self, step: str, error: BaseException) -> None:
        self.step, self.error = step, error

    def _maybe_fail(self, name: str) -> None:
        if name == self.step:
            raise self.error

    def open_part(self, path: Path) -> BinaryIO:
        self._maybe_fail("open_part")
        return super().open_part(path)

    def write_block(self, handle: BinaryIO, block: bytes) -> None:
        self._maybe_fail("write_block")
        super().write_block(handle, block)

    def sync_close(self, handle: BinaryIO) -> None:
        self._maybe_fail("sync_close")
        super().sync_close(handle)

    def rename(self, source: Path, target: Path) -> None:
        self._maybe_fail("rename")
        super().rename(source, target)


@pytest.mark.parametrize("step", ["open_part", "write_block", "sync_close", "rename"])
@pytest.mark.parametrize("code", [errno.ENOSPC, errno.EDQUOT], ids=["ENOSPC", "EDQUOT"])
def test_a_full_disk_at_any_file_step_is_a_retryable_507_and_cleans_up(
    client: AppClient, step: str, code: int
) -> None:
    _batch, [it] = allocate(client, DATA)
    slots = spy_slots(client)
    runtime(client).files = FaultyFiles(step, OSError(code, "No space left on device"))

    sent = put(client, it, [DATA[:7], DATA[7:]])

    assert_error(sent, 507, "insufficient_storage", True)
    assert item_error(client, it) == ("allocated", "insufficient_storage", 1)
    assert_ended_once(client, it, slots)


def test_another_write_error_is_a_retryable_500_and_cleans_up(client: AppClient) -> None:
    _batch, [it] = allocate(client, DATA)
    slots = spy_slots(client)
    runtime(client).files = FaultyFiles("write_block", OSError(errno.EIO, "I/O error"))

    sent = put(client, it, [DATA])

    assert_error(sent, 500, "upload_write_failed", True)
    assert item_error(client, it) == ("allocated", "upload_write_failed", 1)
    assert_ended_once(client, it, slots)


def test_an_unexpected_exception_still_ends_the_transfer_cleanly(client: AppClient) -> None:
    _batch, [it] = allocate(client, DATA)
    slots = spy_slots(client)
    runtime(client).files = FaultyFiles("write_block", RuntimeError("bug"))

    with pytest.raises(RuntimeError):  # the server's error middleware re-raises after its 500
        put(client, it, [DATA])

    assert item_error(client, it) == ("allocated", "upload_interrupted", 1)
    assert_ended_once(client, it, slots)


def test_a_request_cancelled_by_the_server_mid_body_still_ends_cleanly(client: AppClient) -> None:
    """Shutdown cancels in-flight requests: the handler is cancelled while it
    waits for the next chunk, and the terminal handler still runs to the end."""
    _batch, [it] = allocate(client, DATA)
    slots = spy_slots(client)
    gate = Gate()

    async def run() -> None:
        async with anyio.create_task_group() as tg:
            tg.start_soon(
                lambda: request(
                    client,
                    "PUT",
                    content_path(it),
                    [DATA[:5], gate, DATA[5:]],
                    content_length=len(DATA),
                )
            )
            await gate.reached.wait()
            tg.cancel_scope.cancel()

    anyio.run(run)

    assert item_error(client, it) == ("allocated", "upload_interrupted", 1)
    assert_ended_once(client, it, slots)


# ── fixed-size blocks, bounded memory, nothing blocking on the loop ───

import threading  # noqa: E402


class RecordingFiles(ReceiptFiles):
    """Records each file call's thread and every written block's size."""

    def __init__(self) -> None:
        self.threads: list[tuple[str, int]] = []
        self.blocks: list[int] = []

    def _note(self, name: str) -> None:
        self.threads.append((name, threading.get_ident()))

    def make_dir(self, path: Path) -> None:
        self._note("make_dir")
        super().make_dir(path)

    def open_part(self, path: Path) -> BinaryIO:
        self._note("open_part")
        return super().open_part(path)

    def write_block(self, handle: BinaryIO, block: bytes) -> None:
        self._note("write_block")
        self.blocks.append(len(block))
        super().write_block(handle, block)

    def sync_close(self, handle: BinaryIO) -> None:
        self._note("sync_close")
        super().sync_close(handle)

    def close(self, handle: BinaryIO) -> None:
        self._note("close")
        super().close(handle)

    def rename(self, source: Path, target: Path) -> None:
        self._note("rename")
        super().rename(source, target)

    def sync_dir(self, path: Path) -> None:
        self._note("sync_dir")
        super().sync_dir(path)

    def remove(self, path: Path) -> None:
        self._note("remove")
        super().remove(path)


@pytest.mark.parametrize(
    "steps",
    [
        [DATA],  # one message far larger than a block
        [DATA[:1], DATA[1:2], DATA[2:15], DATA[15:]],  # tiny and large pieces
        [bytes([b]) for b in DATA],  # one byte at a time
    ],
    ids=["one-message", "mixed", "bytewise"],
)
def test_bytes_are_written_in_fixed_size_blocks_whatever_the_client_sends(
    client: AppClient, steps: list[bytes]
) -> None:
    _batch, [it] = allocate(client, DATA)
    rt = runtime(client)
    rt.chunk_size = 4
    rt.files = files = RecordingFiles()

    sent = put(client, it, steps)

    assert sent.status == 200, sent.body
    # Every block is exactly one chunk except the last: memory per transfer is
    # bounded by the block size, however the body arrives.
    assert files.blocks == [4, 4, 4, 4, 3]
    assert (uploads_root(client) / item(client, it)["source_path"]).read_bytes() == DATA


def test_no_file_call_runs_on_the_event_loop_thread(client: AppClient) -> None:
    _batch, [it] = allocate(client, DATA)
    rt = runtime(client)
    rt.chunk_size = 4
    rt.files = files = RecordingFiles()
    # The driver runs the app's event loop on this test's thread.
    loop_thread = threading.get_ident()

    assert put(client, it, [DATA[:9], DATA[9:]]).status == 200

    names = {name for name, _ in files.threads}
    assert {"make_dir", "open_part", "write_block", "sync_close", "rename", "sync_dir"} <= names
    assert [name for name, thread in files.threads if thread == loop_thread] == []


def test_the_answer_of_a_transfer_is_built_off_the_event_loop_thread(
    client: AppClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The item answer reads the stored duplicate report and
    looks up every match in SQLite; that never runs on the event loop, also
    when the same bytes are sent again for an item already past receiving."""
    from app.services import uploads as upload_rules

    _batch, [it] = allocate(client, DATA)
    built = []
    real = upload_rules.item_out

    def recording(row: dict, library: Library) -> UploadItemOut:
        built.append(threading.get_ident())
        return real(row, library)

    monkeypatch.setattr(upload_rules, "item_out", recording)
    loop_thread = threading.get_ident()  # the driver runs the loop on this thread

    assert put(client, it, [DATA]).status == 200
    assert put(client, it, [DATA]).status == 200  # a completed receipt answers its status

    assert len(built) == 2
    assert loop_thread not in built


def test_no_file_call_of_a_failed_transfer_runs_on_the_event_loop_thread(
    client: AppClient,
) -> None:
    _batch, [it] = allocate(client, DATA)
    rt = runtime(client)
    rt.files = files = RecordingFiles()
    loop_thread = threading.get_ident()

    put(client, it, [bytes(reversed(DATA))])  # digest mismatch: close + remove

    names = {name for name, _ in files.threads}
    assert {"close", "remove"} <= names
    assert [name for name, thread in files.threads if thread == loop_thread] == []


# ── shared helpers for transfers that run while the test acts ──────────────

# A safety net only: a broken build fails here instead of hanging the suite.
# No test waits on wall-clock time; every wait below is on a gate or event.
HANG_GUARD_S = 10


def run_concurrently[T](scenario: Callable[[], Awaitable[T]]) -> T:
    """Run ``scenario()`` (async) on one event loop with the hang guard."""

    async def guarded() -> T:
        with anyio.fail_after(HANG_GUARD_S):
            return await scenario()

    return anyio.run(guarded)


async def start_put(
    tg: TaskGroup,
    client: AppClient,
    item_uuid: str,
    steps: Sequence[object],
    results: list[Sent],
    *,
    content_length: int | Literal["auto"] = "auto",
) -> None:
    if content_length == "auto":
        content_length = sum(len(s) for s in steps if isinstance(s, bytes))

    async def go() -> None:
        results.append(
            await request(
                client, "PUT", content_path(item_uuid), steps, content_length=content_length
            )
        )

    tg.start_soon(go)


async def thread_get(client: AppClient, path: str) -> Response:
    return await anyio.to_thread.run_sync(client.get, path)


async def thread_delete(client: AppClient, path: str) -> Response:
    return await anyio.to_thread.run_sync(client.delete, path)


# ── throttled progress ─────────────────────────────────────────────────


def test_progress_is_persisted_at_most_once_per_interval_and_shows_in_the_status(
    client: AppClient,
) -> None:
    _batch, [it] = allocate(client, DATA)
    rt = runtime(client)
    rt.chunk_size = 4
    rt.progress_interval_s = 1.0
    clock = [100.0]
    rt.monotonic = lambda: clock[0]
    first, second = Gate(), Gate()
    item_path = f"/tracks/uploads/items/{it}"

    async def scenario() -> tuple[list[Sent], list[dict]]:
        results, seen = [], []
        async with anyio.create_task_group() as tg:
            await start_put(
                tg, client, it, [DATA[:8], first, DATA[8:16], second, DATA[16:]], results
            )
            await first.reached.wait()
            # 8 bytes written, but no time has passed: nothing persisted yet.
            seen.append((await thread_get(client, item_path)).json())
            clock[0] = 101.0  # one interval later
            first.open()
            await second.reached.wait()
            seen.append((await thread_get(client, item_path)).json())
            second.open()
        return results, seen

    results, seen = run_concurrently(scenario)

    assert [(s["state"], s["received_bytes"]) for s in seen[:1]] == [("receiving", 0)]
    assert seen[1]["state"] == "receiving"
    assert seen[1]["received_bytes"] == 12
    assert results[0].status == 200
    [(progress_at,)] = sql_rows(
        client, "SELECT progress_at FROM upload_items WHERE item_uuid = ?", (it,)
    )
    # Row time = the request's wall clock plus the monotonic time elapsed.
    assert progress_at == NOW + 1


# ── DELETE while receiving ──────────────────────────────────────────────


def _assert_cancelled_put(client: AppClient, it: str, sent: Sent, slots: SpySlots) -> None:
    assert_error(sent, 409, "upload_item_cancelled", False)
    row = item(client, it)
    assert (row["state"], row["cancel_requested"], row["source_path"]) == ("cancelled", 1, None)
    assert slots.calls == [[True]]
    assert_released(client, it)
    assert files_under_uploads(client) == []
    assert reservations(client) == []


@pytest.mark.parametrize("where", ["before-first-chunk", "mid-body"])
def test_delete_cancels_a_stalled_transfer_at_once_without_waiting_for_it(
    client: AppClient, where: str
) -> None:
    _batch, [it] = allocate(client, DATA)
    slots = spy_slots(client)
    gate = Gate()  # never opened: the client stalls
    steps = [gate, DATA] if where == "before-first-chunk" else [DATA[:5], gate, DATA[5:]]

    async def scenario() -> tuple[list[Sent], Response]:
        results = []
        async with anyio.create_task_group() as tg:
            await start_put(tg, client, it, steps, results)
            await gate.reached.wait()
            deleted = await thread_delete(client, f"/tracks/uploads/items/{it}")
            # DELETE answered while the transfer is still blocked on its client.
            assert not gate.event.is_set()
        return results, deleted

    results, deleted = run_concurrently(scenario)

    assert (deleted.status_code, deleted.json()["state"]) == (200, "cancelled")
    _assert_cancelled_put(client, it, results[0], slots)


class PausingFiles(ReceiptFiles):
    """Holds the receipt (in its worker thread) right after the source rename,
    before the commit, until the test lets it go."""

    def __init__(self) -> None:
        self.paused = threading.Event()
        self.resume = threading.Event()

    def sync_dir(self, path: Path) -> None:
        super().sync_dir(path)
        self.paused.set()
        assert self.resume.wait(HANG_GUARD_S)


def test_delete_just_after_the_last_chunk_wins_and_removes_the_source_too(
    client: AppClient,
) -> None:
    _batch, [it] = allocate(client, DATA)
    slots = spy_slots(client)
    rt = runtime(client)
    rt.files = files = PausingFiles()

    async def scenario() -> tuple[list[Sent], Response]:
        results = []
        async with anyio.create_task_group() as tg:
            await start_put(tg, client, it, [DATA], results)
            assert await anyio.to_thread.run_sync(files.paused.wait, HANG_GUARD_S)
            deleted = await thread_delete(client, f"/tracks/uploads/items/{it}")
            files.resume.set()
        return results, deleted

    results, deleted = run_concurrently(scenario)

    assert (deleted.status_code, deleted.json()["state"]) == (200, "cancelled")
    _assert_cancelled_put(client, it, results[0], slots)


def test_a_repeated_delete_of_a_cancelled_transfer_still_succeeds(client: AppClient) -> None:
    _batch, [it] = allocate(client, DATA)
    gate = Gate()

    async def scenario() -> tuple[Response, Response]:
        results = []
        async with anyio.create_task_group() as tg:
            await start_put(tg, client, it, [gate, DATA], results)
            await gate.reached.wait()
            first = await thread_delete(client, f"/tracks/uploads/items/{it}")
        second = await thread_delete(client, f"/tracks/uploads/items/{it}")
        return first, second

    first, second = run_concurrently(scenario)

    assert [(r.status_code, r.json()["state"]) for r in (first, second)] == [
        (200, "cancelled"),
        (200, "cancelled"),
    ]


def test_delete_cancels_a_receiving_item_whose_transfer_is_gone(client: AppClient) -> None:
    """A receiving row with a dead lease (e.g. the startup reconcile could not
    run) can still be cancelled; nothing waits for a transfer that isn't there."""
    _batch, [it] = allocate(client, DATA)
    _force_state(client, it, "receiving", lease_boot_id="a-dead-boot")

    deleted = client.delete(f"/tracks/uploads/items/{it}")

    assert (deleted.status_code, deleted.json()["state"]) == (200, "cancelled")
    assert item(client, it)["cancel_requested"] == 1


def test_a_cancelled_transfer_is_seen_by_its_own_progress_write_too(client: AppClient) -> None:
    """The durable flag is re-checked: if the token were missed, the next
    progress write still finds the item cancelled and ends the transfer."""
    _batch, [it] = allocate(client, DATA)
    slots = spy_slots(client)
    rt = runtime(client)
    rt.chunk_size = 4
    rt.progress_interval_s = 0.0  # persist after every block
    gate = Gate()

    async def scenario() -> list[Sent]:
        results = []
        async with anyio.create_task_group() as tg:
            await start_put(tg, client, it, [DATA[:4], gate, DATA[4:]], results)
            await gate.reached.wait()
            # Cancel durably, behind the token's back.
            _force_state(client, it, "cancelled", cancel_requested=1)
            gate.open()
        return results

    results = run_concurrently(scenario)

    _assert_cancelled_put(client, it, results[0], slots)


# ── the idle timeout ──────────────────────────────────────────────────


class FakeIdle:
    """Stands in for the idle sleep: records each requested bound and returns
    only when the test says the time has passed."""

    def __init__(self) -> None:
        self.asked: list[float] = []
        self._elapsed: anyio.Event | None = None

    @property
    def elapsed(self) -> anyio.Event:
        if self._elapsed is None:
            self._elapsed = anyio.Event()
        return self._elapsed

    async def __call__(self, seconds: float) -> None:
        self.asked.append(seconds)
        await self.elapsed.wait()


@pytest.mark.parametrize("where", ["before-first-chunk", "mid-body"])
def test_a_client_that_sends_nothing_for_the_idle_bound_is_cut_off(
    client: AppClient, where: str
) -> None:
    _batch, [it] = allocate(client, DATA)
    slots = spy_slots(client)
    rt = runtime(client)
    rt.sleep = idle = FakeIdle()
    gate = Gate()  # never opened
    steps = [gate, DATA] if where == "before-first-chunk" else [DATA[:5], gate, DATA[5:]]

    async def scenario() -> list[Sent]:
        results = []
        async with anyio.create_task_group() as tg:
            await start_put(tg, client, it, steps, results)
            await gate.reached.wait()
            idle.elapsed.set()  # 30 seconds pass with no chunk
        return results

    results = run_concurrently(scenario)

    assert idle.asked and set(idle.asked) == {30}
    assert_error(results[0], 408, "upload_idle_timeout", True)
    assert item_error(client, it) == ("allocated", "upload_idle_timeout", 1)
    assert_ended_once(client, it, slots)


def test_a_client_that_keeps_sending_is_never_cut_off(client: AppClient) -> None:
    _batch, [it] = allocate(client, DATA)
    rt = runtime(client)
    rt.sleep = idle = FakeIdle()  # time never passes

    sent = put(client, it, [bytes([b]) for b in DATA])

    assert sent.status == 200
    assert set(idle.asked) == {30}


# ── four receiving transfers per sign-in ──────────────────────────────


def _assert_slots_busy(sent: Sent) -> None:
    assert_error(sent, 503, "upload_slots_busy", True)
    detail = sent.json()["detail"]
    assert isinstance(detail["retry_after_s"], int) and detail["retry_after_s"] > 0
    assert sent.headers["retry-after"] == str(detail["retry_after_s"])
    assert sent.reads == 0


def _with_four_in_flight(
    client: AppClient, in_flight: list[str], then: Callable[[], Awaitable[Sent]]
) -> Sent:
    """Four transfers of the client's sign-in stall mid-body; ``then()`` (async)
    runs meanwhile and its result is returned once the four have finished."""
    gates = [Gate() for _ in in_flight]

    async def scenario() -> tuple[Sent, list[Sent]]:
        results = []
        async with anyio.create_task_group() as tg:
            for it, gate in zip(in_flight, gates, strict=False):
                await start_put(tg, client, it, [DATA[:5], gate, DATA[5:]], results)
            for gate in gates:
                await gate.reached.wait()
            outcome = await then()
            for gate in gates:
                gate.open()
        return outcome, results

    outcome, results = run_concurrently(scenario)
    assert [r.status for r in results] == [200] * len(in_flight)
    return outcome


def _put_now(client: AppClient, it: str) -> Awaitable[Sent]:
    return request(client, "PUT", content_path(it), [DATA], content_length=len(DATA))


def test_a_fifth_transfer_of_one_sign_in_is_refused_with_retry_after_5_and_reads_nothing(
    client: AppClient,
) -> None:
    _batch, items = allocate(client, *[DATA] * 5)
    fifth = items[4]

    async def then() -> Sent:
        return await _put_now(client, fifth)

    sent = _with_four_in_flight(client, items[:4], then)

    _assert_slots_busy(sent)
    assert sent.headers["retry-after"] == "5"
    assert sent.json()["detail"]["retry_after_s"] == 5
    assert item(client, fifth)["state"] == "allocated"
    assert [r for r in reservations(client) if r[2] == fifth] == []
    assert put(client, fifth, [DATA]).status == 200  # the four ended, the place is free


def test_a_second_sign_in_of_the_same_user_has_its_own_four(client: AppClient) -> None:
    from tests.auth_helpers import create_session
    from tests.conftest import bearer

    _batch, items = allocate(client, *[DATA] * 5)
    second = create_session(client.app.state.database, client.app.state.admin_user_id)
    first_headers = dict(client.headers)

    async def then() -> Sent:
        client.headers.update(bearer(second.token))
        try:
            return await _put_now(client, items[4])
        finally:
            client.headers.update(first_headers)

    sent = _with_four_in_flight(client, items[:4], then)

    assert sent.status == 200


def test_another_users_transfers_never_refuse_my_sign_in_and_mine_never_refuse_theirs(
    client: AppClient,
) -> None:
    _batch, mine = allocate(client, *[DATA] * 5)
    _sam, sam_headers = _second_user(client)
    _b, theirs = allocate(client, *[DATA] * 5, headers=sam_headers, batch=uid(1, space=9), space=3)
    my_headers = dict(client.headers)

    async def sam_sends() -> Sent:
        client.headers.update(sam_headers)
        try:
            return await _put_now(client, theirs[0])
        finally:
            client.headers.update(my_headers)

    sent = _with_four_in_flight(client, mine[:4], sam_sends)
    assert sent.status == 200  # my four never refuse sam

    client.headers.update(sam_headers)

    async def i_send() -> Sent:
        client.headers.update(my_headers)
        try:
            return await _put_now(client, mine[4])
        finally:
            client.headers.update(sam_headers)

    sent = _with_four_in_flight(client, theirs[1:5], i_send)
    client.headers.update(my_headers)
    assert sent.status == 200  # sam's four never refuse me


def test_a_new_receipt_runtime_starts_at_zero(open_app_client: OpenAppClient) -> None:

    with open_app_client() as first:
        app, headers, sign_in = first.app, dict(first.headers), my_sign_in(first)
        before = runtime(first)
        held = [before.slots.try_acquire(sign_in) for _ in range(4)]
        assert places_held(before.slots, sign_in) == 4

    # Start-up again on the same app and data folder: the lifespan builds the
    # receipt runtime the way main.py does.
    with AppClient(app, headers=headers) as restarted_client:
        restarted = runtime(restarted_client)
        assert restarted is not before
        assert restarted.slots is not before.slots
        assert places_held(restarted.slots) == 0
        assert places_held(restarted.slots, sign_in) == 0
        place = restarted.slots.try_acquire(sign_in)
        assert place is not None
        place.release()

    for place in held:
        must(place).release()


class _KeepSlots:
    """Wraps the real count and keeps every place it hands out."""

    def __init__(self, inner: _SlotsLike) -> None:
        self.inner, self.handed = inner, []

    def try_acquire(self, session_hash: str) -> _SlotLike | None:
        slot = self.inner.try_acquire(session_hash)
        if slot is not None:
            self.handed.append(slot)
        return slot


def _three_places_held(client: AppClient) -> tuple[_KeepSlots, str, list[_SlotLike]]:
    """Three of the sign-in's four places are taken by transfers that stay; the
    count is wrapped so the test can see the places the next transfer takes."""
    rt = runtime(client)
    sign_in = my_sign_in(client)
    held = [must(rt.slots.try_acquire(sign_in)) for _ in range(3)]
    rt.slots = keep = _KeepSlots(rt.slots)
    assert places_held(keep, sign_in) == 3
    return keep, sign_in, held


def test_a_client_that_goes_away_mid_body_frees_its_place_at_once(client: AppClient) -> None:
    _batch, [gone, next_item] = allocate(client, DATA, DATA)
    keep, sign_in, held = _three_places_held(client)

    sent = put(client, gone, [DATA[:6], DISCONNECT], content_length=len(DATA))

    assert_error(sent, 400, "upload_interrupted", True)
    assert places_held(keep, sign_in) == 3
    assert [slot.release() for slot in keep.handed] == [False]  # released once already
    # A leaked place would make this fourth transfer the one that is refused.
    assert put(client, next_item, [DATA]).status == 200
    assert places_held(keep, sign_in) == 3
    for slot in held:
        slot.release()


def test_a_client_that_stops_sending_without_closing_is_ended_and_frees_its_place(
    client: AppClient,
) -> None:
    _batch, [silent, next_item] = allocate(client, DATA, DATA)
    keep, sign_in, held = _three_places_held(client)
    rt = runtime(client)
    rt.sleep = idle = FakeIdle()
    gate = Gate()  # never opened: the client stays silent and does not close

    async def scenario() -> list[Sent]:
        results = []
        async with anyio.create_task_group() as tg:
            await start_put(tg, client, silent, [DATA[:5], gate, DATA[5:]], results)
            await gate.reached.wait()
            assert places_held(keep, sign_in) == 4  # counted while it is silent
            idle.elapsed.set()  # the idle bound passes
        return results

    results = run_concurrently(scenario)

    assert_error(results[0], 408, "upload_idle_timeout", True)
    assert item_error(client, silent) == ("allocated", "upload_idle_timeout", 1)
    assert places_held(keep, sign_in) == 3
    assert [slot.release() for slot in keep.handed] == [False]  # released once already
    assert put(client, next_item, [DATA]).status == 200
    for slot in held:
        slot.release()


def test_a_complete_body_is_flushed_to_disk_before_it_is_kept(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    import os

    from app.services import upload_receipt

    calls = []
    monkeypatch.setattr(os, "fsync", lambda fd: calls.append(("fsync", fd)))
    monkeypatch.setattr(upload_receipt, "fsync_dir", lambda p: calls.append(("fsync_dir", p)))

    handle = ReceiptFiles().open_part(tmp_path / "p")
    fd = handle.fileno()
    ReceiptFiles().sync_close(handle)
    ReceiptFiles().sync_dir(tmp_path)

    assert calls == [("fsync", fd), ("fsync_dir", tmp_path)]
    assert handle.closed


# ── a completed receipt, and a second PUT while one runs ─────────────


def _received(client: AppClient, contents: bytes = DATA) -> tuple[str, tuple]:
    _batch, [it] = allocate(client, contents)
    assert put(client, it, [contents]).status == 200
    [snap] = sql_rows(client, "SELECT * FROM upload_items WHERE item_uuid = ?", (it,))
    return it, snap


def _unchanged(client: AppClient, it: str, snap: tuple) -> None:
    [now] = sql_rows(client, "SELECT * FROM upload_items WHERE item_uuid = ?", (it,))
    assert now == snap
    owner = client.app.state.admin_user_id
    assert reservations(client) == [(owner, "upload_source", it, len(DATA), None)]
    assert (uploads_root(client) / item(client, it)["source_path"]).read_bytes() == DATA
    assert places_held(runtime(client).slots) == 0


def test_sending_the_same_content_again_answers_the_current_status_and_changes_nothing(
    client: AppClient,
) -> None:
    it, snap = _received(client)
    slots = spy_slots(client)

    sent = put(client, it, [DATA[:3], DATA[3:]])

    assert sent.status == 200, sent.body
    assert (sent.json()["item_uuid"], sent.json()["state"]) == (it, "validating")
    _unchanged(client, it, snap)
    assert slots.calls == [[True]]
    assert files_under_uploads(client) == [
        str(Path(item(client, it)["source_path"]).relative_to(uploads_root(client)))
    ]


@pytest.mark.parametrize(
    "state, extra",
    [
        ("review_ready", {}),
        ("committing", {}),
        ("duplicate_conflict", {}),
        ("imported", {"result_track_uuid": uid(50), "result_revision": 3}),
        ("duplicate", {"result_track_uuid": uid(50), "duplicate_kind": "exact"}),
    ],
)
def test_the_same_content_after_any_later_state_answers_that_state(
    client: AppClient, state: str, extra: dict[str, object]
) -> None:
    it, _snap = _received(client)
    _force_state(client, it, state, **extra)

    sent = put(client, it, [DATA])

    assert (sent.status, sent.json()["state"]) == (200, state)
    assert item(client, it)["state"] == state


def test_different_bytes_for_a_completed_receipt_are_a_422_and_change_nothing(
    client: AppClient,
) -> None:
    it, snap = _received(client)
    slots = spy_slots(client)

    sent = put(client, it, [bytes(reversed(DATA))])

    assert_error(sent, 422, "upload_digest_mismatch", False)
    _unchanged(client, it, snap)
    assert slots.calls == [[True]]


@pytest.mark.parametrize(
    "steps, declared, status, code, retryable",
    [
        ([DATA + b"!"], None, 413, "upload_too_large", False),
        ([DATA + b"!"], "auto", 413, "upload_too_large", False),
        ([DATA[:-1]], None, 422, "upload_incomplete", True),
        ([DATA[:-1]], "auto", 422, "upload_length_mismatch", False),
    ],
    ids=["long-chunked", "long-declared", "short-chunked", "short-declared"],
)
def test_another_length_for_a_completed_receipt_changes_nothing(
    client: AppClient,
    steps: list[bytes],
    declared: Literal["auto"] | None,
    status: int,
    code: str,
    retryable: bool,
) -> None:
    it, snap = _received(client)

    sent = put(client, it, steps, content_length=declared)

    assert_error(sent, status, code, retryable)
    _unchanged(client, it, snap)


def test_another_user_learns_nothing_from_a_completed_receipt(client: AppClient) -> None:
    it, _snap = _received(client)
    _sam, sam_headers = _second_user(client)
    client.headers.update(sam_headers)

    theirs = put(client, it, [DATA])
    unknown = put(client, uid(98), [DATA])

    assert (theirs.status, theirs.json()) == (unknown.status, unknown.json())
    assert theirs.error == "upload_item_not_found"
    assert theirs.reads == 0


def test_a_second_put_while_one_is_running_is_a_retryable_409_and_the_first_completes(
    client: AppClient,
) -> None:
    _batch, [it] = allocate(client, DATA)
    gate = Gate()

    async def scenario() -> tuple[list[Sent], Sent]:
        results = []
        async with anyio.create_task_group() as tg:
            await start_put(tg, client, it, [DATA[:5], gate, DATA[5:]], results)
            await gate.reached.wait()
            second = await request(
                client, "PUT", content_path(it), [DATA], content_length=len(DATA)
            )
            gate.open()
        return results, second

    results, second = run_concurrently(scenario)

    assert_error(second, 409, "upload_transfer_in_progress", True)
    assert second.reads == 0
    assert results[0].status == 200
    assert item(client, it)["state"] == "validating"
    assert places_held(runtime(client).slots) == 0


# ── a claim lost to a racing request answers like that request's state ──


class _RacingLedger:
    """Takes the reservation, then lets another request win the item before
    this transfer claims it (deterministic stand-in for the race)."""

    def __init__(self, inner: _LedgerLike, on_reserve: Callable[[], object]) -> None:
        self.inner, self.on_reserve = inner, on_reserve
        self.released: list[int] = []

    def reserve(self, **kwargs: object) -> int:
        rid = self.inner.reserve(**kwargs)
        self.on_reserve()
        return rid

    def release(self, reservation_id: int) -> bool:
        self.released.append(reservation_id)
        return self.inner.release(reservation_id)


@pytest.mark.parametrize(
    "winner, status, code, retryable",
    [
        (
            {"state": "receiving", "lease_boot_id": "another-transfer"},
            409,
            "upload_transfer_in_progress",
            True,
        ),
        ({"state": "cancelled", "cancel_requested": 1}, 409, "upload_item_not_receivable", False),
    ],
    ids=["another-put", "a-delete"],
)
def test_a_claim_lost_to_a_racing_request_answers_its_state_and_gives_everything_back(
    client: AppClient, winner: dict[str, str | int], status: int, code: str, retryable: bool
) -> None:
    _batch, [it] = allocate(client, DATA)
    slots = spy_slots(client)
    rt = runtime(client)
    winner = dict(winner)
    state = winner.pop("state")
    rt.ledger = ledger = _RacingLedger(rt.ledger, lambda: _force_state(client, it, state, **winner))

    sent = put(client, it, [DATA])

    assert_error(sent, status, code, retryable)
    assert sent.reads == 0
    assert slots.calls == [[True]]
    assert len(ledger.released) == 1
    assert reservations(client) == []
    assert files_under_uploads(client) == []
    assert item(client, it)["state"] == state


# ── removal, tokens and event-loop use ──────────────────────────────────────


class _RemoveFails(ReceiptFiles):
    def remove(self, path: Path) -> NoReturn:
        raise PermissionError(errno.EACCES, "Permission denied")


def test_r1_1_a_partial_that_cannot_be_removed_stays_recorded_and_counted(
    client: AppClient,
) -> None:
    """A reservation is released only after verified removal. A partial
    the server could not delete keeps its row and its reservation, so the next
    startup still finds and removes it."""
    _batch, [it] = allocate(client, DATA)
    slots = spy_slots(client)
    runtime(client).files = _RemoveFails()

    put(client, it, [DATA[:-1]], content_length=len(DATA))

    row = item(client, it)
    assert (row["state"], row["error_code"], row["error_retryable"]) == (
        "failed",
        "upload_cleanup_failed",
        0,
    )
    assert row["part_path"] is not None and Path(row["part_path"]).is_file()
    owner = client.app.state.admin_user_id
    # Unleased, so a restart's reconcile of other boots' leases keeps it counted.
    assert reservations(client) == [(owner, "upload_receive", it, len(DATA), None)]
    assert slots.calls == [[True]]
    # A failed item takes no more bytes until the leftover is cleaned up.
    assert put(client, it, [DATA]).status == 409


class _SpyTokens:
    """The real registry, remembering every token handed out."""

    def __init__(self, inner: _TokensLike) -> None:
        self.inner = inner
        self.handed: list[CancelToken] = []

    def register(self, key: Hashable) -> CancelToken:
        token = self.inner.register(key)
        self.handed.append(token)
        return token

    def cancel(self, key: Hashable) -> bool:
        return self.inner.cancel(key)

    def discard(self, key: Hashable) -> None:
        return self.inner.discard(key)


def test_r1_2_a_new_transfer_never_inherits_the_token_of_one_that_just_ended(
    client: AppClient,
) -> None:
    """Once the item is claimable again, the ended transfer's token
    must already be gone, or the next transfer shares it and loses it."""
    _batch, [it] = allocate(client, DATA)
    rt = runtime(client)
    rt.tokens = tokens = _SpyTokens(rt.tokens)
    owner = client.app.state.admin_user_id
    seen: list[CancelToken] = []

    def after_end() -> None:
        # The item is back to allocated here: a second transfer could claim it now.
        assert item(client, it)["state"] == "allocated"
        seen.append(tokens.register((owner, it)))
        tokens.discard((owner, it))

    rt.ledger = _RacingLedger(rt.ledger, lambda: None)
    real_release = rt.ledger.release

    def release(reservation_id: int) -> bool:
        result = real_release(reservation_id)
        after_end()
        return result

    rt.ledger.release = release

    put(client, it, [DATA[:-1]], content_length=len(DATA))  # short body: ends allocated

    first, second = tokens.handed[0], seen[0]
    assert second is not first


class _DeletesOnFirstWrite(ReceiptFiles):
    def __init__(self, client: AppClient, item_uuid: str) -> None:
        self.client, self.item_uuid, self.done = client, item_uuid, False

    def write_block(self, handle: BinaryIO, block: bytes) -> None:
        super().write_block(handle, block)
        if not self.done:
            self.done = True
            response = self.client.delete(f"/tracks/uploads/items/{self.item_uuid}")
            assert response.json()["state"] == "cancelled"


def test_r1_3_a_cancel_stops_a_client_whose_next_chunk_is_already_there(client: AppClient) -> None:
    """The token must win even when the next chunk needs no wait."""
    _batch, [it] = allocate(client, DATA)
    rt = runtime(client)
    rt.chunk_size = 1
    rt.progress_interval_s = 10**9  # the durable guard must not be what stops it
    rt.files = _DeletesOnFirstWrite(client, it)
    steps = [bytes([b]) for b in DATA]

    sent = put(client, it, steps)

    assert_error(sent, 409, "upload_item_cancelled", False)
    assert sent.reads <= 2
    assert_released(client, it)


def test_r1_6_the_items_path_is_resolved_off_the_event_loop(
    client: AppClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    """``assert_within`` resolves paths (filesystem calls)."""
    from app.services import upload_receipt
    from app.services.path_sanitize import assert_within as real

    threads = []

    def recording(path: Path | str, root: Path | str) -> None:
        threads.append(threading.get_ident())
        return real(path, root)

    monkeypatch.setattr(upload_receipt, "assert_within", recording)
    _batch, [it] = allocate(client, DATA)
    loop_thread = threading.get_ident()

    assert put(client, it, [DATA]).status == 200

    assert threads and loop_thread not in threads


def test_r1_7_a_refusal_for_the_limit_tells_nobody_the_other_users_totals(
    client: AppClient,
) -> None:
    sam, _sam_headers = _second_user(client)
    _batch, [it] = allocate(client, DATA)
    _own_limit(client, client.app.state.admin_user_id, len(DATA) - 1)
    _staged_row(client, sam, 987654321)

    sent = put(client, it, [DATA])

    assert_error(sent, 413, "storage_limit_exceeded", False)
    detail = sent.json()["detail"]
    assert detail["used_bytes"] == 0 and "987654321" not in sent.body.decode()
    assert not any(ch.isdigit() for ch in detail["message"])


# ── the final write after the part became `source` ──────────────────────────


def _completion_fails_after_the_rename(
    client: AppClient, monkeypatch: pytest.MonkeyPatch, on_complete: Callable[[str], bool]
) -> tuple[SpySlots, _RacingLedger, list[bool]]:
    """Replaces the database's ``complete_upload_receipt`` with ``on_complete``,
    called once the part was renamed to the staged source (checked on disk).
    Returns (slot spy, ledger spy, what the call saw)."""
    db = client.app.state.database
    seen: list[bool] = []

    def complete(item_uuid: str, **kwargs: Unpack[_CompleteArgs]) -> bool:
        seen.append(
            Path(kwargs["source_path"]).is_file() and not Path(kwargs["part_path"]).exists()
        )
        return on_complete(item_uuid)

    monkeypatch.setattr(db, "complete_upload_receipt", complete)
    slots = spy_slots(client)
    rt = runtime(client)
    rt.ledger = ledger = _RacingLedger(rt.ledger, lambda: None)
    return slots, ledger, seen


def test_a_failed_completion_write_removes_the_source_and_returns_the_item(
    client: AppClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    from app.services import upload_receipt

    monkeypatch.setattr(upload_receipt, "COMPLETE_RECEIPT_RETRY_S", 0)
    _batch, [it] = allocate(client, DATA)

    def fails(_item_uuid: str) -> NoReturn:
        raise sqlite3.OperationalError("database is locked")

    slots, ledger, seen = _completion_fails_after_the_rename(client, monkeypatch, fails)

    sent = put(client, it, [DATA])

    assert sent.status == 503
    assert sent.headers["retry-after"] == "1"
    assert sent.json() == {"detail": database_busy_error().detail}
    assert seen == [True] * 4, (
        "the write failed after the rename, with the source on disk, on each of its four tries"
    )
    assert item_error(client, it) == ("allocated", "upload_interrupted", 1)
    row = item(client, it)
    assert (row["received_bytes"], row["source_path"], row["part_path"], row["lease_boot_id"]) == (
        0,
        None,
        None,
        None,
    )
    assert files_under_uploads(client) == []
    assert [r for r in reservations(client) if r[1] in ("upload_receive", "upload_source")] == []
    assert reservations(client) == []
    assert slots.calls == [[True]]
    assert len(ledger.released) == 1
    assert_released(client, it)


def test_a_completion_refused_because_the_item_was_cancelled_removes_the_source(
    client: AppClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    _batch, [it] = allocate(client, DATA)

    def cancelled_meanwhile(item_uuid: str) -> bool:
        _force_state(client, item_uuid, "cancelled", cancel_requested=1)
        return False

    slots, ledger, seen = _completion_fails_after_the_rename(
        client, monkeypatch, cancelled_meanwhile
    )

    sent = put(client, it, [DATA])

    assert seen == [True]
    assert len(ledger.released) == 1
    _assert_cancelled_put(client, it, sent, slots)


# ── a busy database at a progress write ─────────────────────────────────────


def _progress_writes_fail_with(
    client: AppClient, monkeypatch: pytest.MonkeyPatch, error: BaseException
) -> list[str]:
    db = client.app.state.database
    calls: list[str] = []

    def record(item_uuid: str, **kwargs: object) -> NoReturn:
        calls.append(item_uuid)
        raise error

    monkeypatch.setattr(db, "record_upload_progress", record)
    rt = runtime(client)
    rt.chunk_size = 4
    rt.progress_interval_s = 0.0  # a progress write after every block
    return calls


def test_a_busy_database_at_a_progress_write_does_not_end_the_transfer(
    client: AppClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    _batch, [it] = allocate(client, DATA)
    slots = spy_slots(client)
    calls = _progress_writes_fail_with(
        client, monkeypatch, sqlite3.OperationalError("database is locked")
    )

    sent = put(client, it, [DATA])

    assert len(calls) == 5  # every block's write was tried and skipped
    assert sent.status == 200, sent.body
    assert item(client, it)["state"] == "validating"
    assert slots.calls == [[True]]


def test_a_progress_write_failing_for_another_reason_still_ends_the_transfer(
    client: AppClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    _batch, [it] = allocate(client, DATA)
    slots = spy_slots(client)
    _progress_writes_fail_with(client, monkeypatch, RuntimeError("bug"))

    with pytest.raises(RuntimeError):
        put(client, it, [DATA])

    assert item_error(client, it) == ("allocated", "upload_interrupted", 1)
    assert_ended_once(client, it, slots)


# ── a busy database at the final write ──────────────────────────────────────


def _busy(_item_uuid: str) -> NoReturn:
    raise sqlite3.OperationalError("database is locked")


def test_a_final_write_busy_twice_is_tried_again_and_the_item_is_received(
    client: AppClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    from app.services import upload_receipt

    monkeypatch.setattr(upload_receipt, "COMPLETE_RECEIPT_RETRY_S", 0)
    _batch, [it] = allocate(client, DATA)
    db = client.app.state.database
    real = db.complete_upload_receipt
    slots, _ledger, seen = _completion_fails_after_the_rename(client, monkeypatch, _busy)
    busy_write = db.complete_upload_receipt  # records what it saw, then is busy
    calls: list[str] = []

    def busy_twice_then_real(item_uuid: str, **kwargs: Unpack[_CompleteArgs]) -> bool:
        calls.append(item_uuid)
        if len(calls) <= 2:
            return busy_write(item_uuid, **kwargs)
        seen.append(
            Path(kwargs["source_path"]).is_file() and not Path(kwargs["part_path"]).exists()
        )
        return real(item_uuid, **kwargs)

    monkeypatch.setattr(db, "complete_upload_receipt", busy_twice_then_real)

    sent = put(client, it, [DATA])

    assert sent.status == 200, sent.body
    assert len(calls) == 3 and seen == [True, True, True]
    assert item(client, it)["state"] == "validating"
    assert slots.calls == [[True]]


def test_a_final_write_busy_on_every_try_keeps_the_file_until_the_fourth_has_failed(
    client: AppClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    from app.services import upload_receipt

    monkeypatch.setattr(upload_receipt, "COMPLETE_RECEIPT_RETRY_S", 0)
    _batch, [it] = allocate(client, DATA)
    present = []

    def busy(item_uuid: str) -> NoReturn:
        present.append(len(files_under_uploads(client)))
        raise sqlite3.OperationalError("database is locked")

    _completion_fails_after_the_rename(client, monkeypatch, busy)

    sent = put(client, it, [DATA])

    assert upload_receipt.COMPLETE_RECEIPT_TRIES == 4
    assert present == [1, 1, 1, 1], "the received file stays at each of the four tries"
    assert sent.status == 503
    assert files_under_uploads(client) == []
    assert item_error(client, it) == ("allocated", "upload_interrupted", 1)
    assert_released(client, it)


def test_a_final_write_failing_for_another_reason_is_not_tried_again(
    client: AppClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    from app.services import upload_receipt

    monkeypatch.setattr(upload_receipt, "COMPLETE_RECEIPT_RETRY_S", 0)
    _batch, [it] = allocate(client, DATA)
    calls = []

    def fails(item_uuid: str) -> NoReturn:
        calls.append(item_uuid)
        raise RuntimeError("bug")

    _completion_fails_after_the_rename(client, monkeypatch, fails)

    with pytest.raises(RuntimeError):
        put(client, it, [DATA])

    assert len(calls) == 1
    assert files_under_uploads(client) == []


# ── a busy database at the closing write of a transfer that did not complete ──


def _end_writes_busy(
    client: AppClient, monkeypatch: pytest.MonkeyPatch, busy_tries: int
) -> list[str]:
    """The database's ``end_upload_receipt`` is busy for its first
    ``busy_tries`` calls, then runs for real; returns the list of calls."""
    from app.services import upload_receipt

    monkeypatch.setattr(upload_receipt, "COMPLETE_RECEIPT_RETRY_S", 0)
    db = client.app.state.database
    real = db.end_upload_receipt
    calls: list[str] = []

    def end(item_uuid: str, **kwargs: object) -> bool:
        calls.append(item_uuid)
        if len(calls) <= busy_tries:
            raise sqlite3.OperationalError("database is locked")
        return real(item_uuid, **kwargs)

    monkeypatch.setattr(db, "end_upload_receipt", end)
    return calls


def test_end_write_is_retried_while_busy(
    client: AppClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    _batch, [it] = allocate(client, DATA)
    slots = spy_slots(client)
    calls = _end_writes_busy(client, monkeypatch, busy_tries=2)

    sent = put(client, it, [DATA[:-1]], content_length=len(DATA))

    assert_error(sent, 422, "upload_incomplete", True)
    assert len(calls) == 3
    assert item_error(client, it) == ("allocated", "upload_incomplete", 1)
    assert reservations(client) == []
    assert_ended_once(client, it, slots)


def test_an_end_write_busy_on_every_try_keeps_the_reservation_recorded(
    client: AppClient, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    from app.services import upload_receipt

    _batch, [it] = allocate(client, DATA)
    slots = spy_slots(client)
    calls = _end_writes_busy(client, monkeypatch, busy_tries=upload_receipt.COMPLETE_RECEIPT_TRIES)

    with caplog.at_level("WARNING", logger=upload_receipt.__name__):
        sent = put(client, it, [DATA[:-1]], content_length=len(DATA))

    assert_error(sent, 422, "upload_incomplete", True)
    assert len(calls) == upload_receipt.COMPLETE_RECEIPT_TRIES
    # The row still reads as receiving, so its reservation stays recorded with it.
    assert item(client, it)["state"] == "receiving"
    owner = client.app.state.admin_user_id
    assert [r[:4] for r in reservations(client)] == [(owner, "upload_receive", it, len(DATA))]
    assert files_under_uploads(client) == []
    assert slots.calls == [[True]]
    warnings = [r.getMessage() for r in caplog.records if r.levelname == "WARNING"]
    assert warnings == [
        "upload receipt cleanup step end failed (OperationalError)",
        upload_receipt.END_BUSY_LINE,
    ]


# ── a second request near the limit, and a cancel just after the rename ──


class _ClaimedFirst:
    """Lets another request of the same user claim the item, holding its own
    reservation, just before this request asks the ledger for room."""

    def __init__(self, inner: _LedgerLike, on_reserve: Callable[[], object]) -> None:
        self.inner, self.on_reserve = inner, on_reserve

    def reserve(self, **kwargs: object) -> int:
        self.on_reserve()
        return self.inner.reserve(**kwargs)

    def release(self, reservation_id: int) -> bool:
        return self.inner.release(reservation_id)


def _another_transfer_holds(client: AppClient, item_uuid: str) -> None:
    _force_state(client, item_uuid, "receiving", lease_boot_id="another-transfer")
    conn = sqlite3.connect(client.app.state.database.context.database_path)
    try:
        with conn:
            conn.execute(
                "INSERT INTO storage_reservations (owner_id, purpose, subject_ref, bytes,"
                " lease_boot_id, created_at) VALUES (?, 'upload_receive', ?, ?, ?, 1)",
                (client.app.state.admin_user_id, item_uuid, len(DATA), client.app.state.boot_id),
            )
    finally:
        conn.close()


@pytest.mark.parametrize("room", ["disk", "limit"])
def test_overlapping_request_near_limit_is_409_not_507(
    client: AppClient, room: Literal["disk", "limit"]
) -> None:
    _batch, [it] = allocate(client, DATA)
    owner = client.app.state.admin_user_id
    rt = runtime(client)
    if room == "disk":
        ledger = _ledger_with_disk(client, free=len(DATA))  # room for one file only
    else:
        _own_limit(client, owner, len(DATA))
        ledger = rt.ledger
    rt.ledger = _ClaimedFirst(ledger, lambda: _another_transfer_holds(client, it))
    slots = spy_slots(client)

    sent = put(client, it, [DATA])

    assert_error(sent, 409, "upload_transfer_in_progress", True)
    assert sent.reads == 0
    assert slots.calls == [[True]]
    # Only the other transfer's reservation is left; its claim is untouched.
    assert [r[:4] for r in reservations(client)] == [(owner, "upload_receive", it, len(DATA))]
    row = item(client, it)
    assert (row["state"], row["lease_boot_id"]) == ("receiving", "another-transfer")
    assert files_under_uploads(client) == []


class _Cancelled(BaseException):
    """Stands for the cancel of the request's task, raised at the rename's await."""


class _CancelledAtRename(ReceiptFiles):
    """Renames the part to the source, then the await of the rename raises the
    cancel (a task cancel can surface there, the rename already done)."""

    def rename(self, source: Path, target: Path) -> NoReturn:
        super().rename(source, target)
        raise _Cancelled()


def test_cancel_after_rename_removes_the_source(client: AppClient) -> None:
    _batch, [it] = allocate(client, DATA)
    slots = spy_slots(client)
    runtime(client).files = _CancelledAtRename()

    with pytest.raises(_Cancelled):
        put(client, it, [DATA])

    assert item_error(client, it) == ("allocated", "upload_interrupted", 1)
    assert_ended_once(client, it, slots)


# ── a closing write the database refused for a full disk, done later by the server ──

FULL_DB = "database or disk is full"


class _Untouchable:
    """Stands in for the receipt's files once the request has ended: records any use."""

    def __init__(self) -> None:
        self.touched: list[str] = []

    def __getattr__(self, name: str) -> NoReturn:
        self.touched.append(name)
        raise AssertionError(f"files.{name} used")


def _closing_write_refused(
    client: AppClient,
    monkeypatch: pytest.MonkeyPatch,
    error: str = FULL_DB,
    reader: Callable[[Path], object] | None = None,
) -> tuple[list[bool], list[float], WaitingWork, list[str]]:
    """The database's end write raises SQLite's ``error`` (full by default)
    while ``full[0]``; a list of waiting work at a fake clock (and ``reader``
    for its room question, when given) stands in for the application's.
    Returns (full, clock, waiting, calls); ``calls`` records each end write and
    each reservation release."""
    from app.services import upload_receipt
    from app.services.waiting_work import WaitingWork

    monkeypatch.setattr(upload_receipt, "COMPLETE_RECEIPT_RETRY_S", 0)
    db = client.app.state.database
    real_end, real_release = db.end_upload_receipt, db.release_storage
    full, clock, calls = [True], [1000.0], []

    def end(item_uuid: str, **kwargs: object) -> bool:
        calls.append("end")
        if full[0]:
            raise sqlite3.OperationalError(error)
        return real_end(item_uuid, **kwargs)

    def release(reservation_id: int) -> bool:
        calls.append("release")
        return real_release(reservation_id)

    monkeypatch.setattr(db, "end_upload_receipt", end)
    monkeypatch.setattr(db, "release_storage", release)
    waiting = (
        WaitingWork(clock=lambda: clock[0])
        if reader is None
        else WaitingWork(clock=lambda: clock[0], reader=reader)
    )
    monkeypatch.setattr(runtime(client), "waiting_work", waiting, raising=False)
    return full, clock, waiting, calls


def _next_look(clock: list[float], waiting: WaitingWork) -> None:
    from app.services.waiting_work import LOOK_INTERVAL_S

    clock[0] += LOOK_INTERVAL_S
    waiting.pass_due(clock[0])


def _operator_warnings(caplog: pytest.LogCaptureFixture) -> list[str]:
    return [
        r.getMessage()
        for r in caplog.records
        if r.name == "uvicorn.error" and r.levelname == "WARNING"
    ]


def test_full_database_at_receipt_end_defers_only_the_fenced_end_write(
    client: AppClient, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    from app.services import upload_receipt

    _batch, [it] = allocate(client, DATA)
    slots = spy_slots(client)
    full, clock, waiting, calls = _closing_write_refused(client, monkeypatch)
    owner = client.app.state.admin_user_id

    with caplog.at_level("WARNING", logger="uvicorn.error"):
        sent = put(client, it, [DATA[:-1]], content_length=len(DATA))

        # The request answers at once and its transfer slot goes back; the row
        # still reads as receiving and keeps its reservation.
        assert_error(sent, 422, "upload_incomplete", True)
        assert slots.calls == [[True]]
        assert calls == ["end"]
        assert item(client, it)["state"] == "receiving"
        assert [r[:4] for r in reservations(client)] == [(owner, "upload_receive", it, len(DATA))]
        assert files_under_uploads(client) == []

        files = _Untouchable()
        monkeypatch.setattr(runtime(client), "files", files)
        # Still full: the same write is refused again; nothing is released before it lands.
        _next_look(clock, waiting)
        assert calls == ["end", "end"]
        assert item(client, it)["state"] == "receiving"
        assert [r[:4] for r in reservations(client)] == [(owner, "upload_receive", it, len(DATA))]

        full[0] = False
        _next_look(clock, waiting)

    # The hand-back's one step: the fenced end write, then the release that
    # follows it; no file call.
    assert calls == ["end", "end", "end", "release"]
    assert files.touched == []
    assert item_error(client, it) == ("allocated", "upload_incomplete", 1)
    assert reservations(client) == []
    assert _operator_warnings(caplog) == [upload_receipt.END_REFUSED_LINE]
    # The wait has ended: a later look writes nothing.
    _next_look(clock, waiting)
    assert calls == ["end", "end", "end", "release"]

    # The app's next ask sends the file again, and it is taken.
    monkeypatch.setattr(runtime(client), "files", ReceiptFiles())
    resent = put(client, it, [DATA])
    assert resent.status == 200, resent.body
    assert item(client, it)["state"] == "validating"


def test_a_late_closing_write_never_lands_on_an_item_cancelled_meanwhile(
    client: AppClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    _batch, [it] = allocate(client, DATA)
    full, clock, waiting, calls = _closing_write_refused(client, monkeypatch)
    put(client, it, [DATA[:-1]], content_length=len(DATA))
    deleted = client.delete(f"/tracks/uploads/items/{it}")
    assert (deleted.status_code, deleted.json()["state"]) == (200, "cancelled")
    before = (item_error(client, it), item(client, it)["cancel_requested"], reservations(client))

    full[0] = False
    _next_look(clock, waiting)

    # The fenced write found another claim: no end over it; the reservation
    # this attempt held is released after it, as the request's own end does.
    assert calls == ["end", "end", "release"]
    assert (item_error(client, it), item(client, it)["cancel_requested"]) == before[:2]
    assert before[0][0] == "cancelled"
    assert len(before[2]) == 1
    assert reservations(client) == []
    # The row still named this attempt's part: its lease and part path are cleared.
    assert (item(client, it)["lease_boot_id"], item(client, it)["part_path"]) == (None, None)
    # The wait has ended.
    _next_look(clock, waiting)
    assert calls == ["end", "end", "release"]


def test_a_late_closing_write_leaves_a_later_claim_of_the_item_alone(
    client: AppClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    _batch, [it] = allocate(client, DATA)
    full, clock, waiting, calls = _closing_write_refused(client, monkeypatch)
    put(client, it, [DATA[:-1]], content_length=len(DATA))
    # A later receive of this server holds the item now, with a part and a reservation of its own.
    _force_state(client, it, "receiving", part_path="later.part")
    later_id = runtime(client).ledger.reserve(
        owner_id=client.app.state.admin_user_id,
        purpose="upload_receive",
        nbytes=len(DATA),
        subject_ref=it,
    )
    before = item(client, it)
    [_first, later] = reservations(client)
    full[0] = False
    _next_look(clock, waiting)

    # Neither the end nor its fallback touches the later claim; this attempt's
    # own reservation is released, the later one's is not.
    assert calls == ["end", "end", "release"]
    assert item(client, it) == before
    assert reservations(client) == [later]
    assert sql_rows(client, "SELECT id FROM storage_reservations") == [(later_id,)]


BUSY_DB = "database is locked"


def test_a_release_refused_after_the_late_closing_write_landed_is_retried_without_ending_again(
    client: AppClient, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    from app.services import upload_receipt

    _batch, [it] = allocate(client, DATA)
    full, clock, waiting, calls = _closing_write_refused(client, monkeypatch)
    db = client.app.state.database
    spied, refuse = db.release_storage, [True]

    def release(reservation_id: int) -> bool:
        if refuse[0]:
            refuse[0] = False
            calls.append("release")
            raise sqlite3.OperationalError(FULL_DB)
        return spied(reservation_id)

    monkeypatch.setattr(db, "release_storage", release)
    with caplog.at_level("WARNING", logger="uvicorn.error"):
        put(client, it, [DATA[:-1]], content_length=len(DATA))
        full[0] = False
        _next_look(clock, waiting)
        # The end landed; the release that follows it was refused.
        assert calls == ["end", "end", "release"]
        assert item_error(client, it) == ("allocated", "upload_incomplete", 1)
        assert len(reservations(client)) == 1
        _next_look(clock, waiting)

    # Only the release is tried again; the end is not written a second time.
    assert calls == ["end", "end", "release", "release"]
    assert reservations(client) == []
    assert _operator_warnings(caplog) == [
        upload_receipt.END_REFUSED_LINE,
        upload_receipt.RELEASE_REFUSED_LINE,
    ]
    _next_look(clock, waiting)
    assert calls == ["end", "end", "release", "release"]


@pytest.mark.parametrize(
    "error, line", [(FULL_DB, "END_REFUSED_LINE"), (BUSY_DB, "END_BUSY_LINE")], ids=["full", "busy"]
)
def test_a_closing_write_refused_full_or_busy_is_done_later_with_its_own_line(
    client: AppClient,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    error: str,
    line: str,
) -> None:
    from app.services import upload_receipt

    asked = []
    _batch, [it] = allocate(client, DATA)
    full, clock, waiting, calls = _closing_write_refused(
        client, monkeypatch, error=error, reader=asked.append
    )
    with caplog.at_level("WARNING", logger="uvicorn.error"):
        sent = put(client, it, [DATA[:-1]], content_length=len(DATA))
        assert_error(sent, 422, "upload_incomplete", True)
        tries = len(calls)
        assert item(client, it)["state"] == "receiving"
        full[0] = False
        _next_look(clock, waiting)

    assert calls == ["end"] * tries + ["end", "release"]
    assert item_error(client, it) == ("allocated", "upload_incomplete", 1)
    assert reservations(client) == []
    assert _operator_warnings(caplog) == [getattr(upload_receipt, line)]
    # A bookkeeping write the database refused: no room question, full or busy.
    assert asked == []
    if error == BUSY_DB:
        assert tries == upload_receipt.COMPLETE_RECEIPT_TRIES


def test_a_closing_write_refused_for_another_database_error_is_done_later(
    client: AppClient, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    from app.services import upload_receipt

    _batch, [it] = allocate(client, DATA)
    full, clock, waiting, calls = _closing_write_refused(
        client, monkeypatch, error="disk I/O error"
    )
    with caplog.at_level("WARNING", logger="uvicorn.error"):
        sent = put(client, it, [DATA[:-1]], content_length=len(DATA))
        assert_error(sent, 422, "upload_incomplete", True)
        full[0] = False
        _next_look(clock, waiting)

    # It waits as any refused closing write does, with its own line.
    assert calls == ["end", "end", "release"]
    assert item(client, it)["state"] == "allocated"
    assert _operator_warnings(caplog) == [upload_receipt.END_ERROR_LINE]


def test_a_late_closing_write_handed_back_after_the_stop_writes_nothing(
    client: AppClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    _batch, [it] = allocate(client, DATA)
    full, _clock, waiting, calls = _closing_write_refused(client, monkeypatch)
    handed = []
    real_wait = waiting.wait
    monkeypatch.setattr(
        waiting, "wait", lambda *a, **kw: (handed.append(a[3]), real_wait(*a, **kw))
    )
    put(client, it, [DATA[:-1]], content_length=len(DATA))
    before = (item(client, it), reservations(client))
    waiting.close()
    full[0] = False

    [hand_back] = handed
    hand_back()

    assert calls == ["end"]
    assert (item(client, it), reservations(client)) == before


def test_a_late_closing_write_carries_the_time_it_is_made(
    client: AppClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    _batch, [it] = allocate(client, DATA)
    full, clock, waiting, _calls = _closing_write_refused(client, monkeypatch)
    mono = [500.0]
    monkeypatch.setattr(runtime(client), "monotonic", lambda: mono[0])
    put(client, it, [DATA[:-1]], content_length=len(DATA))
    mono[0] += 3600
    full[0] = False
    _next_look(clock, waiting)

    assert item(client, it)["state"] == "allocated"
    [(updated_at,)] = sql_rows(
        client, "SELECT updated_at FROM upload_items WHERE item_uuid = ?", (it,)
    )
    assert updated_at == NOW + 3600


def test_two_refused_closing_writes_of_one_item_each_release_their_own_hold(
    client: AppClient, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    from app.services import upload_receipt

    _batch, [it] = allocate(client, DATA)
    full, clock, waiting, calls = _closing_write_refused(client, monkeypatch)
    with caplog.at_level("WARNING", logger="uvicorn.error"):
        put(client, it, [DATA[:-1]], content_length=len(DATA))
        # The person cancels the stuck item and sends it again; that closing write is refused too.
        assert client.delete(f"/tracks/uploads/items/{it}").json()["state"] == "cancelled"
        _force_state(
            client, it, "allocated", lease_boot_id=None, part_path=None, cancel_requested=0
        )
        put(client, it, [DATA[:-1]], content_length=len(DATA))
        assert item(client, it)["state"] == "receiving"
        assert len(reservations(client)) == 2
        full[0] = False
        _next_look(clock, waiting)

    # Both attempts were done later: each released its own reservation.
    assert calls.count("release") == 2
    assert reservations(client) == []
    assert item_error(client, it) == ("allocated", "upload_incomplete", 1)
    # One line for the item and its reason.
    assert _operator_warnings(caplog) == [upload_receipt.END_REFUSED_LINE]


def test_a_late_closing_write_refused_for_a_new_reason_writes_one_new_line(
    client: AppClient, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    from app.services import upload_receipt

    _batch, [it] = allocate(client, DATA)
    full, clock, waiting, _calls = _closing_write_refused(client, monkeypatch)
    db = client.app.state.database
    refusing = db.end_upload_receipt
    reason: list[str | None] = [FULL_DB]

    def end(item_uuid: str, **kwargs: object) -> bool:
        full[0] = reason[0] is not None
        try:
            return refusing(item_uuid, **kwargs)
        except sqlite3.OperationalError:
            raise sqlite3.OperationalError(reason[0]) from None

    monkeypatch.setattr(db, "end_upload_receipt", end)
    with caplog.at_level("WARNING", logger="uvicorn.error"):
        put(client, it, [DATA[:-1]], content_length=len(DATA))
        for again in (BUSY_DB, BUSY_DB, FULL_DB, None):
            reason[0] = again
            _next_look(clock, waiting)

    assert item_error(client, it) == ("allocated", "upload_incomplete", 1)
    assert reservations(client) == []
    # Full, then busy: one line each; a repeat of either writes nothing.
    assert _operator_warnings(caplog) == [
        upload_receipt.END_REFUSED_LINE,
        upload_receipt.END_BUSY_LINE,
    ]


def test_a_release_refused_after_the_closing_write_landed_is_done_later(
    client: AppClient, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    from app.services import upload_receipt

    _batch, [it] = allocate(client, DATA)
    full, clock, waiting, calls = _closing_write_refused(client, monkeypatch)
    full[0] = False
    db = client.app.state.database
    spied, refuse = db.release_storage, [True]

    def release(reservation_id: int) -> bool:
        if refuse[0]:
            calls.append("release")
            raise sqlite3.OperationalError(FULL_DB)
        return spied(reservation_id)

    monkeypatch.setattr(db, "release_storage", release)
    with caplog.at_level("WARNING", logger="uvicorn.error"):
        put(client, it, [DATA[:-1]], content_length=len(DATA))
        # The request's own end landed; its release was refused and stays counted.
        assert calls == ["end", "release"]
        assert item_error(client, it) == ("allocated", "upload_incomplete", 1)
        assert len(reservations(client)) == 1
        _next_look(clock, waiting)  # still refused: it waits again
        refuse[0] = False
        _next_look(clock, waiting)

    # Only the release is done later; the end is not written again.
    assert calls == ["end", "release", "release", "release"]
    assert reservations(client) == []
    assert _operator_warnings(caplog) == [upload_receipt.RELEASE_REFUSED_LINE]
    _next_look(clock, waiting)
    assert calls == ["end", "release", "release", "release"]


def _releases_refused(
    client: AppClient, monkeypatch: pytest.MonkeyPatch, calls: list[str], error: str
) -> tuple[list[bool], list[int]]:
    """The database's ``release_storage`` raises SQLite's ``error`` while
    ``refuse[0]``; returns (refuse, released): the ids each call was given."""
    db = client.app.state.database
    real, refuse, released = db.release_storage, [True], []

    def release(reservation_id: int) -> bool:
        released.append(reservation_id)
        if refuse[0]:
            calls.append("release")
            raise sqlite3.OperationalError(error)
        return real(reservation_id)

    monkeypatch.setattr(db, "release_storage", release)
    return refuse, released


@pytest.mark.parametrize(
    "end_error, lines",
    [
        (FULL_DB, ["END_REFUSED_LINE", "RELEASE_BUSY_LINE"]),
        (BUSY_DB, ["END_BUSY_LINE", "RELEASE_BUSY_LINE"]),
    ],
    ids=["end-full", "end-busy"],
)
def test_a_release_refused_busy_after_the_late_closing_write_landed_writes_the_release_line(
    client: AppClient,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    end_error: str,
    lines: list[str],
) -> None:
    from app.services import upload_receipt

    _batch, [it] = allocate(client, DATA)
    full, clock, waiting, calls = _closing_write_refused(client, monkeypatch, error=end_error)
    refuse, _released = _releases_refused(client, monkeypatch, calls, BUSY_DB)
    with caplog.at_level("WARNING", logger="uvicorn.error"):
        put(client, it, [DATA[:-1]], content_length=len(DATA))
        ends = calls.count("end")
        full[0] = False
        _next_look(clock, waiting)
        # The end landed; the release that follows it was refused, and says so.
        assert item_error(client, it) == ("allocated", "upload_incomplete", 1)
        assert calls.count("end") == ends + 1
        _next_look(clock, waiting)  # refused again for the same reason: no new line
        refuse[0] = False
        _next_look(clock, waiting)

    assert calls.count("end") == ends + 1
    assert reservations(client) == []
    assert _operator_warnings(caplog) == [getattr(upload_receipt, line) for line in lines]


def test_overlapping_attempts_of_one_item_write_each_reason_once_until_the_last_ends(
    client: AppClient, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    from app.services import upload_receipt

    _batch, [it] = allocate(client, DATA)
    full, clock, waiting, _calls = _closing_write_refused(client, monkeypatch)
    full[0] = False
    db = client.app.state.database
    landing = db.end_upload_receipt  # the helper's spy, which now lets the write land
    # The error each attempt's end write meets, by its part path (None: it lands).
    refusal, first = {}, [FULL_DB]

    def end(item_uuid: str, **kwargs: object) -> bool:
        reason = refusal.setdefault(kwargs["part_path"], first[0])
        if reason is not None:
            raise sqlite3.OperationalError(reason)
        return landing(item_uuid, **kwargs)

    monkeypatch.setattr(db, "end_upload_receipt", end)
    with caplog.at_level("WARNING", logger="uvicorn.error"):
        put(client, it, [DATA[:-1]], content_length=len(DATA))
        [one] = refusal
        # The person cancels the stuck item and sends it again; that end is refused busy.
        assert client.delete(f"/tracks/uploads/items/{it}").json()["state"] == "cancelled"
        _force_state(
            client, it, "allocated", lease_boot_id=None, part_path=None, cancel_requested=0
        )
        first[0] = BUSY_DB
        put(client, it, [DATA[:-1]], content_length=len(DATA))
        [two] = [part for part in refusal if part != one]
        refusal[one] = None
        _next_look(clock, waiting)  # the first attempt ends; the second is still busy
        refusal[two] = FULL_DB
        _next_look(clock, waiting)  # the first attempt's reason again, while the item still waits
        refusal[two] = None
        _next_look(clock, waiting)

    assert reservations(client) == []
    assert _operator_warnings(caplog) == [
        upload_receipt.END_REFUSED_LINE,
        upload_receipt.END_BUSY_LINE,
    ]
    assert runtime(client).late_lines == {}
    # After the stop nothing is recorded for a refused closing write.
    waiting.close()
    first[0] = FULL_DB
    put(client, it, [DATA[:-1]], content_length=len(DATA))
    assert runtime(client).late_lines == {}


@pytest.mark.parametrize("claim", ["busy", "lost"])
def test_a_hold_whose_claim_was_refused_and_whose_release_was_refused_is_released_later(
    client: AppClient, monkeypatch: pytest.MonkeyPatch, claim: Literal["busy", "lost"]
) -> None:
    _batch, [it] = allocate(client, DATA)
    _full, clock, waiting, calls = _closing_write_refused(client, monkeypatch)
    db = client.app.state.database
    refuse, released = _releases_refused(client, monkeypatch, calls, FULL_DB)

    def begin(item_uuid: str, **kwargs: object) -> bool:
        if claim == "busy":
            raise sqlite3.OperationalError(BUSY_DB)
        _force_state(client, item_uuid, "receiving", lease_boot_id="another-transfer")
        return False

    monkeypatch.setattr(db, "begin_upload_receipt", begin)
    sent = put(client, it, [DATA])

    if claim == "busy":
        assert sent.status == 503
        assert sent.json() == {"detail": database_busy_error().detail}
    else:
        assert_error(sent, 409, "upload_transfer_in_progress", True)
    owner = client.app.state.admin_user_id
    assert [r[:4] for r in reservations(client)] == [(owner, "upload_receive", it, len(DATA))]
    [(held,)] = sql_rows(client, "SELECT id FROM storage_reservations")
    assert released == [held]
    refuse[0] = False
    _next_look(clock, waiting)

    assert released == [held, held]
    assert reservations(client) == []
    assert "end" not in calls
