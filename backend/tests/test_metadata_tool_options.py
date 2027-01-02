from __future__ import annotations

import contextvars
import threading
from pathlib import Path

import pytest

from app.services import metadata
from app.services.ffmpeg_runner import NO_OPTIONS, FfmpegProcessRegistry, ToolLane, ToolOptions


class _Slot:
    released = False


def _seen() -> ToolOptions:
    with metadata.probe_registration() as options:
        return options


class TestToolOptions:
    def test_nothing_set__a_probe_gets_no_options(self) -> None:
        with metadata.probe_registration() as options:
            assert options is NO_OPTIONS

    def test_a_registry_inside_a_held_value__the_probe_sees_both(self) -> None:
        slot, registry = _Slot(), FfmpegProcessRegistry()
        with (
            metadata.tool_options(ToolOptions(held=slot)),
            metadata.tool_options(ToolOptions(registry=registry)),
        ):
            seen = _seen()
        assert seen.held is slot
        assert seen.registry is registry
        assert seen.job_id is not None

    def test_each_field_left_at_its_default_inside__keeps_the_outer_value(self) -> None:
        slot, registry = _Slot(), FfmpegProcessRegistry()
        outer = ToolOptions(registry=registry, low_priority=True, input_format="mp3", held=slot)
        with metadata.tool_options(outer), metadata.tool_options(ToolOptions()):
            seen = _seen()
        assert seen.held is slot
        assert seen.registry is registry
        assert seen.low_priority is True
        assert seen.input_format == "mp3"

    def test_a_field_given_inside__replaces_the_outer_one_and_the_rest_stay(self) -> None:
        slot, registry = _Slot(), FfmpegProcessRegistry()
        outer = ToolOptions(registry=registry, held=slot, input_format="mp3")
        with metadata.tool_options(outer):
            with metadata.tool_options(ToolOptions(held=ToolLane.PLAYBACK, input_format="flac")):
                inner = _seen()
            outer_again = _seen()
        assert inner.held is ToolLane.PLAYBACK
        assert inner.input_format == "flac"
        assert inner.registry is registry
        assert outer_again.held is slot
        assert outer_again.input_format == "mp3"

    def test_after_the_block__the_value_is_forgotten(self) -> None:
        with metadata.tool_options(ToolOptions(held=ToolLane.PLAYBACK)):
            pass
        assert _seen() is NO_OPTIONS

    def test_concurrent_probes__get_distinct_job_ids(self) -> None:
        registry = FfmpegProcessRegistry()
        with metadata.tool_options(ToolOptions(registry=registry)):
            with metadata.probe_registration() as first, metadata.probe_registration() as second:
                assert first.job_id is not second.job_id

            ids: list[object] = []
            lock = threading.Lock()
            barrier = threading.Barrier(4)

            def probe() -> None:
                with metadata.probe_registration() as options:
                    barrier.wait(timeout=5)
                    with lock:
                        ids.append(options.job_id)

            threads = [
                threading.Thread(target=contextvars.copy_context().run, args=(probe,))
                for _ in range(4)
            ]
            for t in threads:
                t.start()
            for t in threads:
                t.join(timeout=5)
        assert len(ids) == 4
        assert len({id(i) for i in ids}) == 4


class TestTagWriteReprobe:
    def test_the_re_probe_of_a_written_file__runs_under_the_same_held_value(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        slot = _Slot()
        seen: list[ToolOptions] = []

        def fake_run_ffmpeg(
            cmd: list[str], output_path: Path, timeout: float, *, options: ToolOptions = NO_OPTIONS
        ) -> None:
            output_path.write_bytes(b"written")

        def fake_probe(
            file_path: Path, input_format: str | None = None, timeout: float | None = None
        ) -> dict | None:
            seen.append(_seen())
            return {"format": {}}

        monkeypatch.setattr(metadata, "run_ffmpeg", fake_run_ffmpeg)
        monkeypatch.setattr(metadata, "ffprobe_for_metadata", fake_probe)
        source = tmp_path / "a.flac"
        source.write_bytes(b"source")

        metadata.write_metadata_tags(
            source, tmp_path / "b.flac", {"title": "New"}, options=ToolOptions(held=slot)
        )

        assert len(seen) == 1
        assert seen[0].held is slot


def test_a_tag_write_puts_the_index_of_an_m4a_file_at_its_start(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    commands: dict[str, list[str]] = {}

    def fake_run_ffmpeg(cmd: list[str], output_path: Path, **_options: object) -> None:
        commands[output_path.name] = cmd
        output_path.write_bytes(b"written")

    monkeypatch.setattr(metadata, "run_ffmpeg", fake_run_ffmpeg)
    monkeypatch.setattr(metadata, "ffprobe_for_metadata", lambda *_args: {"format": {}})
    source = tmp_path / "source"
    source.write_bytes(b"source")

    for name in ("a.m4a", "B.M4A", "a.flac", "a.mp3"):
        metadata.write_metadata_tags(source, tmp_path / name, {"title": "New"})

    # As options of the output, so after the input.
    options = {name: cmd[cmd.index(str(source)) + 1 : -1] for name, cmd in commands.items()}
    assert [o[o.index("-movflags") + 1] for o in (options["a.m4a"], options["B.M4A"])] == [
        "+faststart",
        "+faststart",
    ]
    assert "-movflags" not in options["a.flac"] + options["a.mp3"]
