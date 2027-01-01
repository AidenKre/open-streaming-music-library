"""A headerless FLAC's fpcalc reply reports ``"duration": 0.00``.

``add_track`` leaves ``trackmetadata.duration`` NULL, so the only duration
source left for the headerless file is decoding it.
"""

from __future__ import annotations

import json
from pathlib import Path
from typing import Any

import pytest

from app.services import audio_identity, fingerprinter
from app.services.ffmpeg_runner import CaptureResult, FfmpegProcessRegistry
from app.services.fingerprinter import FpcalcFingerprinter
from app.services.identity_wakeup import IdentityWakeup
from app.services.identity_worker import AudioIdentityWorker, StepResult
from tests.duplicate_rows import stored_pairs
from tests.fingerprint_fixtures import EXPLICIT, noisy, pin_matcher_settings
from tests.identity_worker_fakes import VARIED_ITEMS, FakeClock, make_worker, worker_args
from tests.identity_worker_fixtures import DIGEST_A, DIGEST_B, add_track, identity, make_db, sql
from tests.owned_database import OwnedTestDatabase
from tests.rows import must
from tests.tool_call_capture import tool_call
from tests.tool_stand_ins import CaptureRunner

type _ToolReplies = tuple[
    FpcalcFingerprinter, dict[Path, CaptureRunner], list[tuple[str, Path, dict[str, Any]]]
]


@pytest.fixture(autouse=True)
def _explicit_matcher_settings(monkeypatch: pytest.MonkeyPatch) -> None:
    pin_matcher_settings(monkeypatch, params=EXPLICIT)


@pytest.fixture
def files(tmp_path: Path) -> tuple[Path, Path, Path, Path]:
    music = tmp_path / "music"
    music.mkdir()
    normal, headerless, mp3 = (
        music / "melody.flac",
        music / "melody_streamed.flac",
        music / "melody.mp3",
    )
    for path in (normal, headerless, mp3):
        path.write_bytes(path.name.encode())
    return tmp_path, normal, headerless, mp3


@pytest.fixture
def tool_replies(
    files: tuple[Path, Path, Path, Path], monkeypatch: pytest.MonkeyPatch
) -> _ToolReplies:
    _, normal, headerless, mp3 = files
    fpcalc = FpcalcFingerprinter("fpcalc", "1.5.1", timeout_s=60)
    prints = {}
    for path, duration, items in (
        (normal, "30", VARIED_ITEMS),
        (headerless, "0.00", VARIED_ITEMS),
        (mp3, "30", noisy(VARIED_ITEMS, bits=2)),
    ):
        raw = f'{{"duration": {duration}, "fingerprint": {json.dumps(items)}}}'.encode()
        prints[path] = CaptureRunner({"fpcalc": CaptureResult(0, raw, "")})

    def print_audio(cmd: list[str], **kwargs: object) -> CaptureResult:
        path = Path(cmd[-1])
        assert path in prints, cmd
        assert "-raw" in cmd and "-json" in cmd, cmd
        return prints[path](cmd, **kwargs)

    monkeypatch.setattr(fingerprinter, "run_capture", print_audio)

    real_capture = audio_identity.run_capture
    audio_calls = []

    def capture_audio(cmd: list[str], **kwargs: object) -> CaptureResult:
        bound = tool_call(real_capture, cmd, **kwargs)
        if cmd[0] == "ffprobe":
            path = Path(cmd[-1])
            assert path in prints, cmd
            audio_calls.append(("probe", path, bound))
            return CaptureResult(
                0,
                b'{"streams": [{"sample_rate": "44100", "channels": 2, '
                b'"bits_per_raw_sample": "16"}]}',
                "",
            )

        assert cmd[0] == "ffmpeg" and "-i" in cmd, cmd
        path = Path(cmd[cmd.index("-i") + 1])
        assert path in prints, cmd
        if "-progress" in cmd:
            assert path == headerless and cmd[-3:] == ["-f", "null", "-"], cmd
            audio_calls.append(("decode", path, bound))
            return CaptureResult(0, b"out_time_us=30000000\nprogress=end\n", "")

        assert cmd[-5:] == ["-f", "hash", "-hash", "sha256", "-"], cmd
        assert cmd[cmd.index("-c:a") + 1] == ("copy" if path == mp3 else "pcm_s32le"), cmd
        audio_calls.append(("hash", path, bound))
        digest = DIGEST_B if path == mp3 else DIGEST_A
        return CaptureResult(0, f"SHA256={digest}\n".encode(), "")

    monkeypatch.setattr(audio_identity, "run_capture", capture_audio)
    return fpcalc, prints, audio_calls


def _converge(
    db: OwnedTestDatabase,
    fpcalc: FpcalcFingerprinter,
    max_steps: int = 300,
    real_versions: bool = False,
) -> StepResult:
    if real_versions:
        # The worker's own tool-versions reader (make_worker replaces it with a fixed string).
        worker = AudioIdentityWorker(
            db,
            wakeup=IdentityWakeup(),
            registry=FfmpegProcessRegistry(),
            clock=FakeClock(),
            compute_exact=audio_identity.compute_exact,
            fingerprinter=fpcalc,
            **worker_args(),
        )
    else:
        worker = make_worker(db, compute=audio_identity.compute_exact, fingerprinter=fpcalc)
    for _ in range(max_steps):
        step = worker.process_one()
        if step.outcome not in ("written", "matched"):
            return step
    raise AssertionError("the worker did not converge")


def _assert_idle(db: OwnedTestDatabase, step: StepResult) -> None:
    assert step.outcome == "idle", step
    rows = sql(db, "SELECT exact_state, fp_state, match_state FROM track_audio_identity")
    assert len(rows) == 3
    assert all("pending" not in row.values() for row in rows), rows


def _pairs(db: OwnedTestDatabase, names: dict[str, str]) -> dict[frozenset[str], tuple[str, int]]:
    return {
        frozenset({names[r["uuid_a"]], names[r["uuid_b"]]}): (r["kind"], r["band_rank"])
        for r in stored_pairs(db).values()
    }


def _print_duration(db: OwnedTestDatabase, uuid_id: str) -> float:
    rows = sql(db, "SELECT duration_s FROM track_audio_fingerprint WHERE uuid_id = ?", (uuid_id,))
    assert len(rows) == 1, "the fingerprint duration must be stored"
    return rows[0]["duration_s"]


def test_a_headerless_flac_is_printed_with_its_decoded_duration_and_matched(
    files: tuple[Path, Path, Path, Path],
    tool_replies: _ToolReplies,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    root, normal, headerless, mp3 = files
    fpcalc, prints, audio_calls = tool_replies
    db = make_db(root)
    uuids = {
        "normal": add_track(db, normal, identity={"fp_state": "pending"}),
        "headerless": add_track(db, headerless, identity={"fp_state": "pending"}),
        "mp3": add_track(db, mp3, codec="mp3", identity={"fp_state": "pending"}),
    }
    monkeypatch.setattr(audio_identity, "_tool_versions_cache", "ffmpeg 8.1")

    step = _converge(db, fpcalc, real_versions=True)

    assert _print_duration(db, uuids["headerless"]) == pytest.approx(30.0, abs=0.1)
    _assert_idle(db, step)
    row = must(identity(db, uuids["headerless"]))
    assert (row["exact_state"], row["fp_state"], row["failure_reason"]) == (
        "current",
        "current",
        None,
    )
    assert row["fp_algorithm"] == "chromaprint-2"
    assert row["tool_versions"] == "ffmpeg 8.1; fpcalc 1.5.1"
    [stored] = sql(
        db,
        "SELECT backend, algorithm, item_count, length(data) AS nbytes "
        "FROM track_audio_fingerprint WHERE uuid_id = ?",
        (uuids["headerless"],),
    )
    assert (stored["backend"], stored["algorithm"]) == ("fpcalc", "chromaprint-2")
    assert stored["item_count"] == len(VARIED_ITEMS)
    assert stored["nbytes"] == 4 * len(VARIED_ITEMS)
    assert all(len(runner.calls) == 1 for runner in prints.values())
    assert [path for kind, path, _ in audio_calls if kind == "decode"] == [headerless]
    names = {u: n for n, u in uuids.items()}
    pairs = _pairs(db, names)
    # Identical decoded audio: an exact pair (the strongest kind wins the stored row).
    assert pairs[frozenset({"normal", "headerless"})] == ("exact", 0)
    # Only the fingerprint layer can find this pair.
    assert pairs[frozenset({"headerless", "mp3"})] == ("fingerprint", 1)
    assert pairs[frozenset({"normal", "mp3"})] == ("fingerprint", 1)


def test_a_headerless_file_whose_exact_layer_is_unsupported_is_still_printed_and_matched(
    files: tuple[Path, Path, Path, Path], tool_replies: _ToolReplies
) -> None:
    root, normal, headerless, mp3 = files
    fpcalc, prints, audio_calls = tool_replies
    db = make_db(root)
    uuids = {
        "normal": add_track(db, normal, identity={"fp_state": "pending"}),
        # A codec the exact layer does not know: exact 'unsupported', no digest.
        "headerless": add_track(
            db, headerless, codec="x-unknown", identity={"fp_state": "pending"}
        ),
        "mp3": add_track(db, mp3, codec="mp3", identity={"fp_state": "pending"}),
    }

    step = _converge(db, fpcalc)

    assert _print_duration(db, uuids["headerless"]) == pytest.approx(30.0, abs=0.1)
    _assert_idle(db, step)
    row = must(identity(db, uuids["headerless"]))
    assert (row["exact_state"], row["fp_state"]) == ("unsupported", "current")
    assert all(len(runner.calls) == 1 for runner in prints.values())
    assert [kind for kind, path, _ in audio_calls if path == headerless] == ["decode"]
    pairs = _pairs(db, {u: n for n, u in uuids.items()})
    assert pairs[frozenset({"normal", "headerless"})] == ("fingerprint", 1)
    assert pairs[frozenset({"headerless", "mp3"})] == ("fingerprint", 1)
