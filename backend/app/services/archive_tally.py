from collections.abc import Collection
from dataclasses import dataclass, field
from pathlib import Path

from app.services.import_outcome import ImportOutcome


@dataclass
class ArchiveAnswers:
    """What an archive's songs met for good, kept while the archive waits for another one."""

    outcomes: dict[Path, ImportOutcome] = field(default_factory=dict)  # by place in the archive
    tracks: set[str] = field(default_factory=set)  # the library tracks they are in as


@dataclass
class ArchiveTally:
    """What an archive's import counted, from its unpack to its verdict."""

    planned: int = 0
    other_audio: int = 0
    in_library: int = 0  # audio files imported, or already in the library byte for byte
    kept: ImportOutcome | None = None  # the first outcome that keeps the archive in its folder
    tracks: Collection[str] = ()  # the library tracks its songs are in as

    @property
    def is_all_in(self) -> bool:
        """Whether every audio file of the archive went into the library or was there."""
        return 0 < self.in_library == self.planned and self.other_audio == 0

    def count(self, outcome: ImportOutcome) -> None:
        if outcome in (ImportOutcome.IMPORTED, ImportOutcome.ALREADY_IN):
            self.in_library += 1
        elif not outcome.is_final:
            self.kept = self.kept or outcome
