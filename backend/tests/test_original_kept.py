"""A conversion and an edit of files replace an original only by a file that is whole,
and only while the original is still the file they read."""

import os
from collections.abc import Callable
from pathlib import Path
from typing import cast

import pytest

from app.core.media_types import CODEC_TO_EXT
from app.database.tracks import SIZE_UNCHANGED
from app.models.track import Track
from app.services import conversion, track_editor
from app.services.audio_identity import AudioIdentity, ExactUnavailable
from app.services.track_editor import TrackEditor, reconcile_journal
from tests.batch_edit_rig import FileRig, written
from tests.conftest import AppClient
from tests.conversion_fixtures import (
    _add_track,
    _assert_track_untouched,
    _lib,
    _make_orchestrator,
    _root,
    _run_submitted,
    _staging_files,
)
from tests.conversion_stand_ins import install_conversion_tools, probe_master, write_master
from tests.rows import must

CUT_SHORT = (
    "Conversion stopped: the converted file was shorter than the original, "
    "so the original was kept."
)
FILE_CHANGED = (
    "The track's file changed on the server during the conversion, so it was not converted."
)
UNCHECKED = "Conversion stopped before its audio check finished, so the original was kept."
TRACK_CHANGED = "The track changed after the conversion was asked for. The original was kept."
EDIT_REASON = "the file changed on the server during the edit"


class _Conversions:
    """One track whose file is a test master, and the conversions asked of it."""

    def __init__(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, media: str, codec: str
    ) -> None:
        self.tmp_path = tmp_path
        self.patch = monkeypatch
        self.db, self.orch, self.coordinator = _make_orchestrator(tmp_path)
        install_conversion_tools(monkeypatch, self.orch)
        self.source = _root(tmp_path) / f"song.{CODEC_TO_EXT.get(codec, 'flac')}"
        write_master(self.source, media)
        self.track = _add_track(self.db, self.source, codec=codec, bitrate_kbps=192.0)
        # What the probe says of the original and of the converted file.
        self.original_length: str | None = "180.0"
        self.converted_length: str | None = "180.0"
        self.original_codec: str | None = None
        self.original_streams = 1
        # The probe that fails: the length check's ("original", "converted"), or the
        # look at the original before it is converted ("first_look").
        self.unanswered: str | None = None
        self.probed: list[Path] = []
        self.stopping = False  # whether the server stops as that probe fails
        monkeypatch.setattr(conversion, "ffprobe_for_metadata", self._probe)

    def _fails(self, path: Path) -> bool:
        """The length check asks last: of the original once the converted file
        has been read, of the converted file a second time."""
        self.probed.append(path)
        converted = [p for p in self.probed if p != self.source]
        if path == self.source:
            return self.unanswered == ("original" if converted else "first_look")
        return self.unanswered == "converted" and converted.count(path) == 2

    def _probe(self, path: Path) -> dict | None:
        if self._fails(path):
            if self.stopping:
                self.patch.setattr(self.orch._registry, "_closed", True)
            return None
        answer = probe_master(path)
        if answer is None:
            return None
        stream = next(s for s in answer["streams"] if s["codec_type"] == "audio")
        converted = Path(path) != self.source
        length = self.converted_length if converted else self.original_length
        if length is None:
            del stream["duration"]
        else:
            stream["duration"] = length
        if not converted:
            stream["codec_name"] = self.original_codec or stream["codec_name"]
            answer["streams"] += [dict(stream)] * (self.original_streams - 1)
        return answer

    def hash_answers(self, side: str, exact: ExactUnavailable) -> None:
        """The hash of the original or of the converted file answers ``exact`` from now on."""
        real = self.orch.compute_identity

        def compute(path: Path, codec: str | None, **kwargs: object) -> AudioIdentity:
            if (path == self.source) == (side == "original"):
                return AudioIdentity(exact=exact, tool_versions=None, computed_at=0)
            return real(path, codec, **kwargs)

        self.orch.compute_identity = compute

    def run(self, target: str, bitrate: int | None) -> dict:
        """The job of one conversion, after it ran."""
        current = must(self.db.get_track_by_uuid(self.track.uuid_id))
        job_id = self.orch.enqueue(
            _lib(self.orch), current.uuid_id, target, bitrate, current.revision
        )
        _run_submitted(self.coordinator)
        return must(self.db.get_conversion_job(job_id))

    def once_during(self, name: str, action: Callable[[], object]) -> None:
        """``action`` runs once, after the next call of ``conversion``'s ``name``."""
        real = getattr(conversion, name)

        def wrapped(*args: object, **kwargs: object) -> object:
            self.patch.setattr(conversion, name, real)
            answer = real(*args, **kwargs)
            action()
            return answer

        self.patch.setattr(conversion, name, wrapped)

    def assert_nothing_done(self, job: dict, error: str, kept: bytes) -> None:
        assert (job["status"], job["error_text"], bool(job["retryable"])) == ("failed", error, True)
        _assert_track_untouched(self.db, self.track, self.source, kept)
        assert sorted(p.name for p in self.source.parent.iterdir()) == [self.source.name]
        assert _lib(self.orch).list_journal_entries() == []
        assert _staging_files(self.tmp_path) == []


@pytest.mark.parametrize(
    ("target", "bitrate"),
    [("mp3", 192), ("aac", 192), ("alac", None)],
    ids=["mp3", "aac", "alac_unproven"],
)
def test_a_converted_file_more_than_a_second_short_is_refused(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, target: str, bitrate: int | None
) -> None:
    rig = _Conversions(tmp_path, monkeypatch, "flac", "flac")
    original = rig.source.read_bytes()
    rig.converted_length = "178.9"

    rig.assert_nothing_done(rig.run(target, bitrate), CUT_SHORT, original)

    rig.converted_length = "179.0"
    assert rig.run(target, bitrate)["status"] == "done"


@pytest.mark.parametrize(
    "doubt",
    ["lossy_original", "no_original_length", "no_converted_length", "two_streams", "hash_proven"],
)
def test_an_uncertain_length_of_the_original_refuses_nothing(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, doubt: str
) -> None:
    media = "flac_24_96" if doubt == "hash_proven" else "flac"
    rig = _Conversions(tmp_path, monkeypatch, media, "flac")
    rig.converted_length = "100.0"
    rig.assert_nothing_done(rig.run("mp3", 192), CUT_SHORT, rig.source.read_bytes())
    target: tuple[str, int | None] = ("mp3", 192)

    match doubt:
        case "lossy_original":
            rig.original_codec = "mp3"
            rig.converted_length = "162.0"
        case "no_original_length":
            rig.original_length = None
        case "no_converted_length":
            rig.converted_length = None
        case "two_streams":
            rig.original_streams = 2
        case "hash_proven":
            rig.original_length = "400.0"
            target = ("alac", None)

    assert rig.run(*target)["status"] == "done"


@pytest.mark.parametrize("unanswered", ["original", "converted"])
def test_a_length_check_without_an_answer_keeps_the_original(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, unanswered: str
) -> None:
    rig = _Conversions(tmp_path, monkeypatch, "flac", "flac")
    original = rig.source.read_bytes()
    rig.converted_length = "100.0"
    rig.unanswered = unanswered

    rig.assert_nothing_done(rig.run("mp3", 192), UNCHECKED, original)


def test_a_length_check_ended_by_a_stop_of_the_server_leaves_the_job_queued(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    rig = _Conversions(tmp_path, monkeypatch, "flac", "flac")
    original = rig.source.read_bytes()
    rig.unanswered, rig.stopping = "original", True

    job = rig.run("mp3", 192)

    assert (job["status"], job["error_text"]) == ("queued", None)
    _assert_track_untouched(rig.db, rig.track, rig.source, original)


def test_an_original_that_cannot_be_examined_in_time_is_kept(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    rig = _Conversions(tmp_path, monkeypatch, "flac_24_96", "flac")
    original = rig.source.read_bytes()
    rig.unanswered = "first_look"

    rig.assert_nothing_done(rig.run("alac", None), UNCHECKED, original)

    rig.probed.clear()
    rig.unanswered = None
    assert rig.run("alac", None)["status"] == "done"

    # Nothing is compared with a format the comparison does not know.
    (tmp_path / "other").mkdir()
    unknown = _Conversions(tmp_path / "other", monkeypatch, "flac_24_96", "opus")
    unknown.original_codec = "opus"
    unknown.unanswered = "first_look"
    unknown.converted_length = "100.0"
    assert unknown.run("alac", None)["status"] == "done"


def test_a_look_at_the_original_ended_by_a_stop_of_the_server_leaves_the_job_queued(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    rig = _Conversions(tmp_path, monkeypatch, "flac_24_96", "flac")
    original = rig.source.read_bytes()
    rig.unanswered, rig.stopping = "first_look", True

    job = rig.run("alac", None)

    assert (job["status"], job["error_text"]) == ("queued", None)
    _assert_track_untouched(rig.db, rig.track, rig.source, original)


@pytest.mark.parametrize("side", ["original", "converted"])
def test_only_a_format_without_a_hash_is_converted_without_the_comparison(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, side: str
) -> None:
    rig = _Conversions(tmp_path, monkeypatch, "flac_24_96", "flac")
    original = rig.source.read_bytes()
    rig.hash_answers(side, ExactUnavailable("failed", "timeout"))

    rig.assert_nothing_done(rig.run("alac", None), UNCHECKED, original)

    rig.hash_answers(side, ExactUnavailable("unsupported", None))
    assert rig.run("alac", None)["status"] == "done"


@pytest.mark.parametrize(
    ("length", "too_short", "long_enough"),
    [("180.0", "161.9", "162.0"), ("20.0", "16.9", "17.0")],
    ids=["a_tenth", "three_seconds"],
)
@pytest.mark.parametrize(
    ("media", "codec", "target", "bitrate"),
    [
        ("mp3_192", "mp3", "mp3", 128),
        ("aac_192", "aac", "mp3", 128),
        ("mp3_320", "mp3", "flac", None),
    ],
    ids=["mp3_in_place", "aac", "mp3_to_lossless"],
)
def test_a_lossy_original_is_kept_when_the_new_file_is_much_shorter(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    media: str,
    codec: str,
    target: str,
    bitrate: int | None,
    length: str,
    too_short: str,
    long_enough: str,
) -> None:
    rig = _Conversions(tmp_path, monkeypatch, media, codec)
    original = rig.source.read_bytes()
    rig.original_length, rig.converted_length = length, too_short

    rig.assert_nothing_done(rig.run(target, bitrate), CUT_SHORT, original)

    rig.converted_length = long_enough
    assert rig.run(target, bitrate)["status"] == "done"


@pytest.mark.parametrize("difference", ["a_second", "no_original_length", "no_converted_length"])
def test_a_small_or_unknown_difference_in_length_converts_a_lossy_original(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, difference: str
) -> None:
    rig = _Conversions(tmp_path, monkeypatch, "aac_192", "aac")
    rig.converted_length = "90.0"
    rig.assert_nothing_done(rig.run("mp3", 128), CUT_SHORT, rig.source.read_bytes())

    match difference:
        case "a_second":
            rig.original_length, rig.converted_length = "5.0", "4.0"
        case "no_original_length":
            rig.original_length = None
        case "no_converted_length":
            rig.converted_length = None

    assert rig.run("mp3", 128)["status"] == "done"


def test_an_original_replaced_between_the_save_and_the_swap_is_kept(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    rig = _Conversions(tmp_path, monkeypatch, "mp3_192", "mp3")
    rig.once_during("reached_durable_point", lambda: write_master(rig.source, "mp3_320"))

    job = rig.run("mp3", 128)

    kept = rig.source.read_bytes()
    write_master(rig.tmp_path / "better.mp3", "mp3_320")
    assert kept == (rig.tmp_path / "better.mp3").read_bytes()
    assert (job["status"], job["error_text"], bool(job["retryable"])) == (
        "failed",
        FILE_CHANGED,
        True,
    )
    assert must(rig.db.get_track_by_uuid(rig.track.uuid_id)).metadata.bitrate_kbps == 192.0
    reconcile_journal(rig.db, rig.orch.music_library_dir)
    assert rig.source.read_bytes() == kept
    assert _lib(rig.orch).list_journal_entries() == []
    assert _staging_files(tmp_path) == []


def _touch(path: Path) -> None:
    st = path.stat()
    os.utime(path, ns=(st.st_atime_ns, st.st_mtime_ns + 1_000_000_000))


@pytest.mark.parametrize("change", ["other_size", "other_time"])
@pytest.mark.parametrize(
    "moment", ["transcode", "fsync_file"], ids=["while_transcoding", "before_the_lock"]
)
@pytest.mark.parametrize(
    ("media", "codec", "other", "bitrate"),
    [("flac", "flac", "flac_24_96", 192), ("mp3_192", "mp3", "mp3_320", 128)],
    ids=["new_path", "same_path"],
)
def test_an_original_that_changes_while_it_is_converted_is_kept(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    media: str,
    codec: str,
    other: str,
    bitrate: int,
    moment: str,
    change: str,
) -> None:
    rig = _Conversions(tmp_path, monkeypatch, media, codec)

    def replace() -> None:
        if change == "other_size":
            write_master(rig.source, other)
        else:
            _touch(rig.source)

    rig.once_during(moment, replace)
    job = rig.run("mp3", bitrate)

    rig.assert_nothing_done(job, FILE_CHANGED, rig.source.read_bytes())
    # A change of the permissions is none of the file's content.
    rig.once_during("transcode", lambda: rig.source.chmod(0o600))
    assert rig.run("mp3", bitrate)["status"] == "done"


@pytest.mark.parametrize(
    "moment", ["transcode", "write_metadata_tags"], ids=["while_transcoding", "while_tagging"]
)
def test_a_longer_copy_put_there_meanwhile_is_a_changed_file_not_a_short_conversion(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, moment: str
) -> None:
    rig = _Conversions(tmp_path, monkeypatch, "flac", "flac")

    def better_copy() -> None:
        write_master(rig.source, "flac_24_96")
        rig.original_length = "200.0"

    rig.once_during(moment, better_copy)
    job = rig.run("mp3", 192)

    rig.assert_nothing_done(job, FILE_CHANGED, rig.source.read_bytes())


def test_a_file_replaced_before_the_transcoder_reads_it_is_not_called_other_audio(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    rig = _Conversions(tmp_path, monkeypatch, "flac_24_96", "flac")
    transcode = conversion.transcode

    def replaced_first(*args: object, **kwargs: object) -> object:
        write_master(rig.source, "flac")
        return cast("Callable[..., object]", transcode)(*args, **kwargs)

    monkeypatch.setattr(conversion, "transcode", replaced_first)
    job = rig.run("alac", None)

    rig.assert_nothing_done(job, FILE_CHANGED, rig.source.read_bytes())


def test_the_servers_own_edit_during_a_conversion_is_still_a_changed_track(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    rig = _Conversions(tmp_path, monkeypatch, "flac", "flac")
    rig.once_during("transcode", lambda: _touch(rig.source))
    assert rig.run("mp3", 192)["error_text"] == FILE_CHANGED

    def edit() -> None:
        _lib(rig.orch).apply_track_metadata_edit(
            rig.track.uuid_id, {"genre": "Rock"}, rig.track.revision, file_size=SIZE_UNCHANGED
        )
        write_master(rig.source, "flac", genre="Rock")
        _touch(rig.source)

    rig.once_during("transcode", edit)

    assert rig.run("mp3", 192)["error_text"] == TRACK_CHANGED


@pytest.fixture
def files(app_client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> FileRig:
    return FileRig(app_client, tmp_path, monkeypatch)


def _replace_during_copy(
    files: FileRig, copy_number: int, replaced: Path, change: str
) -> list[bytes]:
    """``replaced`` changes once, when the copy of this number is made; the list
    gets the bytes the file then holds."""
    write = cast("Callable[..., None]", files.writer)
    kept: list[bytes] = []

    def followed(*args: object, **kwargs: object) -> None:
        write(*args, **kwargs)
        if len(files.writer.sources) == copy_number and not kept:
            if change == "other_size":
                title = replaced.stem
                replaced.write_bytes(f'{title}|{{"comment": "better"}}'.encode())
            else:
                _touch(replaced)
            kept.append(replaced.read_bytes())

    files.patch.setattr(track_editor, "write_metadata_tags", followed)
    return kept


@pytest.mark.parametrize("change", ["other_size", "other_time"])
@pytest.mark.parametrize(
    "edit", [{"genre": "Rock"}, {"album": "OKNOTOK"}], ids=["in_place", "moving"]
)
def test_an_edit_of_many_tracks_keeps_a_file_that_changed_after_its_copy(
    files: FileRig, edit: dict[str, str], change: str
) -> None:
    album = _album(files)
    changed = album[1]
    before = files.files()
    rows = files.snapshot()
    kept = _replace_during_copy(files, 3, Path(changed.file_path), change)
    body = files.body(album, write_mode="db_and_master", **edit)

    response = files.post(body)

    assert (response.status_code, response.json()["detail"]) == (
        500,
        {
            "error": "master_write_failed",
            "message": f'The file of "{changed.metadata.title}" could not be written: '
            f"{EDIT_REASON}. Nothing was changed.",
            "retryable": True,
            "uuid_id": changed.uuid_id,
        },
    )
    name = Path(changed.file_path).relative_to(files.music).as_posix()
    assert files.files() == before | {name: kept[0]}
    assert files.snapshot() == rows
    assert files.post(body).status_code == 200
    assert files.tags(changed).get("comment") == ("better" if change == "other_size" else None)
    [(field, value)] = edit.items()
    assert [files.tags(track)[field] for track in album] == [value] * 3


@pytest.mark.parametrize(
    "edit", [{"title": "Airbag 2"}, {"artist": "Muse"}], ids=["in_place", "moving"]
)
def test_an_edit_of_one_track_keeps_a_file_that_changed_after_its_copy(
    files: FileRig, edit: dict[str, str]
) -> None:
    track = files.add_file("Airbag")
    rows = files.snapshot()
    before = files.files()
    kept = _replace_during_copy(files, 1, Path(track.file_path), "other_size")

    response = files.client.patch(
        f"/tracks/{track.uuid_id}",
        json={"base_revision": track.revision, "write_mode": "db_and_master", **edit},
    )

    assert (response.status_code, response.json()["detail"]) == (
        500,
        f"Master file write failed: {EDIT_REASON}",
    )
    name = Path(track.file_path).relative_to(files.music).as_posix()
    assert files.files() == before | {name: kept[0]}
    assert files.snapshot() == rows


def _album(files: FileRig) -> list[Track]:
    return sorted(
        (files.add_file(name) for name in ("Airbag", "Lucky", "Karma Police")),
        key=lambda track: track.uuid_id,
    )


def test_an_edit_of_many_tracks_stops_at_a_file_that_changed_before_its_copy(
    files: FileRig,
) -> None:
    album = _album(files)
    _replace_during_copy(files, 1, Path(album[1].file_path), "other_size")

    response = files.write(album, genre="Rock")

    assert response.json()["detail"]["uuid_id"] == album[1].uuid_id
    assert files.writer.sources == [Path(album[0].file_path)]


def test_an_edit_of_many_tracks_keeps_a_file_replaced_between_the_save_and_its_swap(
    files: FileRig,
) -> None:
    album = _album(files)
    later = Path(album[2].file_path)
    better = b'Better|{"comment": "better"}'
    swap = cast("Callable[..., bool]", TrackEditor._swap_in)

    def replaced_during_the_first(*args: object) -> bool:
        if files.writer.sources and later.read_bytes() != better:
            later.write_bytes(better)
        return swap(*args)

    files.patch.setattr(TrackEditor, "_swap_in", staticmethod(replaced_during_the_first))

    written(files.write(album, genre="Rock"))

    files.recover()
    reconcile_journal(files.db, files.music)
    assert later.read_bytes() == better
    assert files.db.list_journal_entries(owner_id=files.owner) == []
    assert files.staged() == []
    assert [files.tags(track)["genre"] for track in album[:2]] == ["Rock"] * 2
