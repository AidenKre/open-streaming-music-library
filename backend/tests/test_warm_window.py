"""How many of the tracks named in a warm request the server prepares."""

from pathlib import Path

import pytest

from app.models import Track, TrackMetaData
from app.services import EncoderCoordinator
from app.services.encoder_coordinator import PrefetchOutcome
from tests.conftest import AppClient


@pytest.fixture
def prepared(monkeypatch: pytest.MonkeyPatch) -> list[tuple[str, str]]:
    """The (track, quality) pairs the server prepares, in order."""
    asked: list[tuple[str, str]] = []

    def enqueue(_self: EncoderCoordinator, uuids: list[str], quality: str) -> list[PrefetchOutcome]:
        asked.extend((uuid_id, quality) for uuid_id in uuids)
        return [PrefetchOutcome.QUEUED] * len(uuids)

    monkeypatch.setattr(EncoderCoordinator, "enqueue_prefetch", enqueue)
    return asked


def _tracks(client: AppClient, folder: Path, count: int) -> list[str]:
    uuids = []
    for number in range(count):
        path = folder / f"{number}.mp3"
        path.write_bytes(b"%d" % number)
        track = Track(file_path=path, metadata=TrackMetaData(title=f"T{number}", codec="mp3"))
        assert client.app.state.admin_library.add_track(track=track)
        uuids.append(track.uuid_id)
    return uuids


def test_warm__the_lookahead_or_the_count_says_how_many(
    app_client: AppClient,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    prepared: list[tuple[str, str]],
) -> None:
    monkeypatch.setattr(app_client.app.state.settings, "prefetch_lookahead", 20)
    uuids = _tracks(app_client, tmp_path, 50)

    queue = app_client.post("/tracks/warm", json={"quality": "192", "track_uuids": uuids})
    assert (queue.status_code, queue.json()["prefetch_queued"]) == (200, 20)
    assert prepared == [(uuid_id, "192") for uuid_id in uuids[:20]]

    prepared.clear()
    batch = {"quality": "128", "track_uuids": uuids[:30], "count": 30}
    downloads = app_client.post("/tracks/warm", json=batch)
    assert (downloads.status_code, downloads.json()["prefetch_queued"]) == (200, 30)
    assert prepared == [(uuid_id, "128") for uuid_id in uuids[:30]]
