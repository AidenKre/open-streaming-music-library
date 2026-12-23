"""The names of staged files: one module writes them and reads them back."""

import pytest

from app.services.staged_files import (
    StagedFile,
    StagedKind,
    read_staged_name,
    staged_name,
    staged_track_uuid,
)

UUID = "11111111-1111-4111-8111-111111111111"


@pytest.mark.parametrize("kind", StagedKind)
@pytest.mark.parametrize("token", ["7", "0a1b2c"])
def test_every_kind_reads_back_as_it_was_written(kind: StagedKind, token: str) -> None:
    name = staged_name(UUID, token, kind, ".m4a")

    assert read_staged_name(name) == StagedFile(UUID, token, kind)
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


@pytest.mark.parametrize(
    ("name", "job_id"),
    [
        (f"{UUID}.7.convert.flac", 7),
        (f"{UUID}.7.tagged.flac", 7),
        (f"{UUID}.7.edit.flac", None),  # an edit's random token can be all digits
        (f"{UUID}.0a1b.tagged.flac", None),
        (f"{UUID}.7.8.tagged.flac", None),
        (f"{UUID}.tagged.flac", None),
    ],
)
def test_only_a_conversion_file_has_a_job_id(name: str, job_id: int | None) -> None:
    staged = read_staged_name(name)

    assert staged is not None
    assert staged.job_id == job_id


@pytest.mark.parametrize(
    ("name", "token"),
    [(f"{UUID}.tagged.m4a", ""), (f"{UUID}.7.tagged.m4a.partial", "7")],
)
def test_a_name_without_a_token_or_with_more_after_the_extension_is_staged(
    name: str, token: str
) -> None:
    assert read_staged_name(name) == StagedFile(UUID, token, StagedKind.TAGGED)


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
    assert read_staged_name(name) is None


@pytest.mark.parametrize("name", [UUID, f"{UUID}.flac", f"{UUID}.7.other.flac"])
def test_a_file_belongs_to_the_track_its_name_starts_with(name: str) -> None:
    assert staged_track_uuid(name) == UUID
