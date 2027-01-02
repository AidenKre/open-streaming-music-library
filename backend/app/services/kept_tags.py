"""Puts back into a tagged copy the tags of the original that ffmpeg left out.

ffmpeg drops each tag it has no name for and says nothing. The tags of an M4A file are
atoms in the ``ilst`` of its index (``moov``); those of an MP3 file are the frames of the
ID3v2 tag it begins with, which ffmpeg writes in version 2.4."""

import os
import re
import struct
from collections.abc import Collection, Iterable, Iterator, Mapping
from dataclasses import dataclass
from pathlib import Path
from typing import BinaryIO

from app.services.file_ops import COPY_BLOCK_BYTES


class UnreadableTags(Exception):
    """A block of tags is cut off, broken or of a form that is not read here."""


def put_back_tags(source: Path, dest: Path, edited: Collection[str]) -> None:
    """Add to ``dest``, ffmpeg's copy of ``source``, each tag of ``source`` that it
    lacks, byte for byte, but none of a field in ``edited`` (``EditFieldSpec.file_tag``).
    A ``dest`` that is neither M4A nor MP3 stays as it is. Raises ``UnreadableTags`` or
    ``OSError``; ``dest`` may then be half written."""
    with source.open("rb") as old, dest.open("r+b") as new:
        head = new.read(8)
        try:
            if head[4:] == b"ftyp":
                _put_back_atoms(old, new, edited)
            elif head.startswith(b"ID3"):
                _put_back_frames(old, new, edited)
        except struct.error as e:
            raise UnreadableTags("a number is cut off or too large for its place") from e


@dataclass(frozen=True)
class _Tag:
    kind: bytes
    """Its atom or frame; a genre by number and a date of an old version count as the
    one ffmpeg writes for them."""

    read_as: str
    """The name ffmpeg reads it by where ``kind`` does not say it: that of a free-form
    tag, or of a field ffmpeg writes under another kind. Empty for any other."""

    raw: bytes


def _left_out(
    old: Iterable[_Tag], new: Iterable[_Tag], edited: Collection[str], kinds: Mapping[str, bytes]
) -> bytes:
    """The tags of ``old`` that ``new`` lacks. ffmpeg takes a free-form tag with the name
    of a field for that field, so an edit of the field is an edit of that tag too."""
    present = {(tag.kind, tag.read_as) for tag in new}
    edited_kinds = {kinds[field] for field in edited}
    return b"".join(
        tag.raw
        for tag in old
        if (tag.kind, tag.read_as) not in present
        and tag.kind not in edited_kinds
        and tag.read_as.lower() not in edited
    )


def _replace_block(file: BinaryIO, start: int, end: int, block: bytes) -> None:
    """Put ``block`` in the place of the shorter one from ``start`` to ``end``."""
    longer = len(block) - (end - start)
    upto = file.seek(0, os.SEEK_END)
    while upto > end:  # From the end, so nothing is written over before it was moved.
        at = max(end, upto - COPY_BLOCK_BYTES)
        file.seek(at)
        moving = file.read(upto - at)
        file.seek(at + longer)
        file.write(moving)
        upto = at
    file.seek(start)
    file.write(block)


# --- M4A ---

_ATOM_KINDS = {
    "title": b"\xa9nam",
    "artist": b"\xa9ART",
    "album": b"\xa9alb",
    "album_artist": b"aART",
    "date": b"\xa9day",
    "genre": b"\xa9gen",
    "track": b"trkn",
    "disc": b"disk",
}
_TAGS_PATH = (b"udta", b"meta", b"ilst")
_PLACES_PATH = (b"trak", b"mdia", b"minf", b"stbl")


@dataclass(frozen=True)
class _Atom:
    kind: bytes
    start: int
    body: int
    end: int


def _put_back_atoms(old: BinaryIO, new: BinaryIO, edited: Collection[str]) -> None:
    start, end = _index_span(new)
    index = _read_span(new, start, end)
    old_tags = _atom_tags(_read_span(old, *_index_span(old)))
    extra = _left_out(old_tags, _atom_tags(index), edited, _ATOM_KINDS)
    if extra:
        _replace_block(new, start, end, _index_with(index, start, extra))


def _read_span(file: BinaryIO, start: int, end: int) -> bytes:
    file.seek(start)
    return file.read(end - start)


def _index_span(file: BinaryIO) -> tuple[int, int]:
    """Where the index of an M4A file starts and ends."""
    file_end = file.seek(0, os.SEEK_END)
    start = 0
    while start < file_end:
        file.seek(start)
        head = file.read(16)
        size, kind = struct.unpack_from(">I4s", head)
        if size == 1:
            [size] = struct.unpack_from(">Q", head, 8)
        elif size == 0:
            size = file_end - start
        if size < 8 or start + size > file_end:
            raise UnreadableTags("an atom is broken")
        if kind == b"moov":
            return start, start + size
        start += size
    raise UnreadableTags("the file has no index")


def _atoms(index: bytes, start: int, end: int) -> Iterator[_Atom]:
    while start < end:
        size = int.from_bytes(index[start : min(start + 4, end)], "big")
        if size == 0 and not any(index[start:end]):
            return  # Zeros may fill up a block.
        if size < 8 or start + size > end:
            raise UnreadableTags("an atom in the index is broken")
        kind = index[start + 4 : start + 8]
        # Before the parts of this one stand its version and its flags.
        body = start + (12 if kind == b"meta" else 8)
        yield _Atom(kind, start, body, start + size)
        start += size


def _paths(index: bytes, kinds: tuple[bytes, ...], parent: _Atom) -> Iterator[tuple[_Atom, ...]]:
    """Each way down from ``parent`` through atoms of these ``kinds``."""
    for atom in _atoms(index, parent.body, parent.end):
        if atom.kind != kinds[0]:
            continue
        if len(kinds) == 1:
            yield (atom,)
        else:
            for path in _paths(index, kinds[1:], atom):
                yield (atom, *path)


def _whole(index: bytes) -> _Atom:
    return _Atom(b"moov", 0, 8, len(index))


def _atom_tags(index: bytes) -> list[_Tag]:
    tags = []
    for *_, block in _paths(index, _TAGS_PATH, _whole(index)):
        for atom in _atoms(index, block.body, block.end):
            # A genre by its number is written as text.
            kind = b"\xa9gen" if atom.kind == b"gnre" else atom.kind
            name = _free_form_name(index, atom) if kind == b"----" else ""
            tags.append(_Tag(kind, name, index[atom.start : atom.end]))
    return tags


def _free_form_name(index: bytes, tag: _Atom) -> str:
    parts = {part.kind: part for part in _atoms(index, tag.body, tag.end)}
    name = parts.get(b"name")
    return "" if name is None else index[name.body + 4 : name.end].decode(errors="replace")


def _index_with(index: bytes, start: int, extra: bytes) -> bytes:
    """``index``, which starts at ``start`` in its file, with the tags ``extra``. The
    places of the sound that comes after it move along."""
    whole = _whole(index)
    path = next(_paths(index, _TAGS_PATH, whole), None)
    if path is None:
        raise UnreadableTags("the copy has no block of tags")
    new = bytearray(index)
    for atom in (whole, *path):
        struct.pack_into(">I", new, atom.start, atom.end - atom.start + len(extra))
    for kind, number in ((b"stco", "I"), (b"co64", "Q")):
        for *_, table in _paths(index, (*_PLACES_PATH, kind), whole):
            body = index[table.body : table.end]
            [count] = struct.unpack_from(">I", body, 4)
            places = struct.unpack_from(f">{count}{number}", body, 8)
            moved = [place + len(extra) if place > start else place for place in places]
            struct.pack_into(f">{count}{number}", new, table.body + 8, *moved)
    new[path[-1].end : path[-1].end] = extra
    return bytes(new)


# --- MP3 ---

_FRAME_KINDS = {
    "title": b"TIT2",
    "artist": b"TPE1",
    "album": b"TALB",
    "album_artist": b"TPE2",
    "date": b"TDRC",
    "genre": b"TCON",
    "track": b"TRCK",
    "disc": b"TPOS",
}
# The year, the day and the time of version 2.3 are written as one date.
_DATE_PARTS = frozenset({b"TYER", b"TDAT", b"TIME"})
# A release time: ffmpeg reads it as the date and writes the date as TDRC.
_ALSO_READ_AS = {b"TDRL": "date"}
# The frames of version 2.2 by their names of today. Left out: CRM and LNK, whose
# bodies are others today.
_NAMES_SINCE_2_2 = dict(
    pair.split(b"=")
    for pair in (
        b"BUF=RBUF CNT=PCNT COM=COMM CRA=AENC EQU=EQUA ETC=ETCO GEO=GEOB IPL=IPLS MCI=MCDI "
        b"MLL=MLLT PIC=APIC POP=POPM REV=RVRB RVA=RVAD SLT=SYLT STC=SYTC TAL=TALB TBP=TBPM "
        b"TCM=TCOM TCO=TCON TCR=TCOP TDA=TDAT TDY=TDLY TEN=TENC TFT=TFLT TIM=TIME TKE=TKEY "
        b"TLA=TLAN TLE=TLEN TMT=TMED TOA=TOPE TOF=TOFN TOL=TOLY TOR=TORY TOT=TOAL TP1=TPE1 "
        b"TP2=TPE2 TP3=TPE3 TP4=TPE4 TPA=TPOS TPB=TPUB TRC=TSRC TRD=TRDA TRK=TRCK TSI=TSIZ "
        b"TSS=TSSE TT1=TIT1 TT2=TIT2 TT3=TIT3 TXT=TEXT TXX=TXXX TYE=TYER UFI=UFID ULT=USLT "
        b"WAF=WOAF WAR=WOAR WAS=WOAS WCM=WCOM WCP=WCOP WPB=WPUB WXX=WXXX "
        # Written by iTunes.
        b"GP1=GRP1 MVI=MVIN MVN=MVNM PCS=PCST TCP=TCMP TCT=TCAT TDR=TDRL TDS=TDES TID=TGID "
        b"TKW=TKWD TS2=TSO2 TSA=TSOA TSC=TSOC TSP=TSOP TST=TSOT WFD=WFED"
    ).split()
)
_TEXT_ENCODINGS = {b"\1": "utf-16", b"\2": "utf-16-be", b"\3": "utf-8"}
_ID3_HEADER_BYTES = 10
# Flags of the ID3v2 header.
_UNSYNCHRONISED = 0x80
_EXTENDED = 0x40  # "Compressed" in version 2.2.
# Flags of a frame of version 2.4.
_FRAME_UNSYNCHRONISED = 0x02
_FRAME_HAS_LENGTH = 0x01


def _put_back_frames(old: BinaryIO, new: BinaryIO, edited: Collection[str]) -> None:
    block = _id3_block(new)
    if block[3] != 4 or block[5] != 0:
        raise UnreadableTags("the copy's tag is not as ffmpeg writes it")
    extra = _left_out(_frame_tags(_id3_block(old)), _frame_tags(block), edited, _FRAME_KINDS)
    if extra:
        frames = extra + block[_ID3_HEADER_BYTES:]
        _replace_block(new, 0, len(block), block[:6] + _seven_bit_size(len(frames)) + frames)


def _id3_block(file: BinaryIO) -> bytes:
    """The ID3v2 tag at the start of the file with its header; empty when it has none."""
    file.seek(0)
    header = file.read(_ID3_HEADER_BYTES)
    if not header.startswith(b"ID3"):
        return b""
    size = _size(header[6:], 7)
    body = file.read(size)
    if len(header) < _ID3_HEADER_BYTES or len(body) < size:
        raise UnreadableTags("the ID3 tag is cut off")
    return header + body


def _size(number: bytes, bits: int) -> int:
    """The size in ``number``, of which each byte holds ``bits`` bits."""
    size = 0
    for byte in number:
        if byte >> bits:
            raise UnreadableTags("a size in the ID3 tag is none")
        size = size << bits | byte
    return size


def _seven_bit_size(size: int) -> bytes:
    if size >> 28:
        raise UnreadableTags("the ID3 tag would be too large")
    return bytes(size >> shift & 0x7F for shift in (21, 14, 7, 0))


def _frame_tags(block: bytes) -> list[_Tag]:
    if not block:
        return []
    version, flags, body = block[3], block[5], block[_ID3_HEADER_BYTES:]
    if version not in (2, 3, 4) or (version == 2 and flags & _EXTENDED):
        raise UnreadableTags("the ID3 tag is of a form that is not known")
    if version < 4:
        if flags & _UNSYNCHRONISED:
            body = body.replace(b"\xff\0", b"\xff")
        if flags & _EXTENDED:
            body = body[4 + _size(body[:4], 8) :]
        return list(_frames(body, version, 8))
    if flags & _EXTENDED:
        body = body[_size(body[:4], 7) :]
    every_frame = _FRAME_UNSYNCHRONISED if flags & _UNSYNCHRONISED else 0
    try:
        return list(_frames(body, version, 7, every_frame))
    except UnreadableTags:  # Old versions of iTunes wrote the sizes of version 2.3.
        return list(_frames(body, version, 8, every_frame))


def _frames(body: bytes, version: int, size_bits: int, every_frame: int = 0) -> Iterator[_Tag]:
    """The frames in ``body`` as frames of version 2.4, each with the flag ``every_frame``."""
    name_bytes, header_bytes = (3, 6) if version == 2 else (4, 10)
    at, end = 0, len(body.rstrip(b"\0"))
    while at < end:
        header = body[at : at + header_bytes]
        size = _size(header[name_bytes : 2 * name_bytes], size_bits)
        content = body[at + header_bytes : at + header_bytes + size]
        # Old versions of iTunes wrote the names of 2.2, filled up, into tags of 2.3.
        name = header[:name_bytes].rstrip(b"\0 ")
        name = _NAMES_SINCE_2_2.get(name, name)
        known = re.fullmatch(rb"[A-Z][A-Z0-9]{3}", name)
        if len(header) < header_bytes or len(content) < size or not known:
            raise UnreadableTags("a frame of the ID3 tag is broken")
        status, form = header[8:] or b"\0\0"
        if version < 4:
            if form:
                raise UnreadableTags("a compressed or encrypted frame of ID3v2.3")
            status >>= 1  # The same flags, one bit further.
        if version == 2 and name == b"APIC":
            content = _picture_of_today(content)
        form |= every_frame
        raw = name + _seven_bit_size(len(content)) + bytes([status, form]) + content
        read_as = _description(content, form) if name == b"TXXX" else _ALSO_READ_AS.get(name, "")
        yield _Tag(b"TDRC" if name in _DATE_PARTS else name, read_as, raw)
        at += header_bytes + size


def _picture_of_today(content: bytes) -> bytes:
    """A picture of version 2.2 with its type as "image/png", not as "PNG"."""
    return content[:1] + b"image/" + content[1:4].lower() + b"\0" + content[4:]


def _description(content: bytes, form: int) -> str:
    """What the free-form text frame of version 2.4 with this ``content`` is called."""
    if form & _FRAME_HAS_LENGTH:
        content = content[4:]
    if form & _FRAME_UNSYNCHRONISED:
        content = content.replace(b"\xff\0", b"\xff")
    encoding = _TEXT_ENCODINGS.get(content[:1], "latin-1")
    return content[1:].decode(encoding, errors="replace").partition("\0")[0]
