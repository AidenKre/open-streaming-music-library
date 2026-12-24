"""The names of the working copies in the staging folder:
``<track uuid>.<token>.<kind>.<extension>``, where the token is the job id for a
conversion and a random one for a tag edit."""

from dataclasses import dataclass
from enum import Enum


class StagedKind(Enum):
    """What a staged file is; the value is the word in its name."""

    CONVERTED = "convert"  # a conversion's transcoded audio
    TAGGED = "tagged"  # the same audio with the tags written: the new master
    EDITED = "edit"  # a tag edit's copy of the master


_KINDS = {kind.value: kind for kind in StagedKind}


@dataclass(frozen=True)
class StagedFile:
    """What a staged file's name says. ``token`` is empty in a name without one."""

    track_uuid: str
    token: str
    kind: StagedKind

    @property
    def job_id(self) -> int | None:
        """The conversion job the file belongs to; None for a tag edit's."""
        if self.kind is StagedKind.EDITED or not self.token.isdecimal():
            return None
        return int(self.token)


def staged_name(track_uuid: str, token: str | int, kind: StagedKind, suffix: str) -> str:
    """The name of a staged file; ``suffix`` is the audio file's, with its dot."""
    return f"{track_uuid}.{token}.{kind.value}{suffix}"


def read_staged_name(name: str) -> StagedFile | None:
    """The parts of a staged file's name, or None when it is not one.

    A name still counts without a token, and with more after its extension (the
    ``.partial`` of an unfinished transcode)."""
    track_uuid, *rest = name.split(".")
    for at, word in enumerate(rest[:-1]):
        if word in _KINDS:
            return StagedFile(track_uuid, ".".join(rest[:at]), _KINDS[word])
    return None


def staged_track_uuid(name: str) -> str:
    """The track a file in the staging folder belongs to, whatever its kind: the
    name up to its first dot."""
    return name.partition(".")[0]
