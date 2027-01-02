"""What the publisher of an upload saw on disk, for the publishing transaction. A leaf:
``database/uploads.py`` and ``services/upload_publish.py`` both name it (a database
module may not import ``app.services``)."""

from dataclasses import dataclass


@dataclass(frozen=True)
class FoundOnDisk:
    """``file_size`` is the placed file's (None: unknown), ``work_removed`` whether the
    work copy is gone, ``gone`` the library tracks with the same audio whose file is lost."""

    file_size: int | None
    work_removed: bool
    gone: frozenset[str] = frozenset()
