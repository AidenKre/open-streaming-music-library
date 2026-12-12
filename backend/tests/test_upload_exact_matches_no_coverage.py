"""The commit's exact-duplicate check (the preflight before the move, and the
check inside the publish transaction) reads only the matches: the finder's
coverage counts read every live track of the owner and nobody uses them
there."""

import sqlite3
from collections.abc import Callable
from pathlib import Path
from typing import Any, NoReturn

import pytest

from app.services import duplicate_detection
from app.services.audio_identity import ExactAudioHash
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_worker_fixtures import sql
from tests.upload_commit_fixtures import journal, library_root
from tests.upload_publish_fixtures import library_track, make_publisher, prepared_commit, track_row
from tests.upload_validation_fixtures import item_row


@pytest.fixture
def coverage_reads(monkeypatch: pytest.MonkeyPatch) -> list[int]:
    calls: list[int] = []
    real = duplicate_detection.coverage
    monkeypatch.setattr(duplicate_detection, "coverage", lambda *a: calls.append(1) or real(*a))
    return calls


def test_the_preflight_finds_the_exact_match_without_counting_coverage(
    db: OwnedTestDatabase, music: Path, coverage_reads: list[int]
) -> None:
    commit = prepared_commit(db, music, content=b"audio-A")
    match = library_track(db, music, b"audio-A")
    library_track(db, music, b"audio-B")  # another song: no match

    assert db.upload_commit_preflight(owner_id=commit["owner_id"], operation_uuid=commit["op"]) == [
        match
    ]
    assert coverage_reads == []


def test_an_acknowledged_match_is_published_without_counting_coverage(
    db: OwnedTestDatabase, music: Path, coverage_reads: list[int]
) -> None:
    match = library_track(db, music, b"audio-A")
    commit = prepared_commit(db, music, content=b"audio-A", acks={"library_tracks": [match]})
    Path(commit["work"]).write_bytes(b"audio-A")
    final = library_root(db, music, commit["owner_id"]) / "Artist" / f"{commit['track']}.flac"
    sql(
        db,
        "UPDATE upload_commit_journal SET final_path = ? WHERE owner_id = ? AND operation_uuid = ?",
        (str(final), commit["owner_id"], commit["op"]),
    )

    assert make_publisher(db, music)(journal(db, commit)) == "imported"

    assert item_row(db, commit)["state"] == "imported"
    assert track_row(db, commit["track"]) is not None
    assert coverage_reads == []


@pytest.fixture
def lookups(monkeypatch: pytest.MonkeyPatch) -> dict[str, list]:
    """What the import guards run: the calls of ``exact_library_matches`` with the
    statements each issued on its connection, and every call of the finder's
    fingerprint layer or of ``find_matches`` (there must be none)."""
    seen = {"exact": [], "statements": [], "other": []}  # statements: one list per lookup
    real = duplicate_detection.exact_library_matches

    def spy(
        conn: sqlite3.Connection, exact: ExactAudioHash, owner_id: int, exclude: frozenset[str]
    ) -> tuple[str, ...]:
        seen["exact"].append((exact, owner_id))
        statements = []
        seen["statements"].append(statements)
        conn.set_trace_callback(statements.append)
        try:
            return real(conn, exact, owner_id, exclude)
        finally:
            conn.set_trace_callback(None)

    def forbidden(name: str) -> Callable[..., NoReturn]:
        def raiser(*args: object, **kwargs: object) -> NoReturn:
            seen["other"].append(name)
            raise AssertionError(f"an import guard called {name}")

        return raiser

    monkeypatch.setattr(duplicate_detection, "exact_library_matches", spy)
    monkeypatch.setattr(duplicate_detection, "find_matches", forbidden("find_matches"))
    monkeypatch.setattr(
        duplicate_detection, "_fingerprint_matches", forbidden("_fingerprint_matches")
    )
    return seen


def plan_of(db: OwnedTestDatabase, statement: str) -> list[Any]:
    conn = sqlite3.connect(db.context.database_path)
    try:
        return [r[3] for r in conn.execute("EXPLAIN QUERY PLAN " + statement)]
    finally:
        conn.close()


def test_the_preflight_runs_one_exact_lookup_and_no_fingerprint_or_coverage_statement(
    db: OwnedTestDatabase, music: Path, lookups: dict[str, list]
) -> None:
    commit = prepared_commit(db, music, content=b"audio-A")
    match = library_track(db, music, b"audio-A")

    assert db.upload_commit_preflight(owner_id=commit["owner_id"], operation_uuid=commit["op"]) == [
        match
    ]

    assert len(lookups["exact"]) == 1 and lookups["other"] == []
    [[statement]] = lookups["statements"]
    assert "track_audio_identity" in statement
    assert "fp_" not in statement


def test_the_publish_runs_one_exact_lookup_per_guard_and_no_fingerprint_or_coverage_statement(
    db: OwnedTestDatabase, music: Path, lookups: dict[str, list]
) -> None:
    match = library_track(db, music, b"audio-A")
    commit = prepared_commit(db, music, content=b"audio-A", acks={"library_tracks": [match]})
    Path(commit["work"]).write_bytes(b"audio-A")
    final = library_root(db, music, commit["owner_id"]) / "Artist" / f"{commit['track']}.flac"
    sql(
        db,
        "UPDATE upload_commit_journal SET final_path = ? WHERE owner_id = ? AND operation_uuid = ?",
        (str(final), commit["owner_id"], commit["op"]),
    )

    assert make_publisher(db, music)(journal(db, commit)) == "imported"

    # the publisher's own preflight, then the publish transaction: one lookup each
    assert len(lookups["exact"]) == 2 and lookups["other"] == []
    for statements in lookups["statements"]:
        assert len(statements) == 1 and "fp_" not in statements[0]


def test_the_guards_lookup_reads_through_an_index(
    db: OwnedTestDatabase, music: Path, lookups: dict[str, list]
) -> None:
    commit = prepared_commit(db, music, content=b"audio-A")
    library_track(db, music, b"audio-A")
    db.upload_commit_preflight(owner_id=commit["owner_id"], operation_uuid=commit["op"])

    plan = plan_of(db, lookups["statements"][0][0])

    assert any(line.startswith("SEARCH") and "idx_tai_exact" in line for line in plan), plan
    assert not [line for line in plan if line.startswith("SCAN")], plan
