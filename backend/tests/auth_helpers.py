"""Sign-in and ownership helpers for tests.

``create_session``: a live ``auth_sessions`` row for a user that a test created
directly (``add_test_user``), without an argon2 login.

Production creates sessions only through register and login (in their own
transactions); this helper writes the same row shape with the same tokens.
"""

import hashlib
import sqlite3
import time
from pathlib import Path

import httpx

from app.auth.sessions import SessionTokens, new_session_tokens
from app.database.database import Database
from app.models.track import Track
from tests.rows import MARKER, track_of


def create_session(database: Database, user_id: int) -> SessionTokens:
    tokens = new_session_tokens()
    conn = sqlite3.connect(database.context.database_path)
    try:
        conn.execute(
            "INSERT INTO auth_sessions (token_hash, media_hash, user_id, created_at) "
            "VALUES (?, ?, ?, ?)",
            (tokens.token_hash, tokens.media_hash, user_id, int(time.time())),
        )
        conn.commit()
    finally:
        conn.close()
    return tokens


def sha256_hex(token: str) -> str:
    """The stored form of a token, computed independently of the product."""
    return hashlib.sha256(token.encode()).hexdigest()


def assert_auth_busy(response: httpx.Response) -> None:
    assert response.status_code == 503, response.text
    detail = response.json()["detail"]
    assert detail["error"] == "auth_busy"
    assert detail["retryable"] is True


def flac_track(source: Path, title: str | None) -> Track:
    """A track to add for a user: a stand-in file (not real FLAC) and fixed tags."""
    return track_of(source, title, artist="Radiohead", album="OK Computer", write=MARKER)
