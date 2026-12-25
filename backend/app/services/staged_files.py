"""The names of the working copies in the staging folder:
``<track uuid>.<token>.<kind>.<extension>``, where the token is the job id for a
conversion and a random one for a tag edit."""

from enum import Enum


class StagedKind(Enum):
    """What a staged file is; the value is the word in its name."""

    CONVERTED = "convert"  # a conversion's transcoded audio
    TAGGED = "tagged"  # the same audio with the tags written: the new master
    EDITED = "edit"  # a tag edit's copy of the master


def staged_name(track_uuid: str, token: str | int, kind: StagedKind, suffix: str) -> str:
    """The name of a staged file; ``suffix`` is the audio file's, with its dot."""
    return f"{track_uuid}.{token}.{kind.value}{suffix}"


def is_staged_name(name: str) -> bool:
    """Whether the name is a staged file's. It still is without a token, and with more
    after its extension (the ``.partial`` of an unfinished transcode)."""
    _track_uuid, *rest = name.split(".")
    return any(word in StagedKind for word in rest[:-1])


def staged_track_uuid(name: str) -> str:
    """The track a file in the staging folder belongs to, whatever its kind: the
    name up to its first dot."""
    return name.partition(".")[0]
