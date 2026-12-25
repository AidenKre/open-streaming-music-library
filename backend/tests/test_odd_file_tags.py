"""Tags no library can hold: a track or disc number outside the range counts as
unknown and a long text is cut, for an upload and for a file of an import folder. One
such file holds up neither the rest of its upload nor its import folder."""

import functools
import json
from pathlib import Path

import pytest

import app.services.metadata as metadata
from app.services import organizer
from app.services.ffmpeg_runner import CaptureResult
from app.services.import_outcome import ImportOutcome
from app.services.upload_validation import probe_upload
from tests.conftest import AppClient
from tests.owned_database import OwnedTestDatabase
from tests.sqlite_helpers import sql_rows
from tests.tool_stand_ins import CaptureRunner
from tests.upload_test_fixtures import UploadApi
from tests.upload_validation_fixtures import item_row, make_worker, new_uuid

HUGE = "99999999999999999999"


def _ffprobe(**tags: str) -> CaptureRunner:
    """ffprobe's answer for a FLAC file with these tags."""
    stream = {
        "codec_type": "audio",
        "codec_name": "flac",
        "sample_rate": "44100",
        "channels": 2,
        "duration": "12.5",
    }
    answer = {"streams": [stream], "format": {"format_name": "flac", "tags": tags}}
    return CaptureRunner({"ffprobe": CaptureResult(0, json.dumps(answer).encode(), "")})


def _probed_tags(tmp_path: Path, **tags: str) -> dict[str, object]:
    source = tmp_path / "source"
    source.write_bytes(b"audio")
    return probe_upload(source, run=_ffprobe(**tags))["tags"]


@pytest.mark.parametrize(("tag", "field"), [("track", "track_number"), ("disc", "disc_number")])
def test_a_number_outside_the_range_is_unknown_and_one_inside_is_kept(
    tmp_path: Path, tag: str, field: str
) -> None:
    expected = {
        "7/12": 7,
        "0": 0,
        "2147483647": 2147483647,
        "2147483648": None,
        "-1": None,
        HUGE: None,
        f"{HUGE}/12": None,
    }

    assert {text: _probed_tags(tmp_path, **{tag: text})[field] for text in expected} == expected


def test_every_text_is_cut_to_its_first_1000_characters(tmp_path: Path) -> None:
    kept = "a" * 999 + "b"
    long = kept + "c" * 999_000

    tags = _probed_tags(
        tmp_path,
        title=long,
        artist=kept,
        album=long,
        album_artist=long,
        genre=long,
        date="1997-05-21" + "d" * 5_000,
    )

    assert tags == {
        "title": kept,
        "artist": kept,
        "album": kept,
        "album_artist": kept,
        "genre": kept,
        "date": "1997-05-21" + "d" * 990,
        "year": 1997,
        "track_number": None,
        "disc_number": None,
    }


def test_a_file_with_odd_tags_is_checked_and_its_uploads_page_lists_every_file(
    client: AppClient,
) -> None:
    api = UploadApi(client)
    batch = new_uuid()
    for n in range(59):
        api.stage(batch_uuid=batch, content=b"%d" % n, state="review_ready")
    odd = api.stage(batch_uuid=batch, content=b"odd")
    run = _ffprobe(title="t" * 1_000_000, artist="Radiohead", track=HUGE, disc="1/2")

    worker = make_worker(api.db, api.root, probe=functools.partial(probe_upload, run=run))
    assert worker.process_one() == "review_ready"

    page = client.get(f"/tracks/uploads/{batch}/items", params={"limit": 100}).json()["items"]
    assert len(page) == 60
    [shown] = [i for i in page if i["item_uuid"] == odd["item_uuid"]]
    tags = shown["detected_metadata"]["tags"]
    assert (tags["track_number"], tags["disc_number"]) == (None, 1)
    assert tags["title"] == "t" * 1000
    assert len(item_row(api.db, odd)["detected_metadata"].encode()) < 20_000


def test_a_file_with_odd_tags_in_an_import_folder_becomes_one_track(
    db: OwnedTestDatabase, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    source = tmp_path / "import" / "song.flac"
    source.parent.mkdir()
    source.write_bytes(b"audio")
    run = _ffprobe(title="t" * 1001, artist="Radiohead", track=HUGE, disc="2")
    monkeypatch.setattr(metadata, "run_capture", run)
    importer = organizer.Organizer(
        organizer.OrganizerContext(
            music_library_dir=tmp_path / "music",
            should_organize_files=True,
            should_copy_files=False,
            add_to_database=db.add_track,
        )
    )

    assert importer.organize(source) is ImportOutcome.IMPORTED

    assert not source.exists()
    assert sql_rows(db, "SELECT title, track_number, disc_number FROM trackmetadata") == [
        ("t" * 1000, None, 2)
    ]
