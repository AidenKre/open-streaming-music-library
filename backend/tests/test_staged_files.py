"""The names of staged files: one module writes them and knows them again."""

import pytest

from app.services.staged_files import (
    StagedKind,
    is_staged_name,
    staged_name,
    staged_track_uuid,
)

UUID = "11111111-1111-4111-8111-111111111111"


@pytest.mark.parametrize("kind", StagedKind)
@pytest.mark.parametrize("token", ["7", "0a1b2c"])
def test_every_name_that_is_written_is_a_staged_name(kind: StagedKind, token: str) -> None:
    name = staged_name(UUID, token, kind, ".m4a")

    assert is_staged_name(name)
    assert staged_track_uuid(name) == UUID


@pytest.mark.parametrize(
    ("kind", "name"),
    [
        (StagedKind.CONVERTED, f"{UUID}.7.convert.flac"),
        (StagedKind.TAGGED, f"{UUID}.7.tagged.flac"),
        (StagedKind.EDITED, f"{UUID}.7.edit.flac"),
    ],
)
def test_the_name_on_disk(kind: StagedKind, name: str) -> None:
    assert staged_name(UUID, 7, kind, ".flac") == name


@pytest.mark.parametrize("name", [f"{UUID}.tagged.m4a", f"{UUID}.7.tagged.m4a.partial"])
def test_a_name_without_a_token_or_with_more_after_the_extension_is_staged(name: str) -> None:
    assert is_staged_name(name)


@pytest.mark.parametrize(
    "name",
    [
        "",
        UUID,
        f"{UUID}.flac",
        f"{UUID}.7.flac",
        f"{UUID}.7.other.flac",
        f"{UUID}.7.converted.flac",
        f"{UUID}.7.edit",
        "convert.flac",
        ".DS_Store",
    ],
)
def test_any_other_name_is_not_a_staged_file(name: str) -> None:
    assert not is_staged_name(name)


@pytest.mark.parametrize("name", [UUID, f"{UUID}.flac", f"{UUID}.7.other.flac"])
def test_a_file_belongs_to_the_track_its_name_starts_with(name: str) -> None:
    assert staged_track_uuid(name) == UUID
