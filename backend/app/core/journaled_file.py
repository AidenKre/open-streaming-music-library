"""How the journals know a music file."""

import os
import stat
from dataclasses import dataclass

from app.core.sqlite_limits import SQLITE_INTEGER_MAX, SQLITE_INTEGER_MIN


@dataclass(frozen=True)
class JournaledFile:
    """What a journal row knows a master by: a rename and a hard link keep both,
    and so does a disk that is mounted again."""

    size: int
    mtime_ns: int

    @classmethod
    def of(cls, st: os.stat_result) -> "JournaledFile":
        # A clock gone wrong can date a file beyond what the database can hold.
        changed = min(max(st.st_mtime_ns, SQLITE_INTEGER_MIN), SQLITE_INTEGER_MAX)
        return cls(st.st_size, changed)

    @classmethod
    def in_row(cls, row: dict) -> "JournaledFile":
        """The file a journal row with a master names."""
        return cls(row["src_size"], row["src_mtime_ns"])

    def matches(self, st: os.stat_result) -> bool:
        """Whether ``st``, an lstat, is of this file: never of a link or a folder."""
        return stat.S_ISREG(st.st_mode) and JournaledFile.of(st) == self
