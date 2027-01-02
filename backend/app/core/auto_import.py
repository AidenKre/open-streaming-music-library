"""The types the database and the checker share for an upload that is
imported without review. A leaf: imports only ``HoldReason`` from
``app/core/upload_states.py``, so that ``database/uploads.py`` and
``services/auto_import.py`` can both name them (a database module may not
import ``app.services``)."""

from collections.abc import Callable, Sequence
from dataclasses import dataclass
from typing import Literal

from app.core.upload_states import HoldReason


@dataclass(frozen=True)
class ExactMatchTags:
    """A live library track that has the same audio as an upload, with the
    three tags the decision compares (the track's own, not its effective artist)."""

    track_uuid: str
    title: str | None
    artist: str | None
    album: str | None


@dataclass(frozen=True)
class UploadCheckResult:
    """What the duplicate check of an upload found: the report to store, whether
    the check could be completed, and the library tracks with the same audio, in
    the report's order."""

    report_json: str
    complete: bool
    exact_copies: tuple[str, ...]


@dataclass(frozen=True)
class AutoImportDecision:
    """What the server does with a file of an Import without review upload:
    skip it as a copy of ``track_uuid``, hold it for review for ``hold_reason``
    (None: only because the person decides it), or import it at once."""

    outcome: Literal["skip", "hold", "commit"]
    hold_reason: HoldReason | None = None
    track_uuid: str | None = None


Decide = Callable[[Sequence[ExactMatchTags], UploadCheckResult], AutoImportDecision]
