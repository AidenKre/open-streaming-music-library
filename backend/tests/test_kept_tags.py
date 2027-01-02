"""A tag write keeps the tags ffmpeg does not copy, in M4A and MP3 files. The files here
are made by hand: ``m4a`` and ``id3`` build them, ``frame`` and ``atom`` their parts."""

import errno
import struct
from collections.abc import Callable
from pathlib import Path

import pytest

from app.core.disk_full import is_disk_full
from app.models.edit_fields import EDIT_FIELD_SPECS
from app.services import audio_identity, kept_tags, metadata
from app.services.kept_tags import put_back_tags
from app.services.metadata import TagWriteError, write_metadata_tags

SOUNDS = (b"first sound", b"second sound", b"third sound")
MP3_SOUND = b"\xff\xfb\x90\x44 mp3 sound"


def atom(kind: bytes, *parts: bytes) -> bytes:
    body = b"".join(parts)
    return struct.pack(">I4s", 8 + len(body), kind) + body


def text_atom(kind: bytes, text: bytes) -> bytes:
    return atom(kind, atom(b"data", b"\0\0\0\1\0\0\0\0", text))


def free_form(name: bytes, text: bytes) -> bytes:
    mean = atom(b"mean", b"\0\0\0\0com.apple.iTunes")
    return atom(b"----", mean, atom(b"name", b"\0\0\0\0", name), atom(b"data", b"\0" * 8, text))


def m4a(
    *tags: bytes,
    table: bytes = b"stco",
    index_first: bool = True,
    sounds: tuple[bytes, bytes, bytes] = SOUNDS,
) -> bytes:
    """Two tracks: the first has the first and the third of ``sounds``, the second the other."""
    layout = {b"stco": ">I", b"co64": ">Q"}[table]

    def track(*places: int) -> bytes:
        packed = b"".join(struct.pack(layout, place) for place in places)
        places_atom = atom(table, struct.pack(">II", 0, len(places)), packed)
        stbl = atom(b"stbl", atom(b"stts", b"\0" * 8), places_atom)
        return atom(b"trak", atom(b"tkhd", b"\0" * 9), atom(b"mdia", atom(b"minf", stbl)))

    def index(first: int) -> bytes:
        second = first + len(sounds[0])
        meta = atom(b"meta", b"\0\0\0\0", atom(b"hdlr", b"mdir"), atom(b"ilst", *tags))
        tracks = track(first, second + len(sounds[1])) + track(second)
        # Four zeros may end the block of user data.
        return atom(b"moov", atom(b"mvhd", b"\0" * 5), tracks, atom(b"udta", meta, b"\0" * 4))

    head, sound = atom(b"ftyp", b"M4A \0\0\2\0"), atom(b"mdat", *sounds)
    if index_first:
        return head + index(len(head) + len(index(0)) + 8) + sound
    return head + sound + index(len(head) + 8)


def synchsafe(size: int) -> bytes:
    return bytes((size >> shift) & 0x7F for shift in (21, 14, 7, 0))


def frame(name: bytes, body: bytes, version: int = 4, flags: bytes = b"\0\0") -> bytes:
    if version == 2:
        return name + struct.pack(">I", len(body))[1:] + body
    size = synchsafe(len(body)) if version == 4 else struct.pack(">I", len(body))
    return name + size + flags + body


def id3(*frames: bytes, version: int = 4, flags: int = 0) -> bytes:
    body = b"".join(frames) + b"\0" * 10
    return b"ID3" + bytes([version, 0, flags]) + synchsafe(len(body)) + body + MP3_SOUND


def utf_16(name: str, text: str) -> bytes:
    """The body of a free-form text frame."""
    return b"\1" + f"\ufeff{name}\0\ufeff{text}".encode("utf-16-le")


def put_back(tmp_path: Path, old: bytes, copy: bytes, *edited: str) -> bytes:
    """What ``copy`` holds once it has the tags of ``old``."""
    source, dest = tmp_path / "old", tmp_path / "copy"
    source.write_bytes(old)
    dest.write_bytes(copy)
    put_back_tags(source, dest, edited)
    assert source.read_bytes() == old
    return dest.read_bytes()


NEW_TITLE = text_atom(b"\xa9nam", b"New")
ENCODER = text_atom(b"\xa9too", b"Lavf")
RATING = atom(b"rtng", atom(b"data", b"\0\0\0\x15\0\0\0\0\4"))
LEFT_OUT_ATOMS = (
    free_form(b"MusicBrainz Track Id", b"0f3a"),
    atom(b"tmpo", atom(b"data", b"\0\0\0\x15\0\0\0\0\0\x78")),
    free_form(b"My own tag", b"mine"),
    text_atom(b"soar", b"Singer, The"),
    RATING,
)


def test_an_m4a_copy_gets_every_tag_that_was_left_out_as_it_was(tmp_path: Path) -> None:
    artist = text_atom(b"\xa9ART", b"Singer")
    first, second, *others = LEFT_OUT_ATOMS
    old = m4a(first, text_atom(b"\xa9nam", b"Old"), second, artist, *others)
    copy = m4a(NEW_TITLE, artist, ENCODER)

    after = put_back(tmp_path, old, copy, "title")

    assert after == m4a(NEW_TITLE, artist, ENCODER, *LEFT_OUT_ATOMS)
    # The next edit starts from this file.
    assert put_back(tmp_path, after, copy, "title") == after


@pytest.mark.parametrize("index_first", [True, False], ids=["index first", "index last"])
@pytest.mark.parametrize(("table", "layout"), [(b"stco", ">I"), (b"co64", ">Q")])
def test_every_place_in_the_index_still_leads_to_its_sound(
    tmp_path: Path, table: bytes, layout: str, index_first: bool
) -> None:
    # Longer than what is moved at a time, and no two parts of it alike.
    long = b"".join(struct.pack(">I", n) for n in range(600_000))
    sounds = (long, b"second sound", b"third sound")
    copy = m4a(NEW_TITLE, table=table, index_first=index_first, sounds=sounds)

    after = put_back(tmp_path, m4a(RATING), copy, "title")

    places = []
    at = after.index(table)
    while at >= 0:
        for n in range(struct.unpack_from(">I", after, at + 8)[0]):
            places += struct.unpack_from(layout, after, at + 12 + n * struct.calcsize(layout))
        at = after.find(table, at + 1)
    in_order_of_the_tracks = (long, b"third sound", b"second sound")
    assert len(places) == 3
    for place, sound in zip(places, in_order_of_the_tracks, strict=True):
        assert after[place : place + len(sound)] == sound
    assert len(after) == len(copy) + len(RATING)


TITLE_FRAME = frame(b"TIT2", b"\3New\0")
STARS = b"me@x\0\xff\0\0\0\7"
RECORDING = b"o\0" + b"r" * 198
VOLUME = b"track\0\1\xfe\0\x10\0\0"
# 200 is 1 * 128 + 72: seven bits of each byte count in this version.
LEFT_OUT_FRAMES = (
    b"POPM\0\0\0\x0a\0\0" + STARS,
    b"UFID\0\0\1\x48\0\0" + RECORDING,
    b"RVA2\0\0\0\x0c\0\0" + VOLUME,
)


def _old_frames(version: int) -> bytes:
    return b"".join(
        frame(name, body, version)
        for name, body in (
            (b"POPM", STARS),
            (b"TIT2", b"\0Old"),
            (b"UFID", RECORDING),
            (b"RVA2", VOLUME),
        )
    )


@pytest.mark.parametrize(
    "old",
    [
        pytest.param(id3(_old_frames(3), version=3), id="2.3"),
        pytest.param(id3(_old_frames(4)), id="2.4"),
        pytest.param(id3(_old_frames(3)), id="2.4 with the sizes of 2.3"),
        pytest.param(
            id3(_old_frames(3).replace(b"\xff\0", b"\xff\0\0"), version=3, flags=0x80),
            id="2.3 unsynchronised",
        ),
        pytest.param(
            id3(b"\0\0\0\6" + b"\0" * 6, _old_frames(3), version=3, flags=0x40),
            id="2.3 with an extended header",
        ),
        pytest.param(
            id3(b"\0\0\0\6\1\0", _old_frames(4), flags=0x40), id="2.4 with an extended header"
        ),
    ],
)
def test_an_mp3_copy_gets_every_tag_that_was_left_out_as_it_was(tmp_path: Path, old: bytes) -> None:
    copy = id3(TITLE_FRAME)

    after = put_back(tmp_path, old, copy, "title")

    assert after == id3(*LEFT_OUT_FRAMES, TITLE_FRAME)
    assert put_back(tmp_path, after, copy, "title") == after


@pytest.mark.parametrize("version", [2, 3], ids=["2.2", "2.3 with the names of 2.2"])
def test_a_tag_with_the_short_names_of_old_files_comes_back_under_its_name_of_today(
    tmp_path: Path, version: int
) -> None:
    filler = b"" if version == 2 else b"\0"
    old = (
        (b"TT2", b"\0Old"),
        (b"PIC", b"\0PNG\3\0png"),
        (b"POP", b"me@x\0\xc4\7"),
        (b"UFI", b"o\0r"),
        (b"TBP", b"\x00120"),
    )
    frames = [frame(name + filler, body, version) for name, body in old]
    kept = (TITLE_FRAME, frame(b"APIC", b"\0image/png\0\3\0png"))

    after = put_back(tmp_path, id3(*frames, version=version), id3(*kept), "title")

    came_back = (
        frame(b"POPM", b"me@x\0\xc4\7"),
        frame(b"UFID", b"o\0r"),
        frame(b"TBPM", b"\x00120"),
    )
    assert after == id3(*came_back, *kept)


def test_a_picture_of_an_old_file_comes_back_with_its_type_of_today(tmp_path: Path) -> None:
    old = id3(frame(b"PIC", b"\0PNG\3\0png", 2), version=2)

    after = put_back(tmp_path, old, id3(TITLE_FRAME), "title")

    assert after == id3(frame(b"APIC", b"\0image/png\0\3\0png"), TITLE_FRAME)


def test_the_marks_of_a_tag_are_written_where_the_new_version_has_them(tmp_path: Path) -> None:
    # "Throw away when the file changes" is the first bit in 2.3 and the second in 2.4.
    marked = id3(frame(b"POPM", STARS, 3, b"\x80\0"), version=3)
    # A mark for the whole block: the copy's block has none, so each tag says it.
    unsynchronised = id3(frame(b"POPM", b"me@x\0\xff\0\0\0\0\7"), flags=0x80)

    assert put_back(tmp_path, marked, id3(TITLE_FRAME)) == id3(
        frame(b"POPM", STARS, flags=b"\x40\0"), TITLE_FRAME
    )
    assert put_back(tmp_path, unsynchronised, id3(TITLE_FRAME)) == id3(
        frame(b"POPM", b"me@x\0\xff\0\0\0\0\7", flags=b"\0\2"), TITLE_FRAME
    )


OLD_ATOMS = {
    "title": (text_atom(b"\xa9nam", b"Old"),),
    "artist": (text_atom(b"\xa9ART", b"Old"),),
    "album": (text_atom(b"\xa9alb", b"Old"),),
    "album_artist": (text_atom(b"aART", b"Old"), free_form(b"ALBUM_ARTIST", b"Old")),
    "date": (text_atom(b"\xa9day", b"1999"), free_form(b"Date", b"1999")),
    "genre": (
        text_atom(b"\xa9gen", b"Rock"),
        atom(b"gnre", atom(b"data", b"\0" * 8, b"\0\x12")),
        free_form(b"GENRE", b"Rock"),
    ),
    "track": (atom(b"trkn", atom(b"data", b"\0" * 8, b"\0\0\0\2\0\x0b\0\0")),),
    "disc": (atom(b"disk", atom(b"data", b"\0" * 8, b"\0\0\0\1\0\2")),),
}
OLD_FRAMES = {
    "title": (frame(b"TIT2", b"\0Old", 3),),
    "artist": (frame(b"TPE1", b"\0Old", 3),),
    "album": (frame(b"TALB", b"\0Old", 3),),
    "album_artist": (frame(b"TPE2", b"\0Old", 3), frame(b"TXXX", b"\0album_artist\0Old", 3)),
    "date": (
        frame(b"TYER", b"\x001999", 3),
        frame(b"TDAT", b"\x000305", 3),
        frame(b"TIME", b"\x001200", 3),
        frame(b"TDRC", b"\x001999", 3),
        frame(b"TDRL", b"\x001999", 3),
    ),
    "genre": (
        frame(b"TCON", b"\0Rock", 3),
        frame(b"TXXX", utf_16("Genre", "Rock"), 3),
    ),
    "track": (frame(b"TRCK", b"\x002/11", 3),),
    "disc": (frame(b"TPOS", b"\x001/2", 3),),
}


@pytest.mark.parametrize("field", sorted({spec.file_tag for spec in EDIT_FIELD_SPECS}))
def test_no_spelling_of_an_edited_field_comes_back(tmp_path: Path, field: str) -> None:
    old = m4a(*OLD_ATOMS[field], RATING)
    assert put_back(tmp_path, old, m4a(ENCODER), field) == m4a(ENCODER, RATING)

    encoder = frame(b"TSSE", b"\3Lavf\0")
    old = id3(*OLD_FRAMES[field], frame(b"POPM", STARS, 3), version=3)
    after = put_back(tmp_path, old, id3(encoder), field)
    assert after == id3(frame(b"POPM", STARS), encoder)


def test_the_name_of_a_free_form_tag_is_read_through_its_marks(tmp_path: Path) -> None:
    # The body has its length in front, and a zero after each byte 0xff.
    stored = synchsafe(35) + utf_16("Genre", "Rock").replace(b"\xff", b"\xff\0")
    old = id3(frame(b"TXXX", stored, flags=b"\0\3"), frame(b"POPM", STARS))

    after = put_back(tmp_path, old, id3(TITLE_FRAME), "title", "genre")

    assert after == id3(frame(b"POPM", STARS), TITLE_FRAME)


def test_a_tag_the_copy_holds_in_another_spelling_is_not_put_back(tmp_path: Path) -> None:
    genre = text_atom(b"\xa9gen", b"Rock")
    mine = free_form(b"Genre", b"Mine")
    old = m4a(atom(b"gnre", atom(b"data", b"\0" * 8, b"\0\x12")), mine)
    assert put_back(tmp_path, old, m4a(genre), "title") == m4a(genre, mine)

    kept = (frame(b"TDRC", b"\x031999\0"), frame(b"TXXX", b"\3Mood\0calm\0"))
    old = id3(
        frame(b"TYER", b"\x001999", 3),
        frame(b"TXXX", utf_16("Mood", "calm"), 3),
        frame(b"TXXX", b"\0MOOD\0wild", 3),
        version=3,
    )
    after = put_back(tmp_path, old, id3(*kept), "title")
    assert after == id3(frame(b"TXXX", b"\0MOOD\0wild"), *kept)


def test_only_an_m4a_and_an_mp3_copy_are_changed(tmp_path: Path) -> None:
    old = id3(*LEFT_OUT_FRAMES)
    for copy in (b"fLaC\0\0\0\x22 flac", b"RIFF\x24\0\0\0WAVEfmt ", MP3_SOUND):
        assert put_back(tmp_path, old, copy) == copy
    # A file without a tag has nothing to give.
    assert put_back(tmp_path, MP3_SOUND, id3(TITLE_FRAME)) == id3(TITLE_FRAME)
    assert put_back(tmp_path, old, id3(TITLE_FRAME)) == id3(*LEFT_OUT_FRAMES, TITLE_FRAME)


class _Write:
    """``write_metadata_tags`` with an ffmpeg whose copy is ``copy``. ``probed`` and
    ``compared`` are what the copy held when it was read back and when its sound was checked."""

    def __init__(self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
        self.source, self.dest = tmp_path / "old", tmp_path / "copy"
        self.copy = b""
        self.probed: list[bytes] = []
        self.compared: list[bytes] = []
        monkeypatch.setattr(metadata, "run_ffmpeg", lambda _, dest, **__: self._run(dest))
        monkeypatch.setattr(metadata, "ffprobe_for_metadata", self._probe)
        monkeypatch.setattr(audio_identity, "hash_audio", self._hash)

    def _run(self, dest: Path) -> None:
        dest.write_bytes(self.copy)

    def _probe(self, path: Path, *_: object) -> dict:
        if path == self.dest:
            self.probed.append(path.read_bytes())
        return {"format": {}}

    def _hash(self, path: Path, *_: object, **__: object) -> str:
        if path == self.dest:
            self.compared.append(path.read_bytes())
        return "the same sound"

    def __call__(self, old: bytes, copy: bytes, tags: dict[str, str | None]) -> bytes:
        self.source.write_bytes(old)
        self.copy = copy
        write_metadata_tags(self.source, self.dest, tags, check_audio=True)
        return self.dest.read_bytes()

    def refused(self, old: bytes, copy: bytes) -> TagWriteError:
        with pytest.raises(TagWriteError) as failure:
            self(old, copy, {"title": "New"})
        assert self.source.read_bytes() == old
        assert not self.dest.exists()
        return failure.value


@pytest.fixture
def write(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> _Write:
    return _Write(tmp_path, monkeypatch)


def test_a_write_puts_the_tags_back_before_the_copy_is_checked(write: _Write) -> None:
    old = m4a(*OLD_ATOMS["genre"], *OLD_ATOMS["track"], RATING)
    # ffmpeg writes no track number 0 into an M4A file.
    after = write(old, m4a(NEW_TITLE), {"title": "New", "genre": None, "track": "0"})

    assert after == m4a(NEW_TITLE, RATING)
    assert write.probed == write.compared == [after]


_LONG_ATOM = struct.pack(">I4s", 999, b"rtng") + b"\0" * 20


@pytest.mark.parametrize(
    "old",
    [
        pytest.param(m4a(RATING, index_first=False)[:-9], id="an index that is cut off"),
        pytest.param(atom(b"ftyp", b"M4A ") + atom(b"mdat", b"sound"), id="no index"),
        pytest.param(m4a(_LONG_ATOM), id="an M4A tag longer than the block"),
        pytest.param(m4a(b"\0\0\0\0" + RATING[4:]), id="an M4A tag without a length"),
        pytest.param(m4a(RATING, b"\1\1\1"), id="bytes after the last M4A tag"),
        pytest.param(m4a(atom(b"----", _LONG_ATOM)), id="a free-form tag with a broken part"),
    ],
)
def test_an_m4a_file_with_a_broken_tag_block_is_refused_and_stays(
    write: _Write, old: bytes
) -> None:
    failure = write.refused(old, m4a(NEW_TITLE))

    assert failure.is_final
    assert str(failure) == "the file's tags could not be kept"


_STARS_FRAME = frame(b"POPM", STARS)


@pytest.mark.parametrize(
    "old",
    [
        pytest.param(id3(_STARS_FRAME)[:25], id="a block that is cut off"),
        pytest.param(b"ID3\4\0", id="a header that is cut off"),
        pytest.param(b"ID3\4\0\0\0\0\0\x80" + b"\0" * 200, id="a size that is none"),
        pytest.param(id3(b"POPM\0\0\0\x7f\0\0" + STARS), id="a tag longer than the block"),
        pytest.param(id3(_STARS_FRAME, b"?!#\1" + b"\0" * 9), id="a name that is none"),
        pytest.param(b"ID3\4\0\0\0\0\0\x09POPM\0\0\0\0\1", id="a tag without its marks"),
        pytest.param(id3(_STARS_FRAME, version=5), id="a version that is not known"),
        pytest.param(id3(frame(b"XYZ", b"x", 2), version=2), id="a short name that is not known"),
        pytest.param(id3(frame(b"POP", STARS, 2), version=2, flags=0x40), id="2.2 compressed"),
        pytest.param(id3(frame(b"POPM", STARS, 3, b"\0\x80"), version=3), id="2.3 compressed"),
    ],
)
def test_an_mp3_file_with_a_broken_tag_block_is_refused_and_stays(
    write: _Write, old: bytes
) -> None:
    failure = write.refused(old, id3(TITLE_FRAME))

    assert failure.is_final
    assert str(failure) == "the file's tags could not be kept"


def _last_place_at_the_limit() -> bytes:
    copy = m4a(NEW_TITLE)
    at = copy.index(b"stco") + 12
    return copy[:at] + b"\xff\xff\xff\xff" + copy[at + 4 :]


def _more_places_than_the_table_holds() -> bytes:
    copy = m4a(NEW_TITLE)
    at = copy.index(b"stco") + 8
    return copy[:at] + b"\0\0\0\x09" + copy[at + 4 :]


def _no_block_of_tags() -> bytes:
    return m4a(NEW_TITLE).replace(b"ilst", b"free")


def _mp3_of_version_3() -> bytes:
    return id3(frame(b"TIT2", b"\0New", 3), version=3)


@pytest.mark.parametrize(
    ("old", "copy"),
    [
        pytest.param(m4a(RATING), _last_place_at_the_limit, id="a place past 32 bits"),
        pytest.param(m4a(RATING), _more_places_than_the_table_holds, id="a table cut short"),
        pytest.param(m4a(RATING), _no_block_of_tags, id="no block of tags"),
        pytest.param(id3(_STARS_FRAME), _mp3_of_version_3, id="an MP3 tag of version 2.3"),
    ],
)
def test_a_copy_that_cannot_take_the_tags_is_refused(
    write: _Write, old: bytes, copy: Callable[[], bytes]
) -> None:
    assert str(write.refused(old, copy())) == "the file's tags could not be kept"


def test_a_disk_that_is_full_while_the_tags_go_back_does_not_blame_the_file(
    write: _Write, monkeypatch: pytest.MonkeyPatch
) -> None:
    def full(*_: object) -> None:
        raise OSError(errno.ENOSPC, "No space left on device")

    monkeypatch.setattr(kept_tags, "put_back_tags", full)

    failure = write.refused(m4a(RATING), m4a(NEW_TITLE))

    assert is_disk_full(failure)
    assert not failure.is_final
