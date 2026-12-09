"""Shared setup for the identity-writer edit tests: a settled track with a real
master file, its identity row read with plain SQL, and a spy for the identity
wake-up."""

import sqlite3
from collections.abc import Callable
from pathlib import Path
from typing import Protocol

from app.database.database import Database
from app.models.track import Track
from app.services.track_editor import TrackEditor
from tests.owned_database import OwnedTestDatabase
from tests.rows import must
from tests.track_editor_fixtures import _add_track, _db, _make_audio

DIGEST = "ef" * 32


def _identity(db: Database, uuid_id: str) -> dict | None:
    conn = sqlite3.connect(db.context.database_path)
    conn.row_factory = sqlite3.Row
    try:
        row = conn.execute(
            "SELECT * FROM track_audio_identity WHERE uuid_id = ?", (uuid_id,)
        ).fetchone()
        return dict(row) if row else None
    finally:
        conn.close()


def _settle(db: Database, uuid_id: str) -> dict | None:
    """The worker's finished state: every layer current, generation 3."""
    conn = sqlite3.connect(db.context.database_path)
    try:
        conn.execute(
            "UPDATE track_audio_identity SET exact_state = 'current', exact_kind = "
            "'packets_sha256', exact_digest = ?, fp_state = 'current', fp_algorithm "
            "= 'chromaprint-2', match_state = 'current', matcher_version = 'm1', priority = "
            "1, generation = 3 WHERE uuid_id = ?",
            (DIGEST, uuid_id),
        )
        conn.commit()
    finally:
        conn.close()
    return _identity(db, uuid_id)


class Wakeup(Protocol):
    def notify(self) -> None: ...


class SpyWakeup:
    """Records the committed generation (seen by a fresh connection) at each notify."""

    def __init__(self, db: Database, uuid_id: str) -> None:
        self.db, self.uuid_id, self.seen = db, uuid_id, []

    def notify(self) -> None:
        self.seen.append(must(_identity(self.db, self.uuid_id))["generation"])


def _editor(library: Path, wakeup: Wakeup | None = None) -> TrackEditor:
    return TrackEditor(library, library / ".staging", identity_signal=wakeup)


def _world(
    tmp_path: Path, name: str = "song.m4a", *, write_audio: Callable[..., None] = _make_audio
) -> tuple[Path, Path, OwnedTestDatabase, Track, dict | None]:
    library = tmp_path / "music"
    audio = library / "owner" / "Art" / name
    write_audio(audio, title="Old", artist="Art")
    db = _db(tmp_path)
    track = _add_track(db, audio, "Old", "Art")
    before = _settle(db, track.uuid_id)
    return library, audio, db, track, before
