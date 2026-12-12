"""The jobs API tests' setup: the conversion request as they send it, and a client
whose encoder pool is held so a job stays queued until a test runs it."""

from collections.abc import Callable, Iterable
from typing import Any, Protocol

import httpx
import pytest
from fastapi.testclient import TestClient

from app.services.work_pool import Slot

_ALL_CODECS = frozenset({"aac", "alac", "flac", "mp3"})


class AppClient(Protocol):
    app: Any


class HeldClient(TestClient):
    held: "_HeldCoordinator"


@pytest.fixture
def jobs_client(app_client: TestClient) -> TestClient:
    return app_client


class _HeldCoordinator:
    """Stands in for the encoder pool: records submissions so jobs stay
    'queued' until a test runs them explicitly (no race with a real worker)."""

    def __init__(self) -> None:
        self.submitted = []

    def submit_conversion(self, fn: Callable[[Slot], None]) -> None:
        self.submitted.append((fn, (object(),), {}))  # run with a stand-in slot

    def run_last(self) -> None:
        fn, args, kwargs = self.submitted[-1]
        fn(*args, **kwargs)


def _hold_worker(
    client: AppClient, encoders: Iterable[str] | None = _ALL_CODECS
) -> _HeldCoordinator:
    orchestrator = client.app.state.conversion_orchestrator
    held = _HeldCoordinator()
    orchestrator.encoder_coordinator = held
    if encoders is not None:
        orchestrator.available_encoders = frozenset(encoders)
    return held


@pytest.fixture
def held_client(jobs_client: HeldClient) -> HeldClient:
    held = _hold_worker(jobs_client)
    jobs_client.held = held
    return jobs_client


def _post_job(
    client: TestClient,
    uuid_id: str,
    target_codec: str,
    base_revision: int | None,
    target_bitrate_kbps: int | None = None,
    **overrides: str,
) -> httpx.Response:
    body = {
        "type": "conversion",
        "uuid_id": uuid_id,
        "params": {"target_codec": target_codec, "target_bitrate_kbps": target_bitrate_kbps},
        "base_revision": base_revision,
    }
    body.update(overrides)
    return client.post("/jobs", json=body)
