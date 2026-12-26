"""A lossless file is converted for every preset, also one its own bitrate is not
above: a device may not play its codec. An MP3 or AAC file is then sent as it is."""

from pathlib import Path
from typing import NoReturn

import pytest

from app.models.track import Track
from app.services.encoder_coordinator import EncoderCoordinator
from app.services.ffmpeg_runner import NO_OPTIONS, ToolOptions
from tests.batch_edit_rig import Rig
from tests.conftest import AppClient
from tests.rows import must, track_of

LOW = [("alac", ".m4a"), ("flac", ".flac"), ("pcm_u8", ".wav"), ("mp3", ".mp3"), ("aac", ".m4a")]


class PresetRig(Rig):
    """The app's encoder with a stand-in for its tool. A probe would fail the test:
    the library knows the bitrate of every track here."""

    def __init__(self, client: AppClient, tmp_path: Path, patch: pytest.MonkeyPatch) -> None:
        super().__init__(client, tmp_path)
        self.encoder: EncoderCoordinator = client.app.state.encoder_coordinator
        self.converted: list[str] = []
        patch.setattr(self.encoder, "transcode_fn", self._encode)
        patch.setattr("app.services.encoder_coordinator.get_audio_bitrate_kbps", self._no_probe)

    def _encode(
        self, source: Path, dest: Path, bitrate: int, options: ToolOptions = NO_OPTIONS
    ) -> bool:
        self.converted.append(source.stem)
        dest.write_bytes(b"encoded")
        return True

    @staticmethod
    def _no_probe(path: Path, **_options: object) -> int:
        raise AssertionError(f"{path.name} was probed")

    def add_low(self) -> dict[str, Track]:
        """By codec, a track of 300 kbps; its title and its file are named for the codec."""
        tracks = {}
        for codec, suffix in LOW:
            path = self.folder / f"{codec}{suffix}"
            track = track_of(path, codec, codec=codec, bitrate_kbps=300.0, write=b"original")
            assert self.db.add_track(track, owner_id=self.owner)
            tracks[codec] = track
        return tracks


@pytest.fixture
def rig(app_client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> PresetRig:
    return PresetRig(app_client, tmp_path, monkeypatch)


def test_a_stream_converts_a_lossless_file_of_a_low_bitrate_and_sends_a_lossy_one(
    rig: PresetRig,
) -> None:
    sent = {}
    for codec, track in rig.add_low().items():
        response = rig.client.get(f"/tracks/{track.uuid_id}/stream", params={"quality": "320"})
        sent[codec] = (response.headers["X-Audio-Codec"], response.content)

    assert sent == {
        "alac": ("aac", b"encoded"),
        "flac": ("aac", b"encoded"),
        "pcm_u8": ("aac", b"encoded"),
        "mp3": ("mp3", b"original"),
        "aac": ("aac", b"original"),
    }


def test_a_stream_judges_the_file_by_the_row_it_has_read_and_asks_the_library_no_more(
    rig: PresetRig, monkeypatch: pytest.MonkeyPatch
) -> None:
    def asked(uuid_id: str) -> NoReturn:
        raise AssertionError(f"the library was asked about {uuid_id} again")

    monkeypatch.setattr(rig.encoder, "stored_audio_lookup", asked)
    tracks = rig.add_low()

    for codec, content in [("mp3", b"original"), ("flac", b"encoded")]:
        stream = f"/tracks/{tracks[codec].uuid_id}/stream"
        assert rig.client.get(stream, params={"quality": "320"}).content == content


@pytest.mark.parametrize("ahead", ["prefetch", "warm-up"])
def test_files_prepared_ahead_follow_the_same_rule(rig: PresetRig, ahead: str) -> None:
    tracks = rig.add_low()
    if ahead == "prefetch":
        for track in tracks.values():
            rig.encoder.enqueue_prefetch(track.uuid_id, "320")
    else:
        rig.encoder.set_default_quality("320")

    assert must(rig.encoder.pool).wait_idle(30)
    rig.encoder.drain()

    assert sorted(rig.converted) == ["alac", "flac", "pcm_u8"]
