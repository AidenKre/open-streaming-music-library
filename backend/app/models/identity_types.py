"""Type names of the audio-identity values the database code passes around.

For annotations only. ``app/database`` must not import ``app.services`` when it
loads, so its modules take these names from here, under ``TYPE_CHECKING``.
"""

from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from app.services.audio_identity import AudioIdentity, FingerprintIdentity
    from app.services.duplicate_detection import DuplicateMatch

    __all__ = ["AudioIdentity", "DuplicateMatch", "FingerprintIdentity"]
