"""One started app shared by the tests of a module whose tests write rows.

``start_shared_app(stack, root)`` starts and logs in one app on ``root`` and
keeps a copy of its database as it stood once started; the caller's
``ExitStack`` shuts the app down. ``restored_after(shared)`` wraps one test:
afterwards it puts back the whole database (from that copy, every table), the
client's headers and cookies and the app's dependency overrides.

It does not put back anything else: the in-memory state of the app's services
(``app.state`` holders, module-level caches) and files written under the root
stay as the test left them. Each adopter puts back its own, or keeps the tests
that change such state on an app of their own."""

import contextlib
import sqlite3
from collections.abc import Iterable, Iterator, Mapping
from dataclasses import dataclass
from pathlib import Path

import httpx
import pytest

from app.services import audio_identity
from tests.conftest import (
    AppClient,
    _configure_app_at,
    _default_process_list,
    _logged_in_client,
    _stop_background_writers,
)

TOOL_VERSIONS = "ffmpeg test"
# How long the put-back waits for the database's write lock before it fails the
# test that left it held.
PUT_BACK_LOCK_WAIT_S = 5.0
STILL_LOCKED = (
    "the shared app's database is still locked by the test that just ran: it left "
    "a transaction open"
)


@dataclass
class SharedApp:
    client: AppClient
    root: Path
    snapshot: sqlite3.Connection


def start_shared_app(
    stack: contextlib.ExitStack,
    root: Path,
    *,
    env: Mapping[str, str] | None = None,
    encoders: Iterable[str] | None = None,
) -> SharedApp:
    """Start and log in one app on ``root``; the start-up environment and working
    directory are put back once it has started. The app runs without its work
    monitor's and its size pass's threads (the monitor's one measurement is
    taken before the start copy); a test of the monitor or of the size pass
    asks for ``app_client``."""
    with pytest.MonkeyPatch.context() as patch:
        _default_process_list(patch)
        patch.setattr(audio_identity, "_tool_versions_cache", TOOL_VERSIONS)
        main = _configure_app_at(root, patch, env=env, encoders=encoders)
        client = stack.enter_context(_logged_in_client(main, env or {}))
        _stop_background_writers(client)
    snapshot = sqlite3.connect(":memory:")
    stack.callback(snapshot.close)
    live = sqlite3.connect(client.app.state.database.context.database_path)
    try:
        live.backup(snapshot)
    finally:
        live.close()
    return SharedApp(client, root, snapshot)


@contextlib.contextmanager
def restored_after(shared: SharedApp) -> Iterator[AppClient]:
    """Yield the shared client for one test; then put back its headers, cookies,
    dependency overrides and the whole database as it stood once started."""
    client = shared.client
    headers = client.headers.copy()
    cookies = httpx.Cookies(client.cookies)
    overrides = dict(client.app.dependency_overrides)
    try:
        with pytest.MonkeyPatch.context() as patch:
            patch.setattr(audio_identity, "_tool_versions_cache", TOOL_VERSIONS)
            yield client
    finally:
        client.headers = headers
        client.cookies = cookies
        client.app.dependency_overrides.clear()
        client.app.dependency_overrides.update(overrides)
        live = sqlite3.connect(
            client.app.state.database.context.database_path, timeout=PUT_BACK_LOCK_WAIT_S
        )
        try:
            try:
                live.execute("BEGIN IMMEDIATE")
            except sqlite3.OperationalError:
                pytest.fail(STILL_LOCKED, pytrace=False)
            live.rollback()
            shared.snapshot.backup(live)
        finally:
            live.close()
