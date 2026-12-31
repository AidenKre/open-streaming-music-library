"""Helpers the identity matching tests share: stale marking and a synchronous drain."""

import sqlite3

from app.database.database import Database
from app.services.identity_worker import AudioIdentityWorker


def mark_stale(db: Database, uuid_id: str, *, audio_unchanged: bool) -> None:
    conn = sqlite3.connect(db.context.database_path)
    try:
        Database._mark_audio_identity_stale_in(conn, uuid_id, audio_unchanged=audio_unchanged)
        conn.commit()
    finally:
        conn.close()


def drain(worker: AudioIdentityWorker, limit: int = 200) -> None:
    """Run steps until the worker goes idle; fail if it never does."""
    for _ in range(limit):
        if worker.process_one().outcome == "idle":
            return
    raise AssertionError("worker never went idle")
