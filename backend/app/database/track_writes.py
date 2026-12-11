"""What the track writers share: the file-size sentinel and the conversion job's refusals.

A leaf module: the core and the parts import it, and it imports no database module.
"""


class _SizeUnchanged:
    """Sentinel for ``apply_track_metadata_edit(file_size=...)``: the edit changes
    no file, so the stored size is left as it is (None would mean "unknown")."""

    def __repr__(self) -> str:
        return "SIZE_UNCHANGED"


SIZE_UNCHANGED = _SizeUnchanged()


def _with_path(file_size: "int | _SizeUnchanged | None") -> int | None:
    """The size written with a new path: a path change always has its file's size."""
    if isinstance(file_size, _SizeUnchanged):
        raise TypeError("a new path is written with its file's size")
    return file_size


class ConversionJobActive(Exception):
    """A conversion is already queued or running for this uuid."""

    def __init__(self, uuid_id: str, job_id: int) -> None:
        self.uuid_id = uuid_id
        self.job_id = job_id
        super().__init__(f"conversion job {job_id} already active for {uuid_id}")


class ConversionJobNotRunning(Exception):
    """The job left 'running' (e.g. cancelled) before its result committed."""
