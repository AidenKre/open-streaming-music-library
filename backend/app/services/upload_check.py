"""Reads the result of an upload's duplicate check from its report."""

from app.core.upload_check import UploadCheckResult
from app.services.duplicate_detection import DuplicateReport, TrackRef
from app.services.duplicate_report_json import duplicate_report_to_json


def exact_library_copies(report: DuplicateReport) -> tuple[str, ...]:
    """The library tracks of ``report`` with the same audio, in its order."""
    return tuple(
        m.subject.uuid_id
        for m in report.matches
        if m.kind == "exact" and isinstance(m.subject, TrackRef)
    )


def check_result(report: DuplicateReport | None) -> UploadCheckResult:
    """The result of a check that ended with ``report`` (None: a finder error)."""
    return UploadCheckResult(
        report_json=duplicate_report_to_json(report),
        complete=report is not None,
        exact_copies=() if report is None else exact_library_copies(report),
    )
