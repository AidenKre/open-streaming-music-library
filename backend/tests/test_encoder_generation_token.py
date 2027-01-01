"""The cache generation is captured *before* the track
row is resolved. ``EncoderCoordinator.capture_generation`` returns a token
holding the target cache and its generation; ``encode_for_stream(...,
generation=token)`` then drops an encode whose uuid was evicted after the
capture, even when the eviction landed before the encode itself began."""

from pathlib import Path

from app.services.encoded_cache import EncodedCache
from app.services.encoder_coordinator import EncodeCause, EncoderCoordinator
from app.services.ffmpeg_runner import ToolLane
from tests.encoder_fixtures import ADMIN, SAM, build_encoder
from tests.rows import must


def _coordinator(
    tmp_path: Path,
) -> tuple[EncoderCoordinator, EncodedCache, EncodedCache, Path]:
    c = build_encoder(tmp_path)
    return c, c.cache, must(c.default_cache), tmp_path / "source.mp3"


def test_an_eviction_after_the_capture_drops_the_encode(tmp_path: Path) -> None:
    c, stream, _default, source = _coordinator(tmp_path)
    token = c.capture_generation("s", "128", owner_id=SAM)
    stream.remove_all_for_uuid("s")  # a conversion replaced the master meanwhile

    result = c.encode_for_stream(
        "s",
        "128",
        source_path=source,
        owner_id=SAM,
        generation=token,
        cause=EncodeCause.STREAM,
        held=ToolLane.PLAYBACK,
    )

    assert result is None
    assert not stream.has("s", "128")
    c.shutdown()


def test_without_an_eviction_the_token_encode_is_cached(tmp_path: Path) -> None:
    c, stream, _default, source = _coordinator(tmp_path)
    token = c.capture_generation("s", "128", owner_id=SAM)

    result = c.encode_for_stream(
        "s",
        "128",
        source_path=source,
        owner_id=SAM,
        generation=token,
        cause=EncodeCause.STREAM,
        held=ToolLane.PLAYBACK,
    )

    assert result is not None and result.transcoded
    assert stream.has("s", "128")
    c.shutdown()


def test_the_token_names_the_owners_write_tier(tmp_path: Path) -> None:
    c, _stream, default, source = _coordinator(tmp_path)
    admin_token = c.capture_generation("a", "192", owner_id=ADMIN)
    sam_token = c.capture_generation("s", "192", owner_id=SAM)
    default.remove_all_for_uuid("a")  # only the admin's default tier moved

    assert admin_token.moved() is True
    assert sam_token.moved() is False
    assert (
        c.encode_for_stream(
            "a",
            "192",
            source_path=source,
            owner_id=ADMIN,
            generation=admin_token,
            cause=EncodeCause.STREAM,
            held=ToolLane.PLAYBACK,
        )
        is None
    )
    assert not default.has("a", "192")
    c.shutdown()


def test_a_token_reports_whether_its_generation_moved(tmp_path: Path) -> None:
    c, stream, _default, _source = _coordinator(tmp_path)
    token = c.capture_generation("s", "original", owner_id=SAM)

    assert token.moved() is False
    stream.remove_all_for_uuid("s")
    assert token.moved() is True
    c.shutdown()


def test_without_a_token_the_generation_is_still_captured_inside_the_lock(tmp_path: Path) -> None:
    # Background callers (prefetch / warm) pass no token.
    c, stream, _default, _source = _coordinator(tmp_path)
    stream.remove_all_for_uuid("s")

    result = c.encode_for_stream(
        "s", "128", owner_id=SAM, cause=EncodeCause.STREAM, held=ToolLane.PLAYBACK
    )

    assert result is not None and stream.has("s", "128")
    c.shutdown()
