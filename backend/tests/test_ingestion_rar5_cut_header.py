"""A RAR5 file cut inside a header's size number is incomplete, not complete."""

from pathlib import Path

import pytest

import app.services.ingestion as ingestion

_RAR5_SIGNATURE = b"Rar!\x1a\x07\x01\x00"


@pytest.mark.parametrize("continuation_bytes", [1, 5, 9])
def test_a_rar5_cut_inside_the_header_size_is_incomplete(
    tmp_path: Path, continuation_bytes: int
) -> None:
    archive = tmp_path / "cut.rar"
    # Every byte after the CRC has the continuation bit set, so the size number
    # runs out at EOF: the copy is still being written.
    archive.write_bytes(_RAR5_SIGNATURE + b"\0\0\0\0" + b"\x80" * continuation_bytes)

    assert ingestion.archive_is_complete(archive) is False


def test_a_full_rar5_header_with_no_size_number_is_complete(tmp_path: Path) -> None:
    # Ten continuation bytes fill the 14-byte read: malformed, so the extractor decides.
    archive = tmp_path / "malformed.rar"
    archive.write_bytes(_RAR5_SIGNATURE + b"\0\0\0\0" + b"\x80" * 10)

    assert ingestion.archive_is_complete(archive) is True
