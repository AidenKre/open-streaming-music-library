"""The result of an upload's duplicate check, which the checker hands to the
database. A leaf: imports nothing of ``app``."""

from dataclasses import dataclass


@dataclass(frozen=True)
class UploadCheckResult:
    """What the duplicate check of an upload found: the report to store, whether
    the check could be completed, and the library tracks with the same audio, in
    the report's order."""

    report_json: str
    complete: bool
    exact_copies: tuple[str, ...]
