"""The one byte-size parser and formatter (``app/core/byte_sizes.py``)."""

import pytest

from app.core.byte_sizes import format_bytes, parse_size

KIB = 1024
MIB = KIB**2
GIB = KIB**3
TIB = KIB**4


@pytest.mark.parametrize(
    ("text", "expected"),
    [
        ("200G", 200 * GIB),
        ("1.5T", int(1.5 * TIB)),
        ("750M", 750 * MIB),
        ("4k", 4 * KIB),
        (" 200g ", 200 * GIB),
        ("1073741824", GIB),
        ("1", 1),
        ("0.5K", 512),
        ("1.9", 1),
        ("none", None),
        (" None ", None),
        ("NONE", None),
    ],
)
def test_sizes_are_read_as_the_contract_says(text: str, expected: int | None) -> None:
    assert parse_size(text) == expected


@pytest.mark.parametrize(
    "text",
    [
        "0",
        "-1",
        "abc",
        "10GB",
        "10GiB",
        "10B",
        "0.4",
        "0G",
        "",
        "  ",
        "1.G",
        ".5G",
        "1 0G",
        "G",
        "-5G",
        "1e3",
    ],
)
def test_other_text_is_refused(text: str) -> None:
    with pytest.raises(ValueError):
        parse_size(text)


def test_the_largest_size_sqlite_can_store_is_the_bound() -> None:
    assert parse_size("9223372036854775807") == 2**63 - 1
    for text in ("9223372036854775808", "9000000T", "8388608T"):
        with pytest.raises(ValueError):
            parse_size(text)


@pytest.mark.parametrize(
    ("value", "text"),
    [
        (0, "0 bytes"),
        (1, "1 byte"),
        (40, "40 bytes"),
        (1023, "1,023 bytes"),
        (1024, "1.0 KB"),
        (1536, "1.5 KB"),
        (256, "256 bytes"),
        (MIB - 1, "1024.0 KB"),
        (MIB, "1.0 MB"),
        (GIB - 1, "1024.0 MB"),
        (5 * GIB, "5.00 GB"),
        (int(1.25 * TIB), "1280.00 GB"),
    ],
)
def test_bytes_are_written_as_the_app_writes_them(value: int, text: str) -> None:
    assert format_bytes(value) == text
