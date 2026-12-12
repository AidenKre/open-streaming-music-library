"""Stand-ins for the media tools of a conversion to a lossy target (AAC 192 or
MP3 128), for tests whose subject is the catalog row, the sizes or the errors
and not the tools: the encoder, the tag writer, the probe and the identity
step are the small callables of ``replace_matrix_rig`` (a file's bytes name its
audio, ``master(audio, title, artist)``), so no process starts and no audio is
decoded.
"""

import pytest

from app.services import conversion as conversion_module
from app.services.conversion import ConversionOrchestrator
from tests.replace_matrix_rig import (
    fake_build_track_metadata,
    fake_compute_identity,
    fake_ffprobe,
    fake_transcode,
    fake_write_metadata_tags,
)


def install_lossy_conversion_tools(
    monkeypatch: pytest.MonkeyPatch, orch: ConversionOrchestrator
) -> None:
    """Make ``orch``'s conversions to AAC 192 or MP3 128 use the rig's stand-ins.
    The caller owns the orchestrator and a function-scoped ``monkeypatch``."""
    monkeypatch.setattr(conversion_module, "transcode", fake_transcode)
    monkeypatch.setattr(conversion_module, "write_metadata_tags", fake_write_metadata_tags)
    monkeypatch.setattr(conversion_module, "ffprobe_for_metadata", fake_ffprobe)
    monkeypatch.setattr(conversion_module, "build_track_metadata", fake_build_track_metadata)
    orch.compute_identity = fake_compute_identity
