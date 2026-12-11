"""The app wires the publisher into the commit worker (its steps run after
``prepared``; after the commit the app's ``IdentityWakeup`` notifies the
normal cache/prefetch machinery), and a commit accepted through the API ends
``imported`` with a track the owner can read. The worker is driven with
``process_one`` (no thread), built from the kwargs the app passed."""

import uuid

import pytest
from fastapi.testclient import TestClient

from app.services import audio_identity
from app.services.upload_commit import UploadCommitWorker
from app.services.upload_publish import UploadPublisher
from tests.conftest import ConfigureApp, OpenAppClient
from tests.upload_commit_fixtures import FakeArt, FakeExact, FakeTagWriter, ready_item
from tests.upload_validation_fixtures import FakeProbe, FakeRegistry
from tests.worker_app_fixtures import FakeCommit

ON = {"ENABLE_UPLOAD_COMMIT_WORKER": "true"}


@pytest.fixture(autouse=True)
def tool_version_cache(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(audio_identity, "_tool_versions_cache", "ffmpeg test")


def test_the_worker_publishes_through_the_apps_publisher(
    configure_app: ConfigureApp, fake_commit: type[FakeCommit]
) -> None:
    with TestClient(configure_app(env=ON, encoders=()).app) as c:
        worker = fake_commit.instances[0]
        publisher = worker.kwargs["after_prepared"]
        state = c.app.state
        assert isinstance(publisher, UploadPublisher)
        assert publisher._identity_signal is state.identity_wakeup
        assert publisher._cover_art is state.cover_art_manager
        assert publisher._fingerprinter_present == (state.fingerprinter is not None)
        assert publisher._uploads_root == state.upload_receipt.uploads_root
        assert publisher._music_library_dir == state.settings.music_library_dir.resolve()
        assert publisher._database is state.database


def test_a_commit_accepted_through_the_api_ends_imported(
    open_app_client: OpenAppClient, fake_commit: type[FakeCommit]
) -> None:
    with open_app_client(env=ON, encoders=()) as c:
        state = c.app.state
        fake = fake_commit.instances[0]
        staged = ready_item(
            state.database, state.upload_receipt.uploads_root, owner_id=state.admin_user_id
        )
        op = str(uuid.uuid4())
        r = c.post(
            f"/tracks/uploads/items/{staged['item_uuid']}/commit",
            json={
                "operation_uuid": op,
                "base_review_version": 0,
                "edits": {"title": "Published"},
                "write_tags": False,
                "acknowledged_duplicates": {"library_tracks": [], "staged_items": []},
            },
        )
        assert r.status_code == 202, r.text

        kwargs = {
            **fake.kwargs,
            "probe": FakeProbe(),
            "compute_exact": FakeExact(),
            "write_tags": FakeTagWriter(),
            "extract_art": FakeArt(None),
            "registry": FakeRegistry(),
        }
        assert UploadCommitWorker(state.database, **kwargs).process_one() == "imported"

        item = c.get(f"/tracks/uploads/items/{staged['item_uuid']}").json()
        assert item["state"] == "imported"
        track = c.get(f"/tracks/{item['result_track_uuid']}")
        assert track.status_code == 200, track.text
        assert track.json()["metadata"]["title"] == "Published"
        assert (
            c.post(
                f"/tracks/uploads/items/{staged['item_uuid']}/commit",
                json={
                    "operation_uuid": op,
                    "base_review_version": 0,
                    "edits": {"title": "Published"},
                    "write_tags": False,
                    "acknowledged_duplicates": {"library_tracks": [], "staged_items": []},
                },
            ).status_code
            == 200
        )
