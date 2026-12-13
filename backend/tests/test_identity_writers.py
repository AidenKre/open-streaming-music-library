"""The audio identity writers.

The post-commit wake-up signal, the two transaction primitives
``_insert_audio_identity_in`` / ``_mark_audio_identity_stale_in`` and the
``add_track`` insertion path. Rows are read back with plain SQL.
"""

import sqlite3
import threading
import uuid
from pathlib import Path
from typing import NoReturn, NotRequired, TypedDict, Unpack

import pytest

from app.database.database import Database
from app.database.tracks import SIZE_UNCHANGED
from app.library import Library
from app.models.track import Track
from app.models.track_meta_data import TrackMetaData
from app.services.audio_identity import (
    KIND_PCM,
    AudioIdentity,
    ExactAudioHash,
    ExactUnavailable,
)
from app.services.identity_wakeup import IdentityWakeup
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_rows import DIGEST, _identity
from tests.rows import must
from tests.sqlite_helpers import sql_dicts
from tests.track_paths import PATH_COLUMNS, PATH_MARKS, path_values


class _InsertKeywords(TypedDict):
    fingerprinter_present: bool
    stat: NotRequired[tuple[int, int, int] | None]


def _bare_track(db: OwnedTestDatabase, owner_id: int | None = None) -> str:
    """A tracks row with no identity row (plain SQL, no writer involved)."""
    uuid_id = str(uuid.uuid4())
    sql_dicts(
        db,
        f"INSERT INTO tracks (uuid_id, {PATH_COLUMNS}, owner_id) VALUES (?, {PATH_MARKS}, ?)",
        (uuid_id, *path_values(f"/m/{uuid_id}.flac"), owner_id or db.owner_id),
    )
    return uuid_id


def _current(tool: str = "ffmpeg 9.0.2", computed_at: int = 1_700_000_000) -> AudioIdentity:
    return AudioIdentity(
        exact=ExactAudioHash(KIND_PCM, DIGEST, 44100, 2, 24),
        tool_versions=tool,
        computed_at=computed_at,
    )


def _insert(
    db: OwnedTestDatabase,
    uuid_id: str,
    identity: AudioIdentity | None,
    *,
    fingerprinter_present: bool = False,
    commit: bool = True,
) -> None:
    with db._connection(commit=commit) as conn:
        Database._insert_audio_identity_in(
            conn, uuid_id, identity, fingerprinter_present=fingerprinter_present
        )


# --- the wake-up signal ---------------------------------------------------------------


def test_a_wait_without_a_notify_times_out() -> None:
    assert IdentityWakeup().wait(0) is False


def test_a_notify_wakes_the_next_wait_once() -> None:
    wakeup = IdentityWakeup()
    wakeup.notify()
    wakeup.notify()  # several writers before the worker looks: one wake-up

    assert wakeup.wait(0) is True
    assert wakeup.wait(0) is False


def test_a_notify_from_another_thread_ends_a_blocked_wait() -> None:
    wakeup = IdentityWakeup()
    woke = []
    waiter = threading.Thread(target=lambda: woke.append(wakeup.wait(10)))
    waiter.start()
    wakeup.notify()
    waiter.join(10)

    assert woke == [True]


# --- _insert_audio_identity_in ------------------------------------------------------

LIFECYCLE = {"match_state": "pending", "priority": 0, "attempts": 0, "next_attempt_at": None}


def test_a_computed_exact_layer_is_written_current(db: OwnedTestDatabase) -> None:
    uuid_id = _bare_track(db)
    _insert(db, uuid_id, _current())

    row = must(_identity(db, uuid_id))
    assert {
        k: row[k]
        for k in (
            "exact_state",
            "exact_kind",
            "exact_digest",
            "sample_rate_hz",
            "channels",
            "bits_per_sample",
            "failure_reason",
            "computed_at",
            "tool_versions",
            "fp_state",
            "fp_algorithm",
            "generation",
            *LIFECYCLE,
        )
    } == {
        "exact_state": "current",
        "exact_kind": "pcm_sha256",
        "exact_digest": DIGEST,
        "sample_rate_hz": 44100,
        "channels": 2,
        "bits_per_sample": 24,
        "failure_reason": None,
        "computed_at": 1_700_000_000,
        "tool_versions": "ffmpeg 9.0.2",
        "fp_state": "unavailable",
        "fp_algorithm": None,
        "generation": 1,
        **LIFECYCLE,
    }


def test_the_fingerprint_layer_is_pending_only_when_a_fingerprinter_is_present(
    db: OwnedTestDatabase,
) -> None:
    with_tool, without = _bare_track(db), _bare_track(db)
    _insert(db, with_tool, _current(), fingerprinter_present=True)
    _insert(db, without, _current(), fingerprinter_present=False)

    assert must(_identity(db, with_tool))["fp_state"] == "pending"
    assert must(_identity(db, without))["fp_state"] == "unavailable"


def test_a_failed_hash_is_stored_pending_never_failed(db: OwnedTestDatabase) -> None:
    """A compute failure at ingest (ffmpeg missing, timeout, kill)
    leaves the exact layer pending for the worker; unknown, not failed."""
    uuid_id = _bare_track(db)
    _insert(
        db,
        uuid_id,
        AudioIdentity(
            exact=ExactUnavailable("failed", "tool_missing"),
            tool_versions=None,
            computed_at=5,
        ),
    )

    row = must(_identity(db, uuid_id))
    assert (row["exact_state"], row["exact_kind"], row["exact_digest"], row["failure_reason"]) == (
        "pending",
        None,
        None,
        None,
    )
    assert {k: row[k] for k in LIFECYCLE} == LIFECYCLE


def test_an_unsupported_codec_is_stored_unsupported(db: OwnedTestDatabase) -> None:
    uuid_id = _bare_track(db)
    _insert(
        db,
        uuid_id,
        AudioIdentity(
            exact=ExactUnavailable("unsupported", None),
            tool_versions="ffmpeg 9.0.2",
            computed_at=5,
        ),
    )

    row = must(_identity(db, uuid_id))
    assert (row["exact_state"], row["exact_digest"]) == ("unsupported", None)


def test_no_identity_writes_a_pending_row(db: OwnedTestDatabase) -> None:
    uuid_id = _bare_track(db)
    _insert(db, uuid_id, None)

    row = must(_identity(db, uuid_id))
    assert (row["exact_state"], row["exact_digest"], row["computed_at"], row["tool_versions"]) == (
        "pending",
        None,
        None,
        None,
    )
    assert row["generation"] == 1
    assert {k: row[k] for k in LIFECYCLE} == LIFECYCLE


def test_a_second_insert_bumps_the_generation_and_replaces_the_values(
    db: OwnedTestDatabase,
) -> None:
    uuid_id = _bare_track(db)
    _insert(db, uuid_id, None)
    sql_dicts(
        db,
        "UPDATE track_audio_identity SET priority = 1, attempts = 2, "
        "next_attempt_at = 99, match_state = 'current' WHERE uuid_id = ?",
        (uuid_id,),
    )
    _insert(db, uuid_id, _current())

    row = must(_identity(db, uuid_id))
    assert (row["generation"], row["exact_state"], row["exact_digest"]) == (2, "current", DIGEST)
    assert {k: row[k] for k in LIFECYCLE} == LIFECYCLE


def test_the_insert_primitive_never_commits(db: OwnedTestDatabase) -> None:
    """``_<verb>_in`` never opens, commits or closes a connection."""
    uuid_id = _bare_track(db)
    _insert(db, uuid_id, _current(), commit=False)

    assert _identity(db, uuid_id) is None


# --- add_track: the one insertion path writes the identity in its transaction ------


def _new_track(title: str = "Lucky", identity: AudioIdentity | None = None) -> Track:
    track = Track(
        file_path=Path(f"/m/{title}.flac"),
        metadata=TrackMetaData(title=title, artist="Radiohead", codec="flac", duration=1.0),
    )
    if identity is not None:
        track.audio_identity = identity
    return track


def test_add_track_writes_a_pending_identity_row_when_nothing_was_computed(
    db: OwnedTestDatabase,
) -> None:
    track = _new_track()
    assert db.add_track(track)

    row = must(_identity(db, track.uuid_id))
    assert (row["exact_state"], row["fp_state"], row["generation"]) == ("pending", "unavailable", 1)
    assert {k: row[k] for k in LIFECYCLE} == LIFECYCLE


def test_add_track_writes_the_computed_exact_layer_current(db: OwnedTestDatabase) -> None:
    track = _new_track(identity=_current())
    assert db.add_track(track)

    row = must(_identity(db, track.uuid_id))
    assert (row["exact_state"], row["exact_kind"], row["exact_digest"]) == (
        "current",
        "pcm_sha256",
        DIGEST,
    )
    assert {k: row[k] for k in LIFECYCLE} == LIFECYCLE


def test_the_owners_library_passes_the_fingerprinter_flag(db: OwnedTestDatabase) -> None:
    track = _new_track()
    assert Library(db, db.owner_id).add_track(track, fingerprinter_present=True)

    assert must(_identity(db, track.uuid_id))["fp_state"] == "pending"


def test_a_failure_before_commit_leaves_neither_the_track_nor_its_identity(
    db: OwnedTestDatabase, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Identity and track commit together or not at all."""
    real = Database._insert_audio_identity_in
    crashed = []

    def insert_then_crash(
        conn: sqlite3.Connection,
        uuid_id: str,
        identity: AudioIdentity | None,
        *,
        fingerprinter_present: bool,
        stat: tuple[int, int, int] | None = None,
    ) -> NoReturn:
        real(conn, uuid_id, identity, fingerprinter_present=fingerprinter_present, stat=stat)
        crashed.append(uuid_id)
        raise RuntimeError("crash before commit")

    monkeypatch.setattr(Database, "_insert_audio_identity_in", staticmethod(insert_then_crash))
    track = _new_track(identity=_current())

    assert db.add_track(track) is False
    assert crashed == [track.uuid_id]  # the identity row was written, then the injected crash
    assert sql_dicts(db, "SELECT uuid_id FROM tracks WHERE uuid_id = ?", (track.uuid_id,)) == []
    assert _identity(db, track.uuid_id) is None


def test_the_identity_is_written_last_in_the_insert_transaction(
    db: OwnedTestDatabase, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The identity insert sees the track row it references (same transaction)."""
    seen = []
    real = Database._insert_audio_identity_in

    def spy(
        conn: sqlite3.Connection,
        uuid_id: str,
        identity: AudioIdentity | None,
        **kwargs: Unpack[_InsertKeywords],
    ) -> None:
        seen.append(
            conn.execute(
                "SELECT count(*) FROM trackmetadata WHERE uuid_id = ?", (uuid_id,)
            ).fetchone()[0]
        )
        real(conn, uuid_id, identity, **kwargs)

    monkeypatch.setattr(Database, "_insert_audio_identity_in", staticmethod(spy))
    track = _new_track()
    assert db.add_track(track)
    assert seen == [1]


def test_the_carried_identity_never_reaches_a_serialized_track() -> None:
    track = _new_track(identity=_current())
    assert "audio_identity" not in track.model_dump()
    assert "audio_identity" not in track.model_dump_json()


# --- _mark_audio_identity_stale_in -----------------------------------------------


def _settled_row(
    db: OwnedTestDatabase, fp_state: str = "current", owner_id: int | None = None
) -> str:
    """A track whose identity the worker has fully computed and matched."""
    uuid_id = _bare_track(db, owner_id)
    _insert(db, uuid_id, _current())
    sql_dicts(
        db,
        "UPDATE track_audio_identity SET fp_state = ?, fp_algorithm = 'chromaprint-2', "
        "match_state = 'current', matcher_version = 'm1', priority = 1, attempts = 2, "
        "next_attempt_at = 99, failure_reason = 'decode_error', generation = 7 "
        "WHERE uuid_id = ?",
        (fp_state, uuid_id),
    )
    return uuid_id


def _mark(db: OwnedTestDatabase, uuid_id: str, reason: str, *, commit: bool = True) -> bool:
    with db._connection(commit=commit) as conn:
        return Database._mark_audio_identity_stale_in(conn, uuid_id, reason)


STALE = {
    "generation": 8,
    "exact_state": "pending",
    "match_state": "pending",
    "priority": 0,
    "attempts": 0,
    "next_attempt_at": None,
    "failure_reason": None,
}
KEPT = {
    "exact_kind": "pcm_sha256",
    "exact_digest": DIGEST,
    "sample_rate_hz": 44100,
    "channels": 2,
    "fp_algorithm": "chromaprint-2",
    "matcher_version": "m1",
}


def test_a_tag_write_marks_the_exact_layer_pending_and_keeps_digest_and_fingerprint(
    db: OwnedTestDatabase,
) -> None:
    uuid_id = _settled_row(db)

    assert _mark(db, uuid_id, "tag_write") is True

    row = must(_identity(db, uuid_id))
    assert {k: row[k] for k in (*STALE, *KEPT, "fp_state")} == {
        **STALE,
        **KEPT,
        "fp_state": "current",
    }


@pytest.mark.parametrize("reason", ["conversion", "settle"])
@pytest.mark.parametrize(
    "fp_before", ["current", "too_short", "low_information", "failed", "pending"]
)
def test_a_conversion_or_settle_marks_every_layer_pending(
    db: OwnedTestDatabase, reason: str, fp_before: str
) -> None:
    uuid_id = _settled_row(db, fp_state=fp_before)

    assert _mark(db, uuid_id, reason) is True

    row = must(_identity(db, uuid_id))
    # The audio changed, so the old digest is dropped (unknown until
    # recomputed), never left to match as an exact copy.
    assert {k: row[k] for k in (*STALE, *KEPT, "fp_state")} == {
        **STALE,
        **KEPT,
        "exact_kind": None,
        "exact_digest": None,
        "fp_state": "pending",
    }


@pytest.mark.parametrize("reason", ["tag_write", "conversion", "settle"])
def test_a_mark_never_claims_a_fingerprinter_exists(db: OwnedTestDatabase, reason: str) -> None:
    """A row written without a fingerprinter stays ``unavailable``; only the
    startup reconcile turns it pending when a tool appears."""
    uuid_id = _settled_row(db, fp_state="unavailable")

    _mark(db, uuid_id, reason)

    assert must(_identity(db, uuid_id))["fp_state"] == "unavailable"


def test_an_unknown_reason_is_refused_and_changes_nothing(db: OwnedTestDatabase) -> None:
    uuid_id = _settled_row(db)
    before = _identity(db, uuid_id)

    with pytest.raises(ValueError):
        _mark(db, uuid_id, "retag")

    assert _identity(db, uuid_id) == before


def test_marking_a_track_with_no_identity_row_changes_nothing(db: OwnedTestDatabase) -> None:
    uuid_id = _bare_track(db)

    assert _mark(db, uuid_id, "tag_write") is False
    assert _identity(db, uuid_id) is None


def test_the_mark_primitive_never_commits(db: OwnedTestDatabase) -> None:
    uuid_id = _settled_row(db)
    before = _identity(db, uuid_id)

    _mark(db, uuid_id, "conversion", commit=False)

    assert _identity(db, uuid_id) == before


# --- the owned public mark (reached only through the owner's track) -----------------


def test_the_owner_marks_its_own_track_through_its_library(db: OwnedTestDatabase) -> None:
    uuid_id = _settled_row(db)

    assert Library(db, db.owner_id).mark_audio_identity_stale(uuid_id, "tag_write") is True
    assert must(_identity(db, uuid_id))["generation"] == 8


def test_another_owner_can_never_mark_a_foreign_track(db: OwnedTestDatabase) -> None:
    from tests.owned_database import add_test_user

    alex = add_test_user(db, "Alex")
    uuid_id = _settled_row(db)
    before = _identity(db, uuid_id)

    assert Library(db, alex).mark_audio_identity_stale(uuid_id, "conversion") is False
    assert _identity(db, uuid_id) == before


# --- no public wrapper (no second connection) inside a writer transaction ---


def test_no_identity_writer_opens_a_connection_inside_its_transaction(
    db: OwnedTestDatabase, connection_depth: dict[str, int]
) -> None:
    track = _new_track(identity=_current())
    assert db.add_track(track, fingerprinter_present=True)
    db.apply_track_metadata_edit(
        track.uuid_id,
        {"title": "New"},
        track.revision,
        master_rewritten=True,
        file_size=SIZE_UNCHANGED,
    )
    db.mark_audio_identity_stale(track.uuid_id, "tag_write")
    assert (
        db.refresh_track_audio_properties(
            track.uuid_id,
            codec="flac",
            bitrate_kbps=None,
            sample_rate_hz=None,
            channels=None,
            duration=None,
            owner_id=db.owner_id,
            file_size=None,
        )
        is not None
    )

    assert must(_identity(db, track.uuid_id))["generation"] == 4
    assert connection_depth["max"] == 1


def test_6_5a2d_the_worker_cas_write_opens_no_second_connection(
    db: OwnedTestDatabase, connection_depth: dict[str, int]
) -> None:
    """The worker's write (and its in-transaction stat check) never opens a
    nested connection."""
    track = _new_track(identity=_current())
    assert db.add_track(track, fingerprinter_present=False)
    generation = must(_identity(db, track.uuid_id))["generation"]
    assert (
        db.update_identity_if_unchanged(
            track.uuid_id,
            generation=generation,
            file_path=str(track.file_path),
            values={"attempts": 1},
            verify=lambda: True,
            owner_id=db.owner_id,
        )
        is True
    )
    assert connection_depth["max"] == 1
