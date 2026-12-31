import json
import os
from pathlib import Path
from typing import Any, NoReturn

import pytest
from fastapi import HTTPException

from app.library import Library
from app.models.track import Track
from app.models.track_meta_data import TrackMetaData
from app.models.write_mode import WriteMode
from app.services import audio_identity, ffmpeg_runner
from app.services import metadata as metadata_mod
from app.services import track_editor as track_editor_mod
from app.services.audio_identity import KIND_PACKETS, ExactAudioHash
from app.services.ffmpeg_runner import CaptureResult, FfmpegError
from app.services.metadata import TagReadbackError, TagWriteError, is_wav, write_metadata_tags
from app.services.path_sanitize import PathEscapesRoot, UnsafePathComponent, sanitize_path_component
from app.services.recovery_audio import PROBE_OK, PROBE_REFUSED, PROBE_UNKNOWN, AudioReading
from app.services.track_editor import MasterSwapPending, TrackEditor, reconcile_journal
from tests.owned_database import OwnedTestDatabase, add_test_user
from tests.rows import must, stored_tracks
from tests.tool_call_capture import tool_call
from tests.tool_stand_ins import CaptureRunner
from tests.track_editor_fixtures import _add_track, _db, _lib
from tests.upload_commit_fixtures import FakeTagWriter

FIXTURES = Path(__file__).parent / "fixtures"
# What ffprobe printed once for a 0.3 s AAC file tagged by ffmpeg 9.1 (its
# folder dropped from ``format.filename``), and what ffmpeg wrote to stderr for a
# file that is not audio (``{path}`` is the file).
PROBE_JSON = json.loads((FIXTURES / "ffprobe_aac_tagged.json").read_text())
NOT_AUDIO_STDERR = (FIXTURES / "ffmpeg_not_audio.stderr").read_text().strip()
# What the editor's stand-in tag writer appends to the source's bytes.
RETAGGED = b"|retagged"


def _marker(path: Path) -> bytes:
    """A stand-in audio file at ``path``, its folders made: short bytes naming it."""
    path.parent.mkdir(parents=True, exist_ok=True)
    data = f"marker audio {path.name}".encode()
    path.write_bytes(data)
    return data


def _probe_answer(**tags: str | None) -> CaptureResult:
    """The recorded ffprobe answer with its format tags set to ``tags`` (None
    leaves the tag out)."""
    answer = json.loads(json.dumps(PROBE_JSON))
    for key, value in tags.items():
        if value is None:
            answer["format"]["tags"].pop(key, None)
        else:
            answer["format"]["tags"][key] = value
    return CaptureResult(returncode=0, stdout=json.dumps(answer).encode(), stderr="")


class _TagTools:
    """The runners under the real ``write_metadata_tags``: ``run_ffmpeg`` records
    each call bound to the real runner and copies the input to the output (or
    raises ``fail``); ``probe``, a ``CaptureRunner``, answers ffprobe."""

    def __init__(self, monkeypatch: pytest.MonkeyPatch) -> None:
        self.writes: list[dict[str, Any]] = []
        self.fail: BaseException | None = None
        self.probe = CaptureRunner({"ffprobe": _probe_answer()})
        monkeypatch.setattr(metadata_mod, "run_ffmpeg", self._run_ffmpeg)
        monkeypatch.setattr(metadata_mod, "run_capture", self.probe)
        # Every copy made here is its source's bytes: one hash for every file.
        monkeypatch.setattr(audio_identity, "hash_audio", lambda *_, **__: "same")

    def answer(self, result: CaptureResult) -> None:
        self.probe.answers["ffprobe"] = result

    def _run_ffmpeg(self, *args: object, **kwargs: object) -> None:
        call = tool_call(ffmpeg_runner.run_ffmpeg, *args, **kwargs)
        self.writes.append(call)
        if self.fail is not None:
            raise self.fail
        cmd = call["cmd"]
        Path(call["output_path"]).write_bytes(Path(cmd[cmd.index("-i") + 1]).read_bytes())


@pytest.fixture
def tag_tools(monkeypatch: pytest.MonkeyPatch) -> _TagTools:
    return _TagTools(monkeypatch)


@pytest.fixture
def tag_writer(monkeypatch: pytest.MonkeyPatch) -> FakeTagWriter:
    """The editor's tag writer: the destination gets the source's bytes plus
    ``RETAGGED``; each call is recorded."""
    writer = FakeTagWriter(extra=RETAGGED)
    monkeypatch.setattr(track_editor_mod, "write_metadata_tags", writer)
    return writer


def _not_audio(path: Path) -> FfmpegError:
    """The runner's error for a file that is not audio (it names the file)."""
    stderr = NOT_AUDIO_STDERR.replace("{path}", str(path))
    return FfmpegError(f"ffmpeg exited 183: {stderr}", stderr, category="exit 183")


def _has(cmd: list[str], *args: str) -> bool:
    return any(cmd[i : i + len(args)] == list(args) for i in range(len(cmd)))


def _assert_remux(write: dict[str, Any], source: Path, dest: Path) -> None:
    """One stream-copying remux from ``source`` to ``dest``, every stream and tag kept."""
    cmd = write["cmd"]
    assert cmd[cmd.index("-i") + 1] == str(source)
    assert cmd[-1] == str(dest) and write["output_path"] == dest
    assert _has(cmd, "-map", "0") and _has(cmd, "-c", "copy") and _has(cmd, "-map_metadata", "0")


def _metadata_args(write: dict[str, Any]) -> list[str]:
    cmd = write["cmd"]
    return [cmd[i + 1] for i, arg in enumerate(cmd) if arg == "-metadata"]


def _tags_written(writer: FakeTagWriter, source: Path, staging: Path) -> dict[str, str | None]:
    """The tags of the one tag write, which read ``source`` and wrote into ``staging``."""
    [call] = writer.calls
    assert call["source"] == source
    assert call["dest"].parent == staging
    return call["tags"]


def _opens(path: Path) -> bool:
    try:
        with open(path, "rb") as f:
            f.read(1)
        return True
    except OSError:
        return False


def _refused_reading(path: Path) -> AudioReading:
    """Recovery's reading of a test's bogus bytes: ffprobe refuses a file that
    opens; a missing one says nothing."""
    if not _opens(path):
        return AudioReading(PROBE_UNKNOWN, None, None)
    return AudioReading(PROBE_REFUSED, None, None)


def _editor_reading(path: Path) -> AudioReading:
    """Recovery's reading of an editor marker: AAC audio with one fixed packet identity."""
    if not _opens(path):
        return AudioReading(PROBE_UNKNOWN, None, None)
    metadata = TrackMetaData(
        codec="aac",
        duration=1.0,
        bitrate_kbps=128.0,
        sample_rate_hz=44100,
        channels=2,
        title="New",
        artist="Art",
    )
    return AudioReading(PROBE_OK, metadata, ExactAudioHash(KIND_PACKETS, "ab" * 32, 44100, 2, None))


# ── sanitization (no ffmpeg) ────────────────────────────────────────────────


class TestSanitize:
    def test_replaces_separators_and_controls(self) -> None:
        assert sanitize_path_component("AC/DC") == "AC_DC"
        assert sanitize_path_component("a\\b") == "a_b"
        assert sanitize_path_component("a\x00b") == "a_b"

    def test_strips_trailing_space_and_dot(self) -> None:
        assert sanitize_path_component("Album. ") == "Album"

    def test_rejects_dot_specials_and_empty(self) -> None:
        # "/" is not here — it sanitizes to "_" (a valid name), covered above.
        for bad in (".", "..", "   ", ""):
            with pytest.raises(UnsafePathComponent):
                sanitize_path_component(bad)

    def test_length_capped(self) -> None:
        assert len(sanitize_path_component("x" * 500)) <= 200


# ── tag writer (ffmpeg) ─────────────────────────────────────────────────────


class TestTagWriter:
    def test_roundtrip_writes_tags(self, tmp_path: Path, tag_tools: _TagTools) -> None:
        src = tmp_path / "in.m4a"
        _marker(src)
        dest = tmp_path / "out.m4a"
        tag_tools.answer(_probe_answer(title="New Title", artist="New Artist"))

        write_metadata_tags(src, dest, {"title": "New Title", "artist": "New Artist"})

        [write] = tag_tools.writes
        _assert_remux(write, src, dest)
        assert _metadata_args(write) == ["title=New Title", "artist=New Artist"]
        meta = metadata_mod.get_track_metadata(dest)
        assert meta is not None
        assert meta.title == "New Title"
        assert meta.artist == "New Artist"

    def test_clearing_a_tag(self, tmp_path: Path, tag_tools: _TagTools) -> None:
        src = tmp_path / "in.m4a"
        _marker(src)
        dest = tmp_path / "out.m4a"
        tag_tools.answer(_probe_answer(title=None))

        write_metadata_tags(src, dest, {"title": None})

        [write] = tag_tools.writes
        _assert_remux(write, src, dest)
        assert _metadata_args(write) == ["title="]
        meta = metadata_mod.get_track_metadata(dest)
        assert meta is None or not meta.title

    def test_corrupt_source_raises(self, tmp_path: Path, tag_tools: _TagTools) -> None:
        bogus = tmp_path / "notaudio.m4a"
        bogus.write_bytes(b"this is not audio")
        tag_tools.fail = _not_audio(bogus)
        with pytest.raises(TagWriteError):
            write_metadata_tags(bogus, tmp_path / "out.m4a", {"title": "X"})

    def test_audio_bytes_preserved(self, tmp_path: Path, tag_tools: _TagTools) -> None:
        # -c copy must not re-encode; the audio stream duration stays the same.
        src = tmp_path / "in.m4a"
        marker = _marker(src)
        dest = tmp_path / "out.m4a"
        write_metadata_tags(src, dest, {"title": "B"})
        [write] = tag_tools.writes
        _assert_remux(write, src, dest)
        assert dest.read_bytes() == marker
        assert must(metadata_mod.get_track_metadata(dest)).duration == pytest.approx(
            must(metadata_mod.get_track_metadata(src)).duration, abs=0.05
        )

    def test_a_written_file_that_does_not_probe_is_removed(
        self, tmp_path: Path, tag_tools: _TagTools
    ) -> None:
        src = tmp_path / "in.m4a"
        _marker(src)
        dest = tmp_path / "out.m4a"
        tag_tools.answer(CaptureResult(returncode=1, stdout=b"{\n\n}\n", stderr=""))

        with pytest.raises(TagReadbackError):
            write_metadata_tags(src, dest, {"title": "B"})

        assert len(tag_tools.writes) == 1
        assert not dest.exists()


def test_is_wav() -> None:
    assert is_wav(Path("/x/song.wav"))
    assert is_wav(Path("/x/SONG.WAV"))
    assert not is_wav(Path("/x/song.m4a"))


# ── TrackEditor with a real master (ffmpeg) ─────────────────────────────────


class TestTrackEditorMaster:
    def _editor(self, db: OwnedTestDatabase, library: Path) -> TrackEditor:
        return TrackEditor(library, library / ".staging")

    def test_inplace_rewrites_tags_same_path(
        self, tmp_path: Path, tag_writer: FakeTagWriter
    ) -> None:
        library = tmp_path / "music"
        audio = library / "owner" / "Art" / "song.m4a"
        marker = _marker(audio)
        db = _db(tmp_path)
        track = _add_track(db, audio, "Old", "Art")

        rev, master_written = self._editor(db, library).apply_edit(
            _lib(db), track.uuid_id, {"title": "New"}, track.revision, WriteMode.db_and_master
        )

        assert master_written is True
        assert audio.exists()  # artist unchanged → in-place
        assert _tags_written(tag_writer, audio, library / ".staging")["title"] == "New"
        assert rev > track.revision
        assert db.get_track_file_path(track.uuid_id) == str(audio)
        assert audio.read_bytes() == marker + RETAGGED

    def _recorded_holds(self, tag_tools: _TagTools) -> dict[str, list[object]]:
        """The ``held`` every tag-write run_ffmpeg and every probe's run_capture
        started with, as the stand-in runners recorded them."""
        return {
            "write": [call["held"] for call in tag_tools.writes],
            "probe": [call["held"] for _, call in tag_tools.probe.calls],
        }

    def test_the_tag_write_and_its_reprobe_carry_the_slot(
        self, tmp_path: Path, tag_tools: _TagTools
    ) -> None:
        library = tmp_path / "music"
        audio = library / "owner" / "Art" / "song.m4a"
        _marker(audio)
        db = _db(tmp_path)
        track = _add_track(db, audio, "Old", "Art")
        slot = object()

        self._editor(db, library).apply_edit(
            _lib(db),
            track.uuid_id,
            {"title": "New"},
            track.revision,
            WriteMode.db_and_master,
            slot=slot,
        )

        seen = self._recorded_holds(tag_tools)
        assert seen["write"] == [slot]
        assert seen["probe"] == [slot, slot]  # the source's tags, then the copy

    def test_without_a_slot_the_tag_write_and_its_reprobe_see_the_default(
        self, tmp_path: Path, tag_tools: _TagTools
    ) -> None:
        library = tmp_path / "music"
        audio = library / "owner" / "Art" / "song.m4a"
        _marker(audio)
        db = _db(tmp_path)
        track = _add_track(db, audio, "Old", "Art")

        self._editor(db, library).apply_edit(
            _lib(db),
            track.uuid_id,
            {"title": "New"},
            track.revision,
            WriteMode.db_and_master,
        )

        seen = self._recorded_holds(tag_tools)
        assert seen["write"] == [None]
        assert seen["probe"] == [None, None]

    def test_relocation_moves_master_and_updates_path(
        self, tmp_path: Path, tag_writer: FakeTagWriter
    ) -> None:
        library = tmp_path / "music"
        audio = library / "owner" / "Old" / "song.m4a"
        marker = _marker(audio)
        db = _db(tmp_path)
        track = _add_track(db, audio, "T", "Old")

        _, master_written = self._editor(db, library).apply_edit(
            _lib(db), track.uuid_id, {"artist": "New"}, track.revision, WriteMode.db_and_master
        )

        new_path = library / "owner" / "New" / "song.m4a"
        assert master_written is True
        assert new_path.exists()
        assert not audio.exists()  # old master removed after commit
        assert db.get_track_file_path(track.uuid_id) == str(new_path)
        assert _tags_written(tag_writer, audio, library / ".staging")["artist"] == "New"
        assert new_path.read_bytes() == marker + RETAGGED
        assert db.list_journal_entries() == []

    def test_relocation_prunes_the_emptied_source_directory(
        self, tmp_path: Path, tag_writer: FakeTagWriter
    ) -> None:
        # The track is the last one under its artist and is renamed to another
        # artist: once the old master is removed after the commit
        # (`master_replace.settle_old_masters`), its now-empty folder is pruned
        # too (`prune_empty_dirs`), so no empty "Old" folder is left behind.
        library = tmp_path / "music"
        audio = library / "owner" / "Old" / "song.m4a"
        _marker(audio)
        db = _db(tmp_path)
        track = _add_track(db, audio, "T", "Old")

        self._editor(db, library).apply_edit(
            _lib(db), track.uuid_id, {"artist": "New"}, track.revision, WriteMode.db_and_master
        )

        new_path = library / "owner" / "New" / "song.m4a"
        assert new_path.exists()
        assert not audio.exists()
        assert not (library / "owner" / "Old").exists(), (
            "orphaned empty artist directory left behind after relocation"
        )

    def test_relocation_keeps_directory_when_sibling_track_remains(
        self, tmp_path: Path, tag_writer: FakeTagWriter
    ) -> None:
        # Two tracks share "Old"; only one relocates. Its sibling means "Old"
        # is not actually empty and must survive.
        library = tmp_path / "music"
        moved = library / "owner" / "Old" / "song1.m4a"
        sibling = library / "owner" / "Old" / "song2.m4a"
        _marker(moved)
        _marker(sibling)
        db = _db(tmp_path)
        track = _add_track(db, moved, "T1", "Old")

        self._editor(db, library).apply_edit(
            _lib(db), track.uuid_id, {"artist": "New"}, track.revision, WriteMode.db_and_master
        )

        assert (library / "owner" / "New" / "song1.m4a").exists()
        assert not moved.exists()
        assert (library / "owner" / "Old").exists(), "sibling's directory was pruned"
        assert sibling.exists()

    def test_relocation_prunes_multiple_empty_ancestor_levels(
        self, tmp_path: Path, tag_writer: FakeTagWriter
    ) -> None:
        # Artist+album relocation empties both the album dir and, since it
        # was the only album, the artist dir above it too.
        library = tmp_path / "music"
        audio = library / "owner" / "Old" / "Album" / "song.m4a"
        _marker(audio)
        db = _db(tmp_path)
        track = _add_track(db, audio, "T", "Old", album="Album")

        self._editor(db, library).apply_edit(
            _lib(db), track.uuid_id, {"artist": "New"}, track.revision, WriteMode.db_and_master
        )

        assert (library / "owner" / "New" / "Album" / "song.m4a").exists()
        assert not (library / "owner" / "Old" / "Album").exists()
        assert not (library / "owner" / "Old").exists(), (
            "emptied artist directory was left behind above the pruned album"
        )

    def test_relocation_conflict_reverts_file(
        self, tmp_path: Path, tag_writer: FakeTagWriter
    ) -> None:
        library = tmp_path / "music"
        audio = library / "owner" / "Old" / "song.m4a"
        _marker(audio)
        db = _db(tmp_path)
        track = _add_track(db, audio, "T", "Old")

        from app.database.tracks import RevisionConflict

        with pytest.raises(RevisionConflict):
            self._editor(db, library).apply_edit(
                _lib(db),
                track.uuid_id,
                {"artist": "New"},
                track.revision + 999,
                WriteMode.db_and_master,
            )

        # DB unchanged, old master intact, no orphaned new file or journal rows.
        assert audio.exists()
        assert not (library / "owner" / "New" / "song.m4a").exists()
        assert db.get_track_file_path(track.uuid_id) == str(audio)
        assert db.list_journal_entries() == []

    def test_relocation_db_failure_after_move_prunes_new_directory(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, tag_writer: FakeTagWriter
    ) -> None:
        # Unlike test_relocation_conflict_reverts_file (which fails the
        # pre-flight revision check before move_file ever runs), this fails
        # AFTER move_file has already created the new artist directory and
        # placed the file — exercising _relocate's post-move except handler.
        library = tmp_path / "music"
        audio = library / "owner" / "Old" / "song.m4a"
        _marker(audio)
        db = _db(tmp_path)
        track = _add_track(db, audio, "T", "Old")

        def _boom(*args: object, **kwargs: object) -> NoReturn:
            raise RuntimeError("simulated db failure after move")

        monkeypatch.setattr(db, "apply_track_metadata_edit", _boom)

        with pytest.raises(RuntimeError):
            self._editor(db, library).apply_edit(
                _lib(db),
                track.uuid_id,
                {"artist": "New"},
                track.revision,
                WriteMode.db_and_master,
            )

        assert audio.exists(), "old master kept since the DB never advanced"
        assert not (library / "owner" / "New" / "song.m4a").exists()
        assert not (library / "owner" / "New").exists(), (
            "orphaned empty artist directory left behind by move_file's mkdir"
        )
        assert db.get_track_file_path(track.uuid_id) == str(audio)
        assert db.list_journal_entries() == []

    def test_empty_field_master_write_retags_file(
        self, tmp_path: Path, tag_writer: FakeTagWriter
    ) -> None:
        # Enabling master-write with no field edits reconciles the FILE to the
        # current DB metadata (not a bare remux): on-disk tags that drifted from
        # the DB — e.g. after an earlier db_only edit — are rewritten to match.
        # Must not trip EmptyTrackEdit (the merged DB state still has a title).
        library = tmp_path / "music"
        audio = library / "owner" / "Art" / "song.m4a"
        # The file's title has drifted away from the DB's title.
        marker = _marker(audio)
        db = _db(tmp_path)
        track = _add_track(db, audio, "DbTitle", "Art")

        rev, master_written = self._editor(db, library).apply_edit(
            _lib(db), track.uuid_id, {}, track.revision, WriteMode.db_and_master
        )

        assert master_written is True
        assert rev > track.revision
        assert audio.exists()  # artist unchanged → in-place re-tag
        # The file now carries the DB's value, proving the full-DB retag.
        assert _tags_written(tag_writer, audio, library / ".staging")["title"] == "DbTitle"
        assert audio.read_bytes() == marker + RETAGGED

    def test_master_write_pushes_full_db_metadata_to_file(
        self, tmp_path: Path, tag_writer: FakeTagWriter
    ) -> None:
        # A master write that edits ONE field still reconciles every field: the
        # file ends up matching the full merged DB state, not just the edit.
        library = tmp_path / "music"
        audio = library / "owner" / "Art" / "song.m4a"
        _marker(audio)
        db = _db(tmp_path)
        track = _add_track(db, audio, "DbTitle", "Art")

        self._editor(db, library).apply_edit(
            _lib(db),
            track.uuid_id,
            {"genre": "Rock"},
            track.revision,
            WriteMode.db_and_master,
        )

        on_disk = _tags_written(tag_writer, audio, library / ".staging")
        assert on_disk["genre"] == "Rock"  # the edit landed
        assert on_disk["title"] == "DbTitle"  # and the drifted title was fixed

    def test_master_write_must_not_erase_file_tags_unknown_to_db(
        self, tmp_path: Path, tag_writer: FakeTagWriter
    ) -> None:
        # A NULL DB column is not the same as "cleared by the user": ingest
        # only captures what ffprobe surfaces (e.g. track numbers like "A1" or
        # "1 of 12" parse to None, external taggers can add tags post-ingest).
        # Reconciling the file to the DB must not blanket-clear those tags —
        # here the file's genre was never in the DB and the edit never touched
        # genre, so `-metadata genre=` destroys master-file data.
        library = tmp_path / "music"
        audio = library / "owner" / "Art" / "song.m4a"
        _marker(audio)
        db = _db(tmp_path)
        track = _add_track(db, audio, "T", "Art")  # DB row: genre = NULL

        self._editor(db, library).apply_edit(
            _lib(db),
            track.uuid_id,
            {"title": "NewTitle"},
            track.revision,
            WriteMode.db_and_master,
        )

        on_disk = _tags_written(tag_writer, audio, library / ".staging")
        assert on_disk["title"] == "NewTitle"  # the edit landed
        assert "genre" not in on_disk  # untouched tag survives (-map_metadata 0 keeps it)

    def test_relocation_uses_nfc_folder_for_decomposed_artist(
        self, tmp_path: Path, tag_writer: FakeTagWriter
    ) -> None:
        # The destination path must be derived from the same bytes the DB
        # stores. A decomposed-Unicode artist edit ("e" + combining acute)
        # NFC-normalizes before path computation, so the file lands in the
        # composed folder instead of a byte-different duplicate.
        library = tmp_path / "music"
        audio = library / "owner" / "Old" / "song.m4a"
        _marker(audio)
        db = _db(tmp_path)
        track = _add_track(db, audio, "T", "Old")

        self._editor(db, library).apply_edit(
            _lib(db),
            track.uuid_id,
            {"artist": "Cafe\u0301"},
            track.revision,
            WriteMode.db_and_master,
        )

        composed = library / "owner" / "Caf\u00e9" / "song.m4a"  # single-codepoint \u00e9
        assert composed.exists()
        assert db.get_track_file_path(track.uuid_id) == str(composed)

    def test_inplace_replace_failure_is_recoverable(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, tag_writer: FakeTagWriter
    ) -> None:
        # A caught os.replace error (soft failure, not a hard crash) after the
        # DB commit + journal write must leave temp + journal row intact so
        # reconcile_journal can redo the replace.
        library = tmp_path / "music"
        audio = library / "owner" / "Art" / "song.m4a"
        marker = _marker(audio)
        db = _db(tmp_path)
        track = _add_track(db, audio, "Old", "Art")
        editor = self._editor(db, library)

        def boom(src: object, dst: object) -> NoReturn:
            raise OSError("simulated replace failure")

        with monkeypatch.context() as failing:
            failing.setattr(os, "replace", boom)
            with pytest.raises(MasterSwapPending):
                editor.apply_edit(
                    _lib(db),
                    track.uuid_id,
                    {"title": "New"},
                    track.revision,
                    WriteMode.db_and_master,
                )

        # DB advanced, but the file is untouched and the staged temp + its
        # journal row survive for recovery.
        entries = db.list_journal_entries()
        assert len(entries) == 1 and entries[0]["intent"] == "inplace"
        temp = Path(entries[0]["temp_path"])  # the staged copy, named per operation
        assert temp.parent == library / ".staging"
        assert temp.exists()
        assert stored_tracks(db)[0].revision > track.revision
        assert audio.read_bytes() == marker
        staged = temp.read_bytes()
        assert staged == marker + RETAGGED

        # Recovery completes the replace and clears the journal.
        reconcile_journal(db, library, read_audio=_editor_reading)
        assert audio.read_bytes() == staged
        assert not temp.exists()
        assert db.list_journal_entries() == []

    def test_journal_row_belongs_to_the_tracks_owner(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, tag_writer: FakeTagWriter
    ) -> None:
        library = tmp_path / "music"
        audio = library / "other" / "Art" / "song.m4a"
        _marker(audio)
        db = _db(tmp_path)
        with db._connection(commit=True) as conn:
            other = must(
                conn.execute(
                    "INSERT INTO users (username, username_key, password_hash, "
                    "library_folder, created_at) VALUES ('other', 'other', 'h', 'other', 0)"
                ).lastrowid
            )
        meta = TrackMetaData(
            codec="aac",
            duration=1.0,
            bitrate_kbps=128.0,
            sample_rate_hz=44100,
            channels=2,
            title="Old",
            artist="Art",
        )
        track = Track(file_path=audio, metadata=meta)
        assert db.add_track(track, owner_id=other)
        editor = self._editor(db, library)

        def boom(src: object, dst: object) -> NoReturn:
            raise OSError("simulated replace failure")

        monkeypatch.setattr(os, "replace", boom)
        with pytest.raises(MasterSwapPending):
            editor.apply_edit(
                Library(db, other, root=library / "other"),
                track.uuid_id,
                {"title": "New"},
                must(db.get_track_by_uuid(track.uuid_id, owner_id=other)).revision,
                WriteMode.db_and_master,
            )

        [entry] = db.list_journal_entries(owner_id=other)
        assert entry["owner_id"] == other

    # ── per-user roots ──────────────────────────────────────────────────────

    def test_second_users_relocation_lands_under_their_root(
        self, tmp_path: Path, tag_writer: FakeTagWriter
    ) -> None:
        music = tmp_path / "music"
        audio = music / "sam" / "Old" / "song.m4a"
        _marker(audio)
        db = _db(tmp_path)
        sam = add_test_user(db, "sam")
        track = Track(
            file_path=audio,
            metadata=TrackMetaData(
                codec="aac",
                duration=1.0,
                bitrate_kbps=128.0,
                sample_rate_hz=44100,
                channels=2,
                title="T",
                artist="Old",
            ),
        )
        assert db.add_track(track, owner_id=sam)
        lib = Library(db, sam, root=music / "sam")

        self._editor(db, music).apply_edit(
            lib,
            track.uuid_id,
            {"artist": "New"},
            track.revision,
            WriteMode.db_and_master,
        )

        new_path = music / "sam" / "New" / "song.m4a"
        assert new_path.exists()
        assert not audio.exists()
        assert db.get_track_file_path(track.uuid_id, owner_id=sam) == str(new_path)
        assert not (music / "owner").exists()
        assert not (music / "New").exists()
        assert sorted(p.name for p in music.iterdir() if p.name != ".staging") == ["sam"]

    def test_pruning_stops_at_the_owners_root(
        self, tmp_path: Path, tag_writer: FakeTagWriter
    ) -> None:
        music = tmp_path / "music"
        root = music / "owner"
        audio = root / "Old" / "Album" / "song.m4a"
        _marker(audio)
        db = _db(tmp_path)
        track = _add_track(db, audio, "T", "Old", album="Album")

        self._editor(db, music).apply_edit(
            _lib(db),
            track.uuid_id,
            {"artist": "New"},
            track.revision,
            WriteMode.db_and_master,
        )

        assert (root / "New" / "Album" / "song.m4a").exists()
        assert not (root / "Old").exists()
        assert root.is_dir() and music.is_dir()

    # ── path containment ────────────────────────────────────────────────────

    def _assert_nothing_staged(self, music: Path) -> None:
        staging = music / ".staging"
        assert not staging.exists() or [p for p in staging.rglob("*") if p.is_file()] == []

    def test_relocate_escaping_root_via_symlink_is_refused(
        self, tmp_path: Path, tag_writer: FakeTagWriter
    ) -> None:
        music = tmp_path / "music"
        outside = tmp_path / "outside"
        outside.mkdir()
        root = music / "owner"
        audio = root / "Old" / "song.m4a"
        _marker(audio)
        (root / "Evil").symlink_to(outside, target_is_directory=True)
        db = _db(tmp_path)
        track = _add_track(db, audio, "T", "Old")
        before = audio.read_bytes()

        with pytest.raises(PathEscapesRoot):
            self._editor(db, music).apply_edit(
                _lib(db),
                track.uuid_id,
                {"artist": "Evil"},
                track.revision,
                WriteMode.db_and_master,
            )

        assert list(outside.iterdir()) == []
        assert audio.read_bytes() == before
        assert tag_writer.calls == []
        row = must(db.get_track_by_uuid(track.uuid_id))
        assert row.revision == track.revision
        assert db.get_track_file_path(track.uuid_id) == str(audio)
        assert row.metadata.artist == "Old"
        assert db.list_journal_entries() == []
        self._assert_nothing_staged(music)

    def test_a_user_folder_that_is_a_symlink_out_of_the_library_is_refused(
        self, tmp_path: Path, tag_writer: FakeTagWriter
    ) -> None:
        """The root itself must be inside the music dir; a
        symlinked ``music/owner`` would otherwise make every path "inside"."""
        music = tmp_path / "music"
        outside = tmp_path / "outside"
        audio = outside / "Old" / "song.m4a"
        _marker(audio)
        music.mkdir()
        (music / "owner").symlink_to(outside, target_is_directory=True)
        db = _db(tmp_path)
        track = _add_track(db, music / "owner" / "Old" / "song.m4a", "T", "Old")
        before = audio.read_bytes()

        with pytest.raises(PathEscapesRoot):
            self._editor(db, music).apply_edit(
                _lib(db),
                track.uuid_id,
                {"artist": "New"},
                track.revision,
                WriteMode.db_and_master,
            )

        assert sorted(p.name for p in outside.iterdir()) == ["Old"]
        assert audio.read_bytes() == before
        assert must(db.get_track_by_uuid(track.uuid_id)).revision == track.revision
        self._assert_nothing_staged(music)

    def test_inplace_edit_of_master_resolving_outside_root_is_refused(
        self, tmp_path: Path, tag_writer: FakeTagWriter
    ) -> None:
        music = tmp_path / "music"
        outside = tmp_path / "outside"
        root = music / "owner"
        root.mkdir(parents=True)
        (root / "Art").symlink_to(
            outside.resolve() if outside.exists() else outside, target_is_directory=True
        )
        audio = root / "Art" / "song.m4a"
        _marker(outside / "song.m4a")
        db = _db(tmp_path)
        track = _add_track(db, audio, "Old", "Art")
        before = (outside / "song.m4a").read_bytes()

        with pytest.raises(PathEscapesRoot):
            self._editor(db, music).apply_edit(
                _lib(db),
                track.uuid_id,
                {"title": "New"},
                track.revision,
                WriteMode.db_and_master,
            )

        assert (outside / "song.m4a").read_bytes() == before
        assert sorted(p.name for p in outside.iterdir()) == ["song.m4a"]
        row = must(db.get_track_by_uuid(track.uuid_id))
        assert row.revision == track.revision
        assert row.metadata.title == "Old"
        assert db.list_journal_entries() == []
        self._assert_nothing_staged(music)

    def test_master_in_another_users_folder_is_refused(
        self, tmp_path: Path, tag_writer: FakeTagWriter
    ) -> None:
        music = tmp_path / "music"
        audio = music / "sam" / "Old" / "song.m4a"
        _marker(audio)
        db = _db(tmp_path)
        track = _add_track(db, audio, "T", "Old")
        before = audio.read_bytes()

        with pytest.raises(PathEscapesRoot):
            self._editor(db, music).apply_edit(
                _lib(db),
                track.uuid_id,
                {"artist": "New"},
                track.revision,
                WriteMode.db_and_master,
            )

        assert audio.read_bytes() == before
        assert not (music / "sam" / "New").exists()
        assert not (music / "owner").exists()
        row = must(db.get_track_by_uuid(track.uuid_id))
        assert row.revision == track.revision
        assert db.get_track_file_path(track.uuid_id) == str(audio)
        assert db.list_journal_entries() == []
        self._assert_nothing_staged(music)

    def test_wav_degrades_to_db_only(self, tmp_path: Path, tag_writer: FakeTagWriter) -> None:
        library = tmp_path / "music"
        wav = library / "owner" / "Art" / "song.wav"
        wav.parent.mkdir(parents=True)
        wav.write_bytes(b"RIFFfake")
        db = _db(tmp_path)
        track = _add_track(db, wav, "Old", "Art")

        rev, master_written = self._editor(db, library).apply_edit(
            _lib(db), track.uuid_id, {"title": "New"}, track.revision, WriteMode.db_and_master
        )

        assert master_written is False  # WAV master left untouched
        assert rev > track.revision  # but the DB edit still applied


# ── year/date normalization (no ffmpeg) ─────────────────────────────────────


class TestTemporalNormalization:
    def _editor(self, db: OwnedTestDatabase, tmp_path: Path) -> TrackEditor:
        return TrackEditor(tmp_path / "music", tmp_path / "music" / ".staging")

    def test_editing_date_derives_year(self, tmp_path: Path) -> None:
        db = _db(tmp_path)
        track = _add_track(db, tmp_path / "song.m4a", "T", "Art")
        self._editor(db, tmp_path).apply_edit(
            _lib(db), track.uuid_id, {"date": "2019-05-01"}, track.revision, WriteMode.db_only
        )
        meta = stored_tracks(db)[0].metadata
        assert meta.date == "2019-05-01"
        assert meta.year == 2019  # derived from the date's leading digits

    def test_editing_year_sets_date(self, tmp_path: Path) -> None:
        db = _db(tmp_path)
        track = _add_track(db, tmp_path / "song.m4a", "T", "Art")
        self._editor(db, tmp_path).apply_edit(
            _lib(db), track.uuid_id, {"year": 2020}, track.revision, WriteMode.db_only
        )
        meta = stored_tracks(db)[0].metadata
        assert meta.year == 2020
        assert meta.date == "2020"  # date column kept consistent

    def test_normalize_helper_edge_cases(self) -> None:
        from app.database.tracks import normalize_edit_fields

        # date is canonical and overrides a co-submitted year
        assert normalize_edit_fields({"date": "1999", "year": 2000})["year"] == 1999
        # unparseable / cleared date clears year
        assert normalize_edit_fields({"date": None})["year"] is None
        assert normalize_edit_fields({"date": "n/a"})["year"] is None
        # clearing year clears the date column
        assert normalize_edit_fields({"year": None})["date"] is None
        # an untouched temporal field is left untouched
        assert normalize_edit_fields({"title": "x"}) == {"title": "x"}
        # every string value is NFC-normalized (e + combining acute -> é)
        assert normalize_edit_fields({"artist": "Cafe\u0301"})["artist"] == "Caf\u00e9"


# ── journal reconcile (no ffmpeg) ───────────────────────────────────────────


class TestReconcileJournal:
    def test_relocate_finish_when_db_advanced(self, tmp_path: Path) -> None:
        db = _db(tmp_path)
        (tmp_path / "owner").mkdir()
        old = tmp_path / "owner" / "old.m4a"
        old.write_bytes(b"old")
        new = tmp_path / "owner" / "sub" / "new.m4a"
        new.parent.mkdir(parents=True)
        new.write_bytes(b"new")
        _add_track(db, new, "T", "Art")  # DB already points at new_path
        uuid = stored_tracks(db)[0].uuid_id
        db.insert_journal_entry("relocate", uuid, str(old), str(new), None)

        reconcile_journal(db, tmp_path, read_audio=_refused_reading)

        assert not old.exists()  # leftover old master removed
        assert new.exists()
        assert db.list_journal_entries() == []

    def test_relocate_revert_when_db_not_advanced(self, tmp_path: Path) -> None:
        db = _db(tmp_path)
        (tmp_path / "owner").mkdir()
        old = tmp_path / "owner" / "old.m4a"
        old.write_bytes(b"old")
        new = tmp_path / "owner" / "sub" / "new.m4a"
        new.parent.mkdir(parents=True)
        new.write_bytes(b"new")
        _add_track(db, old, "T", "Art")  # DB still points at old_path
        uuid = stored_tracks(db)[0].uuid_id
        db.insert_journal_entry(
            "relocate", uuid, str(old), str(new), str(tmp_path / ".staging" / "moved.m4a")
        )  # the move consumed it

        reconcile_journal(db, tmp_path, read_audio=_refused_reading)

        assert old.exists()  # old master kept
        assert not new.exists()  # uncommitted new copy removed
        assert db.list_journal_entries() == []

    def test_inplace_redoes_pending_replace(self, tmp_path: Path) -> None:
        db = _db(tmp_path)
        (tmp_path / "owner").mkdir()
        target = tmp_path / "owner" / "song.m4a"
        target.write_bytes(b"stale")
        temp = tmp_path / ".staging" / "temp.m4a"
        temp.parent.mkdir(parents=True)
        temp.write_bytes(b"fresh")
        _add_track(db, target, "T", "Art")
        uuid = stored_tracks(db)[0].uuid_id
        db.insert_journal_entry("inplace", uuid, str(target), None, str(temp))

        reconcile_journal(db, tmp_path, read_audio=_refused_reading)

        assert target.read_bytes() == b"fresh"  # replace completed
        assert not temp.exists()
        assert db.list_journal_entries() == []

    def test_idempotent_clean_run_is_noop(self, tmp_path: Path) -> None:
        db = _db(tmp_path)
        (tmp_path / "owner").mkdir()
        reconcile_journal(db, tmp_path, read_audio=_refused_reading)
        reconcile_journal(db, tmp_path, read_audio=_refused_reading)
        assert db.list_journal_entries() == []

    def test_relocate_finish_prunes_emptied_source_directory(self, tmp_path: Path) -> None:
        db = _db(tmp_path)
        (tmp_path / "owner").mkdir()
        old = tmp_path / "owner" / "Old" / "old.m4a"
        old.parent.mkdir(parents=True)
        old.write_bytes(b"old")
        new = tmp_path / "owner" / "New" / "new.m4a"
        new.parent.mkdir(parents=True)
        new.write_bytes(b"new")
        _add_track(db, new, "T", "Art")  # DB already points at new_path
        uuid = stored_tracks(db)[0].uuid_id
        db.insert_journal_entry("relocate", uuid, str(old), str(new), None)

        reconcile_journal(db, tmp_path, read_audio=_refused_reading)

        assert not old.exists()
        assert not old.parent.exists(), (
            "orphaned empty source directory left behind after a crash-recovered relocation"
        )
        assert new.exists()
        assert db.list_journal_entries() == []

    def test_relocate_revert_prunes_emptied_new_directory(self, tmp_path: Path) -> None:
        db = _db(tmp_path)
        (tmp_path / "owner").mkdir()
        old = tmp_path / "owner" / "Old" / "old.m4a"
        old.parent.mkdir(parents=True)
        old.write_bytes(b"old")
        new = tmp_path / "owner" / "New" / "new.m4a"
        new.parent.mkdir(parents=True)
        new.write_bytes(b"new")
        _add_track(db, old, "T", "Art")  # DB still points at old_path
        uuid = stored_tracks(db)[0].uuid_id
        db.insert_journal_entry(
            "relocate", uuid, str(old), str(new), str(tmp_path / ".staging" / "moved.m4a")
        )  # the move consumed it

        reconcile_journal(db, tmp_path, read_audio=_refused_reading)

        assert old.exists()  # old master kept
        assert not new.exists()  # uncommitted new copy removed
        assert not new.parent.exists(), (
            "orphaned empty destination directory left behind after a "
            "reverted crash-recovered relocation"
        )
        assert db.list_journal_entries() == []

    def test_convert_with_new_path_finishes_like_relocate(self, tmp_path: Path) -> None:
        # A conversion that changed the extension (e.g. .flac -> .m4a) and
        # committed should behave exactly like a finished relocate.
        db = _db(tmp_path)
        (tmp_path / "owner").mkdir()
        old = tmp_path / "owner" / "old.flac"
        old.write_bytes(b"old")
        new = tmp_path / "owner" / "new.m4a"
        new.write_bytes(b"new")
        _add_track(db, new, "T", "Art")  # DB already points at new_path
        uuid = stored_tracks(db)[0].uuid_id
        db.insert_journal_entry("convert", uuid, str(old), str(new), None)

        reconcile_journal(db, tmp_path, read_audio=_refused_reading)

        assert not old.exists()
        assert new.exists()
        assert db.list_journal_entries() == []

    def test_convert_with_new_path_reverts_when_db_not_advanced(self, tmp_path: Path) -> None:
        db = _db(tmp_path)
        (tmp_path / "owner").mkdir()
        old = tmp_path / "owner" / "old.flac"
        old.write_bytes(b"old")
        new = tmp_path / "owner" / "new.m4a"
        new.write_bytes(b"new")
        _add_track(db, old, "T", "Art")  # DB still points at old_path
        uuid = stored_tracks(db)[0].uuid_id
        db.insert_journal_entry(
            "convert", uuid, str(old), str(new), str(tmp_path / ".staging" / "moved.m4a")
        )  # the move consumed it

        reconcile_journal(db, tmp_path, read_audio=_refused_reading)

        assert old.exists()
        assert not new.exists()
        assert db.list_journal_entries() == []

    def test_convert_same_path_redoes_pending_replace_like_inplace(self, tmp_path: Path) -> None:
        # A same-codec re-encode (path unchanged) behaves like inplace.
        db = _db(tmp_path)
        (tmp_path / "owner").mkdir()
        target = tmp_path / "owner" / "song.mp3"
        target.write_bytes(b"stale")
        temp = tmp_path / ".staging" / "temp.mp3"
        temp.parent.mkdir(parents=True)
        temp.write_bytes(b"fresh")
        _add_track(db, target, "T", "Art")
        uuid = stored_tracks(db)[0].uuid_id
        db.insert_journal_entry("convert", uuid, str(target), None, str(temp))

        reconcile_journal(db, tmp_path, read_audio=_refused_reading)

        assert target.read_bytes() == b"fresh"
        assert not temp.exists()
        assert db.list_journal_entries() == []

    # ── recovery resolves each row's root ───────────────────────────────────

    def _row_track(self, db: OwnedTestDatabase, path: Path, owner_id: int | None = None) -> str:
        track = Track(
            file_path=path,
            metadata=TrackMetaData(
                codec="aac",
                duration=1.0,
                bitrate_kbps=128.0,
                sample_rate_hz=44100,
                channels=2,
                title="T",
                artist="Art",
            ),
        )
        if owner_id is None:
            assert db.add_track(track)
        else:
            assert db.add_track(track, owner_id=owner_id)
        return track.uuid_id

    def test_row_with_old_path_in_another_users_folder_is_left_alone(self, tmp_path: Path) -> None:
        db = _db(tmp_path)
        foreign = tmp_path / "sam" / "Old" / "old.m4a"
        foreign.parent.mkdir(parents=True)
        foreign.write_bytes(b"sams")
        new = tmp_path / "owner" / "New" / "new.m4a"
        new.parent.mkdir(parents=True)
        new.write_bytes(b"new")
        bad = self._row_track(db, new)
        db.insert_journal_entry("relocate", bad, str(foreign), str(new), None)
        # a second, valid row in the same pass
        old2 = tmp_path / "owner" / "Old2" / "old.m4a"
        old2.parent.mkdir(parents=True)
        old2.write_bytes(b"old2")
        new2 = tmp_path / "owner" / "New2" / "new.m4a"
        new2.parent.mkdir(parents=True)
        new2.write_bytes(b"new2")
        good = self._row_track(db, new2)
        db.insert_journal_entry("relocate", good, str(old2), str(new2), None)

        reconcile_journal(db, tmp_path, read_audio=_refused_reading)

        assert foreign.read_bytes() == b"sams"
        assert new.exists()
        assert [e["uuid_id"] for e in db.list_journal_entries()] == [bad]
        assert not old2.exists() and new2.exists()

    def test_row_with_new_path_escaping_via_symlink_is_left_alone(self, tmp_path: Path) -> None:
        db = _db(tmp_path)
        root = tmp_path / "owner"
        outside = tmp_path / "outside"
        outside.mkdir()
        victim = outside / "new.m4a"
        victim.write_bytes(b"not ours")
        root.mkdir()
        (root / "Evil").symlink_to(outside, target_is_directory=True)
        old = root / "Old" / "old.m4a"
        old.parent.mkdir()
        old.write_bytes(b"old")
        uuid = self._row_track(db, old)  # DB not advanced: revert case
        db.insert_journal_entry("relocate", uuid, str(old), str(root / "Evil" / "new.m4a"), None)

        reconcile_journal(db, tmp_path, read_audio=_refused_reading)

        assert victim.read_bytes() == b"not ours"
        assert old.exists()
        assert len(db.list_journal_entries()) == 1

    def test_row_with_temp_path_outside_the_music_dir_is_left_alone(self, tmp_path: Path) -> None:
        music = tmp_path / "music"
        db = _db(tmp_path)
        target = music / "owner" / "song.m4a"
        target.parent.mkdir(parents=True)
        target.write_bytes(b"stale")
        temp = tmp_path / "elsewhere" / "temp.m4a"
        temp.parent.mkdir()
        temp.write_bytes(b"fresh")
        uuid = self._row_track(db, target)
        db.insert_journal_entry("inplace", uuid, str(target), None, str(temp))

        reconcile_journal(db, music, read_audio=_refused_reading)

        assert target.read_bytes() == b"stale"
        assert temp.read_bytes() == b"fresh"
        assert len(db.list_journal_entries()) == 1

    # A temp must be a staging file, never another master.
    @pytest.mark.parametrize("intent", ["relocate", "inplace"])
    @pytest.mark.parametrize("where", ["sam", "owner"])
    def test_row_whose_temp_is_a_library_file_is_left_alone(
        self, tmp_path: Path, intent: str, where: str
    ) -> None:
        music = tmp_path / "music"
        db = _db(tmp_path)
        victim = music / where / "B" / "master.m4a"
        victim.parent.mkdir(parents=True)
        victim.write_bytes(b"victim")
        target = music / "owner" / "A" / "song.m4a"
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(b"mine")
        uuid = self._row_track(db, target)
        if intent == "relocate":
            db.insert_journal_entry(
                "relocate", uuid, str(music / "owner" / "Gone" / "x.m4a"), str(target), str(victim)
            )
        else:
            db.insert_journal_entry("inplace", uuid, str(target), None, str(victim))

        reconcile_journal(db, music, read_audio=_refused_reading)

        assert victim.read_bytes() == b"victim"
        assert target.read_bytes() == b"mine"
        assert len(db.list_journal_entries()) == 1

    def test_revert_prune_stops_at_the_owners_root(self, tmp_path: Path) -> None:
        db = _db(tmp_path)
        root = tmp_path / "owner"
        new = root / "New" / "new.m4a"
        new.parent.mkdir(parents=True)
        new.write_bytes(b"new")
        missing_old = root / "Old" / "old.m4a"  # never on disk
        uuid = self._row_track(db, missing_old)  # DB not advanced
        db.insert_journal_entry(
            "relocate", uuid, str(missing_old), str(new), str(tmp_path / ".staging" / "moved.m4a")
        )  # the move consumed it

        reconcile_journal(db, tmp_path, read_audio=_refused_reading)

        # The old master is missing, so the moved copy is the track's last one:
        # it is adopted and the row goes. Nothing is pruned. (The root guard stays
        # covered by test_second_users_row_is_reconciled_against_their_root.)
        assert new.read_bytes() == b"new"
        assert db.get_track_file_path(uuid) == str(new)
        assert root.is_dir(), "pruning walked past the owner's root"
        assert db.list_journal_entries() == []

    def test_second_users_row_is_reconciled_against_their_root(self, tmp_path: Path) -> None:
        db = _db(tmp_path)
        alex = add_test_user(db, "alex")
        root = tmp_path / "alex"
        old = root / "Old" / "old.m4a"
        old.parent.mkdir(parents=True)
        old.write_bytes(b"old")
        new = root / "New" / "new.m4a"
        new.parent.mkdir(parents=True)
        new.write_bytes(b"new")
        uuid = self._row_track(db, new, owner_id=alex)
        db.insert_journal_entry("relocate", uuid, str(old), str(new), None, owner_id=alex)
        # alex's only content moves out of Old; Old is pruned, the root stays

        reconcile_journal(db, tmp_path, read_audio=_refused_reading)

        assert not old.exists() and not (root / "Old").exists()
        assert new.exists()
        assert root.is_dir()
        assert db.list_journal_entries(owner_id=alex) == []


# ── master-write errors name no server path ──────────────────────────────────


@pytest.mark.usefixtures("tag_writer")
class TestMasterWriteErrorsCarryNoPaths:
    def test_a_relocation_onto_an_occupied_path_is_refused_without_paths(
        self, tmp_path: Path
    ) -> None:
        from app.services.track_editor import NewPathOccupied

        library = tmp_path / "music"
        audio = library / "owner" / "Old" / "song.m4a"
        _marker(audio)
        occupied = library / "owner" / "New" / "song.m4a"
        occupied.parent.mkdir(parents=True)
        occupied.write_bytes(b"someone else's file")
        db = _db(tmp_path)
        track = _add_track(db, audio, "T", "Old")
        editor = TrackEditor(library, library / ".staging")

        with pytest.raises(NewPathOccupied) as raised:
            editor.apply_edit(
                _lib(db),
                track.uuid_id,
                {"artist": "New"},
                track.revision,
                WriteMode.db_and_master,
            )

        assert str(tmp_path) not in str(raised.value)
        assert "song.m4a" not in str(raised.value)
        assert occupied.read_bytes() == b"someone else's file"
        assert audio.exists()

    def test_a_failed_tag_write_names_no_path(self, tmp_path: Path, tag_tools: _TagTools) -> None:
        bogus = tmp_path / "notaudio.m4a"
        bogus.write_bytes(b"this is not audio")
        tag_tools.fail = _not_audio(bogus)

        with pytest.raises(TagWriteError) as raised:
            write_metadata_tags(bogus, tmp_path / "out.m4a", {"title": "X"})

        assert str(tmp_path) not in str(raised.value)
        assert "notaudio" not in str(raised.value)


# ── a tag edit onto another track's file name ───────────────────────────────


@pytest.mark.usefixtures("tag_writer")
class TestRelocationOntoAnotherTracksName:
    def _world(self, tmp_path: Path) -> tuple[Path, Path, Path, OwnedTestDatabase, Track, Track]:
        library = tmp_path / "music"
        audio = library / "owner" / "Old" / "song.m4a"
        _marker(audio)
        db = _db(tmp_path)
        track = _add_track(db, audio, "T", "Old")
        # Another track's row names the new path; no file is there.
        taken = library / "owner" / "New" / "song.m4a"
        other = _add_track(db, taken, "Other", "New")
        return library, audio, taken, db, track, other

    def _assert_untouched(
        self, library: Path, audio: Path, taken: Path, db: OwnedTestDatabase, track: Track
    ) -> None:
        assert audio.exists()
        assert not taken.exists()
        assert db.get_track_file_path(track.uuid_id) == str(audio)
        assert db.list_journal_entries() == []
        staging = library / ".staging"
        assert not staging.exists() or [p for p in staging.rglob("*") if p.is_file()] == []

    def test_a_row_naming_the_new_path_is_refused_as_name_in_use(self, tmp_path: Path) -> None:
        from app.services.track_editor import NameInUse

        library, audio, taken, db, track, _ = self._world(tmp_path)

        with pytest.raises(NameInUse):
            TrackEditor(library, library / ".staging").apply_edit(
                _lib(db),
                track.uuid_id,
                {"artist": "New"},
                track.revision,
                WriteMode.db_and_master,
            )

        self._assert_untouched(library, audio, taken, db, track)

    def test_a_row_that_comes_to_name_the_path_at_the_commit_is_name_in_use(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        from app.database.core import TrackPathTaken
        from app.services.track_editor import NameInUse

        library, audio, taken, db, track, _other = self._world(tmp_path)
        # The question finds nothing; the database refuses at the commit.
        monkeypatch.setattr(db, "track_path_in_use", lambda *a, **k: False)

        def _refuse(*args: object, **kwargs: object) -> NoReturn:
            raise TrackPathTaken(track.uuid_id)

        monkeypatch.setattr(db, "apply_track_metadata_edit", _refuse)

        with pytest.raises(NameInUse):
            TrackEditor(library, library / ".staging").apply_edit(
                _lib(db),
                track.uuid_id,
                {"artist": "New"},
                track.revision,
                WriteMode.db_and_master,
            )

        self._assert_untouched(library, audio, taken, db, track)
        assert not (library / "owner" / "New").exists()

    def test_an_unrelated_file_at_the_new_path_is_answered_as_a_file_in_the_way(
        self, tmp_path: Path
    ) -> None:
        from app.services.tag_edit_answers import single_edit_errors
        from app.services.track_edit_errors import new_path_occupied

        library = tmp_path / "music"
        audio = library / "owner" / "Old" / "song.m4a"
        _marker(audio)
        occupied = library / "owner" / "New" / "song.m4a"
        occupied.parent.mkdir(parents=True)
        occupied.write_bytes(b"someone else's file")
        db = _db(tmp_path)
        track = _add_track(db, audio, "T", "Old")

        with pytest.raises(HTTPException) as raised, single_edit_errors():
            TrackEditor(library, library / ".staging").apply_edit(
                _lib(db),
                track.uuid_id,
                {"artist": "New"},
                track.revision,
                WriteMode.db_and_master,
            )

        assert raised.value.detail == new_path_occupied().to_http().detail
        assert occupied.read_bytes() == b"someone else's file"
        assert db.list_journal_entries() == []


def test_a_move_refusal_carries_its_reason() -> None:
    from app.services.master_replace import MoveRefused

    assert MoveRefused.PATH_RECORDED == "path_recorded"
    assert MoveRefused.NOT_PLACED == "not_placed"
    assert MoveRefused(MoveRefused.PATH_RECORDED).reason == "path_recorded"


# ── an artist named like an internal dir ────────────────────────────────────


@pytest.mark.usefixtures("tag_writer")
class TestRelocationToAnInternalDirName:
    def test_the_folder_is_suffixed_and_pruned_when_the_track_moves_on(
        self, tmp_path: Path
    ) -> None:
        library = tmp_path / "music"
        audio = library / "owner" / "Old" / "song.m4a"
        _marker(audio)
        db = _db(tmp_path)
        track = _add_track(db, audio, "T", "Old")
        editor = TrackEditor(library, library / ".staging")

        rev, written = editor.apply_edit(
            _lib(db),
            track.uuid_id,
            {"artist": ".uploads"},
            track.revision,
            WriteMode.db_and_master,
        )

        placed = library / "owner" / ".uploads_" / "song.m4a"
        assert written is True
        assert db.get_track_file_path(track.uuid_id) == str(placed)
        assert placed.exists()
        assert not (library / "owner" / ".uploads").exists()

        editor.apply_edit(
            _lib(db),
            track.uuid_id,
            {"artist": "New"},
            rev,
            WriteMode.db_and_master,
        )

        assert (library / "owner" / "New" / "song.m4a").exists()
        assert not (library / "owner" / ".uploads_").exists()  # pruned when empty
