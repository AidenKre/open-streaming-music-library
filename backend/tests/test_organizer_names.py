"""How many rounds of "choose a name, the move was refused" an import may take:
sized from the work pool's hard maximum, 16 when no pool gives one."""

from __future__ import annotations

import dataclasses
from collections.abc import Callable
from pathlib import Path
from typing import TypedDict, Unpack

import pytest

import app.services.organizer as organizer
from app.models.track_meta_data import TrackMetaData
from app.services.audio_identity import AudioIdentity
from app.services.ffmpeg_runner import ToolLane, ToolOptions
from app.services.file_ops import MoveResult
from app.services.import_outcome import ImportOutcome
from app.services.work_pool import Slot, WorkPool
from tests.conftest import acquire_on_own_thread
from tests.name_clash_rig import Rig
from tests.rows import must
from tests.test_work_pool import _Clock as _PoolClock  # the pool's own injected clock

# Every pool test runs on one core and on a large server.
POOL_SIZES = [1, 12]


@pytest.fixture
def rig(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Rig:
    return Rig(tmp_path, monkeypatch)


def test_the_attempts_are_twice_the_larger_of_eight_and_the_hard_maximum() -> None:
    assert organizer.name_attempts(1) == 16
    assert organizer.name_attempts(8) == 16
    assert organizer.name_attempts(12) == 24


def test_a_context_without_the_setting_allows_sixteen_attempts(rig: Rig) -> None:
    assert rig.organizer.ctx.name_attempts == 16


def _lose_the_name_race(monkeypatch: pytest.MonkeyPatch, folder: Path, lost: int) -> list[str]:
    """The first ``lost`` moves are refused because another import placed a
    different track at the chosen name just before; the next one really moves."""
    real_move = organizer.move_file
    calls: list[str] = []

    def move(file_path: Path, destination_path: Path) -> MoveResult:
        calls.append(destination_path.name)
        if len(calls) <= lost:
            destination_path.parent.mkdir(parents=True, exist_ok=True)
            destination_path.write_bytes(f"racer{len(calls)}|x".encode())
            return MoveResult(moved=False)
        return real_move(file_path=file_path, destination_path=destination_path)

    monkeypatch.setattr(organizer, "move_file", move)
    return calls


def test_an_import_that_loses_twenty_three_races_ends_with_sixteen_attempts_by_default(
    rig: Rig, monkeypatch: pytest.MonkeyPatch
) -> None:
    source = rig.source("a", "song.flac", b"mine|t")
    calls = _lose_the_name_race(monkeypatch, rig.folder, lost=23)

    assert rig.organize(source) is ImportOutcome.MOVE_FAILED

    assert len(calls) == 16


def test_an_import_that_loses_twenty_three_races_finds_a_name_with_twenty_four_attempts(
    rig: Rig, monkeypatch: pytest.MonkeyPatch
) -> None:
    rig.organizer = organizer.Organizer(
        dataclasses.replace(rig.organizer.ctx, name_attempts=organizer.name_attempts(12))
    )
    source = rig.source("a", "song.flac", b"mine|t")
    calls = _lose_the_name_race(monkeypatch, rig.folder, lost=23)

    assert rig.organize(source) is ImportOutcome.IMPORTED

    assert len(calls) == 24
    assert (rig.folder / "song (24).flac").read_bytes() == b"mine|t"


# --- a loose file of a wide codec asks for three slots before its hash ---


class _Reweighs:
    """Records each re-weigh a slot is asked for, then lets the pool answer."""

    def __init__(self, monkeypatch: pytest.MonkeyPatch) -> None:
        from app.services import work_pool

        self.asked: list[int] = []
        real: Callable[..., bool] = work_pool.Slot.reweigh

        def reweigh(slot: Slot, slots: int, **kwargs: object) -> bool:
            self.asked.append(slots)
            return real(slot, slots, **kwargs)

        monkeypatch.setattr(work_pool.Slot, "reweigh", reweigh)


class _ComputeOptions(TypedDict):
    options: ToolOptions


def _organize_under(
    rig: Rig,
    monkeypatch: pytest.MonkeyPatch,
    source: Path,
    meta: TrackMetaData | None,
    held: Slot | ToolLane | None,
    *,
    events: list[tuple[str, object]] | None = None,
) -> ImportOutcome:
    """Organize ``source`` with ``held`` set as the import's slot (no block when
    None); ``events`` records the slot's count at the probe and at the hash."""
    from unittest.mock import patch

    from app.services import audio_identity, metadata
    from tests.name_clash_rig import META

    meta = META if meta is None else meta
    events = [] if events is None else events
    real_compute = audio_identity.compute_identity

    def probe(file_path: Path, timeout: float | None = None) -> TrackMetaData:
        events.append(("probe", getattr(held, "count", None)))
        return meta

    def compute(
        path: Path, codec_hint: str | None, **kwargs: Unpack[_ComputeOptions]
    ) -> AudioIdentity:
        events.append(("hash", getattr(kwargs["options"].held, "count", None)))
        return real_compute(path, codec_hint, **kwargs)

    monkeypatch.setattr(audio_identity, "compute_identity", compute)
    with (
        patch("app.services.organizer.get_track_metadata", side_effect=probe),
        patch("app.services.organizer.extract_cover_art_bytes", return_value=None),
    ):
        if held is None:
            return rig.organizer.organize(source)
        with metadata.tool_options(ToolOptions(held=held, low_priority=True)):
            return rig.organizer.organize(source)


def _bulk_slot(pool: WorkPool, slots: int = 1) -> Slot | None:
    from app.services.work_pool import WorkLevel

    return pool.acquire(
        WorkLevel.BULK, source="import_folder", should_stop=lambda: False, slots=slots
    )


@pytest.mark.parametrize("hard_max", POOL_SIZES)
def test_a_flac_loose_file_asks_for_three_slots_after_its_probe_and_before_its_hash(
    rig: Rig, monkeypatch: pytest.MonkeyPatch, hard_max: int
) -> None:
    from app.services.work_pool import WorkPool

    reweighs = _Reweighs(monkeypatch)
    pool = WorkPool(hard_maximum=hard_max, base_budget=hard_max, clock=_PoolClock())
    slot = must(_bulk_slot(pool))
    events: list[tuple[str, object]] = []

    outcome = _organize_under(
        rig, monkeypatch, rig.source("a", "song.flac", b"mine|t"), None, slot, events=events
    )

    assert outcome is ImportOutcome.IMPORTED
    assert reweighs.asked == [3]
    assert events == [("probe", 1), ("hash", 3)]
    assert pool.running == 3
    slot.release(finished=True)


@pytest.mark.parametrize("hard_max", POOL_SIZES)
def test_an_mp3_loose_file_keeps_its_one_slot(
    rig: Rig, monkeypatch: pytest.MonkeyPatch, hard_max: int
) -> None:
    from app.models.track_meta_data import TrackMetaData
    from app.services.work_pool import WorkPool

    reweighs = _Reweighs(monkeypatch)
    pool = WorkPool(hard_maximum=hard_max, base_budget=hard_max, clock=_PoolClock())
    slot = must(_bulk_slot(pool))
    events: list[tuple[str, object]] = []

    outcome = _organize_under(
        rig,
        monkeypatch,
        rig.source("a", "song.mp3", b"mine|t"),
        TrackMetaData(title="Song", artist="Artist", album="Album", codec="mp3", duration=1.0),
        slot,
        events=events,
    )

    assert outcome is ImportOutcome.IMPORTED
    assert reweighs.asked == []
    assert events == [("probe", 1), ("hash", 1)]
    slot.release(finished=True)


@pytest.mark.parametrize("hard_max", POOL_SIZES)
def test_a_slot_already_at_three_is_not_reweighed(
    rig: Rig, monkeypatch: pytest.MonkeyPatch, hard_max: int
) -> None:
    from app.services.work_pool import WIDE_DECODE_SLOTS, WorkPool

    reweighs = _Reweighs(monkeypatch)
    pool = WorkPool(hard_maximum=hard_max, base_budget=hard_max, clock=_PoolClock())
    slot = must(_bulk_slot(pool, slots=WIDE_DECODE_SLOTS))

    outcome = _organize_under(rig, monkeypatch, rig.source("a", "song.flac", b"mine|t"), None, slot)

    assert outcome is ImportOutcome.IMPORTED
    assert reweighs.asked == []
    slot.release(finished=True)


def test_with_no_slot_held_nothing_is_reweighed(rig: Rig, monkeypatch: pytest.MonkeyPatch) -> None:
    from app.services.ffmpeg_runner import ToolLane

    reweighs = _Reweighs(monkeypatch)

    assert (
        _organize_under(rig, monkeypatch, rig.source("a", "song.flac", b"mine|t"), None, None)
        is ImportOutcome.IMPORTED
    )
    assert (
        _organize_under(
            rig, monkeypatch, rig.source("b", "other.flac", b"other|t"), None, ToolLane.STARTUP
        )
        is ImportOutcome.IMPORTED
    )
    assert reweighs.asked == []


def test_on_one_core_a_flac_loose_file_runs_alone(
    rig: Rig, monkeypatch: pytest.MonkeyPatch
) -> None:
    from app.services.work_pool import WorkPool

    reweighs = _Reweighs(monkeypatch)
    pool = WorkPool(hard_maximum=1, base_budget=1, clock=_PoolClock())
    slot = must(_bulk_slot(pool))
    events: list[tuple[str, object]] = []

    outcome = _organize_under(
        rig, monkeypatch, rig.source("a", "song.flac", b"mine|t"), None, slot, events=events
    )

    assert outcome is ImportOutcome.IMPORTED
    assert reweighs.asked == [3]
    assert events[-1][0] == "hash" and not slot.released
    slot.release(finished=True)


@pytest.mark.parametrize("hard_max", [4, 12])
def test_a_stop_during_the_reweigh_ends_the_import_as_stopped_with_nothing_moved(
    rig: Rig, monkeypatch: pytest.MonkeyPatch, hard_max: int
) -> None:
    from app.services.work_pool import WorkLevel, WorkPool

    reweighs = _Reweighs(monkeypatch)
    # A budget of two: the other job's slot leaves one, so three are never granted.
    pool = WorkPool(hard_maximum=hard_max, base_budget=2, clock=_PoolClock())
    slot = must(_bulk_slot(pool))
    # Another job holds the second slot; the stop ends the wait.
    other = acquire_on_own_thread(
        pool, WorkLevel.BULK, source="upload_check", should_stop=lambda: False
    )
    rig.organizer = organizer.Organizer(
        dataclasses.replace(rig.organizer.ctx, should_stop=lambda: True)
    )
    events = []
    source = rig.source("a", "song.flac", b"mine|t")

    outcome = _organize_under(rig, monkeypatch, source, None, slot, events=events)

    assert outcome is ImportOutcome.STOPPED
    assert reweighs.asked == [3]
    assert source.read_bytes() == b"mine|t"
    assert not rig.folder.exists() or list(rig.folder.iterdir()) == []
    assert [e for e in events if e[0] == "hash"] == []
    assert slot.released
    other.release()
