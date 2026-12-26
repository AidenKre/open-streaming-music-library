import os
import threading
import time
from collections.abc import Callable
from pathlib import Path
from typing import Any, BinaryIO

import pytest
from fastapi import HTTPException
from httpx import Headers

from app.database.tracks import SIZE_UNCHANGED
from app.models import Track, TrackMetaData
from app.services import EncoderCoordinator, audio_identity, metadata, track_source
from app.services.encoded_cache import EncodedCache, EncodedCacheContext
from app.services.encoder_coordinator import EncodeCause, EncodeResult, SourceAudio
from app.services.ffmpeg_runner import CaptureResult, CaptureTimeout, ToolLane, ToolOptions
from app.services.transcoder import ORIGINAL_QUALITY
from tests.conftest import AppClient
from tests.encoder_pool_fixtures import stop_every_encoder_pool  # noqa: F401  (autouse fixture)
from tests.rows import must
from tests.tool_stand_ins import CaptureRunner

# The master admin's id: only its tracks are routed to default_cache.
ADMIN_OWNER = 1
_Opts = ToolOptions | None


def _fake_transcode_factory(payload_for_quality: Callable[[int], bytes]) -> Callable[..., bool]:
    """Returns a transcode_fn that writes a deterministic byte payload."""

    def fake_transcode(source: Path, dest: Path, bitrate: int, options: _Opts = None) -> bool:
        if not source.exists():
            return False
        dest.parent.mkdir(parents=True, exist_ok=True)
        body = payload_for_quality(bitrate)
        dest.write_bytes(body)
        return True

    return fake_transcode


def _install_fake_coordinator(
    client: AppClient,
    payload_for_quality: Callable[[int], bytes],
    max_size_bytes: int = 10 * 1024 * 1024,
    *,
    default_cache: EncodedCache | None = None,
    default_quality: str = ORIGINAL_QUALITY,
) -> EncoderCoordinator:
    """Replace the app's encoder coordinator with a fake-driven one (with a
    default-quality cache only when one is given)."""
    cache_dir = Path(client.app.state.encoded_cache.ctx.cache_dir)
    new_cache = EncodedCache(
        ctx=EncodedCacheContext(cache_dir=cache_dir, max_size_bytes=max_size_bytes)
    )
    coordinator = EncoderCoordinator(
        admin_owner_id=client.app.state.encoder_coordinator.admin_owner_id,
        owner_lookup=client.app.state.encoder_coordinator.owner_lookup,
        cache=new_cache,
        source_lookup=client.app.state.encoder_coordinator.source_lookup,
        workers=2,
        transcode_fn=_fake_transcode_factory(payload_for_quality),
        default_cache=default_cache,
        default_quality=default_quality,
    )
    client.app.state.encoded_cache = new_cache
    client.app.state.encoder_coordinator.shutdown()
    client.app.state.encoder_coordinator = coordinator
    return coordinator


@pytest.fixture
def client(app_client: AppClient) -> AppClient:
    return app_client


def _add_track_with_file(
    client: AppClient,
    tmp_path: Path,
    name: str = "track.mp3",
    bitrate_kbps: float | None = None,
    codec: str = "mp3",
) -> Track:
    track_path = tmp_path / name
    track_path.write_bytes(b"original-source-bytes" * 100)
    metadata = TrackMetaData(title=name, duration=1.0, codec=codec, bitrate_kbps=bitrate_kbps)
    track = Track(file_path=track_path, metadata=metadata)
    assert client.app.state.admin_library.add_track(track=track)
    return track


# ffprobe's answer for a file it cannot read: a non-zero exit and no output.
_PROBE_FAILED = CaptureResult(returncode=1, stdout=b"", stderr="")


def _record_probes(
    monkeypatch: pytest.MonkeyPatch, answer: CaptureResult | BaseException
) -> CaptureRunner:
    """Stand in for the bitrate probe's runner; returns the recorder."""
    runner = CaptureRunner({"ffprobe": answer})
    monkeypatch.setattr(metadata, "run_capture", runner)
    return runner


class TestStreamQuality:
    def test_stream__no_quality__returns_original(self, client: AppClient, tmp_path: Path) -> None:
        track = _add_track_with_file(client, tmp_path)
        original_bytes = track.file_path.read_bytes()

        # Use a fake transcoder so a programming error would still let us catch
        # accidental transcoding (its bytes would differ).
        _install_fake_coordinator(client, payload_for_quality=lambda br: b"FAKE-ENCODED" * 10)

        with client.stream("GET", f"/tracks/{track.uuid_id}/stream") as resp:
            assert resp.status_code == 200, resp.text
            body = b"".join(resp.iter_bytes())

        assert body == original_bytes

    def test_stream__original_quality__returns_original(
        self, client: AppClient, tmp_path: Path
    ) -> None:
        track = _add_track_with_file(client, tmp_path)
        original_bytes = track.file_path.read_bytes()
        _install_fake_coordinator(client, payload_for_quality=lambda br: b"FAKE-ENCODED" * 10)

        with client.stream("GET", f"/tracks/{track.uuid_id}/stream?quality=original") as resp:
            assert resp.status_code == 200, resp.text
            body = b"".join(resp.iter_bytes())

        assert body == original_bytes

    def test_stream__quality_preset__transcodes(self, client: AppClient, tmp_path: Path) -> None:
        for quality, expected_bitrate in [("320", 320), ("256", 256), ("192", 192), ("128", 128)]:
            track = _add_track_with_file(client, tmp_path, name=f"q{quality}.flac")
            seen_bitrates: list[int] = []

            def payload(bitrate: int, seen: list[int] = seen_bitrates) -> bytes:
                seen.append(bitrate)
                return f"BR={bitrate}-".encode() * 50

            _install_fake_coordinator(client, payload_for_quality=payload)

            with client.stream("GET", f"/tracks/{track.uuid_id}/stream?quality={quality}") as resp:
                assert resp.status_code == 200, (resp.text, quality)
                assert resp.headers["content-type"].startswith("audio/mp4"), quality
                body = b"".join(resp.iter_bytes())

            assert seen_bitrates == [expected_bitrate], quality
            assert f"BR={expected_bitrate}-".encode() in body, quality

    def test_stream__transcoded__returns_bitrate_and_extension_headers(
        self, client: AppClient, tmp_path: Path
    ) -> None:
        track = _add_track_with_file(client, tmp_path)
        _install_fake_coordinator(client, payload_for_quality=lambda br: b"FAKE" * 20)

        with client.stream("GET", f"/tracks/{track.uuid_id}/stream?quality=192") as resp:
            assert resp.status_code == 200
            assert resp.headers["x-audio-bitrate-kbps"] == "192"
            assert resp.headers["x-audio-extension"] == "m4a"
            _ = b"".join(resp.iter_bytes())

    def test_stream__original_quality__returns_source_extension_header(
        self, client: AppClient, tmp_path: Path
    ) -> None:
        track = _add_track_with_file(client, tmp_path, codec="flac")
        _install_fake_coordinator(client, payload_for_quality=lambda br: b"FAKE" * 20)

        with client.stream("GET", f"/tracks/{track.uuid_id}/stream?quality=original") as resp:
            assert resp.status_code == 200
            assert resp.headers["x-audio-extension"] == "flac"
            _ = b"".join(resp.iter_bytes())

    def test_stream__passthrough_unknown_codec__uses_source_suffix(
        self, client: AppClient, tmp_path: Path
    ) -> None:
        """A codec outside [MIME_EXTENSION] (opus, vorbis, ...) gets the source
        file's own suffix, as a direct file download would, never ``audio``."""
        track = _add_track_with_file(client, tmp_path, name="track.opus", codec="opus")
        _install_fake_coordinator(client, payload_for_quality=lambda br: b"FAKE" * 20)

        with client.stream("GET", f"/tracks/{track.uuid_id}/stream?quality=original") as resp:
            assert resp.status_code == 200
            assert resp.headers["x-audio-extension"] == "opus"
            _ = b"".join(resp.iter_bytes())

    def test_stream__passthrough__serves_source_when_bitrate_below_requested(
        self, client: AppClient, tmp_path: Path
    ) -> None:
        track = _add_track_with_file(client, tmp_path, name="low.mp3", bitrate_kbps=96.0)
        original_bytes = track.file_path.read_bytes()
        transcoded = {"calls": 0}

        def payload(bitrate: int) -> bytes:
            transcoded["calls"] += 1
            return b"TRANSCODED" * 20

        _install_fake_coordinator(client, payload_for_quality=payload)

        with client.stream("GET", f"/tracks/{track.uuid_id}/stream?quality=320") as resp:
            assert resp.status_code == 200
            # Source bitrate (96) <= requested (320) → passthrough, not audio/mp4
            assert not resp.headers["content-type"].startswith("audio/mp4")
            assert resp.headers["x-audio-bitrate-kbps"] == "96"
            assert resp.headers["x-audio-extension"] == "mp3"
            body = b"".join(resp.iter_bytes())

        assert body == original_bytes
        assert transcoded["calls"] == 0

    def test_stream__passthrough__range_request_works(
        self, client: AppClient, tmp_path: Path
    ) -> None:
        track = _add_track_with_file(client, tmp_path, name="low.mp3", bitrate_kbps=64.0)
        _install_fake_coordinator(client, payload_for_quality=lambda br: b"TRANSCODED" * 20)

        with client.stream(
            "GET",
            f"/tracks/{track.uuid_id}/stream?quality=256",
            headers={"Range": "bytes=0-9"},
        ) as resp:
            assert resp.status_code == 206
            assert resp.headers["x-audio-bitrate-kbps"] == "64"
            body = b"".join(resp.iter_bytes())

        assert len(body) == 10

    def test_stream__invalid_quality__returns_422(self, client: AppClient, tmp_path: Path) -> None:
        track = _add_track_with_file(client, tmp_path)
        r = client.get(f"/tracks/{track.uuid_id}/stream?quality=999")
        assert r.status_code == 422, r.text

    def test_stream__missing_source_file__returns_404_original(
        self, client: AppClient, tmp_path: Path
    ) -> None:
        # Track row exists but its source file is gone: the client must get a
        # 404 (drop it) rather than a 500 (retry forever).
        track = _add_track_with_file(client, tmp_path)
        track.file_path.unlink()
        r = client.get(f"/tracks/{track.uuid_id}/stream?quality=original")
        assert r.status_code == 404, r.text

    def test_stream__missing_source_file__returns_404_transcode(
        self, client: AppClient, tmp_path: Path
    ) -> None:
        track = _add_track_with_file(client, tmp_path)
        _install_fake_coordinator(client, payload_for_quality=lambda br: b"FAKE-ENCODED" * 10)
        track.file_path.unlink()
        r = client.get(f"/tracks/{track.uuid_id}/stream?quality=192")
        assert r.status_code == 404, r.text

    def test_stream__transcode_failure__returns_500(
        self, client: AppClient, tmp_path: Path
    ) -> None:
        # A genuine encode failure (source present) is still a 500, not a 404.
        track = _add_track_with_file(client, tmp_path)

        def _failing_transcode(src: Path, dst: Path, bitrate: int, options: _Opts = None) -> bool:
            return False

        coordinator = _install_fake_coordinator(client, payload_for_quality=lambda br: b"x" * 10)
        coordinator.transcode_fn = _failing_transcode
        r = client.get(f"/tracks/{track.uuid_id}/stream?quality=192")
        assert r.status_code == 500, r.text

    def test_stream__quality_uses_cache_on_repeat(self, client: AppClient, tmp_path: Path) -> None:
        track = _add_track_with_file(client, tmp_path)
        encode_count = {"n": 0}

        def payload(bitrate: int) -> bytes:
            encode_count["n"] += 1
            return f"call-{encode_count['n']}-".encode() * 50

        _install_fake_coordinator(client, payload_for_quality=payload)

        for _ in range(3):
            with client.stream("GET", f"/tracks/{track.uuid_id}/stream?quality=192") as resp:
                assert resp.status_code == 200
                _ = b"".join(resp.iter_bytes())

        assert encode_count["n"] == 1

    def test_stream__quality_range_request__works(self, client: AppClient, tmp_path: Path) -> None:
        track = _add_track_with_file(client, tmp_path)
        encoded_payload = b"X" * 200
        _install_fake_coordinator(client, payload_for_quality=lambda br: encoded_payload)

        with client.stream(
            "GET",
            f"/tracks/{track.uuid_id}/stream?quality=128",
            headers={"Range": "bytes=10-29"},
        ) as resp:
            assert resp.status_code == 206
            assert int(resp.headers["content-length"]) == 20
            assert resp.headers["x-audio-bitrate-kbps"] == "128"
            assert resp.headers["x-audio-extension"] == "m4a"
            body = b"".join(resp.iter_bytes())

        assert body == encoded_payload[10:30]

    def test_stream__passthrough__ffprobe_fallback_when_db_bitrate_zero(
        self, client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """When DB bitrate_kbps is 0/unknown, coordinator ffprobes the source.

        The probe answers as ffprobe does for a file it cannot read, so the
        bitrate is None: the coordinator cannot confirm passthrough and
        transcodes, and the response headers are still present.
        """
        track = _add_track_with_file(
            client, tmp_path, name="unknown_bitrate.mp3", bitrate_kbps=None
        )
        probes = _record_probes(monkeypatch, _PROBE_FAILED)
        transcode_calls = {"n": 0}

        def payload(bitrate: int) -> bytes:
            transcode_calls["n"] += 1
            return b"TRANSCODED" * 20

        _install_fake_coordinator(client, payload_for_quality=payload)

        with client.stream("GET", f"/tracks/{track.uuid_id}/stream?quality=320") as resp:
            assert resp.status_code == 200
            assert "x-audio-bitrate-kbps" in resp.headers
            assert "x-audio-extension" in resp.headers
            _ = b"".join(resp.iter_bytes())

        assert transcode_calls["n"] == 1
        assert [cmd[0] for cmd, _ in probes.calls] == ["ffprobe"]

    def test_stream__unknown_bitrate__a_hung_probe_still_answers(
        self, client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """With no stored bitrate the coordinator probes the source
        inside the (uuid, quality) lock. A probe that never answers ends at the
        bound: the bitrate is unknown, the request transcodes and answers.
        The runner's own deadline tests (``test_ffmpeg_runner.py``) end the
        process; here the runner answers that it timed out."""
        track = _add_track_with_file(client, tmp_path, name="hung_probe.mp3", bitrate_kbps=None)
        probes = _record_probes(monkeypatch, CaptureTimeout("ffprobe timed out"))
        _install_fake_coordinator(client, payload_for_quality=lambda br: b"TRANSCODED" * 20)

        with client.stream("GET", f"/tracks/{track.uuid_id}/stream?quality=320") as resp:
            assert resp.status_code == 200
            body = b"".join(resp.iter_bytes())

        [(cmd, bound)] = probes.calls
        assert cmd[0] == "ffprobe" and cmd[-1] == str(track.file_path)
        assert "stream=bit_rate" in cmd
        assert bound["timeout_s"] == audio_identity.PROBE_TIMEOUT_S > 0
        assert bound["held"] is ToolLane.PLAYBACK
        assert body == b"TRANSCODED" * 20

    def test_original_quality_unknown_bitrate__header_omitted(
        self, client: AppClient, tmp_path: Path
    ) -> None:
        """A master whose bitrate is unknown (NULL) must not be reported as
        "0" -- the client would record a fabricated 0 kbps download."""
        track = _add_track_with_file(client, tmp_path, name="unknown.flac", bitrate_kbps=None)
        with client.stream("GET", f"/tracks/{track.uuid_id}/stream") as resp:
            assert resp.status_code == 200
            assert "x-audio-bitrate-kbps" not in resp.headers
            _ = b"".join(resp.iter_bytes())

    def test_original_quality_zero_bitrate__header_reports_zero(
        self, client: AppClient, tmp_path: Path
    ) -> None:
        track = _add_track_with_file(client, tmp_path, name="zero.flac", bitrate_kbps=0.0)
        with client.stream("GET", f"/tracks/{track.uuid_id}/stream") as resp:
            assert resp.status_code == 200
            assert resp.headers["x-audio-bitrate-kbps"] == "0"
            _ = b"".join(resp.iter_bytes())


class TestStreamCodecRevisionHeaders:
    """X-Audio-Codec / X-Track-Revision describe exactly what was served, so a
    client saving the bytes can record its codec and staleness."""

    def _get_headers(self, client: AppClient, uuid_id: str, quality: str | None = None) -> Headers:
        url = f"/tracks/{uuid_id}/stream" + (f"?quality={quality}" if quality else "")
        with client.stream("GET", url) as resp:
            assert resp.status_code == 200, resp.text
            _ = b"".join(resp.iter_bytes())
            return resp.headers

    def test_passthrough__master_codec_and_revision(
        self, client: AppClient, tmp_path: Path
    ) -> None:
        for quality in [None, "original"]:
            for codec, name in [("flac", "t.flac"), ("mp3", "t.mp3")]:
                case = (quality, codec)
                track = _add_track_with_file(
                    client, tmp_path, name=f"{quality}-{name}", codec=codec
                )
                _install_fake_coordinator(client, payload_for_quality=lambda br: b"FAKE" * 20)
                revision = client.app.state.admin_library.get_track_by_uuid(track.uuid_id).revision

                headers = self._get_headers(client, track.uuid_id, quality)

                assert headers["x-audio-codec"] == codec, case
                assert headers["x-track-revision"] == str(revision), case

    def test_transcoded__aac_and_revision(self, client: AppClient, tmp_path: Path) -> None:
        track = _add_track_with_file(client, tmp_path, name="t.flac", codec="flac")
        _install_fake_coordinator(client, payload_for_quality=lambda br: b"FAKE" * 20)
        revision = client.app.state.admin_library.get_track_by_uuid(track.uuid_id).revision

        headers = self._get_headers(client, track.uuid_id, "192")

        assert headers["x-audio-codec"] == "aac"
        assert headers["x-track-revision"] == str(revision)

    def test_revision_header__follows_track_revision_after_edit(
        self, client: AppClient, tmp_path: Path
    ) -> None:
        track = _add_track_with_file(client, tmp_path, name="t.mp3", codec="mp3")
        _install_fake_coordinator(client, payload_for_quality=lambda br: b"FAKE" * 20)
        before = client.app.state.admin_library.get_track_by_uuid(track.uuid_id).revision
        new_revision = client.app.state.admin_library.apply_track_metadata_edit(
            track.uuid_id, {"title": "New"}, before, file_size=SIZE_UNCHANGED
        ).revision
        assert new_revision > before

        headers = self._get_headers(client, track.uuid_id)

        assert headers["x-track-revision"] == str(new_revision)

    def test_range_request__also_carries_codec_and_revision(
        self, client: AppClient, tmp_path: Path
    ) -> None:
        track = _add_track_with_file(client, tmp_path, name="t.mp3", codec="mp3")
        _install_fake_coordinator(client, payload_for_quality=lambda br: b"FAKE" * 20)
        revision = client.app.state.admin_library.get_track_by_uuid(track.uuid_id).revision

        with client.stream(
            "GET", f"/tracks/{track.uuid_id}/stream", headers={"Range": "bytes=0-9"}
        ) as resp:
            assert resp.status_code == 206
            _ = b"".join(resp.iter_bytes())
            assert resp.headers["x-audio-codec"] == "mp3"
            assert resp.headers["x-track-revision"] == str(revision)


class TestStreamCacheRace:
    """The cache-prune-during-stream race: stream_track must open the cache
    file before returning the StreamingResponse so EncodedCache pruning /
    default-quality cleanups cannot unlink the path between the existence
    check and the first read.
    """

    def _payload_for(self, byte: bytes, size: int) -> Callable[[int], bytes]:
        def payload(_bitrate: int) -> bytes:
            return byte * size

        return payload

    @staticmethod
    def _prune_once_opened(monkeypatch: pytest.MonkeyPatch, prune: Callable[[], object]) -> None:
        """Run ``prune`` inside the request, right after the stream opened its
        file and before the first byte is read. (The test client reads the
        whole body before ``client.stream`` returns, so a prune inside the
        ``with`` block would come after the last byte.)"""
        real = track_source._open_source

        def open_then_prune(path: Path) -> BinaryIO:
            handle = real(path)
            prune()
            return handle

        monkeypatch.setattr(track_source, "_open_source", open_then_prune)

    @staticmethod
    def _unlink_every_file(client: AppClient) -> None:
        cache_dir = Path(client.app.state.encoded_cache.ctx.cache_dir)
        for entry in cache_dir.iterdir():
            if entry.is_file():
                entry.unlink()

    @staticmethod
    def _cache_files(client: AppClient) -> list[Path]:
        cache_dir = Path(client.app.state.encoded_cache.ctx.cache_dir)
        return [entry for entry in cache_dir.iterdir() if entry.is_file()]

    def test_stream_survives_cache_clear_after_response_opens(
        self, client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        track = _add_track_with_file(client, tmp_path)
        expected = b"K" * 4096
        _install_fake_coordinator(client, payload_for_quality=self._payload_for(b"K", 4096))
        # Wipe the entire encoded cache once the file is open. The open file
        # descriptor must keep the data alive.
        self._prune_once_opened(monkeypatch, client.app.state.encoded_cache.clear)

        with client.stream("GET", f"/tracks/{track.uuid_id}/stream?quality=192") as resp:
            assert resp.status_code == 200
            body = b"".join(resp.iter_bytes())

        assert body == expected
        assert self._cache_files(client) == []

    def test_stream_survives_path_unlink_before_first_read(
        self, client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """Unlink the cache file after the endpoint returns but before any
        bytes are read off the response: the eagerly opened FD pins the
        inode, so reads still succeed."""
        track = _add_track_with_file(client, tmp_path)
        expected = b"Z" * 2048
        _install_fake_coordinator(client, payload_for_quality=self._payload_for(b"Z", 2048))
        # Unlink every encoded cache file directly via Path.unlink, the same
        # mechanism EncodedCache._prune_locked uses.
        self._prune_once_opened(monkeypatch, lambda: self._unlink_every_file(client))

        with client.stream("GET", f"/tracks/{track.uuid_id}/stream?quality=128") as resp:
            assert resp.status_code == 200
            body = b"".join(resp.iter_bytes())

        assert body == expected
        assert self._cache_files(client) == []

    def test_range_stream_survives_unlink(
        self, client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        track = _add_track_with_file(client, tmp_path)
        encoded = b"R" * 1000
        _install_fake_coordinator(client, payload_for_quality=lambda br: encoded)
        self._prune_once_opened(monkeypatch, lambda: self._unlink_every_file(client))

        with client.stream(
            "GET",
            f"/tracks/{track.uuid_id}/stream?quality=192",
            headers={"Range": "bytes=100-299"},
        ) as resp:
            assert resp.status_code == 206
            body = b"".join(resp.iter_bytes())

        assert body == encoded[100:300]
        assert self._cache_files(client) == []

    def test_stream_survives_default_quality_change_cleanup(
        self, client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """A default-quality change wipes the old-quality default-cache
        directory via Path.unlink; an active stream off that cache must
        continue to read successfully."""
        track = _add_track_with_file(client, tmp_path)  # the master admin's
        expected = b"D" * 3000
        default_dir = tmp_path / "default-cache"
        coordinator = _install_fake_coordinator(
            client,
            payload_for_quality=self._payload_for(b"D", 3000),
            default_cache=EncodedCache(
                ctx=EncodedCacheContext(cache_dir=default_dir, max_size_bytes=10**9)
            ),
            default_quality="256",
        )
        served_from = []

        def change_the_default() -> None:
            # The stream's file is in the default cache; the change's own
            # clean-up (queued, then run here by draining the pool) deletes it.
            served_from.extend(p.name for p in default_dir.iterdir() if p.is_file())
            coordinator.set_default_quality("320")
            coordinator.drain()

        self._prune_once_opened(monkeypatch, change_the_default)

        with client.stream("GET", f"/tracks/{track.uuid_id}/stream?quality=256") as resp:
            assert resp.status_code == 200
            body = b"".join(resp.iter_bytes())

        assert body == expected
        assert len(served_from) == 1  # the file was there when the stream opened it
        assert [p for p in default_dir.iterdir() if p.is_file()] == []
        assert self._cache_files(client) == []  # never in the stream cache


class TestRangeParsing:
    """Direct tests for the HTTP Range parser used by /tracks/{uuid}/stream.

    These pin down RFC 7233 semantics — especially suffix ranges (``bytes=-N``),
    which are not ``bytes=0-N``.
    """

    def _parser(self) -> Callable[..., tuple[int, int]]:
        # Re-import each call so a hot reload during a different test doesn't
        # leak a stale parser reference.
        from app.core.byte_range import parse_byte_range

        return parse_byte_range

    def test_explicit_range_returns_inclusive_window(self) -> None:
        assert self._parser()("bytes=0-99", file_size=1000) == (0, 99)

    def test_open_ended_range_extends_to_eof(self) -> None:
        assert self._parser()("bytes=100-", file_size=1000) == (100, 999)

    def test_suffix_range_returns_last_n_bytes(self) -> None:
        # Suffix ranges mean "the last N bytes", so for a 1000-byte file that
        # is [900, 999].
        assert self._parser()("bytes=-100", file_size=1000) == (900, 999)

    def test_suffix_range_larger_than_file_clamps_to_zero(self) -> None:
        assert self._parser()("bytes=-10000", file_size=1000) == (0, 999)

    def test_empty_suffix_returns_416(self) -> None:
        with pytest.raises(Exception) as exc:
            self._parser()("bytes=-", file_size=1000)
        assert getattr(exc.value, "status_code", None) == 416

    def test_extra_separator_returns_416(self) -> None:
        with pytest.raises(Exception) as exc:
            self._parser()("bytes=1-2-3", file_size=1000)
        assert getattr(exc.value, "status_code", None) == 416

    def test_negative_start_returns_416(self) -> None:
        with pytest.raises(Exception) as exc:
            self._parser()("bytes=-5-10", file_size=1000)
        # Either rejected by the count check or the negative-start check.
        assert getattr(exc.value, "status_code", None) == 416

    def test_unsatisfiable_range_returns_416(self) -> None:
        with pytest.raises(Exception) as exc:
            self._parser()("bytes=2000-3000", file_size=1000)
        assert getattr(exc.value, "status_code", None) == 416

    def test_multi_range_rejected(self) -> None:
        with pytest.raises(Exception) as exc:
            self._parser()("bytes=0-9,20-29", file_size=1000)
        assert getattr(exc.value, "status_code", None) == 416

    def test_garbage_value_returns_416(self) -> None:
        with pytest.raises(Exception) as exc:
            self._parser()("bytes=abc-def", file_size=1000)
        assert getattr(exc.value, "status_code", None) == 416


class TestEncodedCache:
    def _make_cache(self, tmp_path: Path, max_bytes: int) -> EncodedCache:
        return EncodedCache(
            ctx=EncodedCacheContext(
                cache_dir=tmp_path / "cache",
                max_size_bytes=max_bytes,
            )
        )

    def _stage_source(self, tmp_path: Path, name: str, body: bytes) -> Path:
        scratch = tmp_path / "scratch"
        scratch.mkdir(exist_ok=True)
        src = scratch / name
        src.write_bytes(body)
        return src

    def test_cache_miss_then_hit(self, tmp_path: Path) -> None:
        cache = self._make_cache(tmp_path, 10 * 1024 * 1024)
        assert cache.get("uuid-a", "192") is None
        src = self._stage_source(tmp_path, "a.m4a", b"hello-cache")
        cache.insert("uuid-a", "192", src)
        path = cache.get("uuid-a", "192")
        assert path is not None
        assert path.read_bytes() == b"hello-cache"

    def test_cache_evicts_when_over_budget(self, tmp_path: Path) -> None:
        # 100 byte budget; insert four 60-byte entries; cache should hold ~1.
        cache = self._make_cache(tmp_path, 100)
        for i in range(4):
            src = self._stage_source(tmp_path, f"e{i}.m4a", b"x" * 60)
            cache.insert(f"uuid-{i}", "192", src)
        total = cache.total_size_bytes()
        assert total <= 100

    def test_cache_lru_keeps_recent(self, tmp_path: Path) -> None:
        cache = self._make_cache(tmp_path, 130)
        for i in range(2):
            src = self._stage_source(tmp_path, f"e{i}.m4a", b"x" * 60)
            cache.insert(f"uuid-{i}", "192", src)
            # Linux file times are coarse enough to tie between two writes.
            os.utime(cache.path_for(f"uuid-{i}", "192"), (1000 + i, 1000 + i))
        # Touch uuid-0 so it becomes most recent.
        assert cache.get("uuid-0", "192") is not None
        # Insert a third entry; eviction should choose uuid-1.
        src = self._stage_source(tmp_path, "e2.m4a", b"x" * 60)
        cache.insert("uuid-2", "192", src)
        assert cache.has("uuid-0", "192")
        assert not cache.has("uuid-1", "192")
        assert cache.has("uuid-2", "192")

    def test_cache_clear_removes_all(self, tmp_path: Path) -> None:
        cache = self._make_cache(tmp_path, 10 * 1024 * 1024)
        for i in range(3):
            src = self._stage_source(tmp_path, f"e{i}.m4a", b"x" * 10)
            cache.insert(f"uuid-{i}", "192", src)
        cache.clear()
        assert cache.total_size_bytes() == 0

    def test_cache_insert_protects_oversize_entry(self, tmp_path: Path) -> None:
        # insert() never prunes the file it has just placed: the caller holds
        # its path.
        cache = self._make_cache(tmp_path, 100)
        src = self._stage_source(tmp_path, "big.m4a", b"x" * 500)
        path = must(cache.insert("uuid-big", "192", src))
        assert path.exists()
        assert cache.get("uuid-big", "192") is not None
        # And a subsequent oversize insert evicts the prior entry but keeps itself.
        src2 = self._stage_source(tmp_path, "big2.m4a", b"y" * 500)
        path2 = must(cache.insert("uuid-big2", "192", src2))
        assert path2.exists()
        assert not cache.has("uuid-big", "192")

    def test_remove_all_for_uuid__removes_only_matching_uuid_across_qualities(
        self, tmp_path: Path
    ) -> None:
        cache = self._make_cache(tmp_path, 10 * 1024 * 1024)
        for quality in ("192", "320"):
            src = self._stage_source(tmp_path, f"target-{quality}.m4a", b"x" * 10)
            cache.insert("uuid-target", quality, src)
        other_src = self._stage_source(tmp_path, "other.m4a", b"y" * 10)
        cache.insert("uuid-other", "192", other_src)

        cache.remove_all_for_uuid("uuid-target")

        assert not cache.has("uuid-target", "192")
        assert not cache.has("uuid-target", "320")
        assert cache.has("uuid-other", "192")


class TestWarmEndpoint:
    def test_warm__prefetches_tracks(self, client: AppClient, tmp_path: Path) -> None:
        track1 = _add_track_with_file(client, tmp_path, name="t1.mp3")
        track2 = _add_track_with_file(client, tmp_path, name="t2.mp3")

        encoded = {"calls": 0}

        def payload(bitrate: int) -> bytes:
            encoded["calls"] += 1
            return b"SYNCED" * 30

        coordinator = _install_fake_coordinator(client, payload_for_quality=payload)

        body = {
            "session_id": "sess-1",
            "current_index": 0,
            "quality": "192",
            "track_uuids": [track1.uuid_id, track2.uuid_id],
        }
        r = client.post("/tracks/warm", json=body)
        assert r.status_code == 200, r.text
        data = r.json()
        assert data["accepted"] is True
        assert data["prefetch_queued"] == 2

        coordinator.drain()

        assert client.app.state.encoded_cache.has(track1.uuid_id, "192")
        assert client.app.state.encoded_cache.has(track2.uuid_id, "192")
        assert encoded["calls"] == 2

    def test_warm__idempotent(self, client: AppClient, tmp_path: Path) -> None:
        track = _add_track_with_file(client, tmp_path)
        encoded = {"calls": 0}

        def payload(bitrate: int) -> bytes:
            encoded["calls"] += 1
            return b"x" * 10

        coordinator = _install_fake_coordinator(client, payload_for_quality=payload)
        body = {
            "session_id": "sess-1",
            "current_index": 0,
            "quality": "192",
            "track_uuids": [track.uuid_id],
        }

        r = client.post("/tracks/warm", json=body)
        assert r.status_code == 200
        assert r.json()["prefetch_queued"] == 1
        deadline = time.monotonic() + 5  # the pool keeps running: wait for the encode
        while not client.app.state.encoded_cache.has(track.uuid_id, "192"):
            assert time.monotonic() < deadline
            time.sleep(0.001)

        # The same request again is accepted and encodes nothing more.
        r = client.post("/tracks/warm", json=body)
        assert r.status_code == 200
        assert r.json()["accepted"] is True
        assert (r.json()["prefetch_queued"], r.json()["prefetch_skipped"]) == (0, 1)
        coordinator.drain()
        assert encoded["calls"] == 1

    def test_warm__invalid_quality__rejected(self, client: AppClient, tmp_path: Path) -> None:
        track = _add_track_with_file(client, tmp_path)
        r = client.post(
            "/tracks/warm",
            json={
                "session_id": "sess-1",
                "current_index": 0,
                "quality": "garbage",
                "track_uuids": [track.uuid_id],
            },
        )
        assert r.status_code == 422, r.text

    def test_warm__original_quality__no_encoding(self, client: AppClient, tmp_path: Path) -> None:
        track = _add_track_with_file(client, tmp_path)
        encoded = {"calls": 0}

        def payload(bitrate: int) -> bytes:
            encoded["calls"] += 1
            return b"x" * 10

        coordinator = _install_fake_coordinator(client, payload_for_quality=payload)

        r = client.post(
            "/tracks/warm",
            json={
                "session_id": "sess-1",
                "current_index": 0,
                "quality": "original",
                "track_uuids": [track.uuid_id],
            },
        )
        assert r.status_code == 200
        # Original-quality is a no-op for the encoder, so prefetch_queued must
        # NOT count it — it goes to prefetch_skipped instead.
        data = r.json()
        assert data["prefetch_queued"] == 0
        assert data["prefetch_skipped"] == 1
        coordinator.drain()
        assert encoded["calls"] == 0

    def test_warm__already_cached__counted_as_skipped(
        self, client: AppClient, tmp_path: Path
    ) -> None:
        track = _add_track_with_file(client, tmp_path)
        coordinator = _install_fake_coordinator(
            client, payload_for_quality=lambda br: b"CACHED" * 10
        )

        # First warm queues a real encode.
        body = {
            "session_id": "sess-1",
            "current_index": 0,
            "quality": "192",
            "track_uuids": [track.uuid_id],
        }
        r = client.post("/tracks/warm", json=body)
        assert r.status_code == 200
        assert r.json()["prefetch_queued"] == 1
        coordinator.drain()

        # Second warm sees a cache hit — must NOT be counted as queued work.
        r = client.post("/tracks/warm", json=body)
        assert r.status_code == 200
        data = r.json()
        assert data["prefetch_queued"] == 0
        assert data["prefetch_skipped"] == 1

    def test_warm__too_many_uuids__rejected(self, client: AppClient) -> None:
        uuids = [f"u-{i}" for i in range(501)]
        r = client.post(
            "/tracks/warm",
            json={
                "session_id": "sess-1",
                "current_index": 0,
                "quality": "192",
                "track_uuids": uuids,
            },
        )
        assert r.status_code == 422, r.text

    def test_warm__prefetch_served_on_subsequent_stream(
        self, client: AppClient, tmp_path: Path
    ) -> None:
        track = _add_track_with_file(client, tmp_path)
        encoded = {"calls": 0}

        def payload(bitrate: int) -> bytes:
            encoded["calls"] += 1
            return b"PRE" * 100

        coordinator = _install_fake_coordinator(client, payload_for_quality=payload)

        r = client.post(
            "/tracks/warm",
            json={
                "session_id": "sess-1",
                "current_index": 0,
                "quality": "256",
                "track_uuids": [track.uuid_id],
            },
        )
        assert r.status_code == 200
        coordinator.drain()
        assert encoded["calls"] == 1

        with client.stream("GET", f"/tracks/{track.uuid_id}/stream?quality=256") as resp:
            assert resp.status_code == 200
            _ = b"".join(resp.iter_bytes())

        assert encoded["calls"] == 1

    def test_warm__current_index_skips_earlier_tracks(
        self, client: AppClient, tmp_path: Path
    ) -> None:
        track1 = _add_track_with_file(client, tmp_path, name="t1.mp3")
        track2 = _add_track_with_file(client, tmp_path, name="t2.mp3")
        track3 = _add_track_with_file(client, tmp_path, name="t3.mp3")

        encoded = {"calls": 0}

        def payload(bitrate: int) -> bytes:
            encoded["calls"] += 1
            return b"ENC" * 30

        coordinator = _install_fake_coordinator(client, payload_for_quality=payload)

        # current_index=1 means start prefetching from track2 onward.
        r = client.post(
            "/tracks/warm",
            json={
                "session_id": "sess-1",
                "current_index": 1,
                "quality": "192",
                "track_uuids": [track1.uuid_id, track2.uuid_id, track3.uuid_id],
            },
        )
        assert r.status_code == 200
        coordinator.drain()

        # track1 should NOT be prefetched (before current_index).
        assert not client.app.state.encoded_cache.has(track1.uuid_id, "192")
        assert client.app.state.encoded_cache.has(track2.uuid_id, "192")
        assert client.app.state.encoded_cache.has(track3.uuid_id, "192")

    def test_warm__without_count__limited_to_lookahead(
        self, client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        # Default behavior: only `prefetch_lookahead` uuids from current_index
        # are warmed.
        import app.main as app_main

        monkeypatch.setattr(app_main.settings, "prefetch_lookahead", 1)
        track1 = _add_track_with_file(client, tmp_path, name="t1.mp3")
        track2 = _add_track_with_file(client, tmp_path, name="t2.mp3")
        track3 = _add_track_with_file(client, tmp_path, name="t3.mp3")

        coordinator = _install_fake_coordinator(client, payload_for_quality=lambda br: b"ENC" * 30)
        r = client.post(
            "/tracks/warm",
            json={
                "current_index": 0,
                "quality": "192",
                "track_uuids": [track1.uuid_id, track2.uuid_id, track3.uuid_id],
            },
        )
        assert r.status_code == 200
        coordinator.drain()

        assert client.app.state.encoded_cache.has(track1.uuid_id, "192")
        assert not client.app.state.encoded_cache.has(track2.uuid_id, "192")
        assert not client.app.state.encoded_cache.has(track3.uuid_id, "192")

    def test_warm__count_warms_full_batch(
        self, client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        # The download-driven path passes count=len(uuids) so every queued
        # download is warmed, even when it exceeds prefetch_lookahead.
        import app.main as app_main

        monkeypatch.setattr(app_main.settings, "prefetch_lookahead", 1)
        track1 = _add_track_with_file(client, tmp_path, name="t1.mp3")
        track2 = _add_track_with_file(client, tmp_path, name="t2.mp3")
        track3 = _add_track_with_file(client, tmp_path, name="t3.mp3")

        coordinator = _install_fake_coordinator(client, payload_for_quality=lambda br: b"ENC" * 30)
        r = client.post(
            "/tracks/warm",
            json={
                "current_index": 0,
                "quality": "192",
                "count": 3,
                "track_uuids": [track1.uuid_id, track2.uuid_id, track3.uuid_id],
            },
        )
        assert r.status_code == 200
        coordinator.drain()

        assert client.app.state.encoded_cache.has(track1.uuid_id, "192")
        assert client.app.state.encoded_cache.has(track2.uuid_id, "192")
        assert client.app.state.encoded_cache.has(track3.uuid_id, "192")


class TestBitratePassthrough:
    """Unit tests for encode_for_stream passthrough behaviour."""

    def _make_coordinator(self, tmp_path: Path, source: Path) -> tuple[EncoderCoordinator, list]:
        cache = EncodedCache(
            ctx=EncodedCacheContext(
                cache_dir=tmp_path / "cache",
                max_size_bytes=10 * 1024 * 1024,
            )
        )
        transcode_calls: list[int] = []

        def fake_transcode(src: Path, dst: Path, bitrate: int, options: _Opts = None) -> bool:
            transcode_calls.append(bitrate)
            dst.parent.mkdir(parents=True, exist_ok=True)
            dst.write_bytes(b"encoded" * 10)
            return True

        coordinator = EncoderCoordinator(
            admin_owner_id=ADMIN_OWNER,
            cache=cache,
            source_lookup=lambda _: source,
            workers=2,
            transcode_fn=fake_transcode,
        )
        return coordinator, transcode_calls

    def test_passthrough_when_source_bitrate_below_requested(self, tmp_path: Path) -> None:
        source = tmp_path / "track.mp3"
        source.write_bytes(b"original" * 100)
        coordinator, calls = self._make_coordinator(tmp_path, source)

        result = coordinator.encode_for_stream(
            "uuid-a",
            "320",
            source_audio=SourceAudio(None, 96),
            owner_id=ADMIN_OWNER,
            cause=EncodeCause.STREAM,
            held=ToolLane.PLAYBACK,
        )

        assert result is not None
        assert result.transcoded is False
        assert result.bitrate_kbps == 96
        assert result.path == source
        assert calls == []  # No transcode occurred

    def test_passthrough_when_source_bitrate_equals_requested(self, tmp_path: Path) -> None:
        source = tmp_path / "track.mp3"
        source.write_bytes(b"original" * 100)
        coordinator, calls = self._make_coordinator(tmp_path, source)

        result = coordinator.encode_for_stream(
            "uuid-a",
            "192",
            source_audio=SourceAudio(None, 192),
            owner_id=ADMIN_OWNER,
            cause=EncodeCause.STREAM,
            held=ToolLane.PLAYBACK,
        )

        assert result is not None
        assert result.transcoded is False
        assert calls == []

    def test_transcodes_when_source_bitrate_above_requested(self, tmp_path: Path) -> None:
        source = tmp_path / "track.mp3"
        source.write_bytes(b"original" * 100)
        coordinator, calls = self._make_coordinator(tmp_path, source)

        result = coordinator.encode_for_stream(
            "uuid-a",
            "128",
            source_audio=SourceAudio(None, 320),
            owner_id=ADMIN_OWNER,
            cause=EncodeCause.STREAM,
            held=ToolLane.PLAYBACK,
        )

        assert result is not None
        assert result.transcoded is True
        assert result.bitrate_kbps == 128
        assert calls == [128]

    def test_transcodes_when_source_bitrate_unknown(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """An unknown bitrate + ffprobe fails → transcode proceeds."""
        source = tmp_path / "track.mp3"
        source.write_bytes(b"not-real-audio")  # ffprobe will fail on this
        probes = _record_probes(monkeypatch, _PROBE_FAILED)
        coordinator, calls = self._make_coordinator(tmp_path, source)

        result = coordinator.encode_for_stream(
            "uuid-a",
            "192",
            owner_id=ADMIN_OWNER,
            cause=EncodeCause.STREAM,
            held=ToolLane.PLAYBACK,
        )

        assert result is not None
        assert result.transcoded is True
        assert calls == [192]
        assert [cmd[0] for cmd, _ in probes.calls] == ["ffprobe"]

    def test_original_quality_returns_source_not_transcoded(self, tmp_path: Path) -> None:
        source = tmp_path / "track.mp3"
        source.write_bytes(b"original" * 100)
        coordinator, calls = self._make_coordinator(tmp_path, source)

        result = coordinator.encode_for_stream(
            "uuid-a",
            "original",
            source_audio=SourceAudio(None, 256),
            owner_id=ADMIN_OWNER,
            cause=EncodeCause.STREAM,
            held=ToolLane.PLAYBACK,
        )

        assert result is not None
        assert result.transcoded is False
        assert result.path == source
        assert result.bitrate_kbps == 256
        assert calls == []

    def test_passthrough_path_releases_lock_for_subsequent_callers(self, tmp_path: Path) -> None:
        """The passthrough early return inside the per-key lock must not
        leave the lock held — a second caller for the same key must be
        able to proceed.
        """
        source = tmp_path / "track.mp3"
        source.write_bytes(b"original" * 100)
        coordinator, _ = self._make_coordinator(tmp_path, source)

        first = coordinator.encode_for_stream(
            "uuid-a",
            "320",
            source_audio=SourceAudio(None, 64),
            owner_id=ADMIN_OWNER,
            cause=EncodeCause.STREAM,
            held=ToolLane.PLAYBACK,
        )
        assert first is not None and first.transcoded is False

        # The passthrough return released the key's lock (a held lock would
        # hang the second call, so it is checked with a timeout first).
        key_lock = coordinator._key_lock("uuid-a", "320")
        assert key_lock.acquire(timeout=2)
        key_lock.release()
        second = coordinator.encode_for_stream(
            "uuid-a",
            "320",
            source_audio=SourceAudio(None, 64),
            owner_id=ADMIN_OWNER,
            cause=EncodeCause.STREAM,
            held=ToolLane.PLAYBACK,
        )
        assert second is not None and second.transcoded is False


class TestEncoderCoordinatorLocks:
    """Per-key lock contract: one transcode per (uuid, quality), no races.

    Locks live for the process lifetime: removing one after release would let
    a new caller create a fresh lock between a waiter waking and the removal,
    so two threads would run the encode/cache-write block in parallel. The map
    is bounded by (track count x quality count).
    """

    def _make_coordinator(self, tmp_path: Path, source: Path) -> EncoderCoordinator:
        cache = EncodedCache(
            ctx=EncodedCacheContext(
                cache_dir=tmp_path / "cache",
                max_size_bytes=10 * 1024 * 1024,
            )
        )

        def fake_transcode(src: Path, dst: Path, bitrate: int, options: _Opts = None) -> bool:
            dst.parent.mkdir(parents=True, exist_ok=True)
            dst.write_bytes(b"encoded" * 10)
            return True

        return EncoderCoordinator(
            admin_owner_id=ADMIN_OWNER,
            cache=cache,
            source_lookup=lambda _: source,
            workers=4,
            transcode_fn=fake_transcode,
        )

    def test_lock_entry_persists_after_encode(self, tmp_path: Path) -> None:
        source = tmp_path / "track.mp3"
        source.write_bytes(b"audio")
        coordinator = self._make_coordinator(tmp_path, source)

        coordinator.encode_for_stream(
            "uuid-a", "192", owner_id=ADMIN_OWNER, cause=EncodeCause.STREAM, held=ToolLane.PLAYBACK
        )

        assert ("uuid-a", "192") in coordinator._key_locks

    def test_lock_map_size_bounded_by_distinct_keys(self, tmp_path: Path) -> None:
        """Distinct (uuid, quality) pairs each get one entry; repeated calls
        for the same pair don't multiply entries.
        """
        source = tmp_path / "track.mp3"
        source.write_bytes(b"audio")
        coordinator = self._make_coordinator(tmp_path, source)

        for i in range(10):
            for q in ("128", "192", "256", "320"):
                coordinator.encode_for_stream(
                    f"uuid-{i}",
                    q,
                    owner_id=ADMIN_OWNER,
                    cause=EncodeCause.STREAM,
                    held=ToolLane.PLAYBACK,
                )

        assert len(coordinator._key_locks) == 10 * 4

    def test_concurrent_requests_encode_once(self, tmp_path: Path) -> None:
        """Only 1 thread executes the transcode (holding the per-key lock); the
        remaining threads block on that lock, then find the cached result.
        """
        source = tmp_path / "track.mp3"
        source.write_bytes(b"audio")

        encode_count = {"n": 0}

        cache = EncodedCache(
            ctx=EncodedCacheContext(
                cache_dir=tmp_path / "cache",
                max_size_bytes=10 * 1024 * 1024,
            )
        )

        all_at_lock = threading.Event()
        at_lock = []

        def slow_transcode(src: Path, dst: Path, bitrate: int, options: _Opts = None) -> bool:
            encode_count["n"] += 1
            # Hold the lock until every caller has reached it (a condition,
            # not a sleep): without the lock they would all be in here too.
            assert all_at_lock.wait(5)
            dst.parent.mkdir(parents=True, exist_ok=True)
            dst.write_bytes(b"encoded" * 10)
            return True

        coordinator = EncoderCoordinator(
            admin_owner_id=ADMIN_OWNER,
            cache=cache,
            source_lookup=lambda _: source,
            workers=8,
            transcode_fn=slow_transcode,
        )

        results = []
        lock = threading.Lock()
        key_lock = coordinator._key_lock

        def counting_key_lock(*key: str) -> threading.Lock:
            with lock:
                at_lock.append(key)
                if len(at_lock) == 8:
                    all_at_lock.set()
            return key_lock(*key)

        coordinator._key_lock = counting_key_lock

        def call() -> None:
            r = coordinator.encode_for_stream(
                "uuid-x",
                "192",
                owner_id=ADMIN_OWNER,
                cause=EncodeCause.STREAM,
                held=ToolLane.PLAYBACK,
            )
            with lock:
                results.append(r)

        threads = [threading.Thread(target=call) for _ in range(8)]
        for t in threads:
            t.start()
        for t in threads:
            t.join(timeout=10)

        assert not any(t.is_alive() for t in threads)
        assert encode_count["n"] == 1
        assert len(results) == 8
        assert all(r is not None for r in results)

    def test_second_thread_finds_cache_after_waiting_on_lock(self, tmp_path: Path) -> None:
        """A thread queued on the lock wakes up after the first encode
        finishes, finds the cached result, and returns it without
        re-transcoding.
        """
        source = tmp_path / "track.mp3"
        source.write_bytes(b"audio")

        encode_count = {"n": 0}
        ready = threading.Event()
        second_at_lock = threading.Event()

        cache = EncodedCache(
            ctx=EncodedCacheContext(
                cache_dir=tmp_path / "cache",
                max_size_bytes=10 * 1024 * 1024,
            )
        )

        def gating_transcode(src: Path, dst: Path, bitrate: int, options: _Opts = None) -> bool:
            encode_count["n"] += 1
            ready.set()  # Signal that encoding has started.
            # Wait until the second thread missed the cache and reached the lock.
            assert second_at_lock.wait(5)
            dst.parent.mkdir(parents=True, exist_ok=True)
            dst.write_bytes(b"encoded" * 10)
            return True

        coordinator = EncoderCoordinator(
            admin_owner_id=ADMIN_OWNER,
            cache=cache,
            source_lookup=lambda _: source,
            workers=2,
            transcode_fn=gating_transcode,
        )
        key_lock = coordinator._key_lock

        def signalling_key_lock(*key: str) -> threading.Lock:
            if threading.current_thread() is t2:
                second_at_lock.set()
            return key_lock(*key)

        coordinator._key_lock = signalling_key_lock

        result1 = [None]
        result2 = [None]

        def first() -> None:
            result1[0] = coordinator.encode_for_stream(
                "uuid-y",
                "192",
                owner_id=ADMIN_OWNER,
                cause=EncodeCause.STREAM,
                held=ToolLane.PLAYBACK,
            )

        def second() -> None:
            assert ready.wait(5)  # Wait until first thread is inside transcode.
            result2[0] = coordinator.encode_for_stream(
                "uuid-y",
                "192",
                owner_id=ADMIN_OWNER,
                cause=EncodeCause.STREAM,
                held=ToolLane.PLAYBACK,
            )

        t1 = threading.Thread(target=first)
        t2 = threading.Thread(target=second)
        t1.start()
        t2.start()
        t1.join(timeout=10)
        t2.join(timeout=10)

        assert not t1.is_alive() and not t2.is_alive()
        assert encode_count["n"] == 1
        assert result1[0] is not None
        assert result2[0] is not None
        assert result1[0] == result2[0]


@pytest.fixture(scope="module")
def range_track() -> dict[str, Any]:
    """The track the module app is seeded with: its UUID, path, size and bytes."""
    return {}


@pytest.fixture(scope="module")
def module_app_seed(
    tmp_path_factory: pytest.TempPathFactory, range_track: dict[str, Any]
) -> Callable[[AppClient], None]:
    def seed(client: AppClient) -> None:
        track = _add_track_with_file(client, tmp_path_factory.mktemp("range-refusals"))
        original = track.file_path.read_bytes()
        range_track.update(
            uuid=track.uuid_id, path=track.file_path, size=len(original), bytes=original
        )

    return seed


class TestStream416ContentRange:
    """RFC 9110 §15.5.17: a 416 carries ``Content-Range: bytes */<size>``."""

    @pytest.mark.parametrize("header", ["bytes=5000-", "bytes=9-3", "bytes=0-1,3-4", "bytes=abc"])
    def test_a_416_names_the_served_files_size(
        self, module_app_client: AppClient, range_track: dict[str, Any], header: str
    ) -> None:
        client = module_app_client
        size = range_track["size"]

        r = client.get(
            f"/tracks/{range_track['uuid']}/stream?quality=original", headers={"Range": header}
        )

        assert r.status_code == 416, r.text
        assert r.headers.get("content-range") == f"bytes */{size}"
        assert range_track["path"].read_bytes() == range_track["bytes"]


class TestStreamRangeEdges:
    """RFC 9110 §14.1.2 clamps a last position at or past the end; §14.2 ignores
    a Range in a unit the server does not understand."""

    @pytest.mark.parametrize("extra", [0, 1, 10_000_000])
    def test_a_last_position_at_or_past_the_end_is_clamped(
        self, client: AppClient, tmp_path: Path, extra: int
    ) -> None:
        track = _add_track_with_file(client, tmp_path)
        size = track.file_path.stat().st_size

        r = client.get(
            f"/tracks/{track.uuid_id}/stream?quality=original",
            headers={"Range": f"bytes=1-{size - 1 + extra}"},
        )

        assert r.status_code == 206, r.text
        assert r.headers["content-range"] == f"bytes 1-{size - 1}/{size}"
        assert r.content == track.file_path.read_bytes()[1:]

    def test_a_range_in_another_unit_is_ignored(self, client: AppClient, tmp_path: Path) -> None:
        track = _add_track_with_file(client, tmp_path)

        r = client.get(
            f"/tracks/{track.uuid_id}/stream?quality=original", headers={"Range": "items=0-1"}
        )

        assert r.status_code == 200, r.text
        assert r.content == track.file_path.read_bytes()
        assert "content-range" not in r.headers

    def test_the_parser_clamps_and_still_refuses_a_start_past_the_end(self) -> None:
        from app.core.byte_range import parse_byte_range

        assert parse_byte_range("bytes=0-1000", 1000) == (0, 999)
        assert parse_byte_range("bytes=990-5000", 1000) == (990, 999)
        with pytest.raises(HTTPException) as exc:
            parse_byte_range("bytes=1000-1005", 1000)
        assert exc.value.status_code == 416


class TestStreamErrorsCarryNoPaths:
    """An error answer never names a server path."""

    # A vanished encoded *cache* file proves only a prune, not that the track
    # is gone: 503, and the answer carries no path.
    def test_a_vanished_encoded_file_answers_503_without_its_path(
        self,
        client: AppClient,
        tmp_path: Path,
        monkeypatch: pytest.MonkeyPatch,
        caplog: pytest.LogCaptureFixture,
    ) -> None:
        track = _add_track_with_file(client, tmp_path)
        dead = tmp_path / "cache-dir" / "gone-encoded.m4a"
        coordinator = client.app.state.encoder_coordinator
        monkeypatch.setattr(
            coordinator,
            "encode_for_stream",
            lambda *a, **k: EncodeResult(path=dead, bitrate_kbps=128, transcoded=True),
        )

        with caplog.at_level("DEBUG"):
            r = client.get(f"/tracks/{track.uuid_id}/stream?quality=original")

        assert r.status_code == 503, r.text
        assert str(tmp_path) not in r.text
        assert "gone-encoded" not in r.text
        assert str(tmp_path) not in caplog.text and "gone-encoded" not in caplog.text

    def test_a_vanished_passthrough_master_answers_404_without_its_path(
        self,
        client: AppClient,
        tmp_path: Path,
        monkeypatch: pytest.MonkeyPatch,
        caplog: pytest.LogCaptureFixture,
    ) -> None:
        track = _add_track_with_file(client, tmp_path)
        dead = tmp_path / "masters" / "gone-master.mp3"
        coordinator = client.app.state.encoder_coordinator
        monkeypatch.setattr(
            coordinator,
            "encode_for_stream",
            lambda *a, **k: EncodeResult(path=dead, bitrate_kbps=None, transcoded=False),
        )

        with caplog.at_level("DEBUG"):
            r = client.get(f"/tracks/{track.uuid_id}/stream?quality=original")

        assert r.status_code == 404, r.text
        assert str(tmp_path) not in r.text
        assert "gone-master" not in r.text
        assert str(tmp_path) not in caplog.text and "gone-master" not in caplog.text
