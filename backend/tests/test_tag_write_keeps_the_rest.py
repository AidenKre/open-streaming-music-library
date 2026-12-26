"""A tag write changes only what was edited: a number's total, a long text and every
other tag nobody edited stay in the file as they are, through an edit of one track,
a batch and a conversion."""

from pathlib import Path

import pytest

import tests.conversion_fixtures as conv
from app.models.write_mode import WriteMode
from app.services import metadata
from app.services.ffmpeg_runner import ToolLane, ToolOptions
from app.services.metadata import ProbeUnavailable, TagWriteError, write_metadata_tags
from app.services.track_editor import TrackEditor
from tests.batch_edit_rig import FileRig, written
from tests.conftest import AppClient
from tests.conversion_stand_ins import (
    install_conversion_tools,
    install_real_tag_writer,
    probe_master,
    write_master,
)
from tests.rows import must, track_of
from tests.track_editor_fixtures import _db, _lib

LONG = "Rock " * 300
LONG_AS_READ = "Rock " * 200  # the library holds the first 1,000 characters


def _tags(path: Path) -> dict[str, str]:
    return must(probe_master(path))["format"]["tags"]


@pytest.mark.parametrize(
    ("in_file", "tags", "unedited", "after"),
    [
        pytest.param(
            {"track": "5/12", "disc": "1/2"},
            {"track": "5", "disc": "1", "album": "New"},
            {"track", "disc"},
            {"track": "5/12", "disc": "1/2", "album": "New"},
            id="unedited numbers keep their totals",
        ),
        pytest.param(
            {"track": "05/012", "disc": "1"},
            {"track": "5", "disc": "1"},
            {"track", "disc"},
            {"track": "05/012", "disc": "1"},
            id="the spelling of an unedited number stays",
        ),
        pytest.param(
            {"track": "5/12", "disc": "1/2"},
            {"track": "6", "disc": "2"},
            {"disc"},
            {"track": "6/12", "disc": "2/2"},
            id="a number that differs takes the total, edited or not",
        ),
        pytest.param(
            {"track": "A1/12", "disc": "1/x"},
            {"track": "5", "disc": "2"},
            {"disc"},
            {"track": "5/12", "disc": "2"},
            id="a total that is no number is not kept",
        ),
        pytest.param(
            {"track": "5/12", "disc": "1/2"},
            {"track": None, "disc": "1"},
            {"disc"},
            {"disc": "1/2"},
            id="a cleared number goes with its total",
        ),
        pytest.param(
            {"genre": LONG, "date": "2001-05-03"},
            {"genre": LONG_AS_READ, "date": "2001"},
            {"genre", "date"},
            {"genre": LONG, "date": "2001"},
            id="an unedited long text is not cut",
        ),
        pytest.param(
            {"genre": LONG, "track": "5/12"},
            {"genre": LONG_AS_READ, "track": "5"},
            {"track"},
            {"genre": LONG_AS_READ, "track": "5/12"},
            id="an edited long text is written",
        ),
        pytest.param(
            {"album": "Cafe\u0301"},
            {"album": "Caf\u00e9"},
            {"album"},
            {"album": "Cafe\u0301"},
            id="an unedited text in another Unicode form stays",
        ),
    ],
)
def test_a_write_changes_only_the_edited_tags_and_those_the_file_has_otherwise(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    in_file: dict[str, str],
    tags: dict[str, str | None],
    unedited: set[str],
    after: dict[str, str],
) -> None:
    install_real_tag_writer(monkeypatch)
    source, dest = tmp_path / "a.flac", tmp_path / "b.flac"
    write_master(source, "flac", **in_file)

    write_metadata_tags(source, dest, tags, unedited=unedited)

    assert _tags(dest) == {"title": "T", "artist": "Art"} | after


def test_a_file_whose_tags_cannot_be_read_now_is_not_written(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    install_real_tag_writer(monkeypatch)
    source, dest = tmp_path / "a.flac", tmp_path / "b.flac"
    write_master(source, "flac", track="5/12")
    seen: list[tuple[Path, str | None, object]] = []

    def timed_out(path: Path, input_format: str | None = None) -> None:
        with metadata.probe_registration() as options:
            seen.append((path, input_format, options.held))
        raise ProbeUnavailable("ffprobe timed out")

    monkeypatch.setattr(metadata, "ffprobe_for_metadata", timed_out)

    with pytest.raises(TagWriteError) as refused:
        write_metadata_tags(
            source,
            dest,
            {"track": "6"},
            options=ToolOptions(held=ToolLane.PLAYBACK, input_format="flac"),
        )

    assert not refused.value.is_final
    assert not dest.exists()
    assert seen == [(source, "flac", ToolLane.PLAYBACK)]


@pytest.mark.parametrize(
    ("edit", "changed"),
    [
        pytest.param({"genre": "Rock"}, {"genre": "Rock"}, id="genre"),
        pytest.param({"artist": "New"}, {"artist": "New"}, id="artist"),
        pytest.param({"track_number": 6}, {"track": "6/12"}, id="track number"),
        pytest.param({"track_number": 5}, {}, id="track number as it is"),
        pytest.param({"genre": LONG_AS_READ}, {"genre": LONG_AS_READ}, id="long text"),
    ],
)
def test_an_edit_of_one_track_writes_its_field_and_what_only_the_library_has(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    edit: dict[str, str | int],
    changed: dict[str, str],
) -> None:
    install_real_tag_writer(monkeypatch)
    music = tmp_path / "music"
    audio = music / "owner" / "Art" / "song.flac"
    in_file = {"artist": "Art", "genre": LONG, "track": "5/12", "disc": "1/2"}
    write_master(audio, "flac", title="Old title", **in_file)
    db = _db(tmp_path)
    fields = {"artist": "Art", "album": None, "genre": LONG_AS_READ}
    track = track_of(audio, "Only in the library", track_number=5, disc_number=1, **fields)
    assert db.add_track(track)

    TrackEditor(music, music / ".staging").apply_edit(
        _lib(db), track.uuid_id, edit, track.revision, WriteMode.db_and_master
    )

    after = Path(must(db.get_track_by_uuid(track.uuid_id)).file_path)
    assert _tags(after) == {"title": "Only in the library"} | in_file | changed


@pytest.mark.parametrize("renamed", [False, True], ids=["genre", "artist renamed"])
def test_an_edit_of_many_tracks_keeps_the_totals_of_each(
    app_client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, renamed: bool
) -> None:
    rig = FileRig(app_client, tmp_path, monkeypatch)
    install_real_tag_writer(monkeypatch)
    tracks = [rig.add_file("Airbag"), rig.add_file("Lucky")]
    totals = [{"track": "1/12", "disc": "1/2"}, {"track": "1/9", "disc": "1/3"}]
    in_file = [
        {"title": track.metadata.title, "artist": "Radiohead", "album": "OK Computer"} | total
        for track, total in zip(tracks, totals, strict=True)
    ]
    for track, tags in zip(tracks, in_file, strict=True):
        write_master(track.file_path, "flac", **tags)
    if renamed:
        body, changed = rig.rename(tracks, "On a Friday"), {"artist": "On a Friday"}
    else:
        body, changed = rig.body(tracks, genre="Rock"), {"genre": "Rock"}

    response = rig.post(body | {"write_mode": "db_and_master"})

    assert written(response) == {track.uuid_id: True for track in tracks}
    assert [_tags(rig.path(track)) for track in tracks] == [tags | changed for tags in in_file]


def test_a_conversion_keeps_the_totals_and_a_long_text_and_writes_what_the_library_changed(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, orch, coordinator = conv._make_orchestrator(tmp_path)
    install_conversion_tools(monkeypatch, orch)
    install_real_tag_writer(monkeypatch)
    source = conv._root(tmp_path) / "song.flac"
    in_file = {"artist": "Art", "genre": LONG, "track": "5/12", "disc": "1/2"}
    write_master(source, "flac", title="Old title", **in_file)
    track = conv._add_track(
        db, source, title="New title", genre=LONG_AS_READ, track_number=5, disc_number=1
    )

    job_id = orch.enqueue(conv._lib(orch), track.uuid_id, "mp3", 192, track.revision)
    conv._run_submitted(coordinator)

    assert must(db.get_conversion_job(job_id))["status"] == "done"
    converted = Path(must(db.get_track_by_uuid(track.uuid_id)).file_path)
    assert _tags(converted) == {"title": "New title"} | in_file
