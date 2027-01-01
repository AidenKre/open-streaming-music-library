"""Rig for a different track that lands on a taken library file name (it
gets a numbered name). A real database and ``make_pipeline``; the audio
identity is faked from the file's bytes: ``b"<label>|<anything>"`` has
the audio ``<label>`` (same label = same audio, whatever follows the bar, as a
re-tagged copy would), and the label ``unavailable`` has no exact hash."""

import hashlib
from pathlib import Path
from unittest.mock import patch

import pytest

from app.database import DatabaseContext
from app.models import Track, TrackMetaData
from app.services import audio_identity
from app.services.audio_identity import (
    KIND_PCM,
    AudioIdentity,
    ExactAudioHash,
    ExactUnavailable,
    compute_identity,
)
from app.services.cover_art_manager import CoverArtContext, CoverArtManager
from app.services.import_outcome import ImportOutcome
from app.services.pipeline import make_pipeline
from tests.owned_database import OwnedTestDatabase
from tests.rows import stored_tracks
from tests.schema_fixtures import INIT_SQL
from tests.tool_call_capture import tool_call

META = TrackMetaData(title="Song", artist="Artist", album="Album", codec="flac", duration=1.0)


def identity_of(label: str) -> AudioIdentity:
    if label == "unavailable":
        return AudioIdentity(
            exact=ExactUnavailable("failed", "decode_error"),
            tool_versions="ffmpeg 9",
            computed_at=1,
        )
    digest = hashlib.sha256(label.encode()).hexdigest()
    return AudioIdentity(
        exact=ExactAudioHash(KIND_PCM, digest, 44100, 2, 16),
        tool_versions="ffmpeg 9",
        computed_at=1,
    )


class Rig:
    def __init__(self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
        self.tmp = tmp_path
        self.db = OwnedTestDatabase(
            DatabaseContext(database_path=tmp_path / "db.sqlite", init_sql_path=INIT_SQL)
        )
        assert self.db.initialize()
        manager = CoverArtManager(CoverArtContext(cover_art_dir=tmp_path / "art", database=self.db))
        self.organizer, self.ingestor = make_pipeline(
            self.db.get_user(self.db.owner_id),
            database=self.db,
            cover_art_manager=manager,
            music_library_dir=tmp_path / "music",
            workspace_root=tmp_path / "workspace",
        )
        self.root = self.organizer.ctx.music_library_dir
        self.folder = self.root / "Artist" / "Album"
        self.decoded: list[Path] = []
        # A path here does not hash: the value is the ExactUnavailable reason
        # its decode reports (a (state, reason) tuple for another state), or an
        # exception the compute raises.
        self.failures: dict[Path, str | tuple[str, str | None] | BaseException | None] = {}

        def fake_compute(path: Path, codec_hint: str | None, **kwargs: object) -> AudioIdentity:
            tool_call(compute_identity, path, codec_hint, **kwargs)
            self.decoded.append(Path(path))
            if Path(path) in self.failures:  # a None reason is a failure too
                failure = self.failures[Path(path)]
                if isinstance(failure, BaseException):
                    raise failure
                state, reason = failure if isinstance(failure, tuple) else ("failed", failure)
                return AudioIdentity(
                    exact=ExactUnavailable(state, reason), tool_versions="ffmpeg 9", computed_at=1
                )
            return identity_of(Path(path).read_bytes().split(b"|")[0].decode())

        monkeypatch.setattr(audio_identity, "compute_identity", fake_compute)

    def source(self, sub: str, name: str, content: bytes) -> Path:
        path = self.tmp / "import" / sub / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(content)
        return path

    def organize(self, path: Path, meta: TrackMetaData = META) -> ImportOutcome:
        with (
            patch("app.services.organizer.get_track_metadata", return_value=meta),
            patch("app.services.organizer.extract_cover_art_bytes", return_value=None),
        ):
            return self.organizer.organize(path)

    def seed_track(
        self, name: str, content: bytes, *, stored: bool = True, folder: Path | None = None
    ) -> Path:
        """A track already in the library at ``folder/name``, its exact hash
        stored as current (``stored``) or left pending."""
        path = (self.folder if folder is None else folder) / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(content)
        label = content.split(b"|")[0].decode()
        track = Track(
            file_path=path, metadata=META, audio_identity=identity_of(label) if stored else None
        )
        assert self.db.add_track(track)
        return path

    def names(self) -> list[str]:
        return sorted(p.name for p in self.folder.iterdir())

    def track_names(self) -> list[str]:
        return sorted(Path(t.file_path).name for t in stored_tracks(self.db))


class ImportRig(Rig):
    """The name clash rig with an import folder the server's ingest reads."""

    def __init__(self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
        super().__init__(tmp_path, monkeypatch)
        self.import_folder = tmp_path / "import"
        self.import_folder.mkdir()

    def tracks(self) -> list[Track]:
        return stored_tracks(self.db)

    def drop(self, name: str, content: bytes) -> ImportOutcome:
        """Put a file into the import folder and let the server look at it."""
        path = self.import_folder / name
        path.write_bytes(content)
        return self.look_at(path)

    def look_at(
        self, path: Path, meta: TrackMetaData = META, art: bytes | None = None
    ) -> ImportOutcome:
        with (
            patch("app.services.ingestion.does_music_pass_quick_check", return_value=True),
            patch("app.services.organizer.get_track_metadata", return_value=meta),
            patch("app.services.organizer.extract_cover_art_bytes", return_value=art),
        ):
            return self.ingestor.ingest(path, imported_dir=self.import_folder / ".imported")

    def waiting(self) -> list[str]:
        return sorted(p.name for p in self.import_folder.iterdir())
