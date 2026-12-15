"""Who refreshes an upload source: the retry, content and commit routes, and
each checker after its finish or fail. Nothing outside the checker's own class
calls a checker's ``wake()``."""

import ast
import hashlib
import threading
import uuid
from collections.abc import AsyncIterator, Awaitable, Callable, Iterator
from pathlib import Path
from typing import NotRequired, TypedDict, Unpack

import pytest
from httpx import Response
from starlette.datastructures import State

from app.library import Library
from app.models.api_return_models import UploadLimitsInfo
from app.routers.uploads import refresh_upload_sources
from app.services.upload_errors import probe_timeout
from app.services.upload_receipt import ReceiptRuntime
from app.services.upload_validation import ValidationFailed
from app.services.work_pool import Slot, SourceLevel, WorkLevel, WorkPool
from tests.conftest import AppClient
from tests.database_fixtures import OwnedTestDatabase
from tests.upload_stream import put
from tests.upload_test_fixtures import Wakes
from tests.upload_validation_fixtures import (
    CheckPool,
    FakeProbe,
    item_row,
    make_worker,
    stage_item,
)

WAIT_S = 30
APP_DIR = Path(__file__).resolve().parent.parent / "app"
DATA = b"0123456789abcdef"


class Source:
    """A source that only records its refreshes."""

    def __init__(self) -> None:
        self.refreshes = 0

    def refresh(self) -> None:
        self.refreshes += 1


@pytest.fixture
def root(request: pytest.FixtureRequest) -> Path:
    """The staging root: the app's own when the test uses the app, else a fresh one."""
    if "client" in request.fixturenames:
        path = request.getfixturevalue("client").app.state.upload_receipt.uploads_root
    else:
        path = request.getfixturevalue("tmp_path") / "music" / ".uploads"
    path.mkdir(parents=True, exist_ok=True)
    return path


@pytest.fixture
def sources(client: AppClient) -> Iterator[dict[str, Source]]:
    state = client.app.state
    state.upload_sources = {"upload_check": Source(), "upload_import": Source()}
    state.upload_validation_worker = [Wakes()]
    state.upload_commit_worker = [Wakes()]
    yield state.upload_sources
    state.upload_validation_worker = None
    state.upload_commit_worker = None


# ── the helper ───────────────────────────────────────────────────────────


def test_the_helper_refreshes_every_registered_source_when_no_name_is_given() -> None:
    state = State({"upload_sources": {"upload_check": Source(), "upload_import": Source()}})

    refresh_upload_sources(state)

    assert [s.refreshes for s in state.upload_sources.values()] == [1, 1]


def test_the_helper_refreshes_the_named_sources_and_skips_a_name_that_is_not_registered() -> None:
    state = State({"upload_sources": {"upload_check": Source(), "upload_import": Source()}})

    refresh_upload_sources(state, "upload_check", "upload_missing")

    assert [s.refreshes for s in state.upload_sources.values()] == [1, 0]


# ── the routes ───────────────────────────────────────────────────────────


def test_the_retry_route_refreshes_the_check_source(
    client: AppClient, sources: dict[str, Source], root: Path
) -> None:
    owner = client.app.state.admin_user_id
    staged = stage_item(client.app.state.database, root, owner_id=owner)
    worker = make_worker(
        client.app.state.database, root, probe=FakeProbe(ValidationFailed(probe_timeout()))
    )
    assert worker.process_one() == "failed"

    response = client.post(
        f"/tracks/uploads/items/{staged['item_uuid']}/retry", json={"expected_review_version": 0}
    )

    assert response.status_code == 200, response.text
    assert response.json()["state"] == "validating"
    assert (sources["upload_check"].refreshes, sources["upload_import"].refreshes) == (1, 0)
    assert client.app.state.upload_validation_worker[0].count == 0


def test_the_content_route_refreshes_the_check_source_off_the_event_loop(
    client: AppClient, sources: dict[str, Source], monkeypatch: pytest.MonkeyPatch
) -> None:
    from app.routers import uploads as uploads_router

    loop_threads, refreshed_on = [], []
    real_receive: Callable[..., Awaitable[dict]] = uploads_router.receive_content

    async def receive_content(*args: *_ReceiveArgs, **kwargs: Unpack[_ReceiveOptions]) -> dict:
        loop_threads.append(threading.get_ident())  # the route's own event loop
        return await real_receive(*args, **kwargs)

    monkeypatch.setattr(uploads_router, "receive_content", receive_content)
    check = sources["upload_check"]
    real_refresh = check.refresh

    def refresh() -> None:
        refreshed_on.append(threading.get_ident())
        real_refresh()

    check.refresh = refresh
    item = str(uuid.uuid4())
    body = {
        "batch_uuid": str(uuid.uuid4()),
        "items": [
            {
                "item_uuid": item,
                "filename": "a.flac",
                "byte_length": len(DATA),
                "sha256": hashlib.sha256(DATA).hexdigest(),
            }
        ],
    }
    assert client.post("/tracks/uploads", json=body).status_code == 201

    sent = put(client, item, [DATA])

    assert (sent.status, sent.json()["state"]) == (200, "validating")
    assert len(loop_threads) == 1 and len(refreshed_on) == 1
    assert refreshed_on[0] != loop_threads[0]
    assert (sources["upload_check"].refreshes, sources["upload_import"].refreshes) == (1, 0)
    assert client.app.state.upload_validation_worker[0].count == 0


def _commit_a_ready_item(client: AppClient, root: Path) -> Response:
    state = client.app.state
    staged = stage_item(state.database, root, owner_id=state.admin_user_id)
    assert make_worker(state.database, root, probe=FakeProbe()).process_one() == "review_ready"
    return client.post(
        f"/tracks/uploads/items/{staged['item_uuid']}/commit",
        json={
            "operation_uuid": str(uuid.uuid4()),
            "base_review_version": 0,
            "edits": {},
            "write_tags": False,
            "acknowledged_duplicates": {"library_tracks": [], "staged_items": []},
        },
    )


def test_the_commit_route_wakes_no_importer_while_the_import_source_is_not_registered(
    client: AppClient, sources: dict[str, Source], root: Path
) -> None:
    del sources["upload_import"]

    response = _commit_a_ready_item(client, root)

    assert response.status_code == 202, response.text
    assert client.app.state.upload_commit_worker[0].count == 0
    assert sources["upload_check"].refreshes == 0


def test_the_commit_route_refreshes_the_import_source_once_it_is_registered(
    client: AppClient, sources: dict[str, Source], root: Path
) -> None:
    response = _commit_a_ready_item(client, root)

    assert response.status_code == 202, response.text
    assert sources["upload_import"].refreshes == 1
    assert sources["upload_check"].refreshes == 0
    assert client.app.state.upload_commit_worker[0].count == 0


# ── the checkers ─────────────────────────────────────────────────────────


_ReceiveArgs = tuple[ReceiptRuntime, Library, UploadLimitsInfo, str, AsyncIterator[bytes]]


class _ReceiveOptions(TypedDict):
    declared_length: NotRequired[str | None]
    session_hash: str
    now: int


class _LevelOptions(TypedDict):
    pool: WorkPool
    wake: Callable[[], object]


class WorkerRefreshes(SourceLevel):
    """A source level that counts the refreshes made by the thread named ``worker_name``."""

    def __init__(
        self, *args: *tuple[str, Callable[[], WorkLevel | None]], **kwargs: Unpack[_LevelOptions]
    ) -> None:
        super().__init__(*args, **kwargs)
        self.worker_name: str | None = None
        self.by_worker = 0

    def refresh(self) -> None:
        if threading.current_thread().name == self.worker_name:
            self.by_worker += 1
        super().refresh()


@pytest.mark.parametrize(
    "probe_result, final_state",
    [
        (None, "review_ready"),
        (ValidationFailed(probe_timeout()), "failed"),
    ],
)
def test_a_checker_refreshes_its_source_after_its_finish_and_after_its_fail(
    db: OwnedTestDatabase, root: Path, probe_result: ValidationFailed | None, final_state: str
) -> None:
    """The base refreshes after a claim that found nothing, which is later than
    what is pinned here: the refresh the checker makes itself, before the
    worker asks the pool for its next slot."""
    setup = CheckPool(db)
    level = WorkerRefreshes(
        "upload_check",
        setup.database_level,
        pool=setup.pool,
        wake=lambda: [w.wake() for w in setup.workers],
    )
    setup.pool.register_source_level(level)
    setup.sources["upload_check"] = level
    try:
        staged = stage_item(db, root)
        worker = setup.worker(db, root, probe=FakeProbe(probe_result), idle_poll_s=60)
        level.refresh()
        level.worker_name = worker.thread_name
        seen_at_acquire: list[int] = []
        second_ask = threading.Event()
        real_acquire: Callable[..., Slot | None] = setup.pool.acquire

        def acquire(*args: object, **kwargs: object) -> Slot | None:
            if threading.current_thread().name == worker.thread_name:
                seen_at_acquire.append(level.by_worker)
                if len(seen_at_acquire) == 2:
                    second_ask.set()
            return real_acquire(*args, **kwargs)

        setup.pool.acquire = acquire
        worker.start()

        assert second_ask.wait(WAIT_S)
        assert item_row(db, staged)["state"] == final_state
        assert seen_at_acquire[:2] == [0, 1]  # one refresh, the checker's own, before it asks again
    finally:
        setup.close()


# ── the one place a checker is woken ─────────────────────────────────────


def _checker_names(tree: ast.AST) -> set[str]:
    """The names a file binds to something taken from ``upload_validation_worker``."""
    names = set()
    for node in ast.walk(tree):
        if isinstance(node, (ast.For, ast.comprehension)):
            targets, source = [node.target], node.iter
        elif isinstance(node, ast.Assign):
            targets, source = node.targets, node.value
        elif isinstance(node, (ast.AnnAssign, ast.NamedExpr)) and node.value is not None:
            targets, source = [node.target], node.value
        else:
            continue
        if "upload_validation_worker" in ast.unparse(source):
            names.update(n.id for t in targets for n in ast.walk(t) if isinstance(n, ast.Name))
    return names


def _checker_wakes(source: str) -> int:
    """How many ``.wake()`` calls of ``source`` are made on a checker: on an
    expression that names ``upload_validation_worker`` or on a name taken from it."""
    if "upload_validation_worker" not in source or "wake" not in source:
        return 0
    tree = ast.parse(source)
    names = _checker_names(tree)
    count = 0
    for call in ast.walk(tree):
        if not (
            isinstance(call, ast.Call)
            and isinstance(call.func, ast.Attribute)
            and call.func.attr == "wake"
            and not call.args
        ):
            continue
        receiver = call.func.value
        base = receiver
        while isinstance(base, (ast.Attribute, ast.Subscript)):
            base = base.value
        if "upload_validation_worker" in ast.unparse(receiver) or (
            isinstance(base, ast.Name) and base.id in names
        ):
            count += 1
    return count


@pytest.mark.parametrize(
    "source, count",
    [
        ("state.upload_validation_worker[0].wake()", 1),
        ("w = state.upload_validation_worker[0]\nw.wake()", 1),
        ("workers = state.upload_validation_worker\nworkers[0].wake()", 1),
        ("for w in state.upload_validation_worker:\n    w.wake()", 1),
        ("[w.wake() for w in (state.upload_validation_worker or ())]", 1),
        ("for w in state.upload_commit_worker:\n    w.wake()", 0),
        ("self.wake()", 0),
    ],
)
def test_the_scan_for_a_checkers_direct_wake_finds_each_form(source: str, count: int) -> None:
    assert _checker_wakes(source) == count


def test_nothing_outside_a_checkers_source_calls_a_checkers_wake() -> None:
    callers = {
        path.relative_to(APP_DIR).as_posix(): count
        for path in sorted(APP_DIR.rglob("*.py"))
        if (count := _checker_wakes(path.read_text()))
    }

    assert callers == {"main.py": 1}


# ── after an automatic commit ────────────────────────────────────────────

from tests.identity_worker_fixtures import add_track, sql  # noqa: E402
from tests.upload_validation_fixtures import detected, exact_for, new_uuid  # noqa: E402


def _same_audio_in_the_library(db: OwnedTestDatabase) -> None:
    track = add_track(
        db,
        f"/m/{new_uuid()}.flac",
        identity={
            "exact_state": "current",
            "exact_kind": "pcm_sha256",
            "exact_digest": exact_for(b"fast").digest,
            "sample_rate_hz": 44100,
            "channels": 2,
            "bits_per_sample": 16,
            "fp_state": "unavailable",
            "match_state": "current",
        },
    )
    sql(
        db,
        "UPDATE trackmetadata SET title = ?, artist = ?, album = ? WHERE uuid_id = ?",
        ("Airbag", "Radiohead", "OK Computer", track),
    )


@pytest.mark.parametrize(
    "probe, library_copy, outcome, refreshes",
    [
        (None, False, "committing", 1),
        (None, True, "duplicate", 0),
        (FakeProbe(detected(title=None)), False, "review_ready", 0),
    ],
)
def test_a_checker_refreshes_the_import_source_after_an_automatic_commit_only(
    db: OwnedTestDatabase,
    root: Path,
    probe: FakeProbe | None,
    library_copy: bool,
    outcome: str,
    refreshes: int,
) -> None:
    if library_copy:
        _same_audio_in_the_library(db)
    staged = stage_item(db, root, content=b"fast")
    sql(
        db,
        "UPDATE upload_batches SET auto_import = 1 WHERE owner_id = ? AND batch_uuid = ?",
        (staged["owner_id"], staged["batch_uuid"]),
    )
    sql(
        db,
        "UPDATE upload_items SET auto_import = 1 WHERE owner_id = ? AND item_uuid = ?",
        (staged["owner_id"], staged["item_uuid"]),
    )
    sources = {"upload_check": Source(), "upload_import": Source()}

    assert make_worker(db, root, probe=probe, sources=sources).process_one() == outcome

    assert item_row(db, staged)["state"] == outcome
    assert sources["upload_import"].refreshes == refreshes


def test_a_checker_without_an_import_source_still_commits(
    db: OwnedTestDatabase, root: Path
) -> None:
    staged = stage_item(db, root, content=b"fast")
    sql(
        db,
        "UPDATE upload_batches SET auto_import = 1 WHERE owner_id = ? AND batch_uuid = ?",
        (staged["owner_id"], staged["batch_uuid"]),
    )
    sql(
        db,
        "UPDATE upload_items SET auto_import = 1 WHERE owner_id = ? AND item_uuid = ?",
        (staged["owner_id"], staged["item_uuid"]),
    )

    assert make_worker(db, root, sources={"upload_check": Source()}).process_one() == "committing"
