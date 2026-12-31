"""Reading a file for startup journal recovery, and the content rule that decides
what happens to a leftover file recovery cannot prove by the ownership rules."""

import logging
from dataclasses import dataclass
from pathlib import Path

from app.models.track_meta_data import TrackMetaData
from app.services import audio_identity
from app.services.audio_identity import ExactAudioHash, ExactUnavailable
from app.services.ffmpeg_runner import ToolLane, ToolOptions
from app.services.identity_reasons import is_content_failure
from app.services.metadata import (
    ProbeUnavailable,
    confirmed_probe,
    get_track_metadata,
    probe_unavailable_raises,
)

logger = logging.getLogger(__name__)

# How a probe went: it read the file, ffprobe refused it twice (the file's own answer),
# or nothing is known (timeout, missing tool, unexpected failure).
PROBE_OK = "ok"
PROBE_REFUSED = "refused"
PROBE_UNKNOWN = "unknown"

# What to do with a leftover file.
REDUNDANT = "redundant"
MAKE_TRACK = "make_track"
UNREADABLE = "unreadable"
LEAVE = "leave"

RECOVERY_PROBE_TIMEOUT_S = 30


@dataclass(frozen=True)
class AudioReading:
    probe: str
    metadata: TrackMetaData | None
    exact: ExactAudioHash | ExactUnavailable | None


def read_audio(path: Path) -> AudioReading:
    """A timed probe of ``path`` and, when it reads as audio, its exact hash."""
    try:
        with probe_unavailable_raises():
            metadata = confirmed_probe(
                lambda: get_track_metadata(path, timeout=RECOVERY_PROBE_TIMEOUT_S), path
            )
            if metadata is None:
                # A file that is gone was not refused.
                probe = PROBE_REFUSED if path.is_file() else PROBE_UNKNOWN
                return AudioReading(probe, None, None)
        exact = audio_identity.compute_exact(
            path, metadata.codec, options=ToolOptions(held=ToolLane.STARTUP)
        )
        return AudioReading(PROBE_OK, metadata, exact)
    except ProbeUnavailable:
        return AudioReading(PROBE_UNKNOWN, None, None)
    # Reason: Any read failure makes the file's audio unknown to recovery, never a verdict.
    except Exception as e:  # noqa: BLE001
        logger.warning("recovery could not read a file: %s", type(e).__name__)
        return AudioReading(PROBE_UNKNOWN, None, None)


def _hash_unknown(reading: AudioReading) -> bool:
    """The hash was not finished for a reason of the tool or the run (a timeout,
    a kill, a missing tool): it says nothing about the file's content."""
    exact = reading.exact
    return (
        isinstance(exact, ExactUnavailable)
        and exact.state != "unsupported"
        and not is_content_failure(exact.reason)
    )


def _hashed(reading: AudioReading) -> bool:
    return reading.probe == PROBE_OK and isinstance(reading.exact, ExactAudioHash)


def leftover_verdict(leftover: AudioReading, track: AudioReading) -> str:
    """The content rule. A readable leftover is deleted only as an exact audio
    match of the track's own file, else it becomes a track. One ffprobe refuses
    is deleted only when the track's file hashed; otherwise, and whenever the
    leftover's reading is unknown, it is left alone. A leftover whose
    hash did not finish is unknown too, never "other audio"."""
    if leftover.probe == PROBE_OK:
        if _hash_unknown(leftover):
            return LEAVE
        if (
            _hashed(leftover)
            and _hashed(track)
            and audio_identity.exact_match(leftover.exact, track.exact)
        ):
            return REDUNDANT
        return MAKE_TRACK
    if leftover.probe == PROBE_REFUSED and _hashed(track):
        return UNREADABLE
    return LEAVE
