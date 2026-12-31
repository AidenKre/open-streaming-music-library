"""What a file's tags and audio details are read as: text in one Unicode form, and no value for
a figure the tool gives as zero."""

import unicodedata
from pathlib import Path

from app.models.edit_fields import TAG_TEXT_MAX_CHARS
from app.models.track_meta_data import TrackMetaData
from app.services.metadata import build_track_metadata
from tests.rows import must, stored_artists
from tests.test_recovery_audio import _organizer
from tests.track_editor_fixtures import _add_track, _db


def _read(tags: dict[str, str], **stream: object) -> TrackMetaData:
    audio = {"codec_type": "audio", "codec_name": "flac", **stream}
    return must(build_track_metadata({"streams": [audio], "format": {"tags": tags}}))


def test_a_leftover_is_stored_as_it_was_read(tmp_path: Path) -> None:
    db = _db(tmp_path)
    root = tmp_path / "owner"
    leftover = root / "Old" / "song.flac"
    leftover.parent.mkdir(parents=True)
    leftover.write_bytes(b"leftover")
    _add_track(db, root / "there.m4a", "There", "Beyonc\u00e9")
    org, _added = _organizer(db, root)
    read = _read({"artist": "Beyonce\u0301"}, bit_rate="0", sample_rate="0", channels=0)

    new_uuid = org.register_in_place(leftover, read, identity=None)

    assert [artist.name for artist in stored_artists(db)] == ["Beyonc\u00e9"]
    stored = must(db.get_track_by_uuid(new_uuid)).metadata
    assert (stored.bitrate_kbps, stored.sample_rate_hz, stored.channels) == (None, None, None)


def test_every_text_tag_is_read_composed() -> None:
    names = ("title", "artist", "album", "album_artist", "genre", "date")

    read = _read({name: unicodedata.normalize("NFD", f"2001 \u00e9 {name}") for name in names})

    assert [getattr(read, name) for name in names] == [f"2001 \u00e9 {name}" for name in names]


def test_a_long_tag_is_composed_before_it_is_cut() -> None:
    start = "a" * (TAG_TEXT_MAX_CHARS - 1)

    read = _read({"title": start + "e\u0301tail"})

    assert read.title == start + "\u00e9"


def test_a_figure_of_zero_or_less_is_no_value() -> None:
    zero = _read({}, duration="0.000000", bit_rate="0", sample_rate="0", channels=0)
    negative = _read({}, duration="-1.0", bit_rate="-1", sample_rate="-1", channels=-1)

    for read in (zero, negative):
        assert (read.duration, read.bitrate_kbps, read.sample_rate_hz, read.channels) == (
            None,
            None,
            None,
            None,
        )
