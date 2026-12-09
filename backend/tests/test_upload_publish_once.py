"""One ``UploadPublisher`` is built at start-up and shared: recovery is given
it, and so is the importer. Recovery runs with it also when the commit worker
is switched off."""

import pytest
from fastapi.testclient import TestClient

from app.services import upload_commit as upload_commit_mod
from app.services import upload_recovery
from app.services.upload_publish import UploadPublisher
from tests.conftest import ConfigureApp
from tests.test_upload_commit_app import FakeCommit

ON = {"ENABLE_UPLOAD_COMMIT_WORKER": "true"}
OFF = {"ENABLE_UPLOAD_COMMIT_WORKER": "false"}


@pytest.fixture
def recovery_calls(monkeypatch: pytest.MonkeyPatch) -> list[dict[str, object]]:
    calls: list[dict[str, object]] = []
    monkeypatch.setattr(
        upload_recovery,
        "reconcile_upload_commits",
        lambda database, **kwargs: calls.append(kwargs),
    )
    return calls


def test_recovery_and_the_importer_hold_the_one_publisher(
    configure_app: ConfigureApp,
    monkeypatch: pytest.MonkeyPatch,
    recovery_calls: list[dict[str, object]],
) -> None:
    FakeCommit.instances, FakeCommit.events = [], []
    monkeypatch.setattr(upload_commit_mod, "UploadCommitWorker", FakeCommit)

    with TestClient(configure_app(env=ON).app) as c:
        worker = FakeCommit.instances[0]
        publisher = c.app.state.upload_publisher

        assert isinstance(publisher, UploadPublisher)
        assert [call["publisher"] for call in recovery_calls] == [publisher]
        assert worker.kwargs["after_prepared"] is publisher


def test_recovery_runs_with_the_publisher_when_the_commit_worker_is_off(
    configure_app: ConfigureApp, recovery_calls: list[dict[str, object]]
) -> None:
    with TestClient(configure_app(env=OFF).app) as c:
        publisher = c.app.state.upload_publisher

        assert isinstance(publisher, UploadPublisher)
        assert [call["publisher"] for call in recovery_calls] == [publisher]
