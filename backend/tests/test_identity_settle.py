"""The settle check is an identity writer.

When a file changed after import (the settle check), the exact digest taken
before the move and any fingerprint taken since came from a partial file. The
refresh marks every identity layer stale (``'settle'``) in its own transaction
and signals the worker after the commit.
"""

import sqlite3
from collections.abc import Callable
from pathlib import Path
from typing import NoReturn
from unittest.mock import Mock, patch

import pytest

from app.database.database import Database
from app.models.track import Track
from app.models.track_meta_data import TrackMetaData
from app.services import audio_identity, metadata
from app.services.ffmpeg_runner import CaptureTimeout
from app.services.settle_check import Refresh, make_settle_refresh
from app.services.track_locks import TrackLocks
from tests.identity_editor_fixtures import SpyWakeup, _identity, _settle
from tests.owned_database import OwnedTestDatabase, add_test_user
from tests.rows import must
from tests.sqlite_helpers import sql_rows
from tests.tool_stand_ins import CaptureRunner
from tests.track_editor_fixtures import _add_track, _db

WHOLE = TrackMetaData(
    title="Lucky",
    artist="Radiohead",
    codec="flac",
    duration=4.0,
    bitrate_kbps=900.0,
    sample_rate_hz=44100,
    channels=2,
)


def _settle_marked(row: dict, fp_state: str = "pending") -> bool:
    # The file changed, so the old digest is cleared (unknown until the worker
    # hashes it again), never left to match as an exact copy.
    return (
        row["generation"],
        row["exact_state"],
        row["exact_kind"],
        row["exact_digest"],
        row["fp_state"],
        row["match_state"],
        row["priority"],
    ) == (4, "pending", None, None, fp_state, "pending", 0)


def _world(tmp_path: Path) -> tuple[OwnedTestDatabase, Path, Track, dict | None]:
    db = _db(tmp_path)
    path = tmp_path / "music" / "owner" / "Radiohead" / "lucky.flac"
    path.parent.mkdir(parents=True)
    path.write_bytes(b"partial then whole")
    track = _add_track(db, path, "Lucky", "Radiohead")
    return db, path, track, _settle(db, track.uuid_id)


def _refresh(
    db: OwnedTestDatabase, path: Path, track: Track, owner_id: int | None = None
) -> int | None:
    return db.refresh_track_audio_properties(
        track.uuid_id,
        codec="flac",
        bitrate_kbps=900.0,
        sample_rate_hz=44100,
        channels=2,
        duration=4.0,
        owner_id=owner_id or db.owner_id,
        file_size=None,
    )


def _duration(db: OwnedTestDatabase, uuid_id: str) -> float | None:
    return sql_rows(db, "SELECT duration FROM trackmetadata WHERE uuid_id = ?", (uuid_id,))[0][0]


# --- the DB refresh marks every layer stale in its own transaction -----------------


def test_a_settle_refresh_marks_every_identity_layer_stale(tmp_path: Path) -> None:
    db, path, track, _ = _world(tmp_path)

    assert _refresh(db, path, track) is not None

    assert _settle_marked(must(_identity(db, track.uuid_id)))


def test_a_settle_refresh_never_claims_a_fingerprinter_exists(tmp_path: Path) -> None:
    db, path, track, _ = _world(tmp_path)
    conn = sqlite3.connect(db.context.database_path)
    conn.execute(
        "UPDATE track_audio_identity SET fp_state = 'unavailable' WHERE uuid_id = ?",
        (track.uuid_id,),
    )
    conn.commit()
    conn.close()

    _refresh(db, path, track)

    assert _settle_marked(must(_identity(db, track.uuid_id)), fp_state="unavailable")


def test_another_owners_refresh_marks_nothing(tmp_path: Path) -> None:
    db, path, track, before = _world(tmp_path)
    alex = add_test_user(db, "Alex")

    assert _refresh(db, path, track, owner_id=alex) is None
    assert _identity(db, track.uuid_id) == before


def test_the_mark_and_the_refresh_commit_together(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, path, track, before = _world(tmp_path)
    duration_before = _duration(db, track.uuid_id)

    def crash(conn: sqlite3.Connection, uuid_id: str, reason: str) -> NoReturn:
        raise sqlite3.OperationalError("disk I/O error")

    monkeypatch.setattr(Database, "_mark_audio_identity_stale_in", staticmethod(crash))
    with pytest.raises(sqlite3.OperationalError):
        _refresh(db, path, track)

    assert _identity(db, track.uuid_id) == before
    assert _duration(db, track.uuid_id) == duration_before


# --- the settle refresh signals the worker after the commit ------------------------


def _settle_refresh(
    db: OwnedTestDatabase, wakeup: SpyWakeup
) -> Callable[[str, int, Path], Refresh]:
    return make_settle_refresh(
        database=db,
        track_locks=TrackLocks(),
        cache=Mock(),
        default_cache=Mock(),
        encoder_coordinator=Mock(),
        identity_signal=wakeup,
    )


def test_the_settle_refresh_signals_after_its_commit(tmp_path: Path) -> None:
    db, path, track, _ = _world(tmp_path)
    wakeup = SpyWakeup(db, track.uuid_id)

    with patch("app.services.settle_check.get_track_metadata", return_value=WHOLE):
        assert (
            _settle_refresh(db, wakeup)(track.uuid_id, db.owner_id, path) is Refresh.KEEP_CHECKING
        )

    assert wakeup.seen == [4]


def test_a_skipped_settle_refresh_never_signals(tmp_path: Path) -> None:
    db, _path, track, before = _world(tmp_path)
    wakeup = SpyWakeup(db, track.uuid_id)
    moved = tmp_path / "elsewhere.flac"

    with patch("app.services.settle_check.get_track_metadata", return_value=WHOLE):
        assert _settle_refresh(db, wakeup)(track.uuid_id, db.owner_id, moved) is Refresh.DONE

    assert wakeup.seen == []
    assert _identity(db, track.uuid_id) == before


def test_a_changed_file_that_cannot_be_read_yet_is_still_marked_stale(tmp_path: Path) -> None:
    """The file changed after import but cannot be probed right now.
    The identity taken from the old bytes is stale whether or not the next
    check can read the file, so the refresh marks it (and signals) now."""
    db, path, track, _ = _world(tmp_path)
    wakeup = SpyWakeup(db, track.uuid_id)

    with patch("app.services.settle_check.get_track_metadata", return_value=None):
        assert (
            _settle_refresh(db, wakeup)(track.uuid_id, db.owner_id, path) is Refresh.KEEP_CHECKING
        )

    assert _settle_marked(must(_identity(db, track.uuid_id)))
    assert wakeup.seen == [4]


# --- the settle check's probe is bounded ---------------------------------


def test_a_hung_probe_in_the_settle_refresh_ends_within_the_bound(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The settle check probes under the track lock: a probe that never
    answers must not hold it. Unreadable for now: the identity is still marked
    stale and the check keeps going."""
    monkeypatch.setattr(audio_identity, "PROBE_TIMEOUT_S", 0.3)
    runner = CaptureRunner({"ffprobe": CaptureTimeout("settle probe timeout")})
    monkeypatch.setattr(metadata, "run_capture", runner)
    db, path, track, _ = _world(tmp_path)
    wakeup = SpyWakeup(db, track.uuid_id)

    kept_checking = _settle_refresh(db, wakeup)(track.uuid_id, db.owner_id, path)

    assert [
        (cmd[0], cmd[-1], bound["timeout_s"], bound["max_stdout_bytes"])
        for cmd, bound in runner.calls
    ] == [("ffprobe", str(path), 0.3, metadata.METADATA_PROBE_MAX_STDOUT_BYTES)]
    assert kept_checking is Refresh.KEEP_CHECKING
    assert _settle_marked(must(_identity(db, track.uuid_id)))
    assert wakeup.seen == [4]
