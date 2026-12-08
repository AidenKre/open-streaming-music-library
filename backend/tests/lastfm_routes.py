"""Helpers for the Last.fm route tests: a started app whose Last.fm
holder talks to the in-process fake (never to Last.fm), fake clocks, a second
signed-in user and direct row seeding.

``open_lastfm_app(open_app_client, env)`` yields a client logged in as the
master admin. ``install(client, fake)`` replaces ``app.state.lastfm_accounts``
with one built on the app's own ``app.state.lastfm`` state and config, the
fake transport, a fake gate clock, a fake cooldown clock and a fixed wall
clock. Every value is made up (``tests/lastfm_secrets.py``)."""

import contextlib
import functools
import json
import sqlite3
import uuid
from dataclasses import dataclass, field

import pytest

from app.services import audio_identity
from app.services.lastfm_accounts import LastfmAccounts
from app.services.lastfm_client import LastfmClient
from app.services.lastfm_crypto import encrypt
from app.services.lastfm_gate import LastfmGate
from app.services.lastfm_outbox import install_scrobble_outbox
from app.services.user_cooldown import UserCooldown
from tests import lastfm_secrets as planted
from tests.auth_helpers import create_session
from tests.conftest import bearer
from tests.lastfm_fake import FakeClock, FakeLastfm
from tests.lastfm_secrets import LASTFM_ENV, valid_env
from tests.lastfm_sender_rig import WallClock, execute
from tests.owned_database import add_test_user
from tests.shared_app import restored_after, start_shared_app

BASE = "/settings/integrations/lastfm"
DAY_MS = 86_400_000
TOKEN_LIFETIME_MS = 600_000


@dataclass
class Rig:
    client: object
    fake: FakeLastfm
    gate_clock: FakeClock
    cooldown_clock: FakeClock
    wall: WallClock
    accounts: LastfmAccounts
    dropped: list = field(default_factory=list)
    noticed: list = field(default_factory=list)  # (owner, track_uuid) per Now Playing put

    @property
    def db(self):
        return self.client.app.state.database

    @property
    def state(self):
        return self.client.app.state.lastfm


class RecordingNotices:
    """Stands in for the sender's Now Playing notices: records puts and
    drops, and is attached like one a running sender listens to."""

    attached = True

    def __init__(self, dropped: list, noticed: list):
        self.dropped, self.noticed = dropped, noticed

    def put(self, owner_id, track_uuid) -> None:
        self.noticed.append((owner_id, track_uuid))

    def drop(self, owner_id) -> None:
        self.dropped.append(owner_id)


def clean_env(monkeypatch):
    for name in LASTFM_ENV:
        monkeypatch.delenv(name, raising=False)


@pytest.fixture(autouse=True)
def clean_lastfm_env(monkeypatch):
    """Every test of a module that imports this starts with no Last.fm variable
    in the process environment."""
    clean_env(monkeypatch)


@pytest.fixture
def lastfm_app_client(open_app_client, clean_lastfm_env, monkeypatch):
    """``open_app_client`` for a test of the Last.fm routes: no encoder is
    probed (nothing here converts) and the tool versions the identity code reads
    are fixed, so no start looks for ffmpeg. Same keyword overrides; each caller
    closes the context it opens."""
    monkeypatch.setattr(audio_identity, "_tool_versions_cache", "ffmpeg test")
    return functools.partial(open_app_client, encoders=())


ENVS = {
    "off": {},
    "running": valid_env(),
    # An invalid gap leaves the server stopped at startup (no config held).
    "stopped": valid_env(LASTFM_MIN_REQUEST_GAP_S="0"),
}


def install(client, fake: FakeLastfm | None = None) -> Rig:
    fake = fake or FakeLastfm()
    state = client.app.state.lastfm
    config = state.config
    gate_clock = FakeClock()
    cooldown_clock = FakeClock()
    wall = WallClock()
    dropped: list = []
    noticed: list = []
    lastfm_client = gate = None
    if config is not None:
        lastfm_client = LastfmClient(config, transport=fake.transport, clock=gate_clock)
        gate = LastfmGate(
            state, gap_s=config.min_request_gap_s, clock=gate_clock, wait=gate_clock.wait
        )
    accounts = LastfmAccounts(
        state,
        client=lastfm_client,
        gate=gate,
        cooldown=UserCooldown(clock=cooldown_clock),
        now_ms=wall,
        notices=RecordingNotices(dropped, noticed),
    )
    replaced = getattr(client.app.state, "lastfm_accounts", None)
    if replaced is not None and replaced.client is not None:
        replaced.client.close()  # the startup client is never used by a test
    client.app.state.lastfm_accounts = accounts
    return Rig(client, fake, gate_clock, cooldown_clock, wall, accounts, dropped, noticed)


@contextlib.contextmanager
def open_rig(open_app_client, server_state: str = "running", fake: FakeLastfm | None = None):
    with open_app_client(env=ENVS[server_state]) as client:
        yield install(client, fake)


@pytest.fixture(scope="module")
def lastfm_apps(tmp_path_factory):
    """``app_for(server_state)``: one started app per server state of ``ENVS``
    for the module, started the first time a state is asked for; all of them
    are shut down at the module's end. ``app_for.drop(server_state)`` shuts one
    down at once, so the next ask starts a fresh one.

    The lazy start decides what no test checks: a test that reads what an app
    logs while it starts (a secret in a start-up line) does not use these apps;
    it takes an app of its own (``open_rig``), started after it set its log
    level, so every run of it sees the start-up lines."""
    with contextlib.ExitStack() as module_stack:
        apps = {}

        def app_for(server_state: str):
            if server_state not in apps:
                app_stack = contextlib.ExitStack()
                module_stack.callback(app_stack.close)
                apps[server_state] = (
                    start_shared_app(
                        app_stack,
                        tmp_path_factory.mktemp(f"lastfm-{server_state}"),
                        env=ENVS[server_state],
                        encoders=(),
                    ),
                    app_stack,
                )
            return apps[server_state][0]

        def drop(server_state: str) -> None:
            _app, app_stack = apps.pop(server_state)
            app_stack.close()

        app_for.drop = drop
        yield app_for


@contextlib.contextmanager
def shared_rig(lastfm_apps, server_state: str = "running", fake: FakeLastfm | None = None):
    """``open_rig`` on the module's shared app of ``server_state``: the database,
    headers, cookies and overrides are put back after the test and ``install``
    builds the accounts afresh. The scrobble outbox's history hook is installed
    for this app before the test (it is one registration for the whole process,
    which any other app's start or shutdown changes). A test that moves the
    Last.fm service (a stop) needs its own app: when one did, this app is shut
    down and dropped so the next test starts a fresh one, and a test that
    otherwise passed fails here."""
    shared = lastfm_apps(server_state)
    state = shared.client.app.state.lastfm
    service = state.service

    def moved() -> bool:
        if state.service is service:
            return False
        lastfm_apps.drop(server_state)
        return True

    try:
        with restored_after(shared) as client:
            rig = install(client, fake)
            install_scrobble_outbox(state, now_ms=rig.wall)
            yield rig
    except BaseException:
        moved()
        raise
    if moved():
        pytest.fail(
            f"a test on the shared {server_state} app moved the Last.fm service to"
            f" {state.service.value}; it needs its own app (open_rig)",
            pytrace=False,
        )


def admin_id(rig: Rig) -> int:
    return _one(rig, "SELECT id FROM users WHERE username = 'admin'")[0]


def second_user(rig: Rig, username: str = "bea") -> tuple[int, dict]:
    """Another user and the headers of a session of theirs."""
    uid = add_test_user(rig.db, username)
    return uid, bearer(create_session(rig.db, uid).token)


def rows(rig: Rig, sql: str, params=()) -> list:
    conn = sqlite3.connect(rig.db.context.database_path)
    try:
        return conn.execute(sql, params).fetchall()
    finally:
        conn.close()


def _one(rig, sql, params=()):
    [row] = rows(rig, sql, params)
    return row


def enc(value: str) -> str:
    return encrypt(planted.CREDENTIAL_KEY, value)


def seed_token(
    rig: Rig, owner: int, *, token: str = planted.TOKEN, expires_at: int | None = None
) -> str:
    """Store a pending token for ``owner``; returns its ciphertext."""
    token_enc = enc(token)
    expires = rig.wall.ms + TOKEN_LIFETIME_MS if expires_at is None else expires_at
    rig.db.store_lastfm_pending_token(token_enc, expires, rig.wall.ms - 1, owner_id=owner)
    return token_enc


def seed_connection(
    rig: Rig,
    owner: int,
    *,
    account: str = "alpha",
    session_key: str = planted.SESSION_KEY,
    opted_in: bool = False,
    needs_reconnect: bool = False,
) -> str:
    """A bound connection for ``owner``; returns its connection_id."""
    token_enc = seed_token(rig, owner, token=f"seed-{uuid.uuid4().hex}")
    connection_id = str(uuid.uuid4())
    rig.db.bind_lastfm_session(
        token_enc,
        account_name=account,
        session_key_enc=enc(session_key),
        new_connection_id=connection_id,
        now=rig.wall.ms - 1,
        owner_id=owner,
    )
    execute(
        rig,
        "UPDATE lastfm_connections SET opted_in = ?, needs_reconnect = ? WHERE owner_id = ?",
        (int(opted_in), int(needs_reconnect), owner),
    )
    return connection_id


def seed_outbox(
    rig: Rig,
    owner: int,
    *,
    status: str = "pending",
    code: str | None = None,
    done_at: int | None = None,
    listened_at_s: int = 1_799_000_000,
    artist: str = "Artist",
    track: str = "Track",
) -> str:
    event_uuid = str(uuid.uuid4())
    payload = json.dumps({"artist": artist, "track": track, "timestamp": listened_at_s})
    execute(
        rig,
        "INSERT INTO scrobble_outbox (event_uuid, owner_id, payload, listened_at_s, status,"
        " result_code, attempts, alone, created_at, done_at) VALUES (?, ?, ?, ?, ?, ?, 0, 0, ?, ?)",
        (event_uuid, owner, payload, listened_at_s, status, code, rig.wall.ms - 10, done_at),
    )
    return event_uuid


def connection_row(rig: Rig, owner: int) -> dict | None:
    return rig.db.get_lastfm_connection(owner_id=owner)
