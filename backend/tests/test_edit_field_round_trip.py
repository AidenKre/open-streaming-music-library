"""Every editable field, sent through an edit, a batch and an upload: each time it ends
in the track's row and in the file's own tag. The table below is written by hand, so a
field added to ``EDIT_FIELD_SPECS`` fails here until each of the three carries it."""

import json
from pathlib import Path

import pytest

from app.models.edit_fields import EDIT_FIELD_SPECS
from app.models.track import Track
from app.services.ffmpeg_runner import CaptureResult
from app.services.upload_validation import probe_upload
from tests.batch_edit_rig import FileRig, written
from tests.conftest import AppClient
from tests.owned_database import OwnedTestDatabase
from tests.tool_stand_ins import CaptureRunner
from tests.upload_commit_fixtures import FakeTagWriter, accept, make_commit_worker, ready_item
from tests.upload_publish_fixtures import make_publisher, meta_row
from tests.upload_validation_fixtures import FakeProbe

# The field's value, and the file's tag and text for it. The year has no tag of its own.
FIELDS: dict[str, tuple[str | int, str, str]] = {
    "title": ("Let Down", "title", "Let Down"),
    "artist": ("On a Friday", "artist", "On a Friday"),
    "album": ("Drill", "album", "Drill"),
    "album_artist": ("Various", "album_artist", "Various"),
    "year": (1992, "date", "1992-05-05"),
    "date": ("1992-05-05", "date", "1992-05-05"),
    "genre": ("Demo", "genre", "Demo"),
    "track_number": (7, "track", "7"),
    "disc_number": (2, "disc", "2"),
}
VALUES = {key: value for key, (value, _tag, _text) in FIELDS.items()}
TAGS = {tag: text for _value, tag, text in FIELDS.values()}


def _table_is_whole() -> None:
    assert {spec.key: spec.file_tag for spec in EDIT_FIELD_SPECS} == {
        key: tag for key, (_value, tag, _text) in FIELDS.items()
    }


@pytest.fixture
def rig(app_client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> FileRig:
    return FileRig(app_client, tmp_path, monkeypatch)


def _row(rig: FileRig, track: Track) -> dict[str, object]:
    return {key: getattr(rig.track(track.uuid_id).metadata, key) for key in FIELDS}


def _file_tags(rig: FileRig, track: Track) -> dict[str, str | None]:
    return json.loads(rig.path(track).read_bytes().split(b"|", 1)[1])


def test_an_edit_carries_every_field_to_the_row_and_the_file(rig: FileRig) -> None:
    _table_is_whole()
    track = rig.add_file("Airbag")

    response = rig.client.patch(
        f"/tracks/{track.uuid_id}",
        json={"base_revision": track.revision, "write_mode": "db_and_master", **VALUES},
    )

    assert response.status_code == 200, response.text
    assert (_row(rig, track), _file_tags(rig, track)) == (VALUES, TAGS)


def test_a_batch_carries_every_field_to_the_row_and_the_file(rig: FileRig) -> None:
    _table_is_whole()
    track = rig.add_file("Airbag")

    response = rig.write([track], **VALUES)

    assert written(response) == {track.uuid_id: True}
    assert (_row(rig, track), _file_tags(rig, track)) == (VALUES, TAGS)


def _ffprobe_answer(tags: dict[str, str]) -> CaptureResult:
    stream = {"codec_type": "audio", "codec_name": "flac", "sample_rate": "44100", "channels": 2}
    answer = {"streams": [stream], "format": {"format_name": "flac", "tags": tags}}
    return CaptureResult(0, json.dumps(answer).encode(), "")


def _imported(
    db: OwnedTestDatabase,
    library: Path,
    probed: dict,
    edits: dict | None = None,
    tag_writer: FakeTagWriter | None = None,
) -> dict[str, object]:
    """The fields of the track an upload becomes whose file reads as ``probed``."""
    staged = ready_item(db, library / ".uploads", meta=probed)
    commit = accept(db, staged, edits=edits, write_tags=edits is not None)
    worker = make_commit_worker(
        db,
        library,
        probe=FakeProbe(probed),
        tag_writer=tag_writer,
        after_prepared=make_publisher(db, library),
    )
    assert worker.process_one() == "imported"
    row = meta_row(db, commit["track"])
    return {key: row[key] for key in FIELDS}


def test_an_upload_carries_every_field_from_the_file_to_the_row(
    db: OwnedTestDatabase,
    music: Path,
    tmp_path: Path,
) -> None:
    _table_is_whole()
    source = tmp_path / "song.flac"
    source.write_bytes(b"audio")

    probed = probe_upload(source, run=CaptureRunner({"ffprobe": _ffprobe_answer(TAGS)}))

    assert _imported(db, music, probed) == VALUES


def test_an_upload_carries_every_field_of_its_review_to_the_row_and_the_file(
    db: OwnedTestDatabase,
    music: Path,
    tmp_path: Path,
) -> None:
    _table_is_whole()
    source = tmp_path / "song.flac"
    source.write_bytes(b"audio")
    untagged = probe_upload(source, run=CaptureRunner({"ffprobe": _ffprobe_answer({})}))
    writer = FakeTagWriter()

    assert _imported(db, music, untagged, edits=VALUES, tag_writer=writer) == VALUES
    assert [call["tags"] for call in writer.calls] == [TAGS]
