"""Session tokens in ``app/auth/sessions.py``.

A login creates one ``auth_sessions`` row holding the SHA-256 hashes of two
256-bit random tokens (the API token and the media token); the plaintext is
returned once and never stored. Lookup is one primary-key read joined to
``users``, run off the event loop, with no cache: a revoked session, a
disabled user or a deleting user is rejected on the very next lookup.
"""

import sqlite3
import threading
from collections.abc import Callable
from pathlib import Path

import anyio
import pytest

from app.auth.sessions import (
    LiveSession,
    hash_token,
    lookup_media_session,
    lookup_session,
    new_session_tokens,
    revoke_session_hash,
)
from app.database.database import Database
from tests.auth_helpers import create_session, sha256_hex
from tests.database_fixtures import plain_database
from tests.owned_database import add_test_user
from tests.rows import must
from tests.sqlite_helpers import sql_rows


@pytest.fixture
def db(tmp_path: Path) -> Database:
    return plain_database(tmp_path)


def _dump(db: Database) -> str:
    conn = sqlite3.connect(db.context.database_path)
    try:
        return "\n".join(conn.iterdump())
    finally:
        conn.close()


def _lookup(db: Database, token: str) -> LiveSession | None:
    return anyio.run(lookup_session, db, token)


def _lookup_media(db: Database, media_token: str) -> LiveSession | None:
    return anyio.run(lookup_media_session, db, media_token)


# ── creation ────────────────────────────────────────────────────────────────


def test_a_session_has_two_distinct_256_bit_url_safe_tokens() -> None:
    tokens = new_session_tokens()

    assert tokens.token != tokens.media_token
    for token in (tokens.token, tokens.media_token):
        # token_urlsafe(32): 32 random bytes, 43 base64url characters.
        assert len(token) == 43
        assert set(token) <= set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")


def test_every_session_gets_fresh_tokens() -> None:
    first, second = new_session_tokens(), new_session_tokens()
    assert {first.token, first.media_token}.isdisjoint({second.token, second.media_token})


def test_the_stored_hashes_are_the_sha256_of_the_tokens() -> None:
    tokens = new_session_tokens()
    assert (tokens.token_hash, tokens.media_hash) == (
        sha256_hex(tokens.token),
        sha256_hex(tokens.media_token),
    )


# ── lookup ──────────────────────────────────────────────────────────────────


def test_a_live_api_token_resolves_to_its_user(db: Database) -> None:
    user_id = add_test_user(db, "sam")
    sql_rows(db, "UPDATE users SET is_admin = 1 WHERE id = ?", (user_id,))
    tokens = create_session(db, user_id)

    assert _lookup(db, tokens.token) == LiveSession(
        session_hash=sha256_hex(tokens.token),
        user_id=user_id,
        is_admin=True,
        is_master_admin=False,
        library_folder="sam",
    )


def test_the_lookup_carries_the_folder_the_users_row_names_at_that_lookup(db: Database) -> None:
    # The request's library folder travels with the session
    # read, so it must be read afresh each time, never remembered.
    user_id = add_test_user(db, "sam")
    tokens = create_session(db, user_id)
    assert must(_lookup(db, tokens.token)).library_folder == "sam"
    assert must(_lookup_media(db, tokens.media_token)).library_folder == "sam"

    sql_rows(db, "UPDATE users SET library_folder = 'sam-2' WHERE id = ?", (user_id,))

    assert must(_lookup(db, tokens.token)).library_folder == "sam-2"
    assert must(_lookup_media(db, tokens.media_token)).library_folder == "sam-2"


@pytest.mark.parametrize("token", ["", "unknown-token", "x" * 43])
def test_an_unknown_token_resolves_to_nothing(db: Database, token: str) -> None:
    create_session(db, add_test_user(db, "sam"))
    assert _lookup(db, token) is None


def test_the_media_token_is_not_an_api_token(db: Database) -> None:
    tokens = create_session(db, add_test_user(db, "sam"))
    assert _lookup(db, tokens.media_token) is None


def test_the_stored_hash_is_not_accepted_as_a_token(db: Database) -> None:
    tokens = create_session(db, add_test_user(db, "sam"))
    assert _lookup(db, sha256_hex(tokens.token)) is None


@pytest.mark.parametrize("column", ["disabled_at", "deleting_at"])
def test_a_disabled_or_deleting_user_is_rejected_on_the_next_lookup(
    db: Database, column: str
) -> None:
    user_id = add_test_user(db, "sam")
    tokens = create_session(db, user_id)
    assert _lookup(db, tokens.token) is not None

    # A CLI-style write from another connection, with no cache to invalidate.
    sql_rows(db, f"UPDATE users SET {column} = 5 WHERE id = ?", (user_id,))

    assert _lookup(db, tokens.token) is None


def test_one_users_flag_leaves_another_users_session_alone(db: Database) -> None:
    sam, alex = add_test_user(db, "sam"), add_test_user(db, "alex")
    sams, alexs = create_session(db, sam), create_session(db, alex)
    sql_rows(db, "UPDATE users SET disabled_at = 5 WHERE id = ?", (sam,))

    assert _lookup(db, sams.token) is None
    assert must(_lookup(db, alexs.token)).user_id == alex


def test_the_lookup_runs_off_the_event_loop_thread(
    db: Database, monkeypatch: pytest.MonkeyPatch
) -> None:
    tokens = create_session(db, add_test_user(db, "sam"))
    threads = []
    real_connect: Callable[..., sqlite3.Connection] = sqlite3.connect

    def recording_connect(*args: object, **kwargs: object) -> sqlite3.Connection:
        threads.append(threading.get_ident())
        return real_connect(*args, **kwargs)

    monkeypatch.setattr(sqlite3, "connect", recording_connect)

    async def lookup_and_report_loop_thread() -> tuple[LiveSession | None, int]:
        return await lookup_session(db, tokens.token), threading.get_ident()

    found, loop_thread = anyio.run(lookup_and_report_loop_thread)

    assert found is not None
    assert threads and loop_thread not in threads


# ── revocation ──────────────────────────────────────────────────────────────


def test_revoking_rejects_the_session_and_keeps_the_row(db: Database) -> None:
    user_id = add_test_user(db, "sam")
    tokens = create_session(db, user_id)

    revoke_session_hash(db, hash_token(tokens.token))

    assert _lookup(db, tokens.token) is None
    [(revoked_at,)] = sql_rows(db, "SELECT revoked_at FROM auth_sessions")
    assert revoked_at is not None


def test_revoking_is_idempotent_and_keeps_the_first_time(db: Database) -> None:
    tokens = create_session(db, add_test_user(db, "sam"))
    revoke_session_hash(db, hash_token(tokens.token))
    [(first,)] = sql_rows(db, "SELECT revoked_at FROM auth_sessions")
    sql_rows(db, "UPDATE auth_sessions SET revoked_at = 1")

    revoke_session_hash(db, hash_token(tokens.token))
    revoke_session_hash(db, hash_token("unknown-token"))

    assert first is not None
    assert sql_rows(db, "SELECT revoked_at FROM auth_sessions") == [(1,)]


def test_revoking_one_session_leaves_the_users_other_sessions(db: Database) -> None:
    user_id = add_test_user(db, "sam")
    first, second = create_session(db, user_id), create_session(db, user_id)

    revoke_session_hash(db, hash_token(first.token))

    assert _lookup(db, first.token) is None
    assert must(_lookup(db, second.token)).user_id == user_id


# ── media-token lookup (``?access_token=`` on media GETs) ────────────────────


def test_a_live_media_token_resolves_to_its_session_and_user(db: Database) -> None:
    user_id = add_test_user(db, "sam")
    sql_rows(db, "UPDATE users SET is_admin = 1 WHERE id = ?", (user_id,))
    tokens = create_session(db, user_id)

    # The principal names the session by its API-token hash in both cases, so
    # a logout through either token revokes the same row.
    assert _lookup_media(db, tokens.media_token) == LiveSession(
        session_hash=sha256_hex(tokens.token),
        user_id=user_id,
        is_admin=True,
        is_master_admin=False,
        library_folder="sam",
    )


@pytest.mark.parametrize("token", ["", "unknown-token", "x" * 43])
def test_an_unknown_media_token_resolves_to_nothing(db: Database, token: str) -> None:
    create_session(db, add_test_user(db, "sam"))
    assert _lookup_media(db, token) is None


def test_the_api_token_is_not_a_media_token(db: Database) -> None:
    tokens = create_session(db, add_test_user(db, "sam"))
    assert _lookup_media(db, tokens.token) is None


def test_the_stored_media_hash_is_not_accepted_as_a_media_token(db: Database) -> None:
    tokens = create_session(db, add_test_user(db, "sam"))
    assert _lookup_media(db, sha256_hex(tokens.media_token)) is None


def test_revoking_the_session_rejects_its_media_token_too(db: Database) -> None:
    user_id = add_test_user(db, "sam")
    first, second = create_session(db, user_id), create_session(db, user_id)

    revoke_session_hash(db, hash_token(first.token))

    assert _lookup_media(db, first.media_token) is None
    assert must(_lookup_media(db, second.media_token)).user_id == user_id


@pytest.mark.parametrize("column", ["disabled_at", "deleting_at"])
def test_a_disabled_or_deleting_users_media_token_is_rejected_next_lookup(
    db: Database, column: str
) -> None:
    user_id = add_test_user(db, "sam")
    tokens = create_session(db, user_id)
    assert _lookup_media(db, tokens.media_token) is not None

    sql_rows(db, f"UPDATE users SET {column} = 5 WHERE id = ?", (user_id,))

    assert _lookup_media(db, tokens.media_token) is None


def test_the_media_lookup_runs_off_the_event_loop_thread(
    db: Database, monkeypatch: pytest.MonkeyPatch
) -> None:
    tokens = create_session(db, add_test_user(db, "sam"))
    threads = []
    real_connect: Callable[..., sqlite3.Connection] = sqlite3.connect

    def recording_connect(*args: object, **kwargs: object) -> sqlite3.Connection:
        threads.append(threading.get_ident())
        return real_connect(*args, **kwargs)

    monkeypatch.setattr(sqlite3, "connect", recording_connect)

    async def lookup_and_report_loop_thread() -> tuple[LiveSession | None, int]:
        return await lookup_media_session(db, tokens.media_token), threading.get_ident()

    found, loop_thread = anyio.run(lookup_and_report_loop_thread)

    assert found is not None
    assert threads and loop_thread not in threads
