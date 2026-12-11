"""Fakes for the identity-worker tests: a manual clock and a stand-in
for ``audio_identity.compute_exact`` whose digest is the SHA-256 of the file
bytes (an independent oracle; no ffmpeg), with an optional hook that runs a
writer "mid-compute" (after the bytes were read, before the result returns).
"""

import hashlib
from collections.abc import Callable
from pathlib import Path
from typing import Any, TypedDict, Unpack

import pytest

from app import config
from app.database.database import Database
from app.services.audio_identity import KIND_PCM, ExactAudioHash, ExactUnavailable
from app.services.duplicate_detection import MatcherParams
from app.services.ffmpeg_runner import NO_OPTIONS, FfmpegProcessRegistry, ToolOptions
from app.services.fingerprinter import FingerprintFailure
from app.services.identity_wakeup import IdentityWakeup
from app.services.identity_worker import (
    AudioIdentityWorker,
    IdentityWorkerShared,
    default_matcher_version,
)
from app.services.work_pool import WorkPool
from app.services.worker_thread import WorkerThread
from tests.manual_clock import ManualClock
from tests.tool_call_capture import option_fields

T0 = 1_800_000_000
TOOLS = "ffmpeg 9.0.2"


class FakeClock(ManualClock):
    def __init__(self, now: float = T0) -> None:
        super().__init__(now)


def bytes_digest(path: Path) -> str:
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def hash_of(path: Path) -> ExactAudioHash:
    return ExactAudioHash(KIND_PCM, bytes_digest(path), 44100, 2, 16)


class FakeCompute:
    """``compute_exact`` stand-in. ``results`` (queue) overrides the next
    result(s); ``raises`` makes the next call raise; ``mid`` runs once per
    call after the file was read."""

    def __init__(self) -> None:
        self.calls: list[dict[str, Any]] = []
        self.results: list[Any] = []
        self.raises: list[BaseException] = []
        self.mid: Callable[[], object] | None = None

    def __call__(
        self, path: Path | str, codec_hint: str | None, *, options: ToolOptions = NO_OPTIONS
    ) -> ExactAudioHash | ExactUnavailable:
        self.calls.append({"path": str(path), "codec_hint": codec_hint, **option_fields(options)})
        if self.raises:
            raise self.raises.pop(0)
        path = Path(path)
        try:
            readable = path.is_file()
        except OSError:
            readable = False
        result = hash_of(path) if readable else ExactUnavailable("failed", "master_missing")
        if self.mid is not None:
            mid, self.mid = self.mid, None
            mid()
        if self.results:
            return self.results.pop(0)
        return result

    def paths(self) -> list[str]:
        return [c["path"] for c in self.calls]


class PoolArgs(TypedDict, total=False):
    shared: IdentityWorkerShared | None
    instance: int | None
    pool: WorkPool | None
    params: MatcherParams | None
    matcher_version: str | None


def worker_args(**kwargs: Unpack[PoolArgs]) -> dict[str, Any]:
    """The constructor's pool arguments as the app passes them: one shared state
    object, instance 0, a real one-slot pool, and the matcher settings read now.
    A keyword given as None keeps the default."""
    args = {
        "shared": IdentityWorkerShared(),
        "instance": 0,
        "pool": WorkPool(hard_maximum=1, base_budget=1),
        "params": MatcherParams.from_settings(config.settings),
        "matcher_version": default_matcher_version(),
    }
    args.update({k: v for k, v in kwargs.items() if v is not None})
    return args


def make_worker(
    db: Database,
    *,
    clock: Callable[[], float] | None = None,
    compute: Callable[..., ExactAudioHash | ExactUnavailable] | None = None,
    wakeup: IdentityWakeup | None = None,
    registry: FfmpegProcessRegistry | None = None,
    shared: IdentityWorkerShared | None = None,
    instance: int | None = None,
    pool: WorkPool | None = None,
    params: MatcherParams | None = None,
    matcher_version: str | None = None,
    # Reason: tests pass stand-in helpers the worker's declared parameter types reject
    **kwargs,  # noqa: ANN003
) -> AudioIdentityWorker:
    return AudioIdentityWorker(
        db,
        wakeup=wakeup or IdentityWakeup(),
        registry=registry or FfmpegProcessRegistry(),
        clock=clock or FakeClock(),
        compute_exact=compute or FakeCompute(),
        tool_versions=lambda options: TOOLS,
        **worker_args(
            shared=shared,
            instance=instance,
            pool=pool,
            params=params,
            matcher_version=matcher_version,
        ),
        **kwargs,
    )


# --- a scripted fingerprinter (no fpcalc) -----------------------------------------------

from app.services.fingerprinter import RawFingerprint  # noqa: E402

# 200 items whose top 14 bits all differ (coarse diversity 1.0): 'current'.
VARIED_ITEMS = tuple(i << 18 for i in range(200))
# 200 identical items (coarse diversity 0.005): 'low_information'.
FLAT_ITEMS = (0x12345678,) * 200


class FakeFingerprinter:
    """``Fingerprinter`` stand-in. ``results`` (queue) overrides the next
    result(s), else a varied 30 s print; ``raises`` makes the next call raise;
    ``mid`` runs once per call before the result returns (a writer racing the
    compute)."""

    name = "fakeprint"
    algorithm = "chromaprint-2"
    tool_version = "1.6.2"

    def __init__(self) -> None:
        self.calls: list[dict[str, Any]] = []
        self.results: list[Any] = []
        self.raises: list[BaseException] = []
        self.mid: Callable[[], object] | None = None

    def fingerprint(
        self, path: Path | str, *, max_seconds: int = 120, options: ToolOptions = NO_OPTIONS
    ) -> RawFingerprint | FingerprintFailure:
        self.calls.append({"path": str(path), "max_seconds": max_seconds, **option_fields(options)})
        if self.raises:
            raise self.raises.pop(0)
        if self.mid is not None:
            mid, self.mid = self.mid, None
            mid()
        if self.results:
            return self.results.pop(0)
        return RawFingerprint(VARIED_ITEMS, 30.0)

    def paths(self) -> list[str]:
        return [c["path"] for c in self.calls]


# --- A tool run that only a registry kill ends (no process) --------------------------------

import signal  # noqa: E402
import threading  # noqa: E402

from app.services import ffmpeg_runner  # noqa: E402
from app.services.ffmpeg_runner import CaptureResult  # noqa: E402
from tests.tool_call_capture import tool_call  # noqa: E402


class FakeChild:
    """What ``BlockingCapture`` registers in place of a ``Popen``: the command it
    stands for, a return code the kill sets, and the event the kill sets."""

    pid = None

    def __init__(self, args: list[str]) -> None:
        self.args = args
        self.returncode: int | None = None
        self.killed = threading.Event()

    def poll(self) -> int | None:
        return self.returncode


class BlockingCapture:
    """A ``run_capture`` stand-in for one identity run that never finishes by
    itself: it registers a ``FakeChild`` on the registry of the run's own
    options (an identity job key required), sets ``registered``, and returns
    ``-SIGKILL`` only once that child is killed. The registry is the real one:
    its ``register``, ``close`` and ``_kill_locked`` run unchanged; only the
    module's ``_kill_group`` (the signal to a process group) is replaced, by a
    recorder that kills the fake child. ``watch(worker)`` makes each kill also
    record whether that worker had been told to stop. ``release()`` is the
    test's clean-up for a failed run; ``released`` tells whether it was needed."""

    def __init__(self, monkeypatch: pytest.MonkeyPatch) -> None:
        self.calls: list[dict[str, Any]] = []
        self.children: list[FakeChild] = []
        self.kills: list[Any] = []
        self.stop_set_at_kill: list[bool | None] = []
        self.registered = threading.Event()
        self.released = False
        self._worker = None
        monkeypatch.setattr(ffmpeg_runner, "_kill_group", self._kill_group)

    def watch(self, worker: WorkerThread) -> None:
        self._worker = worker

    def __call__(self, cmd: list[str], **kwargs: object) -> CaptureResult:
        call = tool_call(ffmpeg_runner.run_capture, cmd, **kwargs)
        registry, job_id = call["registry"], call["job_id"]
        assert isinstance(registry, ffmpeg_runner.FfmpegProcessRegistry), registry
        assert isinstance(job_id, tuple) and job_id[0] == "identity", job_id
        self.calls.append(call)
        child = FakeChild(list(cmd))
        self.children.append(child)
        try:
            registry.register(job_id, child)
            self.registered.set()
            child.killed.wait()
            return CaptureResult(-signal.SIGKILL, b"", "")
        finally:
            registry.discard(job_id)

    def _kill_group(self, proc: FakeChild) -> bool:
        self.kills.append(proc)
        assert any(proc is child for child in self.children), proc
        self.stop_set_at_kill.append(None if self._worker is None else self._worker._stop.is_set())
        proc.returncode = -signal.SIGKILL
        proc.killed.set()
        return True

    def release(self) -> None:
        for child in self.children:
            if not child.killed.is_set():
                self.released = True
                child.killed.set()
