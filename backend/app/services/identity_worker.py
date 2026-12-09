"""The audio-identity maintenance worker.

``process_one()`` is one synchronous step: take the next queued row, stat()
the master, compute the pending layers and write them with a compare-and-set
(generation, master path, second equal stat(), no edit_journal row). A row
whose exact layer is settled but whose ``match_state`` is pending gets a match
step instead: find its duplicates and store the candidate pairs.
"""

from __future__ import annotations

import itertools
import logging
import threading
import time
from collections.abc import Callable, Hashable, Mapping
from collections.abc import Set as AbstractSet
from dataclasses import dataclass, replace
from pathlib import Path
from typing import Any, Literal

from app import config
from app.core.invariant import not_none
from app.core.operator_log import operator_logger
from app.core.owner import ANY_OWNER
from app.core.sqlite_busy import is_sqlite_busy
from app.database.core import FINGERPRINT_COLUMNS
from app.database.database import Database
from app.services import audio_identity
from app.services.audio_identity import (
    REASON_INTERNAL_ERROR,
    REASON_KILLED,
    REASON_TOOL_MISSING,
    AudioIdentity,
    ExactAudioHash,
    ExactUnavailable,
    FingerprintIdentity,
    FingerprintUnavailable,
    fingerprint_to_columns,
    identity_to_columns,
)
from app.services.duplicate_detection import (
    DuplicateMatch,
    MatcherParams,
    _rank_key,
    classifier_version,
)
from app.services.duplicate_detection import (
    matcher_version as _matcher_version_of,
)
from app.services.ffmpeg_runner import FfmpegProcessRegistry, ToolOptions
from app.services.fingerprinter import Fingerprinter, RawFingerprint
from app.services.fingerprinter import classify as classify_print
from app.services.identity_wakeup import IdentityWakeup
from app.services.matching_helper import MatchingHelper, MatchingUnavailable
from app.services.work_pool import (
    BUSY_RETRY_S,
    WIDE_DECODE_SLOTS,
    WorkPool,
    WorkSource,
    acquire_for,
    needs_wide_decode,
)
from app.services.worker_thread import PooledWorker, WorkerThread

logger = logging.getLogger(__name__)

Exact = ExactAudioHash | ExactUnavailable

IDLE_POLL_S = 60.0
JOIN_TIMEOUT_S = 10.0
BACKOFF_S = (60, 3600, 86400)
MAX_ATTEMPTS = len(BACKOFF_S) + 1  # 1 min, 1 h and 1 day waits, then failed on the 4th failure
TOOL_MISSING_RETRY_S = 300.0

_Stat = tuple[int, int, int]
_stat = audio_identity.stat_snapshot
# States that hold no print: a changed digest leaves them as they are.
_FP_NO_PRINT = frozenset({"pending", "unavailable"})
_MAX_DEFERRED = 256


def default_matcher_version() -> str:
    """The matcher version for the current settings (read at call time)."""
    return _matcher_version_of(MatcherParams.from_settings(config.settings))


@dataclass(frozen=True)
class StepResult:
    outcome: str
    uuid_id: str | None = None
    delay_s: float = 0.0  # how long the loop waits before the next step


class IdentityWorkerShared:
    """What every identity worker instance shares: the tracks in flight, the
    rows set aside (uuid -> generation it is set aside at, and until when; a
    generation bump or the expiry lifts it) and the two tool pauses. Every
    attribute is touched only under ``lock``; no slot, token or track lock is
    ever taken while it is held."""

    def __init__(self) -> None:
        self.lock = threading.Lock()
        self.in_flight: set[str] = set()
        self.deferred: dict[str, int] = {}
        self.deferred_until: dict[str, float] = {}
        self.ffmpeg_paused_until: float = 0.0
        self.fp_paused_until: float = 0.0
        self.warned: set[str] = set()

    def pick(
        self, choose: Callable[[Mapping[str, int], AbstractSet[str]], str | None]
    ) -> str | None:
        """Choose a track and register it as in flight, in one step under the lock."""
        with self.lock:
            uuid_id = choose(self.deferred, self.in_flight)
            if uuid_id is not None:
                self.in_flight.add(uuid_id)
            return uuid_id

    def done(self, uuid_id: str) -> None:
        """The track is no longer in flight (idempotent)."""
        with self.lock:
            self.in_flight.discard(uuid_id)

    def pause(self, kind: Literal["ffmpeg", "fpcalc"], until: float) -> bool:
        """Pause ``kind`` until ``until``; True only the first time it is paused."""
        with self.lock:
            if kind == "ffmpeg":
                self.ffmpeg_paused_until = until
            else:
                self.fp_paused_until = until
            if kind in self.warned:
                return False
            self.warned.add(kind)
            return True


class AudioIdentityWorker(PooledWorker, WorkerThread):
    thread_name = "audio-identity-worker"
    join_timeout_s = JOIN_TIMEOUT_S
    job_kind = "identity"

    def __init__(
        self,
        database: Database,
        *,
        shared: IdentityWorkerShared,
        instance: int,
        pool: WorkPool,
        wakeup: IdentityWakeup,
        registry: FfmpegProcessRegistry,
        params: MatcherParams,
        matcher_version: str,
        fingerprinter: Fingerprinter | None = None,
        journal_finisher: Callable[[], Any] | None = None,
        clock: Callable[[], float] = time.time,
        compute_exact: Callable[..., Exact] = audio_identity.compute_exact,
        tool_versions: Callable[[ToolOptions], str | None] | None = None,
        idle_poll_s: float = IDLE_POLL_S,
        matching_helper: MatchingHelper | None = None,
    ) -> None:
        self.database = database
        self.wakeup = wakeup  # before the pool can reach on_tick
        super().__init__(
            pool=pool, source=WorkSource.IDENTITY, instance=instance, kill_registry=registry
        )
        self.shared = shared
        self.registry = registry
        self._clock = clock
        self._compute_exact = compute_exact
        self._fingerprinter = fingerprinter
        self._journal_finisher = journal_finisher
        self._params = params  # classification thresholds
        self._tool_versions = tool_versions or (
            lambda options: audio_identity.tool_versions(
                fingerprinter=self._fingerprinter, options=options
            )
        )
        self._idle_poll_s = idle_poll_s
        # None only for a worker built directly by a test: it then compares
        # prints in this process. A worker given a helper never does.
        self._matching_helper = matching_helper
        self._matcher_version = matcher_version
        self._layer: str | None = None  # which layer the step in flight is on
        self._job_ids = itertools.count(1)
        # What the step in flight knows, for recording an unexpected failure.
        self._uuid: str | None = None
        self._subject: dict | None = None
        self._stat1: _Stat | None = None
        self._stat_known = False

    def _wait(self, timeout: float | None) -> None:
        self.wakeup.wait(timeout)

    def _signal(self) -> None:
        self.wakeup.notify()

    def on_tick(self) -> None:
        """The pool's clock does not end the idle wait: the worker is woken by
        the writers' ``IdentityWakeup`` and idles ``IDLE_POLL_S`` otherwise."""

    def run_step(self) -> float | None:
        result = self.process_one()
        return result.delay_s if result.delay_s > 0 else None

    def process_one(self) -> StepResult:
        """One step; never raises an Exception."""
        self._uuid = self._subject = self._stat1 = None
        self._stat_known = False
        self._layer = None
        try:
            return self._step()
        except Exception as e:  # noqa: BLE001 - the loop must survive anything
            return self._after_exception(e)
        finally:
            if self._uuid is not None:
                self.shared.done(self._uuid)

    def _step(self) -> StepResult:
        db = self.database
        now = int(self._clock())
        shared = self.shared
        with shared.lock:
            for expired in [u for u, t in shared.deferred_until.items() if t <= now]:
                shared.deferred.pop(expired, None)
                shared.deferred_until.pop(expired, None)
            ffmpeg_paused_until = shared.ffmpeg_paused_until
        if now < ffmpeg_paused_until:
            # Paused for a missing tool: a wake-up does not end the wait.
            return StepResult("tool_missing", delay_s=ffmpeg_paused_until - now)
        fingerprint = self._fingerprint_enabled(now)
        uuid_id = self._uuid = shared.pick(
            lambda deferred, in_flight: db.next_identity_work(
                now, skip=deferred, owner_id=ANY_OWNER, fingerprint=fingerprint, in_flight=in_flight
            )
        )
        if uuid_id is None:
            if self._journal_finisher is not None:
                try:
                    self._journal_finisher()
                except Exception as e:  # noqa: BLE001 - idling must survive it
                    logger.warning("journal finisher failed: %s", type(e).__name__)
            return StepResult("idle", delay_s=self._idle_poll_s)
        subject = db.get_identity_subject(uuid_id, owner_id=ANY_OWNER)
        if subject is None:
            return StepResult("vanished", uuid_id)
        self._subject = subject
        layer = self._work_layer(subject, now)
        if layer in ("exact", "fingerprint"):
            return self._in_slot(layer, subject, now)
        if layer == "match":
            pool = self.live_pool()
            slot = acquire_for(pool, self.source, should_stop=self._stop.is_set)
            if slot is None:  # a stop or a closed pool
                return StepResult("stopped", uuid_id)
            # Everything after the grant runs inside the release: a read that raises leaks nothing.
            token = finished = False
            result = None
            try:
                now = int(
                    self._clock()
                )  # the backoff counts from the attempt, not from before the wait
                if not self._still_due(subject, "match"):
                    return StepResult("discarded", uuid_id, delay_s=0)
                token = pool.matcher_token.try_take()
                if token:
                    self._layer = "match"
                    result = self._match(subject, now)
                    finished = True  # only a match that returned is a finished job
            finally:
                if token:
                    pool.matcher_token.release()
                slot.release(finished=finished)
            if not token:
                return self._while_token_taken(now)
            result = not_none(result, "the match's result")
            if result.outcome == "discarded":
                # An unexplained refusal must not hot-loop; a generation bump retries now.
                current = db.get_identity_subject(uuid_id, owner_id=ANY_OWNER)
                if current is not None and current["generation"] == subject["generation"]:
                    self._defer(uuid_id, subject["generation"], now + BACKOFF_S[0])
            return result
        # Queued but nothing is due for this worker: set it aside, never spin.
        self._defer(uuid_id, subject["generation"], now + BACKOFF_S[0])
        return StepResult("discarded", uuid_id, delay_s=0)

    def _while_token_taken(self, now: int) -> StepResult:
        """The matcher token is taken: do a hash or a print instead; with none to
        do, wait for the token holding no slot and no lock, then pick again from
        the top."""
        db, shared = self.database, self.shared
        shared.done(not_none(self._uuid, "the item in flight"))
        self._uuid = self._subject = None
        fingerprint = self._fingerprint_enabled(now)
        uuid_id = self._uuid = shared.pick(
            lambda deferred, in_flight: db.next_identity_work(
                now,
                skip=deferred,
                owner_id=ANY_OWNER,
                fingerprint=fingerprint,
                layers=("exact", "fingerprint"),
                in_flight=in_flight,
            )
        )
        subject = None
        if uuid_id is not None:
            subject = db.get_identity_subject(uuid_id, owner_id=ANY_OWNER)
            if subject is None:
                return StepResult("vanished", uuid_id)
            self._subject = subject
            layer = self._work_layer(subject, now)
            if layer in ("exact", "fingerprint"):
                return self._in_slot(layer, subject, now)
            shared.done(uuid_id)  # nothing to do on it here: not kept in flight while waiting
            self._uuid = self._subject = None
        if not self.live_pool().matcher_token.wait_free(should_stop=self._stop.is_set):
            return StepResult("stopped")
        return StepResult("token_free")

    def _in_slot(self, layer: str, subject: dict, now: int) -> StepResult:
        """Run an exact or fingerprint step holding a pool slot: three for an
        exact step of a wide codec, else one. No lock is held while it waits."""
        wide = layer == "exact" and needs_wide_decode(subject["codec"])
        slot = acquire_for(
            self.live_pool(),
            self.source,
            should_stop=self._stop.is_set,
            slots=WIDE_DECODE_SLOTS if wide else 1,
        )
        if slot is None:  # a stop or a closed pool
            return StepResult("stopped", subject["uuid_id"])
        started = False
        try:  # everything after the grant: a read that raises leaks no slot
            now = int(
                self._clock()
            )  # the backoff counts from the attempt, not from before the wait
            if not self._still_due(subject, layer):
                return StepResult("discarded", subject["uuid_id"], delay_s=0)
            self.slot = slot
            started = True
            if layer == "exact":
                return self._exact_step(subject, now)
            return self._fingerprint_step(subject, now)
        finally:
            self.slot = None
            slot.release(finished=started)

    def _still_due(self, subject: dict, layer: str) -> bool:
        """After a wait for a slot: an edit, a deletion or another worker's result
        may have come meanwhile. Work that is no longer due starts no tool."""
        return self.database.identity_work_still_due(
            uuid_id=subject["uuid_id"], owner_id=subject["owner_id"], kind=layer
        )

    def _work_layer(self, subject: dict, now: int) -> str | None:
        """The one layer a step works on for this row (exact, fingerprint, match),
        or None when nothing is due for this worker."""
        if subject["exact_state"] == "pending":
            return "exact"
        if (
            self._fingerprint_enabled(now)
            and subject["fp_state"] == "pending"
            and subject["exact_state"] in ("current", "unsupported")
            and (subject["next_attempt_at"] is None or subject["next_attempt_at"] <= now)
        ):
            return "fingerprint"
        if subject["match_state"] == "pending":
            return "match"
        return None

    def _fingerprint_enabled(self, now: int) -> bool:
        if self._fingerprinter is None:
            return False
        with self.shared.lock:
            return now >= self.shared.fp_paused_until

    def _tool_runs(self, kind: str) -> None:
        """A step of ``kind`` succeeded: a tool that goes missing again warns again."""
        with self.shared.lock:
            self.shared.warned.discard(kind)

    def _exact_step(self, subject: dict, now: int) -> StepResult:
        uuid_id = subject["uuid_id"]
        self._layer = "exact"
        path = subject["file_path"]
        stat1 = self._stat1 = _stat(path)
        self._stat_known = True

        exact = self._compute_exact_layer(subject, path)
        if isinstance(exact, ExactUnavailable) and exact.state == "failed":
            return self._handle_failure(subject, exact, now)
        values = self._exact_values(subject, exact, stat1, now)
        self._tool_runs("ffmpeg")
        if self._write(subject, values):
            self._undefer(uuid_id)
            return StepResult("written", uuid_id)
        return StepResult("discarded", uuid_id)

    def _matches_through_helper(
        self,
        helper: MatchingHelper,
        uuid_id: str,
        owner: int,
        identity: AudioIdentity,
        fingerprint: FingerprintIdentity | None,
    ) -> tuple[DuplicateMatch, ...]:
        """The exact matches here, the fingerprint matches from the helper, merged
        and ordered as ``find_matches`` does. The caller holds the matcher token.
        A failed request raises ``MatchingUnavailable``; nothing is compared here."""
        exact_matches = self.database.find_duplicates_for_track(
            uuid_id, replace(identity, fingerprint=None), owner_id=owner
        )
        if fingerprint is None or fingerprint.state != "current":
            return exact_matches
        seen = {m.subject for m in exact_matches}
        found = helper.match(
            owner_id=owner,
            subject_print=fingerprint,
            params=self._params,
            exclude=frozenset({uuid_id}),
            staged=None,
            include_waiting=False,
        )
        merged = list(exact_matches) + [m for m in found if m.subject not in seen]
        return tuple(sorted(merged, key=_rank_key))

    def _match(self, subject: dict, now: int) -> StepResult:
        """Find and store the subject's duplicate pairs."""
        uuid_id, owner = subject["uuid_id"], subject["owner_id"]
        if subject["exact_state"] == "current":
            exact = ExactAudioHash(
                subject["exact_kind"],
                subject["exact_digest"],
                subject["sample_rate_hz"],
                subject["channels"],
                subject["bits_per_sample"],
            )
        else:
            exact = ExactUnavailable(subject["exact_state"], None)
        fingerprint = None
        if subject["fp_state"] == "current":
            fingerprint = self.database.get_identity_fingerprint(uuid_id, owner_id=owner)
        identity = AudioIdentity(
            exact=exact, tool_versions=None, computed_at=now, fingerprint=fingerprint
        )
        if self._matching_helper is None:
            matches = self.database.find_duplicates_for_track(uuid_id, identity, owner_id=owner)
        else:
            matches = self._matches_through_helper(
                self._matching_helper, uuid_id, owner, identity, fingerprint
            )
        if self.database.store_duplicate_candidates(
            uuid_id,
            generation=subject["generation"],
            exact_state=subject["exact_state"],
            fp_state=subject["fp_state"],
            matches=matches,
            matcher_version=self._matcher_version,
            now=now,
            owner_id=owner,
        ):
            self._undefer(uuid_id)
            return StepResult("matched", uuid_id)
        return StepResult("discarded", uuid_id)

    def _undefer(self, uuid_id: str) -> None:
        shared = self.shared
        with shared.lock:
            shared.deferred.pop(uuid_id, None)
            shared.deferred_until.pop(uuid_id, None)

    def _defer(self, uuid_id: str, generation: int, until: float) -> None:
        """Set a row aside (bounded; the oldest entry goes first when full)."""
        shared = self.shared
        with shared.lock:
            if uuid_id not in shared.deferred and len(shared.deferred) >= _MAX_DEFERRED:
                oldest = next(iter(shared.deferred))
                shared.deferred.pop(oldest, None)
                shared.deferred_until.pop(oldest, None)
            shared.deferred[uuid_id] = generation
            shared.deferred_until[uuid_id] = until

    def _write(
        self, subject: dict, values: dict[str, Any], fingerprint: dict | None = None
    ) -> bool:
        """The CAS write. A refusal while the master's stat moved (bytes changing
        before any generation bump) sets the row aside for BACKOFF_S[0]."""
        written = self._write_cas(subject, values, fingerprint)
        if not written and _stat(subject["file_path"]) != self._stat1:
            self._defer(subject["uuid_id"], subject["generation"], self._clock() + BACKOFF_S[0])
        return written

    def _write_cas(
        self, subject: dict, values: dict[str, Any], fingerprint: dict | None = None
    ) -> bool:
        path, stat1 = subject["file_path"], self._stat1
        return self.database.update_identity_if_unchanged(
            subject["uuid_id"],
            generation=subject["generation"],
            file_path=path,
            values=values,
            verify=lambda: _stat(path) == stat1,
            owner_id=subject["owner_id"],
            fingerprint=fingerprint,
        )

    def _compute_exact_layer(self, subject: dict, path: str) -> Exact:
        job_id = self.job_id(next(self._job_ids))
        try:
            return self._process_step(self._exact_job, subject, path, job_id=job_id)
        finally:
            self.registry.forget(job_id)

    def _exact_job(self, subject: dict, path: str, *, job_id: Hashable) -> Exact:
        if self._stop.is_set():  # a stop between the loop check and here must not be lost
            return ExactUnavailable("failed", REASON_KILLED)
        return self._compute_exact(Path(path), subject["codec"], options=self._tool_options(job_id))

    def _fingerprint_job(
        self, subject: dict, path: str, *, job_id: Hashable
    ) -> FingerprintIdentity | FingerprintUnavailable:
        if self._stop.is_set():  # a stop between the loop check and here must not be lost
            return FingerprintUnavailable(REASON_KILLED)
        return audio_identity.compute_fingerprint(
            Path(path),
            not_none(self._fingerprinter, "the fingerprinter"),
            params=self._params,
            known_duration_s=subject["duration"],
            options=self._tool_options(job_id),
        )

    def _versions(self) -> str | None:
        """The tool versions to record: inside a step through the step's options
        (its slot); outside a slot from the cache only, which starts no process
        and is None when empty."""
        if self.slot is None:
            return audio_identity.cached_tool_versions(fingerprinter=self._fingerprinter)
        return self._tool_versions(self._tool_options(None))

    def _tool_options(self, job_id: Hashable | None) -> ToolOptions:
        """Every identity tool run: killable through this worker's registry, low priority."""
        return ToolOptions(registry=self.registry, job_id=job_id, low_priority=True, held=self.slot)

    def _exact_values(
        self, subject: dict, exact: Exact, stat1: _Stat | None, now: int
    ) -> dict[str, Any]:
        values = identity_to_columns(
            AudioIdentity(exact=exact, tool_versions=self._versions(), computed_at=now)
        )
        if stat1 is not None:
            values.update(zip(("stat_size", "stat_mtime_ns", "stat_inode"), stat1, strict=False))
        values.update(attempts=0, next_attempt_at=None, failure_reason=None)
        values.update(
            self._fp_after_exact(
                subject, exact.digest if isinstance(exact, ExactAudioHash) else None
            )
        )
        return values

    def _fp_after_exact(self, subject: dict, digest: str | None) -> dict[str, Any]:
        """The one rule for the fingerprint after an exact result: keep it only when
        the kept digest and the new digest are both known and equal. Without that
        proof (``digest`` None: unsupported or finally failed; or a changed digest)
        a settled print goes back to pending; pending and unavailable stay. A
        ``failed`` print is not a stored print: a successful exact compute retries it."""
        old, fp_state = subject["exact_digest"], subject["fp_state"]
        if digest is not None and old == digest and fp_state != "failed":
            return {}
        if digest is not None and old is not None and old != digest and fp_state != "pending":
            logger.warning(
                "audio identity anomaly: digest changed for %s while the fingerprint was kept",
                subject["uuid_id"],
            )
        return {} if fp_state in _FP_NO_PRINT else {"fp_state": "pending"}

    @staticmethod
    def _attempt_values(attempts: int, reason: str | None, now: int) -> dict[str, Any]:
        """Count one failed attempt: back off, or fail the layer after MAX_ATTEMPTS."""
        n = attempts + 1
        if n >= MAX_ATTEMPTS:
            return {
                "state": "failed",
                "attempts": n,
                "next_attempt_at": None,
                "failure_reason": reason,
            }
        return {
            "state": "pending",
            "attempts": n,
            "next_attempt_at": now + BACKOFF_S[n - 1],
            "failure_reason": reason,
        }

    def _record_attempt(
        self, subject: dict, reason: str | None, now: int, layer: str = "exact"
    ) -> StepResult:
        """Count an attempt through the same CAS; if a writer raced it, change nothing.
        ``layer`` picks the state it moves: exact_state, or the fingerprint's
        (a final failure is written through ``fingerprint=`` and drops the blob)."""
        attempt = self._attempt_values(subject["attempts"], reason, now)
        state = attempt.pop("state")
        attempt["tool_versions"] = self._versions()  # so an unchanged tool never revives it
        fingerprint = None
        if layer == "exact":
            attempt["exact_state"] = state
            if state == "failed":
                if self._fingerprinter is not None and subject["fp_state"] != "unavailable":
                    # The file cannot be read, so the print fails with it (no fpcalc run).
                    fingerprint = self._failed_fingerprint()
                elif subject["fp_state"] != "failed":
                    # The final failure proves nothing about the audio: a stored print
                    # goes back to pending. A failed one stays (pending would strand it).
                    attempt.update(self._fp_after_exact(subject, None))
        elif state == "failed":
            fingerprint = self._failed_fingerprint()
        if self._write(subject, attempt, fingerprint=fingerprint):
            return StepResult("failed", subject["uuid_id"])
        return StepResult("discarded", subject["uuid_id"])

    def _failed_fingerprint(self) -> dict[str, Any]:
        """The final-failure fingerprint write: state failed with the algorithm, no blob."""
        fingerprint = dict.fromkeys(FINGERPRINT_COLUMNS)
        fingerprinter = not_none(self._fingerprinter, "the fingerprinter")
        fingerprint.update(fp_state="failed", fp_algorithm=fingerprinter.algorithm)
        return fingerprint

    def _handle_failure(self, subject: dict, exact: ExactUnavailable, now: int) -> StepResult:
        reason, uuid_id = exact.reason, subject["uuid_id"]
        if reason == REASON_KILLED and (self._stop.is_set() or self.registry.closed):
            return StepResult("stopped", uuid_id)
        if reason == REASON_TOOL_MISSING:
            if self.shared.pause("ffmpeg", now + TOOL_MISSING_RETRY_S):
                logger.warning(
                    "audio identity paused: tool (ffmpeg/ffprobe) cannot run; retrying later"
                )
            return StepResult("tool_missing", uuid_id, TOOL_MISSING_RETRY_S)
        return self._record_attempt(subject, reason, now)

    def _after_exception(self, e: Exception) -> StepResult:
        uuid_id = self._uuid
        if is_sqlite_busy(e):
            logger.info("audio identity worker: database busy; retrying later")
            return StepResult("busy", uuid_id, BUSY_RETRY_S)
        if uuid_id is None:
            logger.warning("audio identity worker: queue read failed: %s", type(e).__name__)
            return StepResult("error", None, BUSY_RETRY_S)
        subject = self._subject
        layer = self._layer
        if isinstance(e, MatchingUnavailable) and layer == "match" and subject is not None:
            # As for a busy database: set aside, nothing written, no row named.
            # The helper writes one operator line when it
            # stops answering and one when it answers again.
            logger.info(
                "audio identity worker: the matching helper is not available; retrying later"
            )
            self._defer(uuid_id, subject["generation"], self._clock() + BACKOFF_S[0])
            return StepResult("error", uuid_id, BUSY_RETRY_S)
        logger.warning("audio identity worker: step failed for %s: %s", uuid_id, type(e).__name__)
        if layer == "match" and subject is not None:
            # A match failure is not an exact-layer attempt: set the row aside.
            self._defer(uuid_id, subject["generation"], self._clock() + BACKOFF_S[0])
            return StepResult("error", uuid_id, BUSY_RETRY_S)
        try:
            if subject is None:
                subject = self.database.get_identity_subject(uuid_id, owner_id=ANY_OWNER)
                if subject is None:
                    return StepResult("vanished", uuid_id)
            if layer is None:  # failed before the layer was known: decide as _step would
                layer = self._work_layer(subject, int(self._clock()))
                if layer not in ("exact", "fingerprint"):  # match work or nothing: no attempt
                    self._defer(uuid_id, subject["generation"], self._clock() + BACKOFF_S[0])
                    return StepResult("error", uuid_id, BUSY_RETRY_S)
            if not self._stat_known:
                self._stat1 = _stat(subject["file_path"])
            return self._record_attempt(
                subject, REASON_INTERNAL_ERROR, int(self._clock()), layer=layer
            )
        except Exception as e2:  # noqa: BLE001
            if is_sqlite_busy(e2):
                return StepResult("busy", uuid_id, BUSY_RETRY_S)
            if subject is None:
                return StepResult("error", uuid_id, BUSY_RETRY_S)
            logger.warning(
                "audio identity worker: setting %s aside: %s", uuid_id, type(e2).__name__
            )
            self._defer(uuid_id, subject["generation"], self._clock() + BACKOFF_S[0])
            return StepResult("error", uuid_id, BUSY_RETRY_S)

    def _fingerprint_step(self, subject: dict, now: int) -> StepResult:
        """Compute and store the pending fingerprint layer (one layer per step).
        The CAS writes no stat_* or computed_at: those describe the exact compute."""
        uuid_id, path = subject["uuid_id"], subject["file_path"]
        self._layer = "fingerprint"
        self._stat1 = _stat(path)
        self._stat_known = True
        job_id = self.job_id(next(self._job_ids))
        try:
            result = self._process_step(self._fingerprint_job, subject, path, job_id=job_id)
        finally:
            self.registry.forget(job_id)
        if isinstance(result, FingerprintUnavailable):
            return self._fingerprint_failure(subject, result.reason, now)
        values = {
            "attempts": 0,
            "next_attempt_at": None,
            "failure_reason": None,
            "tool_versions": self._versions(),
        }
        if self._write(subject, values, fingerprint=fingerprint_to_columns(result)):
            self._tool_runs("fpcalc")
            self._undefer(uuid_id)
            return StepResult("written", uuid_id)
        return StepResult("discarded", uuid_id)

    def _fingerprint_failure(self, subject: dict, reason: str, now: int) -> StepResult:
        """A fingerprint that could not be computed this time."""
        uuid_id = subject["uuid_id"]
        if reason == REASON_KILLED and (self._stop.is_set() or self.registry.closed):
            return StepResult("stopped", uuid_id)
        if reason == REASON_TOOL_MISSING:
            # Not an attempt: pause fingerprint work only; exact work and matching go on.
            if self.shared.pause("fpcalc", now + TOOL_MISSING_RETRY_S):
                logger.warning(
                    "audio identity: fingerprinting paused: a tool (fpcalc or ffmpeg) cannot run; "
                    "retrying later"
                )
            return StepResult("tool_missing", uuid_id, delay_s=0)
        return self._record_attempt(subject, reason, now, layer="fingerprint")


def reconcile_audio_identity(
    database: Database,
    *,
    tool_versions: str | None,
    fingerprinter_present: bool,
    batch_size: int = 500,
    matcher_version: str | None = None,
    fingerprint_algorithm: str | None = None,
    classifier_params: MatcherParams | None = None,
) -> None:
    """Startup reconcile: idempotent and non-fatal. Inserts missing
    rows, sets fingerprint availability and re-queues prints of another
    algorithm, retries failed rows after a tool-version change, and retries
    master_missing rows whose master is back. When ``matcher_version`` is given
    and differs from the stored one, every row is re-queued for matching (no
    decoding); None leaves matching alone. When ``classifier_params`` is given,
    stored prints are reclassified if the item or diversity minimum changed, with
    or without a fingerprinter (matching re-runs only for rows whose class
    changed). Each part runs on its own."""
    failed: set[str] = set()  # a part that raised is told apart from one that was skipped

    def part[T](key: str, what: str, call: Callable[[], T]) -> T | None:
        try:
            return call()
        except Exception as e:  # noqa: BLE001
            logger.warning("identity reconcile: %s failed: %s", what, type(e).__name__)
            failed.add(key)
            return None

    def revive() -> int:
        back = [
            uuid_id
            for uuid_id, file_path in database.list_master_missing_identity(
                owner_id=ANY_OWNER, fingerprint=fingerprinter_present
            )
            if Path(file_path).is_file()
        ]
        return sum(
            database.reset_master_missing_identity(
                back[i : i + batch_size], owner_id=ANY_OWNER, fingerprint=fingerprinter_present
            )
            for i in range(0, len(back), batch_size)
        )

    realgorithm = reclassified = reset = rule_requeued = requeued = None
    inserted = part(
        "inserted",
        "inserting missing rows",
        lambda: database.insert_missing_identity_rows(
            fingerprinter_present=fingerprinter_present, owner_id=ANY_OWNER
        ),
    )
    availability = part(
        "availability",
        "fingerprint availability",
        lambda: database.set_fingerprint_availability(
            fingerprinter_present,
            algorithm=fingerprint_algorithm if fingerprinter_present else None,
            owner_id=ANY_OWNER,
        ),
    )
    if fingerprinter_present and fingerprint_algorithm is not None:
        realgorithm = part(
            "realgorithm",
            "re-queueing fingerprints",
            lambda: database.requeue_fingerprint_algorithm(
                fingerprint_algorithm, owner_id=ANY_OWNER
            ),
        )
    if classifier_params is not None:
        # Without a fingerprinter stored prints are still matched, so they are
        # reclassified too (any algorithm; too_short waits as 'unavailable').
        reclassified = part(
            "reclassified",
            "reclassifying prints",
            lambda: database.reclassify_fingerprints(
                classifier_version(classifier_params),
                fingerprint_algorithm if fingerprinter_present else None,
                lambda items: classify_print(RawFingerprint(items, None), classifier_params),
                owner_id=ANY_OWNER,
                fingerprinter_present=fingerprinter_present,
            ),
        )
    if tool_versions is not None:  # a missing tool is not a version change
        reset = part(
            "reset",
            "resetting failed rows",
            lambda: database.reset_failed_identity_rows(
                tool_versions, owner_id=ANY_OWNER, fingerprint=fingerprinter_present
            ),
        )
    if fingerprinter_present:
        rule_requeued = part(
            "rule_requeued",
            "re-queueing duration_unknown prints",
            lambda: database.requeue_unknown_duration_prints(
                audio_identity.FINGERPRINT_DURATION_RULE, owner_id=ANY_OWNER
            ),
        )
    if matcher_version is not None:
        requeued = part(
            "requeued",
            "re-queueing matching",
            lambda: database.requeue_matching(matcher_version, owner_id=ANY_OWNER),
        )
    revived = part("revived", "master_missing sweep", revive)
    parts = (
        ("inserted", inserted, "rows inserted"),
        ("availability", availability, "fingerprint availability changes"),
        ("realgorithm", realgorithm, "prints re-queued for a new algorithm"),
        ("reset", reset, "failed rows reset"),
        ("revived", revived, "missing masters back"),
        ("requeued", requeued, "rows re-queued for matching"),
        ("reclassified", reclassified, "prints reclassified"),
        ("rule_requeued", rule_requeued, "prints re-queued for the new duration rule"),
    )
    operator_logger.info(
        "identity reconcile: %s",
        ", ".join(
            f"{label}: failed"
            if key in failed
            else f"{label}: not run"
            if count is None
            else f"{count} {label}"
            for key, count, label in parts
        ),
    )
