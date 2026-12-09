"""Shared opt-in pytest fixtures for new upload tests (older files still
define their own copies). A test module imports the ones it uses::

    from tests.upload_test_fixtures import music, uploads_root  # noqa: F401

Nothing here is in ``conftest.py``. The plain helpers stay in the five
``upload_*_fixtures.py`` modules.
"""

from collections.abc import Callable, Iterator
from contextlib import AbstractContextManager
from pathlib import Path
from typing import Any, Protocol, TypedDict, Unpack

import httpx
import pytest

from tests.auth_helpers import create_session
from tests.conftest import AppClient as StartedClient
from tests.conftest import bearer
from tests.owned_database import OwnedTestDatabase, add_test_user
from tests.upload_recovery_fixtures import World
from tests.upload_validation_fixtures import StageOptions, stage_item

NOW = 1_700_000_000


class PostOptions(TypedDict, total=False):
    headers: dict[str, str]


class BatchFlags(TypedDict, total=False):
    auto_import: bool


class AppClient(Protocol):
    app: Any


class ApiClient(AppClient, Protocol):
    get: Callable[..., httpx.Response]
    post: Callable[..., httpx.Response]
    delete: Callable[..., httpx.Response]


OpenAppClient = Callable[..., AbstractContextManager[StartedClient]]


@pytest.fixture
def music(tmp_path: Path) -> Path:
    """The music library directory with its empty ``.uploads`` staging root."""
    path = tmp_path / "music"
    (path / ".uploads").mkdir(parents=True)
    return path


@pytest.fixture
def uploads_root(music: Path) -> Path:
    """The staging root, ``music/.uploads`` (old files call it ``root``)."""
    return music / ".uploads"


@pytest.fixture
def recovery_world(db: OwnedTestDatabase, music: Path) -> World:
    """One library and its cover art over simulated restarts (old files call it
    ``world``); ``db`` is ``conftest.py``'s."""
    return World(db, music)


def pin_upload_clock[C: AppClient](client: C, now: int = NOW) -> C:
    """Make every upload row the app writes through ``client`` carry ``now``.
    Cleanup is the caller's: a client shared across functions restores its
    prior override after each one."""
    from app.routers.uploads import upload_clock  # the module the started app imported

    client.app.dependency_overrides[upload_clock] = lambda: now
    return client


@pytest.fixture
def client(
    open_app_client: OpenAppClient, monkeypatch: pytest.MonkeyPatch
) -> Iterator[StartedClient]:
    """A started app (no encoders, a fixed ffmpeg version so start-up runs no
    tool) whose upload clock is pinned to ``NOW``. The staging folders are made
    by the caller or by ``UploadApi``, so a test keeps the filesystem the app
    started with. The client's context closes the app."""
    from app.services import audio_identity

    monkeypatch.setattr(audio_identity, "_tool_versions_cache", "ffmpeg test")
    with open_app_client(encoders=()) as opened:
        yield pin_upload_clock(opened)


class Wakes:
    """A stand-in checker or worker that counts its wake-ups."""

    def __init__(self) -> None:
        self.count = 0

    def wake(self) -> None:
        self.count += 1


class UploadApi:
    """What an upload API test needs of a started app: its database, its admin
    owner and its staging root (made here), plus staging and reading an item."""

    def __init__(self, client: ApiClient) -> None:
        self.client = client
        self.db = client.app.state.database
        self.admin = client.app.state.admin_user_id
        self.root = client.app.state.upload_receipt.uploads_root
        self.root.mkdir(parents=True, exist_ok=True)

    def stage(self, **kwargs: Unpack[StageOptions]) -> dict:
        kwargs.setdefault("owner_id", self.admin)
        return stage_item(self.db, self.root, **kwargs)

    def get(self, staged: dict) -> dict:
        response = self.client.get(f"/tracks/uploads/items/{staged['item_uuid']}")
        assert response.status_code == 200, response.text
        return response.json()


def second_user(client: AppClient) -> tuple[int, dict]:
    """A second user, ``sam``, with a session: ``(user id, bearer headers)``."""
    db = client.app.state.database
    sam = add_test_user(db, "sam")
    return sam, bearer(create_session(db, sam).token)
