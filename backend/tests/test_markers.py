"""``requires_ffmpeg``/``requires_fpcalc`` are registered markers and a
collection hook skips the tests carrying them when the tool is absent."""

from collections.abc import Callable, Iterable, Iterator
from typing import Any

import pytest

from tests import conftest


def _which_only(*present: str) -> Callable[[str], str | None]:
    return lambda name: f"/usr/bin/{name}" if name in present else None


class _FakeItem:
    def __init__(self, *marker_names: str) -> None:
        self._names = marker_names
        self.added: list[pytest.MarkDecorator] = []

    def iter_markers(self, name: str | None = None) -> Iterator[Any]:
        for n in self._names:
            if name is None or n == name:
                yield getattr(pytest.mark, n).mark

    def add_marker(self, marker: pytest.MarkDecorator) -> None:
        self.added.append(marker)


def test_markers_are_registered(pytestconfig: pytest.Config) -> None:
    names = {line.split(":")[0].strip() for line in pytestconfig.getini("markers")}
    assert {"requires_ffmpeg", "requires_fpcalc", "integration"} <= names


def test_requires_ffmpeg_needs_both_ffmpeg_and_ffprobe() -> None:
    assert conftest.tool_skip_reason({"requires_ffmpeg"}, _which_only("ffmpeg", "ffprobe")) is None
    reason = conftest.tool_skip_reason({"requires_ffmpeg"}, _which_only("ffmpeg"))
    assert reason is not None and "ffprobe" in reason
    reason = conftest.tool_skip_reason({"requires_ffmpeg"}, _which_only("ffprobe"))
    assert reason is not None and "ffmpeg" in reason


def test_requires_fpcalc_needs_fpcalc_only() -> None:
    assert conftest.tool_skip_reason({"requires_fpcalc"}, _which_only("fpcalc")) is None
    reason = conftest.tool_skip_reason({"requires_fpcalc"}, _which_only("ffmpeg", "ffprobe"))
    assert reason is not None and "fpcalc" in reason


def test_unmarked_test_is_never_skipped() -> None:
    assert conftest.tool_skip_reason(set(), _which_only()) is None
    assert conftest.tool_skip_reason({"parametrize"}, _which_only()) is None


def _names(markers: Iterable[pytest.MarkDecorator]) -> list[str]:
    return [m.name for m in markers]


def test_hook_skips_only_items_whose_tool_is_absent(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(conftest.shutil, "which", _which_only("ffmpeg", "ffprobe"))
    plain, ffmpeg_test, fpcalc_test = (
        _FakeItem(),
        _FakeItem("requires_ffmpeg"),
        _FakeItem("requires_fpcalc"),
    )
    conftest.pytest_collection_modifyitems(None, [plain, ffmpeg_test, fpcalc_test])
    assert "skip" not in _names(plain.added) and "skip" not in _names(ffmpeg_test.added)
    assert _names(fpcalc_test.added).count("skip") == 1
    skip = next(m for m in fpcalc_test.added if m.name == "skip")
    assert "fpcalc" in skip.kwargs["reason"]


@pytest.mark.parametrize("present", [("ffmpeg", "ffprobe", "fpcalc"), ()])
def test_integration_is_added_to_tool_marked_items_whether_or_not_the_tool_is_present(
    monkeypatch: pytest.MonkeyPatch, present: tuple[str, ...]
) -> None:
    monkeypatch.setattr(conftest.shutil, "which", _which_only(*present))
    ffmpeg_test, fpcalc_test = _FakeItem("requires_ffmpeg"), _FakeItem("requires_fpcalc")
    conftest.pytest_collection_modifyitems(None, [ffmpeg_test, fpcalc_test])
    assert _names(ffmpeg_test.added).count("integration") == 1
    assert _names(fpcalc_test.added).count("integration") == 1


def test_integration_is_not_added_to_unmarked_items(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(conftest.shutil, "which", _which_only())
    plain, other = _FakeItem(), _FakeItem("parametrize")
    conftest.pytest_collection_modifyitems(None, [plain, other])
    assert plain.added == [] and other.added == []


def test_integration_is_added_exactly_once_when_both_tool_markers_are_set(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setattr(conftest.shutil, "which", _which_only("ffmpeg", "ffprobe", "fpcalc"))
    both = _FakeItem("requires_ffmpeg", "requires_fpcalc")
    conftest.pytest_collection_modifyitems(None, [both])
    assert _names(both.added) == ["integration"]
