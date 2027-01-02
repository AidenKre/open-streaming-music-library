"""The cache generation is captured *before* the track
row is resolved. ``EncoderCoordinator.capture_generation`` returns a token
holding the target cache and its generation; ``encode_for_stream(...,
generation=token)`` then drops an encode whose uuid was evicted after the
capture, even when the eviction landed before the encode itself began."""

from collections.abc import Callable
from pathlib import Path

import pytest

from app.services.encoder_coordinator import EncoderCoordinator, SourceChanged
from app.services.ffmpeg_runner import NO_OPTIONS, ToolLane, ToolOptions
from tests.encoder_pool_fixtures import (
    ADMIN_OWNER,
    make_encoder,
    # Reason: The import alone applies this autouse fixture to the module.
    stop_every_encoder_pool,  # noqa: F401
)

SAM = 2


def test_an_eviction_after_the_capture_drops_the_encode(tmp_path: Path) -> None:
    c = make_encoder(tmp_path)
    token = c.capture_generation("s", "128", owner_id=SAM)
    c.cache.remove_all_for_uuid("s")  # a conversion replaced the master meanwhile

    with pytest.raises(SourceChanged):
        c.encode_for_stream(
            "s",
            "128",
            source_path=tmp_path / "source.flac",
            owner_id=SAM,
            generation=token,
            held=ToolLane.PLAYBACK,
        )

    assert not c.cache.has("s", "128")


def test_without_an_eviction_the_token_encode_is_cached(tmp_path: Path) -> None:
    c = make_encoder(tmp_path)
    token = c.capture_generation("s", "128", owner_id=SAM)

    result = c.encode_for_stream(
        "s",
        "128",
        source_path=tmp_path / "source.flac",
        owner_id=SAM,
        generation=token,
        held=ToolLane.PLAYBACK,
    )

    assert result is not None and result.transcoded
    assert c.cache.has("s", "128")


def test_the_token_names_the_owners_write_tier(tmp_path: Path) -> None:
    c = make_encoder(tmp_path)
    admin_token = c.capture_generation("a", "192", owner_id=ADMIN_OWNER)
    sam_token = c.capture_generation("s", "192", owner_id=SAM)
    c.default_cache.remove_all_for_uuid("a")  # only the admin's default tier moved

    assert admin_token.moved() is True
    assert sam_token.moved() is False
    with pytest.raises(SourceChanged):
        c.encode_for_stream(
            "a",
            "192",
            source_path=tmp_path / "source.flac",
            owner_id=ADMIN_OWNER,
            generation=admin_token,
            held=ToolLane.PLAYBACK,
        )
    assert not c.default_cache.has("a", "192")


def test_a_token_reports_whether_its_generation_moved(tmp_path: Path) -> None:
    c = make_encoder(tmp_path)
    token = c.capture_generation("s", "original", owner_id=SAM)

    assert token.moved() is False
    c.cache.remove_all_for_uuid("s")
    assert token.moved() is True


def test_without_a_token_the_generation_is_still_captured_inside_the_lock(tmp_path: Path) -> None:
    # Background callers (prefetch / warm) pass no token.
    c = make_encoder(tmp_path)
    c.cache.remove_all_for_uuid("s")

    result = c.encode_for_stream("s", "128", owner_id=SAM, held=ToolLane.PLAYBACK)

    assert result is not None and c.cache.has("s", "128")


def _encodes_dropped(c: EncoderCoordinator, _source: Path) -> None:
    c.cache.remove_all_for_uuid("s")


def _another_file(_c: EncoderCoordinator, source: Path) -> None:
    source.write_bytes(b"converted")


def _moved_away(_c: EncoderCoordinator, source: Path) -> None:
    source.unlink()


@pytest.mark.parametrize("replace", [_encodes_dropped, _another_file, _moved_away])
def test_an_encode_that_fails_because_the_song_was_replaced_says_that_it_changed(
    tmp_path: Path, replace: Callable[[EncoderCoordinator, Path], None]
) -> None:
    def transcode(
        source: Path, dest: Path, _bitrate: int, options: ToolOptions = NO_OPTIONS
    ) -> bool:
        dest.write_bytes(b"half an enc")
        replace(c, source)
        return False

    c = make_encoder(tmp_path, transcode_fn=transcode)

    with pytest.raises(SourceChanged):
        c.encode_for_stream("s", "128", owner_id=SAM, held=ToolLane.PLAYBACK)

    assert list(tmp_path.rglob("*.m4a")) == []
