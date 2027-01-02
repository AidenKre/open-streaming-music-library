"""The startup identity reconcile. Idempotent, non-fatal, bounded on a large library.

It:
- inserts a pending row (priority 0) for every track that lacks one;
- resets a ``failed`` exact layer whose ``tool_versions`` differ from the
  current ones (a missing tool is not a version change);
- resets a ``master_missing`` row (failed or still backing off) whose master
  now exists.
The fingerprint transitions and the matcher re-match have their own test files.
"""

import logging
from collections.abc import Iterable
from pathlib import Path
from typing import NoReturn, TypedDict, Unpack

import pytest

from app import config
from app.services.duplicate_detection import MatcherParams
from app.services.identity_worker import reconcile_audio_identity
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_worker_fakes import TOOLS
from tests.identity_worker_fixtures import DIGEST_A, add_track, identity, sql
from tests.owned_database import add_test_user
from tests.rows import must
from tests.sqlite_helpers import sqlite_error


class _Extra(TypedDict, total=False):
    batch_size: int


def _reconcile(
    db: OwnedTestDatabase,
    tools: str | None = TOOLS,
    fingerprinter_present: bool = False,
    **kwargs: Unpack[_Extra],
) -> None:
    reconcile_audio_identity(
        db, tool_versions=tools, fingerprinter_present=fingerprinter_present, **kwargs
    )


def _table(db: OwnedTestDatabase) -> list[dict]:
    return sql(db, "SELECT * FROM track_audio_identity ORDER BY uuid_id")


FAILED = {
    "exact_state": "failed",
    "attempts": 3,
    "failure_reason": "decode_error",
    "exact_digest": DIGEST_A,
    "exact_kind": "pcm_sha256",
}
RESET = {"exact_state": "pending", "attempts": 0, "next_attempt_at": None, "failure_reason": None}


def _pick(row: dict, keys: Iterable[str]) -> dict:
    return {k: row[k] for k in keys}


@pytest.mark.parametrize("present, fp_state", [(False, "unavailable"), (True, "pending")])
def test_a_track_without_a_row_gets_a_pending_one_first_in_line(
    db: OwnedTestDatabase, present: bool, fp_state: str
) -> None:
    other_owner = add_test_user(db, "alex")
    mine = add_track(db, "/m/a.flac", identity={"_none": True})
    theirs = add_track(db, "/m/b.flac", owner_id=other_owner, identity={"_none": True})

    _reconcile(db, fingerprinter_present=present)

    for uuid_id in (mine, theirs):
        row = must(identity(db, uuid_id))
        assert _pick(
            row,
            (
                "exact_state",
                "fp_state",
                "match_state",
                "priority",
                "attempts",
                "next_attempt_at",
                "exact_digest",
            ),
        ) == {
            "exact_state": "pending",
            "fp_state": fp_state,
            "match_state": "pending",
            "priority": 0,
            "attempts": 0,
            "next_attempt_at": None,
            "exact_digest": None,
        }


def test_existing_rows_are_left_alone(db: OwnedTestDatabase, music: Path) -> None:
    (music / "a.flac").write_bytes(b"x")
    rows = [
        add_track(
            db,
            music / "a.flac",
            identity={
                "exact_state": "current",
                "exact_digest": DIGEST_A,
                "exact_kind": "pcm_sha256",
                "tool_versions": "old",
            },
        ),
        add_track(db, "/m/b.flac", identity={"exact_state": "unsupported", "tool_versions": "old"}),
        add_track(
            db,
            "/m/c.flac",
            identity={"attempts": 1, "next_attempt_at": 5, "failure_reason": "decode_error"},
        ),
        add_track(db, "/m/d.flac", identity={**FAILED, "tool_versions": TOOLS}),
    ]
    before = _table(db)
    _reconcile(db)
    assert _table(db) == before
    assert len(rows) == 4


def test_a_failed_row_is_retried_after_a_tool_version_change(db: OwnedTestDatabase) -> None:
    old_tools = add_track(db, "/m/a.flac", identity={**FAILED, "tool_versions": "ffmpeg 8.1"})
    no_tools = add_track(db, "/m/b.flac", identity={**FAILED, "tool_versions": None})
    same = add_track(db, "/m/c.flac", identity={**FAILED, "tool_versions": TOOLS})

    _reconcile(db)

    for uuid_id in (old_tools, no_tools):
        row = must(identity(db, uuid_id))
        assert _pick(row, RESET) == RESET
        assert row["exact_digest"] == DIGEST_A  # stale-but-safe digest kept
    assert must(identity(db, same))["exact_state"] == "failed"


def test_a_missing_tool_is_not_a_version_change(db: OwnedTestDatabase) -> None:
    uuid_id = add_track(db, "/m/a.flac", identity={**FAILED, "tool_versions": "ffmpeg 8.1"})
    _reconcile(db, tools=None)
    assert must(identity(db, uuid_id))["exact_state"] == "failed"


def test_a_missing_master_that_is_back_is_retried(db: OwnedTestDatabase, music: Path) -> None:
    back = music / "back.flac"
    back.write_bytes(b"x")
    failed_back = add_track(
        db, back, identity={**FAILED, "failure_reason": "master_missing", "tool_versions": TOOLS}
    )
    still_gone = add_track(
        db,
        music / "gone.flac",
        identity={**FAILED, "failure_reason": "master_missing", "tool_versions": TOOLS},
    )
    for name in ("backing-off.flac", "other.flac"):  # back as well, each its own file
        (music / name).write_bytes(b"x")
    backing_off = add_track(
        db,
        music / "backing-off.flac",
        identity={
            "attempts": 2,
            "next_attempt_at": 9_999_999_999,
            "failure_reason": "master_missing",
        },
    )
    other_failure = add_track(db, music / "other.flac", identity={**FAILED, "tool_versions": TOOLS})

    _reconcile(db)

    assert _pick(must(identity(db, failed_back)), RESET) == RESET
    assert _pick(must(identity(db, backing_off)), RESET) == RESET
    assert must(identity(db, still_gone))["exact_state"] == "failed"
    assert must(identity(db, other_failure))["exact_state"] == "failed"


def test_reconcile_run_twice_gives_the_same_rows(db: OwnedTestDatabase, music: Path) -> None:
    back = music / "back.flac"
    back.write_bytes(b"x")
    add_track(db, "/m/a.flac", identity={"_none": True})
    add_track(db, "/m/b.flac", identity={**FAILED, "tool_versions": "ffmpeg 8.1"})
    add_track(
        db, back, identity={**FAILED, "failure_reason": "master_missing", "tool_versions": TOOLS}
    )
    add_track(
        db,
        music / "gone.flac",
        identity={**FAILED, "failure_reason": "master_missing", "tool_versions": TOOLS},
    )

    _reconcile(db)
    once = _table(db)
    _reconcile(db)
    assert _table(db) == once


def test_the_missing_master_sweep_works_in_batches(db: OwnedTestDatabase, music: Path) -> None:
    rows = []
    for i in range(7):
        path = music / f"{i}.flac"
        path.write_bytes(b"x")
        rows.append(
            add_track(
                db,
                path,
                identity={**FAILED, "failure_reason": "master_missing", "tool_versions": TOOLS},
            )
        )

    _reconcile(db, batch_size=3)

    assert all(must(identity(db, u))["exact_state"] == "pending" for u in rows)


def test_a_reconcile_failure_never_stops_startup(
    db: OwnedTestDatabase, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    add_track(db, "/m/a.flac", identity={"_none": True})

    def boom(*args: object, **kwargs: object) -> NoReturn:
        raise RuntimeError("disk on fire")

    for name in (
        "insert_missing_identity_rows",
        "reset_failed_identity_rows",
        "list_master_missing_identity",
        "reset_master_missing_identity",
    ):
        monkeypatch.setattr(db, name, boom)

    _reconcile(db)  # does not raise
    assert caplog.records


@pytest.mark.parametrize(
    "name",
    [
        "insert_missing_identity_rows",
        "reset_failed_identity_rows",
        "list_master_missing_identity",
        "reset_master_missing_identity",
    ],
)
def test_the_reconcile_primitives_take_any_owner_only(db: OwnedTestDatabase, name: str) -> None:
    import inspect

    method = getattr(db, name)
    params = inspect.signature(method).parameters
    assert params["owner_id"].kind is inspect.Parameter.KEYWORD_ONLY
    args = {
        "insert_missing_identity_rows": {"fingerprinter_present": False},
        "reset_failed_identity_rows": {"tool_versions": TOOLS},
        "list_master_missing_identity": {},
        "reset_master_missing_identity": {"uuids": []},
    }[name]
    with pytest.raises(TypeError):
        method(**args, owner_id=db.owner_id)


# --- one step that raises ------------------------------------------------------------------------


def test_a_step_that_raises_is_named_and_every_other_step_still_runs(
    db: OwnedTestDatabase,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
) -> None:
    master = tmp_path / "back.flac"
    master.write_bytes(b"back")
    # Each step answers a count of its own, so the summary shows which is which.
    steps = (
        "insert_missing_identity_rows",
        "set_fingerprint_availability",
        "requeue_fingerprint_algorithm",
        "reclassify_fingerprints",
        "reset_failed_identity_rows",
        "requeue_unknown_duration_prints",
        "requeue_matching",
        "reset_master_missing_identity",
    )
    for count, step in enumerate(steps, start=1):
        monkeypatch.setattr(db, step, lambda *args, count=count, **kwargs: count)
    monkeypatch.setattr(db, "list_master_missing_identity", lambda **kwargs: [("u-1", str(master))])

    def locked(*args: object, **kwargs: object) -> NoReturn:
        raise sqlite_error("database is locked")

    monkeypatch.setattr(db, "set_fingerprint_availability", locked)

    with caplog.at_level(logging.INFO):
        for present in (True, False):
            reconcile_audio_identity(
                db,
                tool_versions=TOOLS,
                fingerprinter_present=present,
                matcher_version="matcher-2",
                fingerprint_algorithm="chromaprint-2",
                classifier_params=MatcherParams.from_settings(config.settings),
            )

    assert [r.getMessage() for r in caplog.records if r.name == "uvicorn.error"] == [
        "identity reconcile: 1 rows inserted, fingerprint availability changes: failed, "
        "3 prints re-queued for a new algorithm, 4 prints reclassified, 5 failed rows reset, "
        "6 prints re-queued for the new duration rule, 7 rows re-queued for matching, "
        "8 missing masters back",
        "identity reconcile: 1 rows inserted, fingerprint availability changes: failed, "
        "prints re-queued for a new algorithm: not run, 4 prints reclassified, "
        "5 failed rows reset, prints re-queued for the new duration rule: not run, "
        "7 rows re-queued for matching, 8 missing masters back",
    ]
    assert [r.getMessage() for r in caplog.records if r.name != "uvicorn.error"] == [
        "identity reconcile: fingerprint availability failed: OperationalError"
    ] * 2
