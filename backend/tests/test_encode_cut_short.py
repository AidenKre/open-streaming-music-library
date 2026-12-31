"""An encode that is clearly shorter than its song is made once more: a read error of the music
disk ends the song early for the tool, which reports no error."""

import json
from collections.abc import Iterator
from pathlib import Path

import pytest

from app.library import Library
from app.models import Track, TrackMetaData
from app.services import metadata
from app.services.encoded_cache import EncodedCache, EncodedCacheContext
from app.services.encoder_coordinator import EncoderCoordinator
from app.services.ffmpeg_runner import CaptureResult
from app.services.track_locks import TrackLocks
from app.services.track_source import (
    TrackSourceError,
    live_source_audio,
    live_source_path,
    live_track_owner,
    open_track_source,
)
from tests.database_fixtures import make_db


class _Songs:
    """A library whose encoder writes the next of ``copies`` at each run: the length its copy
    states, "unstated" for none, None for a run that fails."""

    def __init__(self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
        self.folder = tmp_path / "music"
        self.folder.mkdir()
        self.db = make_db(tmp_path)
        self.library = Library(self.db, self.db.owner_id, root=self.folder)
        self.cache = EncodedCache(EncodedCacheContext(tmp_path / "cache", 10_000_000))
        self.copies: Iterator[str | None] = iter(())
        self.runs = 0
        self.changed_during: set[int] = set()
        self.coordinator = EncoderCoordinator(
            cache=self.cache,
            source_lookup=lambda uuid_id: live_source_path(self.db, uuid_id),
            workers=1,
            transcode_fn=self._encode,
            owner_lookup=lambda uuid_id: live_track_owner(self.db, uuid_id),
            stored_audio_lookup=lambda uuid_id: live_source_audio(self.db, uuid_id),
        )
        monkeypatch.setattr(metadata, "run_capture", self._probe)

    def _encode(self, source: Path, copy: Path, bitrate: int, options: object = None) -> bool:
        self.runs += 1
        if self.runs in self.changed_during:
            source.write_bytes(source.read_bytes() + b"more")
        length = next(self.copies)
        if length is not None:
            copy.write_text(f"{length} run {self.runs}")
        return length is not None

    def _probe(self, cmd: list[str], **_: object) -> CaptureResult:
        length = Path(cmd[-1]).read_text().split()[0]
        stream = {"codec_type": "audio", "codec_name": "aac"}
        if length != "unstated":
            stream["duration"] = length
        return CaptureResult(0, json.dumps({"streams": [stream]}).encode(), "")

    def add(self, name: str, length: float | None, *copies: str | None) -> str:
        """A song of ``length`` seconds, whose next encodes give ``copies``."""
        path = self.folder / f"{name}.flac"
        path.write_bytes(b"audio")
        track = Track(
            file_path=path,
            metadata=TrackMetaData(title=name, codec="flac", duration=length, bitrate_kbps=900.0),
        )
        assert self.db.add_track(track)
        self.copies = iter(copies)
        self.runs = 0
        return track.uuid_id

    def play(self, uuid_id: str) -> str:
        opened = open_track_source(
            self.library, uuid_id, "128", coordinator=self.coordinator, track_locks=TrackLocks()
        )
        with opened.file as copy:
            return copy.read().decode()

    def prefetch(self, uuid_id: str) -> None:
        self.coordinator.enqueue_prefetch([uuid_id], "128")
        self.coordinator.drain()


@pytest.fixture
def songs(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Iterator[_Songs]:
    songs = _Songs(tmp_path, monkeypatch)
    yield songs
    songs.coordinator.shutdown()


def test_a_copy_that_lacks_the_end_of_its_song_is_made_again_and_the_whole_one_plays(
    songs: _Songs,
) -> None:
    song = songs.add("Airbag", 200.0, "90.0", "200.0")

    assert songs.play(song) == "200.0 run 2"

    assert songs.play(song) == "200.0 run 2"
    assert songs.runs == 2


def test_a_prefetched_copy_is_measured_against_its_song_too(songs: _Songs) -> None:
    song = songs.add("Airbag", 200.0, "90.0", "200.0")

    songs.prefetch(song)

    assert songs.play(song) == "200.0 run 2"


def test_a_second_copy_that_is_as_short_is_kept(songs: _Songs) -> None:
    song = songs.add("Lucky", 200.0, "90.0", "90.0", "200.0")

    assert songs.play(song) == "90.0 run 2"

    assert songs.play(song) == "90.0 run 2"
    assert songs.runs == 2


def test_only_a_copy_more_than_a_second_short_is_made_again(songs: _Songs) -> None:
    runs = {}
    for name, length, copy in [
        ("half a second short", 200.0, "199.5"),
        ("a second short", 200.0, "199.0"),
        ("a little more", 200.0, "198.9"),
        ("longer", 200.0, "200.1"),
        ("song of unknown length", None, "90.0"),
        ("copy of unknown length", 200.0, "unstated"),
    ]:
        songs.play(songs.add(name, length, copy, "200.0"))
        runs[name] = songs.runs

    assert runs == {
        "half a second short": 1,
        "a second short": 1,
        "a little more": 2,
        "longer": 1,
        "song of unknown length": 1,
        "copy of unknown length": 1,
    }


def test_a_short_copy_is_not_kept_when_the_second_encode_fails(songs: _Songs) -> None:
    song = songs.add("Let Down", 200.0, "90.0", None, "200.0")

    with pytest.raises(TrackSourceError):
        songs.play(song)

    assert songs.play(song) == "200.0 run 3"


def test_a_song_that_changed_during_a_short_encode_starts_over_with_two_encodes(
    songs: _Songs,
) -> None:
    song = songs.add("No Surprises", 200.0, "90.0", "80.0", "200.0")
    songs.changed_during = {1}

    assert songs.play(song) == "200.0 run 3"
