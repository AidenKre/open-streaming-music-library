"""Whether a RAR file has all its bytes: a walk of its blocks to the end-of-archive block.

Layouts: https://www.rarlab.com/technote.htm (RAR5) and libarchive's
archive_read_support_format_rar.c (RAR 1.5-4.x).
"""

import os
import struct
from collections.abc import Callable
from typing import BinaryIO

_Stop = Callable[[], bool] | None

_STOP_CHECK_EVERY = 1024  # blocks between two asks of should_stop

_RAR5_SIGNATURE = b"Rar!\x1a\x07\x01\x00"
# A RAR5 block is a CRC32, the header's size, then the header. Sizes are vints.
_RAR5_CRC_BYTES = 4
_VINT_MAX_BYTES = 10  # enough for a 64-bit value
_RAR5_MAX_HEADER = 2 * 1024 * 1024  # the format caps a header at 2 MB
_RAR5_END_OF_ARCHIVE = 5  # header type
_RAR5_HAS_EXTRA_AREA = 0x0001  # header flags
_RAR5_HAS_DATA_AREA = 0x0002

_RAR4_SIGNATURE = b"Rar!\x1a\x07\x00"
_RAR4_BASE = struct.Struct("<HBHH")  # CRC16, type, flags, header size
_RAR4_U32 = struct.Struct("<I")  # a data size: its low or high 32 bits
_RAR4_FILE_BLOCK = 0x74  # block type
_RAR4_END_OF_ARCHIVE = 0x7B  # block type
_RAR4_HAS_DATA_SIZE = 0x8000  # block flag: the data's size follows the base header
_RAR4_LARGE_FILE = 0x0100  # file flag: the sizes' high bits follow the fixed header
_RAR4_FILE_HEADER_BYTES = 32  # base header and a file block's fixed fields


def rar_is_complete(
    f: BinaryIO, *, should_stop: _Stop = None, max_headers: int | None = None
) -> bool:
    """False when the file ends before the archive does (or ``should_stop()``);
    True for anything else, including what the extractor will refuse."""
    size = os.fstat(f.fileno()).st_size
    sig = f.read(len(_RAR5_SIGNATURE))
    if sig == _RAR5_SIGNATURE:
        return _rar5_is_complete(f, size, should_stop, max_headers)
    if sig.startswith(_RAR4_SIGNATURE):
        return _rar4_is_complete(f, size, should_stop, max_headers)
    return True


def _vint(buf: bytes, pos: int) -> tuple[int, int] | None:
    """(value, next position) of a RAR5 variable-length integer, or None.

    Each byte holds 7 bits of the value, lowest first; its high bit says another
    byte follows.
    """
    value = 0
    for i in range(_VINT_MAX_BYTES):
        if pos + i >= len(buf):
            return None
        byte = buf[pos + i]
        value |= (byte & 0x7F) << (7 * i)
        if not byte & 0x80:
            return value, pos + i + 1
    return None


def _rar5_is_complete(f: BinaryIO, size: int, should_stop: _Stop, max_headers: int | None) -> bool:
    pos = len(_RAR5_SIGNATURE)
    headers = 0
    while pos < size:
        headers += 1
        if max_headers is not None and headers > max_headers:
            return True
        if should_stop is not None and headers % _STOP_CHECK_EVERY == 0 and should_stop():
            return False
        f.seek(pos)
        wanted = _RAR5_CRC_BYTES + _VINT_MAX_BYTES
        head = f.read(wanted)
        if len(head) <= _RAR5_CRC_BYTES:
            return False
        parsed = _vint(head, _RAR5_CRC_BYTES)
        if parsed is None:
            return len(head) == wanted  # a short read ran out at EOF: still being copied
        hsize, body_at = parsed
        if hsize > _RAR5_MAX_HEADER:
            return True  # not a valid header: the extractor fails it
        f.seek(pos + body_at)
        body = f.read(hsize)
        if len(body) < hsize:
            return False
        fields = []
        p = 0
        for _ in range(2):
            parsed = _vint(body, p)
            if parsed is None:
                return True
            fields.append(parsed[0])
            p = parsed[1]
        kind, flags = fields
        if kind == _RAR5_END_OF_ARCHIVE:
            return True
        if flags & _RAR5_HAS_EXTRA_AREA:
            parsed = _vint(body, p)
            if parsed is None:
                return True
            p = parsed[1]
        data = 0
        if flags & _RAR5_HAS_DATA_AREA:
            parsed = _vint(body, p)
            if parsed is None:
                return True
            data = parsed[0]
        pos += body_at + hsize + data
    return False


def _rar4_is_complete(f: BinaryIO, size: int, should_stop: _Stop, max_headers: int | None) -> bool:
    pos = len(_RAR4_SIGNATURE)
    headers = 0
    with_data_size = _RAR4_BASE.size + _RAR4_U32.size
    while pos < size:
        headers += 1
        if max_headers is not None and headers > max_headers:
            return True
        if should_stop is not None and headers % _STOP_CHECK_EVERY == 0 and should_stop():
            return False
        f.seek(pos)
        head = f.read(with_data_size)
        if len(head) < _RAR4_BASE.size:
            return False
        _crc, kind, flags, hsize = _RAR4_BASE.unpack_from(head)
        if hsize < _RAR4_BASE.size:
            return True
        if kind == _RAR4_END_OF_ARCHIVE:
            return True
        data = 0
        if flags & _RAR4_HAS_DATA_SIZE:
            if hsize < with_data_size:
                return True
            if len(head) < with_data_size:
                return False
            data = _RAR4_U32.unpack_from(head, _RAR4_BASE.size)[0]
            if kind == _RAR4_FILE_BLOCK and flags & _RAR4_LARGE_FILE:
                if hsize < _RAR4_FILE_HEADER_BYTES + _RAR4_U32.size:
                    return True
                f.seek(pos + _RAR4_FILE_HEADER_BYTES)
                high = f.read(_RAR4_U32.size)
                if len(high) < _RAR4_U32.size:
                    return False
                data += _RAR4_U32.unpack(high)[0] << 32
        pos += hsize + data
    return False
