"""The key that compares a file's title, artist and album with a library track's."""

import sqlite3
import unicodedata

import pytest

from app.database.core import tag_match_key


def _matches(left: str | None, right: str | None) -> bool:
    return tag_match_key(left) == tag_match_key(right)


def test_nfd_and_nfc_spellings_match() -> None:
    nfc = unicodedata.normalize("NFC", "Björk")
    nfd = unicodedata.normalize("NFD", "Björk")
    assert nfc != nfd
    assert _matches(nfc, nfd)


def test_case_of_non_ascii_letters_is_kept_apart() -> None:
    assert not _matches("Björk", "BJÖRK")


def test_ascii_case_is_folded() -> None:
    assert _matches("Bjork", "BJORK")


def test_surrounding_white_space_is_stripped() -> None:
    assert tag_match_key("  Title \t") == "title"
    assert _matches("  Title ", "Title")


@pytest.mark.parametrize("value", ["", " ", " \t\n "])
def test_empty_and_white_space_only_are_missing(value: str) -> None:
    assert tag_match_key(value) is None


def test_none_is_missing() -> None:
    assert tag_match_key(None) is None


def test_one_side_missing_does_not_match() -> None:
    assert not _matches("Title", None)
    assert not _matches(None, "Title")
    assert not _matches("", "Title")


def test_both_missing_match() -> None:
    assert _matches(None, None)
    assert _matches(None, "  ")


@pytest.mark.parametrize(
    "text",
    [
        "Hello World",
        "ABC xyz 123",
        "Björk",
        "BJÖRK",
        "ÉCOLE Normale",
        "straße",
        "STRASSE",
        "İstanbul",
        "Καλημέρα ABC",
        "東京 Tokyo",
        "café CAFÉ",
        "A-Z [ \\ ] ^ _ `",
    ],
)
def test_case_folding_equals_sqlite_lower(text: str) -> None:
    connection = sqlite3.connect(":memory:")
    try:
        lowered = connection.execute("SELECT LOWER(?)", (text,)).fetchone()[0]
    finally:
        connection.close()
    assert tag_match_key(text) == unicodedata.normalize("NFC", lowered).strip()
