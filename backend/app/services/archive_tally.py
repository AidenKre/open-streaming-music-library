"""What one attempt at an import-folder archive counted."""

from dataclasses import dataclass

from app.services.import_outcome import ImportOutcome


@dataclass
class ArchiveTally:
    """What an archive's import counted, from its unpack to its verdict."""

    planned: int = 0
    other_audio: int = 0
    in_library: int = 0  # audio files imported, or already in the library byte for byte
    kept: ImportOutcome | None = None  # the first outcome that keeps the archive in its folder

    def count(self, outcome: ImportOutcome) -> None:
        if outcome in (ImportOutcome.IMPORTED, ImportOutcome.ALREADY_IN):
            self.in_library += 1
        elif not outcome.is_final:
            self.kept = self.kept or outcome
