"""The jobs API tests' setup: the conversion request as they send it, and a client
whose encoder pool is held so a job stays queued until a test runs it."""

import pytest

_ALL_CODECS = frozenset({"aac", "alac", "flac", "mp3"})


@pytest.fixture
def jobs_client(app_client):
    return app_client


class _HeldCoordinator:
    """Stands in for the encoder pool: records submissions so jobs stay
    'queued' until a test runs them explicitly (no race with a real worker)."""

    def __init__(self):
        self.submitted = []

    def submit_conversion(self, fn):
        self.submitted.append((fn, (object(),), {}))  # run with a stand-in slot

    def run_last(self):
        fn, args, kwargs = self.submitted[-1]
        fn(*args, **kwargs)


def _hold_worker(client, encoders=_ALL_CODECS) -> _HeldCoordinator:
    orchestrator = client.app.state.conversion_orchestrator
    held = _HeldCoordinator()
    orchestrator.encoder_coordinator = held
    if encoders is not None:
        orchestrator.available_encoders = frozenset(encoders)
    return held


@pytest.fixture
def held_client(jobs_client):
    held = _hold_worker(jobs_client)
    jobs_client.held = held
    return jobs_client


def _post_job(client, uuid_id, target_codec, base_revision, target_bitrate_kbps=None, **overrides):
    body = {
        "type": "conversion",
        "uuid_id": uuid_id,
        "params": {"target_codec": target_codec, "target_bitrate_kbps": target_bitrate_kbps},
        "base_revision": base_revision,
    }
    body.update(overrides)
    return client.post("/jobs", json=body)
