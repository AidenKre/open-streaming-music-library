"""The conversion queue's claim: the oldest queued job of the least recently
served user, marked ``running`` in the transaction that selects it, never a job
of a user being deleted. Rows are generated with plain SQL on a database the
product's own initialisation made."""

import sqlite3
import threading
from collections.abc import Callable, Iterator
from contextlib import contextmanager
from pathlib import Path
from typing import NoReturn, TypedDict, Unpack

import pytest

from app.database import core
from app.database.database import Database, DatabaseContext
from app.database.track_writes import AudioColumns
from app.models.track import Track
from app.services.audio_identity import KIND_PCM, AudioIdentity, ExactAudioHash, ExactUnavailable
from app.services.conversion import (
    AUDIO_CHECK_STOPPED_ERROR,
    ConversionFailed,
    ConversionOrchestrator,
    reconcile_conversion_jobs,
)
from app.services.identity_reasons import REASON_KILLED
from app.services.metadata import TagWriteError, write_metadata_tags
from app.services.transcoder import TranscodeResult, transcode
from app.services.work_pool import UserTurns
from tests.conversion_fixtures import (
    _add_track,
    _FakeCoordinator,
    _lib,
    _make_orchestrator,
    _root,
    _run_submitted,
    _staging_files,
)
from tests.database_fixtures import OwnedTestDatabase, plain_database
from tests.identity_conversion_fixtures import _settled
from tests.identity_rows import DIGEST
from tests.owned_database import add_test_user
from tests.rows import must
from tests.sqlite_helpers import sql_dicts, sql_exec, trace_connections
from tests.tool_call_capture import bound_to
from tests.tool_stand_ins import copying_tags, copying_transcode

INIT_SQL = Path(__file__).parent.parent / "app" / "database" / "init.sql"
NOW = 1_800_000_000


def make(tmp_path: Path, name: str = "db", cls: type[Database] = Database) -> Database:
    database = cls(
        DatabaseContext(database_path=tmp_path / f"{name}.sqlite", init_sql_path=INIT_SQL)
    )
    assert database.initialize()
    return database


@pytest.fixture
def db(tmp_path: Path) -> Database:
    return plain_database(tmp_path)


run = sql_dicts


def user(db: Database, name: str, *, deleting: bool = False) -> int:
    owner = add_test_user(db, name)
    if deleting:
        sql_exec(db, "UPDATE users SET deleting_at = ? WHERE id = ?", (NOW, owner))
    return owner


_n = iter(range(1, 10_000_000))


def job(db: Database, owner: int, *, status: str = "queued") -> int:
    uuid = f"track-{next(_n):07d}"
    run(
        db,
        "INSERT INTO conversion_jobs (uuid_id, target_codec, target_container, status, owner_id)"
        " VALUES (?, 'aac', 'm4a', ?, ?)",
        (uuid, status, owner),
    )
    return run(db, "SELECT id FROM conversion_jobs WHERE uuid_id = ?", (uuid,))[0]["id"]


def jobs(db: Database, owner: int, count: int) -> None:
    conn = sqlite3.connect(db.context.database_path)
    try:
        with conn:
            conn.executemany(
                "INSERT INTO conversion_jobs (uuid_id, target_codec, "
                "target_container, status, owner_id) VALUES (?, 'aac', 'm4a', 'queued', ?)",
                ((f"track-{next(_n):07d}", owner) for _ in range(count)),
            )
    finally:
        conn.close()


def status(db: Database, job_id: int) -> str:
    return run(db, "SELECT status FROM conversion_jobs WHERE id = ?", (job_id,))[0]["status"]


def claim(db: Database, turns: UserTurns) -> dict | None:
    return db.claim_next_conversion(order=turns.order, served=turns.served, now=NOW)


def test_users_take_turns_and_each_gets_their_oldest_job_first(db: Database) -> None:
    ann, bob = user(db, "ann"), user(db, "bob")
    a1, a2, a3 = job(db, ann), job(db, ann), job(db, ann)
    b1, b2 = job(db, bob), job(db, bob)
    turns = UserTurns()

    claimed = []
    while (got := claim(db, turns)) is not None:
        claimed.append(got["id"])

    assert claimed == [a1, b1, a2, b2, a3]


def test_the_claimed_row_has_the_shape_of_a_conversion_job_and_is_running(db: Database) -> None:
    ann = user(db, "ann")
    a1 = job(db, ann)

    got = must(claim(db, UserTurns()))

    assert got == db.get_conversion_job(a1, owner_id=ann)
    assert got["status"] == "running"
    assert got["updated_at"] == NOW
    assert status(db, a1) == "running"


def test_a_job_of_a_user_being_deleted_is_not_claimed(db: Database) -> None:
    gone = user(db, "gone", deleting=True)
    ann = user(db, "ann")
    g1 = job(db, gone)
    a1 = job(db, ann)
    turns = UserTurns()

    assert must(claim(db, turns))["id"] == a1
    assert claim(db, turns) is None
    assert status(db, g1) == "queued"


def test_a_cancelled_job_is_not_claimed(db: Database) -> None:
    ann = user(db, "ann")
    cancelled = job(db, ann, status="cancelled")

    assert claim(db, UserTurns()) is None
    assert status(db, cancelled) == "cancelled"

    later = job(db, ann)
    assert must(claim(db, UserTurns()))["id"] == later


def test_nothing_queued_claims_nothing_and_serves_nobody(db: Database) -> None:
    user(db, "ann")
    served = []

    assert db.claim_next_conversion(order=sorted, served=served.append, now=NOW) is None
    assert served == []


def test_served_is_called_before_the_commit_and_its_failure_leaves_the_job_queued(
    db: Database,
) -> None:
    ann = user(db, "ann")
    a1 = job(db, ann)
    seen = []

    def served(owner: int) -> None:
        # Inside the claim's transaction: another connection still sees it queued.
        seen.append((owner, status(db, a1)))

    got = must(db.claim_next_conversion(order=sorted, served=served, now=NOW))
    assert got["id"] == a1
    assert seen == [(ann, "queued")]

    a2 = job(db, ann)

    def refuse(owner: int) -> NoReturn:
        raise RuntimeError("served refused")

    with pytest.raises(RuntimeError, match="served refused"):
        db.claim_next_conversion(order=sorted, served=refuse, now=NOW)
    assert status(db, a2) == "queued"


class _ConnectionOptions(TypedDict, total=False):
    commit: bool
    timeout: float
    immediate: bool


class RacedDatabase(Database):
    """Runs a second thread's claim right after the first claim's transaction ends."""

    race = None

    @contextmanager
    def _connection(self, **kw: Unpack[_ConnectionOptions]) -> Iterator[sqlite3.Connection]:
        with super()._connection(**kw) as conn:
            yield conn
        race, RacedDatabase.race = RacedDatabase.race, None
        if race is not None:
            race()


def test_a_racing_claim_from_a_second_thread_gets_another_job_or_none(tmp_path: Path) -> None:
    db = make(tmp_path, cls=RacedDatabase)
    ann = user(db, "ann")
    a1, a2 = job(db, ann), job(db, ann)
    results = {}

    def second() -> None:
        results["second"] = db.claim_next_conversion(order=sorted, served=lambda o: None, now=NOW)

    def race() -> None:
        thread = threading.Thread(target=second)
        thread.start()
        thread.join(timeout=30)
        assert not thread.is_alive()

    RacedDatabase.race = race
    first = must(db.claim_next_conversion(order=sorted, served=lambda o: None, now=NOW))

    assert first["id"] == a1
    assert results["second"]["id"] == a2
    assert {status(db, a1), status(db, a2)} == {"running"}

    # With one job left for two claims, one gets it and the other none.
    a3 = job(db, ann)
    RacedDatabase.race = race
    first = must(db.claim_next_conversion(order=sorted, served=lambda o: None, now=NOW))
    assert first["id"] == a3
    assert results["second"] is None


def test_concurrent_claims_never_take_the_same_job(db: Database) -> None:
    owners = [user(db, f"u{n}") for n in range(3)]
    for owner in owners:
        jobs(db, owner, 20)
    turns = UserTurns()
    claimed: list[int] = []
    lock = threading.Lock()

    def worker() -> None:
        while (got := claim(db, turns)) is not None:
            with lock:
                claimed.append(got["id"])

    threads = [threading.Thread(target=worker) for _ in range(4)]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join(timeout=60)
    assert not any(thread.is_alive() for thread in threads)

    assert len(claimed) == 60
    assert len(set(claimed)) == 60


@pytest.fixture
def traced(monkeypatch: pytest.MonkeyPatch) -> list[str]:
    """Every statement the database's own connections run."""
    statements: list[str] = []
    monkeypatch.setattr(
        core, "open_connection", trace_connections(core.open_connection, statements)
    )
    return statements


def _plans(db: Database, statements: list[str]) -> dict[str, list[str]]:
    conn = sqlite3.connect(db.context.database_path)
    try:
        return {
            s: [row[3] for row in conn.execute(f"EXPLAIN QUERY PLAN {s}")]
            for s in statements
            if s.lstrip().upper().startswith(("SELECT", "UPDATE"))
        }
    finally:
        conn.close()


def test_the_claim_picks_its_job_through_the_queue_index(db: Database, traced: list[str]) -> None:
    ann = user(db, "ann")
    job(db, ann)

    assert claim(db, UserTurns()) is not None

    plans = _plans(db, traced)
    picks = [
        plan
        for s, plan in plans.items()
        if s.startswith("SELECT") and "FROM conversion_jobs WHERE" in s
    ]
    assert len(picks) == 1, plans
    assert any("INDEX idx_conversion_jobs_queue" in d for d in picks[0]), picks[0]
    for s, plan in plans.items():
        assert not any(d.startswith("SCAN conversion_jobs") for d in plan), (s, plan)


def _world(tmp_path: Path, name: str, *, users: int, total: int) -> tuple[Database, list[int]]:
    database = make(tmp_path, name)
    owners = [user(database, f"{name}{n:02d}") for n in range(users)]
    for owner in owners:
        jobs(database, owner, total // users)
    return database, owners


def test_a_large_queue_costs_the_same_statements_and_plans_as_a_small_one(
    tmp_path: Path, traced: list[str]
) -> None:
    small, _ = _world(tmp_path, "small", users=2, total=50)
    large, owners = _world(tmp_path, "large", users=25, total=500)

    results = {}
    for name, database in (("small", small), ("large", large)):
        traced.clear()
        got = claim(database, UserTurns())
        assert got is not None
        statements = list(traced)
        plans = _plans(database, statements)
        for s, plan in plans.items():
            assert not any(d.startswith("SCAN conversion_jobs") for d in plan), (s, plan)
        results[name] = (len(statements), sorted(map(tuple, plans.values())))

    assert results["large"][0] == results["small"][0]
    assert results["large"][1] == results["small"][1]
    assert got["owner_id"] == owners[0]


# ── a conversion stopped by the server's stop ────────────────────────────────


def _seeded_flac(
    tmp_path: Path,
) -> tuple[OwnedTestDatabase, ConversionOrchestrator, _FakeCoordinator, Path, Track]:
    """An orchestrator over a database holding one FLAC track whose file exists."""
    db, orch, coordinator = _make_orchestrator(tmp_path)
    source = _root(tmp_path) / "song.flac"
    source.write_bytes(b"fake")
    track = _add_track(db, source, codec="flac")
    return db, orch, coordinator, source, track


def _one_job(
    tmp_path: Path,
) -> tuple[OwnedTestDatabase, ConversionOrchestrator, _FakeCoordinator, Path, int]:
    db, orch, coordinator, source, track = _seeded_flac(tmp_path)
    job_id = orch.enqueue(_lib(orch), track.uuid_id, "aac", 192, track.revision)
    return db, orch, coordinator, source, job_id


def _transcode(monkeypatch: pytest.MonkeyPatch, fn: Callable[..., TranscodeResult]) -> None:
    monkeypatch.setattr("app.services.conversion.transcode", bound_to(transcode)(fn))


def test_a_job_killed_by_shutdown_returns_to_queued(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, orch, coordinator, source, job_id = _one_job(tmp_path)

    def killed_by_the_stop(*args: object, **kwargs: object) -> TranscodeResult:
        orch.shutdown()  # the stop closes the registry, which kills the running ffmpeg
        return TranscodeResult(ok=False, stderr="killed")

    _transcode(monkeypatch, killed_by_the_stop)

    _run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"]) == ("queued", None)
    assert source.read_bytes() == b"fake"
    assert _staging_files(tmp_path) == []


def test_a_job_cancelled_before_the_stop_stays_cancelled(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, orch, coordinator, source, job_id = _one_job(tmp_path)

    def cancelled_then_stopped(*args: object, **kwargs: object) -> TranscodeResult:
        assert orch.cancel(_lib(orch), job_id)
        orch.shutdown()
        return TranscodeResult(ok=False, stderr="killed")

    _transcode(monkeypatch, cancelled_then_stopped)

    _run_submitted(coordinator)

    assert must(db.get_conversion_job(job_id))["status"] == "cancelled"
    assert source.read_bytes() == b"fake"


def test_a_real_transcode_failure_is_still_failed(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, _orch, coordinator, _source, job_id = _one_job(tmp_path)
    _transcode(monkeypatch, lambda *a, **k: TranscodeResult(ok=False, stderr="boom"))

    _run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"]) == (
        "failed",
        "The conversion failed. The original was kept.",
    )


def test_putting_a_job_back_moves_only_the_owners_running_row(db: Database) -> None:
    owner, other = user(db, "a"), user(db, "b")
    running = job(db, owner, status="running")
    others = job(db, other, status="running")
    settled = {s: job(db, owner, status=s) for s in ("queued", "done", "failed", "cancelled")}
    run(db, "UPDATE conversion_jobs SET error_text = 'x' WHERE id = ?", (running,))

    assert db.requeue_conversion_job(running, owner_id=owner)
    assert not db.requeue_conversion_job(others, owner_id=owner)
    for job_id in settled.values():
        assert not db.requeue_conversion_job(job_id, owner_id=owner)

    row = run(db, "SELECT status, error_text FROM conversion_jobs WHERE id = ?", (running,))[0]
    assert (row["status"], row["error_text"]) == ("queued", None)
    assert status(db, others) == "running"
    assert {s: status(db, j) for s, j in settled.items()} == {s: s for s in settled}


def test_a_row_left_running_by_a_crash_is_marked_interrupted_at_the_start(
    db: Database, tmp_path: Path
) -> None:
    owner = user(db, "a")
    left = job(db, owner, status="running")
    queued = job(db, owner)

    reconcile_conversion_jobs(db, tmp_path / ".staging")

    row = run(db, "SELECT status, error_text FROM conversion_jobs WHERE id = ?", (left,))[0]
    assert (row["status"], row["error_text"]) == ("failed", "Interrupted by a server restart.")
    assert status(db, queued) == "queued"


# ── every tool step of a conversion killed by the stop ───────────────────────

GOOD = ExactAudioHash(KIND_PCM, DIGEST, 44100, 2, 16)
OTHER = ExactAudioHash(KIND_PCM, "cd" * 32, 44100, 2, 16)
KILLED = ExactUnavailable("failed", REASON_KILLED)


def _identity_of(exact: ExactAudioHash | ExactUnavailable) -> AudioIdentity:
    return AudioIdentity(exact=exact, tool_versions=None, computed_at=1)


def _lossless_job(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, *, stored: bool = False
) -> tuple[OwnedTestDatabase, ConversionOrchestrator, _FakeCoordinator, Path, int]:
    """A FLAC to ALAC job (both audio checks apply) whose every tool is a fake:
    the strict decode passes, each hash reads ``GOOD``, the transcode and the
    tag write copy their input. A test replaces the step it stops."""
    db, orch, coordinator, source, track = _seeded_flac(tmp_path)
    if stored:
        _settled(db, track.uuid_id)
    monkeypatch.setattr(
        "app.services.conversion.ffprobe_for_metadata",
        lambda path: {"streams": [{"codec_type": "audio", "sample_rate": "44100", "channels": 2}]},
    )
    monkeypatch.setattr(
        "app.services.conversion._probe_intrinsic_fields",
        lambda path, codec: AudioColumns(codec, None, 44100, 2),
    )
    orch.check_strict_decode = lambda path, **kwargs: None
    orch.compute_identity = lambda path, codec, **kwargs: _identity_of(GOOD)
    _copying_tools(monkeypatch)
    job_id = orch.enqueue(_lib(orch), track.uuid_id, "alac", None, track.revision)
    return db, orch, coordinator, source, job_id


def _copying_tools(monkeypatch: pytest.MonkeyPatch) -> None:
    _transcode(monkeypatch, copying_transcode)
    monkeypatch.setattr(
        "app.services.conversion.write_metadata_tags", bound_to(write_metadata_tags)(copying_tags)
    )


def _stopped_in_the_strict_decode(
    orch: ConversionOrchestrator, monkeypatch: pytest.MonkeyPatch
) -> None:
    def killed(path: Path, **kwargs: object) -> str:
        orch.shutdown()
        return REASON_KILLED

    orch.check_strict_decode = killed


def _stopped_in_the_hash_of_the_converted_file(
    orch: ConversionOrchestrator, monkeypatch: pytest.MonkeyPatch
) -> None:
    def hashed(path: Path, codec: str, **kwargs: object) -> AudioIdentity:
        if ".tagged." not in Path(path).name:
            return _identity_of(GOOD)
        orch.shutdown()
        return _identity_of(KILLED)

    orch.compute_identity = hashed


def _stopped_in_the_re_hash_of_the_original(
    orch: ConversionOrchestrator, monkeypatch: pytest.MonkeyPatch
) -> None:
    def hashed(path: Path, codec: str, **kwargs: object) -> AudioIdentity:
        if ".tagged." in Path(path).name:
            return _identity_of(
                OTHER
            )  # disagrees with the stored digest: the original is hashed again
        orch.shutdown()
        return _identity_of(KILLED)

    orch.compute_identity = hashed


def _stopped_in_the_tag_write(
    orch: ConversionOrchestrator, monkeypatch: pytest.MonkeyPatch
) -> None:
    def killed(source: Path, dest: Path, tags: dict[str, str | None], **kwargs: object) -> NoReturn:
        orch.shutdown()
        raise TagWriteError("ffmpeg was killed")

    monkeypatch.setattr(
        "app.services.conversion.write_metadata_tags", bound_to(write_metadata_tags)(killed)
    )


@pytest.mark.parametrize(
    "stop, stored",
    [
        (_stopped_in_the_strict_decode, False),
        (_stopped_in_the_hash_of_the_converted_file, False),
        (_stopped_in_the_re_hash_of_the_original, True),
        (_stopped_in_the_tag_write, False),
    ],
    ids=["strict decode", "hash check", "re-hash of the original", "tag write"],
)
def test_a_job_whose_step_is_killed_by_the_stop_returns_to_queued(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    stop: Callable[[ConversionOrchestrator, pytest.MonkeyPatch], None],
    stored: bool,
) -> None:
    db, orch, coordinator, source, job_id = _lossless_job(tmp_path, monkeypatch, stored=stored)
    stop(orch, monkeypatch)

    _run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"]) == ("queued", None)
    assert source.read_bytes() == b"fake"
    assert _staging_files(tmp_path) == []


def test_a_killed_step_without_a_stop_still_fails_the_job(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, orch, coordinator, _source, job_id = _lossless_job(tmp_path, monkeypatch)
    orch.check_strict_decode = lambda path, **kwargs: REASON_KILLED

    _run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"]) == ("failed", AUDIO_CHECK_STOPPED_ERROR)


def test_a_late_failure_of_the_job_does_not_undo_the_stops_queued(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The stop's sweep puts the row back to ``queued`` while the job's thread is
    still in a step; that step then fails for a reason of its own: the row stays
    ``queued``."""
    db, orch, coordinator, _source, job_id = _lossless_job(tmp_path, monkeypatch)

    def swept_then_failed(path: Path, codec: str) -> NoReturn:
        orch.shutdown()
        orch.requeue_running()
        raise ConversionFailed("post-conversion probe failed")

    monkeypatch.setattr("app.services.conversion._probe_intrinsic_fields", swept_then_failed)

    _run_submitted(coordinator)

    job = must(db.get_conversion_job(job_id))
    assert (job["status"], job["error_text"]) == ("queued", None)
    assert _staging_files(tmp_path) == []
