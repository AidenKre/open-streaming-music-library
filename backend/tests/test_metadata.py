from __future__ import annotations

import json
import signal
from collections.abc import Callable
from pathlib import Path
from typing import Any
from unittest.mock import patch

import pytest

import app.services.metadata as metadata
from app.services import audio_identity
from app.services.ffmpeg_runner import (
    CaptureOverflow,
    CaptureResult,
    CaptureTimeout,
    FfmpegError,
    FfmpegProcessRegistry,
    ToolOptions,
    run_capture,
)
from tests.tool_call_capture import tool_call
from tests.tool_stand_ins import CaptureRunner


def _completed(args: list[str], returncode: int, stdout: str, stderr: str) -> CaptureResult:
    """What ``run_capture`` returns for a finished probe (the probes run
    through it, bounded)."""
    return CaptureResult(returncode=returncode, stdout=stdout.encode("utf-8"), stderr=stderr)


class TestGetTrackMetadata:
    def test_get_track_metadata__ffprobe_returns_none__returns_none(self, tmp_path: Path) -> None:
        with patch("app.services.metadata.ffprobe_for_metadata", return_value=None):
            assert metadata.get_track_metadata(tmp_path / "song.mp3") is None

    def test_get_track_metadata__build_returns_none__returns_none(self, tmp_path: Path) -> None:
        with (
            patch(
                "app.services.metadata.ffprobe_for_metadata",
                return_value={"streams": [], "format": {}},
            ),
            patch("app.services.metadata.build_track_metadata", return_value=None),
        ):
            assert metadata.get_track_metadata(tmp_path / "song.mp3") is None

    def test_get_track_metadata__valid_file__returns_track_metadata(self) -> None:
        fake_ffprobe_response = {
            "streams": [
                {
                    "index": 0,
                    "codec_name": "aac",
                    "codec_long_name": "AAC (Advanced Audio Coding)",
                    "profile": "LC",
                    "codec_type": "audio",
                    "sample_rate": "44100",
                    "channels": 2,
                    "duration": "181.0",
                    "bit_rate": "256000",
                    "disposition": {
                        "attached_pic": 0,
                    },
                },
                {
                    "index": 1,
                    "codec_name": "mjpeg",
                    "codec_long_name": "Motion JPEG",
                    "profile": "Baseline",
                    "codec_type": "video",
                    "disposition": {
                        "attached_pic": 1,
                    },
                },
            ],
            "format": {
                "filename": "Test Artist - Test Album - 01 Test Title.m4a",
                "duration": "181.0",
                "bit_rate": "256000",
                "tags": {
                    "album_artist": "Test Album Artist",
                    "track": "1",
                    "artist": "Test Artist",
                    "album": "Test Album",
                    "date": "2021-06-01",
                    "title": "Test Title",
                    "genre": "Electronic",
                },
            },
        }

        with patch(
            "app.services.metadata.ffprobe_for_metadata",
            return_value=fake_ffprobe_response,
        ):
            track_metadata = metadata.get_track_metadata(Path("test.mp3"))
            assert track_metadata is not None

            assert track_metadata.title == "Test Title"
            assert track_metadata.artist == "Test Artist"
            assert track_metadata.album == "Test Album"
            assert track_metadata.album_artist == "Test Album Artist"
            # Should parse the year from "date" tag
            assert track_metadata.year == 2021
            assert track_metadata.track_number == 1
            assert track_metadata.genre == "Electronic"

            assert track_metadata.codec == "aac"
            assert track_metadata.duration == 181.0
            assert track_metadata.bitrate_kbps == 256.0  # 256000 / 1000
            assert track_metadata.sample_rate_hz == 44100
            assert track_metadata.channels == 2
            assert track_metadata.has_album_art is True


class TestFfprobeForMetadata:
    def test_ffprobe_for_metadata__ffprobe_missing__returns_none(self) -> None:
        with patch("app.services.ffmpeg_runner.subprocess.Popen", side_effect=FileNotFoundError):
            assert metadata.ffprobe_for_metadata(Path("song.mp3")) is None

    def test_ffprobe_for_metadata__oserror__returns_none(self) -> None:
        with patch("app.services.ffmpeg_runner.subprocess.Popen", side_effect=OSError):
            assert metadata.ffprobe_for_metadata(Path("song.mp3")) is None

    def test_ffprobe_for_metadata__nonzero_exit_code__returns_none(self, tmp_path: Path) -> None:
        with patch("app.services.metadata.run_capture", autospec=True) as subprocess_run:
            subprocess_run.return_value = _completed(
                args=["ffprobe"],
                returncode=1,
                stdout="",
                stderr="",
            )
            json_data = metadata.ffprobe_for_metadata(tmp_path / "empty.mp3")
            assert json_data is None

    def test_ffprobe_for_metadata__valid_file__returns_output_json(self) -> None:
        with patch("app.services.metadata.run_capture", autospec=True) as subprocess_run:
            fake_output_json = {
                "streams": [],
                "format": {
                    "tags": {
                        "title": "Test",
                        "artist": "Test",
                    }
                },
            }
            subprocess_run.return_value = _completed(
                args=["ffprobe"],
                returncode=0,
                stdout=json.dumps(fake_output_json),
                stderr="",
            )

            json_data = metadata.ffprobe_for_metadata(Path("test.mp3"))
            assert json_data is not None
            assert json_data == fake_output_json

    def test_ffprobe_for_metadata__invalid_json__returns_none(self) -> None:
        with patch("app.services.metadata.run_capture", autospec=True) as subprocess_run:
            subprocess_run.return_value = _completed(
                args=["ffprobe"],
                returncode=0,
                stdout="invalid json",
                stderr="",
            )
            json_data = metadata.ffprobe_for_metadata(Path("test.mp3"))
            assert json_data is None

    def test_ffprobe_for_metadata__empty_stdout__returns_empty_dict(self) -> None:
        with patch("app.services.metadata.run_capture", autospec=True) as subprocess_run:
            subprocess_run.return_value = _completed(
                args=["ffprobe"],
                returncode=0,
                stdout="",
                stderr="",
            )
            assert metadata.ffprobe_for_metadata(Path("test.mp3")) == {}


class TestTheMetadataProbesReadExitsLikeTheSharedRule:
    """An OSError while starting is "cannot run now". Any signal is
    "unreadable for now" (startup recovery); the import quick check keeps the
    SIGKILL-only rule (test_ingestion)."""

    def test_a_sigkill_is_unavailable_for_now_when_asked(self) -> None:
        import signal

        with patch(
            "app.services.metadata.run_capture",
            autospec=True,
            return_value=_completed([], -signal.SIGKILL, "", ""),
        ):
            assert metadata.ffprobe_for_metadata(Path("a.flac")) is None
            with metadata.probe_unavailable_raises(), pytest.raises(metadata.ProbeUnavailable):
                metadata.ffprobe_for_metadata(Path("a.flac"))

    @pytest.mark.parametrize("sig", ["SIGSEGV", "SIGABRT", "SIGTERM"])
    def test_another_signal_is_unavailable_for_now_too(self, sig: str) -> None:
        """Startup recovery's content rule deletes a leftover
        only when ffprobe refuses it, so a probe killed by any signal reads as
        unknown here (test_recovery_audio "crashed"); outside the block None."""
        import signal

        with patch(
            "app.services.metadata.run_capture",
            autospec=True,
            return_value=_completed([], -getattr(signal, sig), "", ""),
        ):
            assert metadata.ffprobe_for_metadata(Path("a.flac")) is None
            with metadata.probe_unavailable_raises(), pytest.raises(metadata.ProbeUnavailable):
                metadata.ffprobe_for_metadata(Path("a.flac"))

    def test_an_oserror_while_starting_is_unavailable_for_now(self) -> None:
        import errno

        error = OSError(errno.EMFILE, "Too many open files")
        with patch("app.services.metadata.run_capture", autospec=True, side_effect=error):
            assert metadata.ffprobe_for_metadata(Path("a.flac")) is None
            assert metadata.get_audio_bitrate_kbps(Path("a.flac")) is None
            with metadata.probe_unavailable_raises(), pytest.raises(metadata.ProbeUnavailable):
                metadata.ffprobe_for_metadata(Path("a.flac"))


class TestBuildTrackMetadata:
    def test_build_track_metadata__empty_json__returns_none(self) -> None:
        assert metadata.build_track_metadata({}) is None

    def test_build_track_metadata__valid_json__returns_track_metadata(self) -> None:
        json_data = {
            "streams": [
                {
                    "codec_type": "audio",
                    "duration": "181.0",
                    "bit_rate": "256000",
                    "sample_rate": "44100",
                    "channels": 2,
                }
            ],
            "format": {
                "tags": {
                    "title": "Test",
                    "artist": "Test",
                }
            },
        }
        track_metadata = metadata.build_track_metadata(json_data)
        assert track_metadata is not None
        assert track_metadata.title == "Test"
        assert track_metadata.artist == "Test"

    def test_build_track_metadata__no_audio_stream__returns_none(self) -> None:
        json_data = {
            "streams": [
                {
                    "codec_type": "video",
                }
            ],
            "format": {
                "tags": {
                    "title": "Test",
                    "artist": "Test",
                }
            },
        }
        assert metadata.build_track_metadata(json_data) is None

    def test_build_track_metadata__audio_stream_missing_numeric_fields__returns_none(
        self,
    ) -> None:
        json_data = {
            "streams": [
                {
                    "codec_type": "audio",
                }
            ],
        }
        assert metadata.build_track_metadata(json_data) is None

    def test_build_track_metadata__no_stream_bit_rate__falls_back_to_format(self) -> None:
        # FLAC: ffprobe reports no stream-level bit_rate, only format.bit_rate.
        json_data = {
            "streams": [
                {
                    "codec_type": "audio",
                    "codec_name": "flac",
                    "duration": "60.0",
                    "sample_rate": "44100",
                    "channels": 2,
                }
            ],
            "format": {"bit_rate": "912345"},
        }
        track_metadata = metadata.build_track_metadata(json_data)
        assert track_metadata is not None
        assert track_metadata.bitrate_kbps == pytest.approx(912.345)

    def test_build_track_metadata__stream_bit_rate_preferred_over_format(self) -> None:
        json_data = {
            "streams": [
                {
                    "codec_type": "audio",
                    "codec_name": "mp3",
                    "duration": "60.0",
                    "bit_rate": "320000",
                    "sample_rate": "44100",
                    "channels": 2,
                }
            ],
            # Includes embedded art, so it's higher than the audio bitrate.
            "format": {"bit_rate": "350000"},
        }
        track_metadata = metadata.build_track_metadata(json_data)
        assert track_metadata is not None
        assert track_metadata.bitrate_kbps == pytest.approx(320.0)

    def test_build_track_metadata__unparseable_bit_rates__unknown(self) -> None:
        json_data = {
            "streams": [
                {
                    "codec_type": "audio",
                    "codec_name": "flac",
                    "duration": "60.0",
                    "bit_rate": "N/A",
                    "sample_rate": "44100",
                    "channels": 2,
                }
            ],
            "format": {"bit_rate": "N/A"},
        }
        track_metadata = metadata.build_track_metadata(json_data)
        assert track_metadata is not None
        assert track_metadata.bitrate_kbps is None

    def test_build_track_metadata__no_bit_rate_anywhere__unknown(self) -> None:
        json_data = {
            "streams": [
                {
                    "codec_type": "audio",
                    "codec_name": "flac",
                    "duration": "60.0",
                    "sample_rate": "44100",
                    "channels": 2,
                }
            ],
        }
        track_metadata = metadata.build_track_metadata(json_data)
        assert track_metadata is not None
        assert track_metadata.bitrate_kbps is None

    def test_build_track_metadata__reported_zero_bit_rate__kept_as_zero(self) -> None:
        # A real "0" from ffprobe is information, not "unknown": keep it, and
        # don't fall back to the container figure.
        json_data = {
            "streams": [
                {
                    "codec_type": "audio",
                    "codec_name": "pcm_s16le",
                    "duration": "60.0",
                    "bit_rate": "0",
                    "sample_rate": "44100",
                    "channels": 2,
                }
            ],
            "format": {"bit_rate": "1411200"},
        }
        track_metadata = metadata.build_track_metadata(json_data)
        assert track_metadata is not None
        assert track_metadata.bitrate_kbps == 0.0

    @pytest.mark.parametrize(
        "bit_rate", ["inf", "1e400", 10**400], ids=["inf", "huge-string", "huge-int"]
    )
    def test_build_track_metadata__impossible_bit_rate__unknown(self, bit_rate: object) -> None:
        json_data = {
            "streams": [{"codec_type": "audio", "codec_name": "flac", "bit_rate": bit_rate}],
            "format": {"bit_rate": bit_rate},
        }

        track_metadata = metadata.build_track_metadata(json_data)

        assert track_metadata is not None
        assert track_metadata.bitrate_kbps is None

    def test_build_track_metadata__has_album_art__track_metadata_has_album_art(self) -> None:
        json_data = {
            "streams": [
                {
                    "codec_type": "audio",
                    "duration": "181.0",
                    "bit_rate": "256000",
                    "sample_rate": "44100",
                    "channels": 2,
                },
                {
                    "disposition": {
                        "attached_pic": 1,
                    },
                },
            ],
            "format": {
                "tags": {
                    "title": "Test",
                    "artist": "Test",
                }
            },
        }
        track_metadata = metadata.build_track_metadata(json_data)
        assert track_metadata is not None
        assert track_metadata.has_album_art is True

    def test_build_track_metadata__capitlized_tags__build_trackmetadata(self) -> None:
        json_data = {
            "streams": [
                {
                    "codec_type": "audio",
                    "duration": "181.0",
                    "bit_rate": "256000",
                    "sample_rate": "44100",
                    "channels": 2,
                }
            ],
            "format": {
                "tags": {
                    "TITLE": "Test",
                    "ARTIST": "Test",
                }
            },
        }

        track_metadata = metadata.build_track_metadata(json_data)
        assert track_metadata is not None
        assert track_metadata.title == "Test"
        assert track_metadata.artist == "Test"

    @pytest.mark.parametrize(
        ("date_val", "expected_year"),
        [
            ("2021-06-01", 2021),
            ("2021", 2021),
            ("", None),
            ("not-a-year", None),
            (None, None),
        ],
    )
    def test_build_track_metadata__date_tag_parsing(
        self, date_val: str | None, expected_year: int | None
    ) -> None:
        json_data = {
            "streams": [
                {
                    "codec_type": "audio",
                    "duration": "1",
                    "bit_rate": "1000",
                    "sample_rate": "1",
                    "channels": 1,
                }
            ],
            "format": {"tags": {"title": "T", "artist": "A", "date": date_val}},
        }
        track_metadata = metadata.build_track_metadata(json_data)
        assert track_metadata is not None
        assert track_metadata.year == expected_year

    @pytest.mark.parametrize(
        ("date_val", "expected_year"),
        [
            ("2021", 2021),
            ("2021-06-01", 2021),
            ("20210601", 2021),
            ("2021/06/01", 2021),
            (20210601, 2021),
            (2021, 2021),
            ("June 2021", None),
            ("0000", None),
            ("", None),
            (None, None),
        ],
    )
    def test_import_and_edit_give_the_same_year_for_a_date_tag(
        self, date_val: str | int | None, expected_year: int | None
    ) -> None:
        from app.database.tracks import normalize_edit_fields

        json_data = {
            "streams": [
                {
                    "codec_type": "audio",
                    "duration": "1",
                    "bit_rate": "1000",
                    "sample_rate": "1",
                    "channels": 1,
                }
            ],
            "format": {"tags": {"title": "T", "artist": "A", "date": date_val}},
        }
        track_metadata = metadata.build_track_metadata(json_data)
        assert track_metadata is not None
        assert track_metadata.year == expected_year
        assert normalize_edit_fields({"date": date_val})["year"] == expected_year

    @pytest.mark.parametrize(
        ("track_val", "expected_track_number"),
        [
            ("1", 1),
            ("1/12", 1),
            ("", None),
            ("A/12", None),
            (None, None),
        ],
    )
    def test_build_track_metadata__track_tag_parsing(
        self, track_val: str | None, expected_track_number: int | None
    ) -> None:
        json_data = {
            "streams": [
                {
                    "codec_type": "audio",
                    "duration": "1",
                    "bit_rate": "1000",
                    "sample_rate": "1",
                    "channels": 1,
                }
            ],
            "format": {"tags": {"title": "T", "artist": "A", "track": track_val}},
        }
        track_metadata = metadata.build_track_metadata(json_data)
        assert track_metadata is not None
        assert track_metadata.track_number == expected_track_number


class TestExtractCoverArtBytes:
    # The extraction runs through the bounded runner (run_capture), so these
    # fakes stand in for it, not for subprocess.run.

    @staticmethod
    def _runner(
        monkeypatch: pytest.MonkeyPatch,
        result: CaptureResult | None = None,
        raises: BaseException | None = None,
    ) -> None:
        def fake(cmd: list[str], **kwargs: object) -> CaptureResult | None:
            if raises is not None:
                raise raises
            return result

        monkeypatch.setattr(metadata, "run_capture", fake)

    def test_returns_none_on_timeout(self, monkeypatch: pytest.MonkeyPatch) -> None:
        self._runner(monkeypatch, raises=CaptureTimeout("ffmpeg timed out after 30s"))
        assert metadata.extract_cover_art_bytes(Path("/fake/file.mp3")) is None

    def test_returns_none_when_ffmpeg_not_found(self, monkeypatch: pytest.MonkeyPatch) -> None:
        self._runner(monkeypatch, raises=FfmpegError("ffmpeg not found", category="not found"))
        assert metadata.extract_cover_art_bytes(Path("/fake/file.mp3")) is None

    def test_returns_none_on_nonzero_exit(self, monkeypatch: pytest.MonkeyPatch) -> None:
        self._runner(monkeypatch, result=CaptureResult(1, b"", ""))
        assert metadata.extract_cover_art_bytes(Path("/fake/file.mp3")) is None

    def test_returns_bytes_on_success(self, monkeypatch: pytest.MonkeyPatch) -> None:
        self._runner(monkeypatch, result=CaptureResult(0, b"\x89PNG fake image data", ""))
        assert (
            metadata.extract_cover_art_bytes(Path("/fake/file.mp3")) == b"\x89PNG fake image data"
        )

    def test_a_cover_over_the_output_bound_is_too_large(
        self, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        self._runner(monkeypatch, raises=CaptureOverflow("ffmpeg stdout exceeded 16777216 bytes"))
        with pytest.raises(metadata.CoverArtTooLarge):
            metadata.extract_cover_art_bytes(Path("/fake/file.mp3"))

    def test_a_cover_over_the_output_bound_is_logged_once_without_its_path(
        self, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
    ) -> None:
        # A dropped cover must not be silent; the log line names no folder or file.
        self._runner(monkeypatch, raises=CaptureOverflow("ffmpeg stdout exceeded 16777216 bytes"))
        caplog.set_level("INFO", logger=metadata.__name__)

        with pytest.raises(metadata.CoverArtTooLarge):
            metadata.extract_cover_art_bytes(Path("/music/Private Artist/Secret Song.m4a"))

        [record] = [r for r in caplog.records if r.name == metadata.__name__]
        message = record.getMessage()
        assert record.levelname == "WARNING"
        assert str(metadata.COVER_ART_MAX_BYTES) in message
        assert "Private Artist" not in message and "Secret Song" not in message

    def test_a_cover_that_cannot_be_read_for_another_reason_is_not_logged_as_too_large(
        self, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
    ) -> None:
        self._runner(monkeypatch, result=CaptureResult(1, b"", ""))
        caplog.set_level("INFO", logger=metadata.__name__)

        metadata.extract_cover_art_bytes(Path("/fake/file.m4a"))

        assert [r for r in caplog.records if r.name == metadata.__name__] == []


# --- the cover extraction on staged upload bytes is bounded ---------------------------


ATTACHED_PICTURE = (Path(__file__).parent / "fixtures" / "attached-picture.jpg").read_bytes()


def _killed_when_registered(
    registry: FfmpegProcessRegistry, calls: list[dict[str, Any]]
) -> Callable[..., CaptureResult]:
    """Stands in for ``run_capture`` while ``registry`` is shut down: a run that
    comes registered in it (with a job id of its own) is killed, as the closed
    registry kills it; any other run answers a picture. Each call is recorded as
    the real runner binds it."""

    def run(cmd: list[str], **kwargs: object) -> CaptureResult:
        call = tool_call(run_capture, cmd, **kwargs)
        calls.append(call)
        if call["registry"] is registry and call["job_id"] is not None:
            return CaptureResult(-signal.SIGKILL, b"", "")
        return CaptureResult(0, ATTACHED_PICTURE, "")

    return run


class TestCoverArtExtractionIsBounded:
    @pytest.fixture
    def picture(self, monkeypatch: pytest.MonkeyPatch) -> CaptureRunner:
        runner = CaptureRunner({"ffmpeg": CaptureResult(0, ATTACHED_PICTURE, "")})
        monkeypatch.setattr(metadata, "run_capture", runner)
        return runner

    @staticmethod
    def _one_frame_of(runner: CaptureRunner, source: Path) -> dict[str, Any]:
        [(cmd, call)] = runner.calls
        assert cmd[cmd.index("-i") - 2 : cmd.index("-i")] == ["-f", "mov"]
        assert cmd[cmd.index("-i") + 1] == str(source)
        after_input = cmd[cmd.index("-i") + 2 :]
        assert after_input[:5] == ["-an", "-vcodec", "copy", "-frames:v", "1"]
        assert cmd[-3:] == ["-f", "image2pipe", "-"]
        return call

    def test_a_video_stream_gives_one_picture_not_the_whole_stream(
        self, picture: CaptureRunner, tmp_path: Path
    ) -> None:
        video = tmp_path / "video.m4a"  # an .m4a carrying a video stream: one frame of it is read
        data = metadata.extract_cover_art_bytes(video, input_format="mov")
        assert data == ATTACHED_PICTURE
        self._one_frame_of(picture, video)

    def test_an_ordinary_cover_is_still_read(self, picture: CaptureRunner, tmp_path: Path) -> None:
        cover = tmp_path / "cover.m4a"  # an ordinary attached picture
        data = metadata.extract_cover_art_bytes(cover, input_format="mov")
        assert data == ATTACHED_PICTURE
        self._one_frame_of(picture, cover)

    def test_a_picture_larger_than_the_bound_is_too_large(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setattr(metadata, "COVER_ART_MAX_BYTES", 1024, raising=False)
        runner = CaptureRunner({"ffmpeg": CaptureOverflow("ffmpeg stdout exceeded 1024 bytes")})
        monkeypatch.setattr(metadata, "run_capture", runner)
        with pytest.raises(metadata.CoverArtTooLarge):
            metadata.extract_cover_art_bytes(tmp_path / "cover.m4a", input_format="mov")
        [(_, call)] = runner.calls
        assert call["max_stdout_bytes"] == 1024

    def test_a_shutdown_kills_the_extraction(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        registry = FfmpegProcessRegistry()
        registry.close()  # shutting down: every run registered from now on is killed
        calls = []
        monkeypatch.setattr(metadata, "run_capture", _killed_when_registered(registry, calls))
        with metadata.tool_options(ToolOptions(registry=registry)):
            assert (
                metadata.extract_cover_art_bytes(tmp_path / "cover.m4a", input_format="mov") is None
            )
        [call] = calls
        assert call["registry"] is registry and call["job_id"] is not None


# --- every probe here is bounded -------------------------------------------------
# A probe that the runner reports as timed out stands in for a hung tool (a
# stalled disk, a crafted file). Each probe must pass the one bound
# (audio_identity.PROBE_TIMEOUT_S, read at call time; a marker value here) to the
# runner and answer "unreadable for now", never a hang, and never reported as a
# missing tool.


class TestProbesAreBounded:
    @pytest.fixture(autouse=True)
    def _hung(self, monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
        monkeypatch.setattr(audio_identity, "PROBE_TIMEOUT_S", 0.123)
        self.runner = CaptureRunner({"ffprobe": CaptureTimeout("ffprobe timed out")})
        monkeypatch.setattr(metadata, "run_capture", self.runner)
        self.audio = tmp_path / "song.flac"
        self.audio.write_bytes(b"not read: the fake never looks at it")

    def _assert_bounded(self) -> None:
        [(cmd, bound)] = self.runner.calls
        assert cmd[0] == "ffprobe" and cmd[-1] == str(self.audio)
        assert bound["timeout_s"] == audio_identity.PROBE_TIMEOUT_S == 0.123

    def test_a_hung_metadata_probe_answers_none_within_the_bound(self) -> None:
        result = metadata.ffprobe_for_metadata(self.audio)

        assert result is None
        self._assert_bounded()

    def test_a_hung_metadata_probe_is_unavailable_for_now_when_asked(self) -> None:
        with (
            metadata.probe_unavailable_raises(),
            pytest.raises(metadata.ProbeUnavailable) as raised,
        ):
            metadata.get_track_metadata(self.audio)

        assert "not found" not in str(raised.value)
        self._assert_bounded()

    def test_a_hung_bitrate_probe_answers_unknown_within_the_bound(self) -> None:
        result = metadata.get_audio_bitrate_kbps(self.audio)

        assert result is None
        self._assert_bounded()
