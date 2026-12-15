"""Stream counters enforce the actual expanded limits and compression ratio,
fail on CRC/corruption, and cancel safely; advertised sizes cannot bypass
actual counters. ``copy_member`` counts the bytes it actually reads, never a
declared size."""

import hashlib
import zipfile
import zlib
from collections.abc import Callable
from pathlib import Path
from typing import TypedDict, Unpack

import pytest

from app.services.upload_validation import ValidationFailed
from app.services.upload_zip import copy_member
from tests.upload_zip_fixtures import Entry, build_zip, corrupt_member_data

BIG = 10**9


class _Caps(TypedDict, total=False):
    compressed_bytes: int
    member_cap: int
    budget_left: int
    ratio: int
    chunk_size: int


class Source:
    """Fake reader: serves ``total`` bytes (None = endless) in requested pieces."""

    def __init__(self, total: int | None = None, fill: bytes = b"x") -> None:
        self.total, self.fill, self.served = total, fill, 0

    def __call__(self, n: int) -> bytes:
        assert self.served < 10**6, "reader was not stopped"
        if self.total is not None:
            n = min(n, self.total - self.served)
        self.served += n
        return self.fill * n


class Sink:
    def __init__(self) -> None:
        self.blocks: list[bytes] = []

    def __call__(self, block: bytes) -> None:
        self.blocks.append(bytes(block))

    @property
    def size(self) -> int:
        return sum(map(len, self.blocks))


def _run(
    src: Callable[[int], bytes],
    sink: Sink | None = None,
    between: Callable[[], None] | None = None,
    **kw: Unpack[_Caps],
) -> tuple[int, str]:
    args: _Caps = {
        "compressed_bytes": BIG,
        "member_cap": BIG,
        "budget_left": BIG,
        "ratio": 1,
        "chunk_size": 4,
    }
    args.update(kw)
    return copy_member(src, sink or Sink(), between=between, **args)


def _fails(code: str, src: Callable[[int], bytes], **kw: Unpack[_Caps]) -> Sink:
    sink = Sink()
    with pytest.raises(ValidationFailed) as ei:
        _run(src, sink, **kw)
    err = ei.value.error
    assert err.code == code and err.retryable is False
    assert "/" not in err.message
    return sink


def test_copy_totals_and_sha() -> None:
    data = bytes(range(37))
    pos = [0]

    def read(n: int) -> bytes:
        out = data[pos[0] : pos[0] + n]
        pos[0] += len(out)
        return out

    sink = Sink()
    total, digest = _run(read, sink, chunk_size=4)
    assert total == 37 and digest == hashlib.sha256(data).hexdigest()
    assert b"".join(sink.blocks) == data
    assert all(len(b) <= 4 for b in sink.blocks)


def test_empty_member() -> None:
    assert _run(Source(0)) == (0, hashlib.sha256(b"").hexdigest())


@pytest.mark.parametrize(
    "kw,code,cap",
    [
        ({"member_cap": 20}, "upload_archive_corrupt", 20),
        ({"budget_left": 20}, "upload_archive_corrupt", 20),
        ({"compressed_bytes": 2, "ratio": 10}, "upload_archive_ratio_exceeded", 20),
        ({"compressed_bytes": 0, "ratio": 20}, "upload_archive_ratio_exceeded", 20),
    ],
)
def test_actual_counters_stop_writes(kw: _Caps, code: str, cap: int) -> None:
    src = Source(None)  # endless: no declared size can bound it
    sink = _fails(code, src, **kw)
    assert sink.size <= cap + 4


@pytest.mark.parametrize(
    "kw",
    [
        {"member_cap": 20},
        {"budget_left": 20},
        {"compressed_bytes": 2, "ratio": 10},
    ],
)
def test_boundary_equal_passes(kw: _Caps) -> None:
    total, _ = _run(Source(20), **kw)
    assert total == 20
    with pytest.raises(ValidationFailed):
        _run(Source(21), **kw)


@pytest.mark.parametrize(
    "exc", [zipfile.BadZipFile("secret.flac"), zlib.error("secret"), EOFError("secret")]
)
def test_read_errors_are_corrupt(exc: BaseException) -> None:
    calls = [0]

    def read(n: int) -> bytes:
        calls[0] += 1
        if calls[0] > 1:
            raise exc
        return b"abcd"

    with pytest.raises(ValidationFailed) as ei:
        _run(read)
    assert ei.value.error.code == "upload_archive_corrupt"
    assert ei.value.error.retryable is False
    assert "secret" not in ei.value.error.message


def test_real_crc_failure(tmp_path: Path) -> None:
    p = build_zip(tmp_path / "c.zip", [Entry("a.flac", b"0123456789" * 5)])
    corrupt_member_data(p, "a.flac")
    with zipfile.ZipFile(p) as zf:
        info = zf.getinfo("a.flac")
        with zf.open(info) as h, pytest.raises(ValidationFailed) as ei:
            _run(h.read, compressed_bytes=info.compress_size, ratio=10, chunk_size=16)
    assert ei.value.error.code == "upload_archive_corrupt"


def test_intact_zip_member_copies(tmp_path: Path) -> None:
    data = b"0123456789" * 5
    p = build_zip(tmp_path / "c.zip", [Entry("a.flac", data)])
    with zipfile.ZipFile(p) as zf, zf.open("a.flac") as h:
        total, digest = _run(h.read, compressed_bytes=len(data), ratio=1, chunk_size=16)
    assert (total, digest) == (50, hashlib.sha256(data).hexdigest())


class Stop(Exception):
    pass


def test_between_propagates_and_stops_writes() -> None:
    calls = [0]

    def between() -> None:
        calls[0] += 1
        if calls[0] == 3:
            raise Stop

    sink = Sink()
    with pytest.raises(Stop):
        _run(Source(100), sink, between=between)
    assert calls[0] == 3 and len(sink.blocks) == 2


def test_between_called_before_each_read() -> None:
    events = []
    src = Source(8)

    def read(n: int) -> bytes:
        events.append("r")
        return src(n)

    _run(read, between=lambda: events.append("b"))
    assert events[:4] == ["b", "r", "b", "r"]
