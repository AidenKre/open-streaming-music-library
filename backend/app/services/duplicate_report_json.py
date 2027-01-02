"""The stored form of a duplicate report: versioned JSON of refs only."""

import json

from app.services.duplicate_detection import (
    DuplicateMatch,
    DuplicateReport,
    LayerCoverage,
    StagedRef,
    TrackRef,
)

_REPORT_VERSION = 1
_LAYER_KEYS = ("subject_state", "library_pending", "library_failed", "library_not_comparable")


def _layer_to_json(layer: LayerCoverage) -> dict:
    return {
        "subject_state": layer.subject_state,
        "library_pending": layer.library_pending,
        "library_failed": layer.library_failed,
        "library_not_comparable": layer.library_not_comparable,
    }


def _layer_from_json(data: object) -> LayerCoverage:
    if not isinstance(data, dict) or set(data) != set(_LAYER_KEYS):
        raise ValueError("malformed duplicate report layer")
    values = [data[k] for k in _LAYER_KEYS]
    counts_ok = all(v is None or type(v) is int for v in values[1:])
    if not isinstance(values[0], str) or not counts_ok:
        raise ValueError("malformed duplicate report layer")
    return LayerCoverage(*values)


def duplicate_report_to_json(report: DuplicateReport | None) -> str:
    """Refs only. ``None`` (a finder error) is stored as the failed report."""
    if report is None:
        return json.dumps(
            {
                "v": _REPORT_VERSION,
                "status": "failed",
                "exact": None,
                "fingerprint": None,
                "matches": [],
            }
        )
    matches = []
    for m in report.matches:
        if isinstance(m.subject, TrackRef):
            ref, ref_id = "library_track", m.subject.uuid_id
        else:
            ref, ref_id = "staged_item", m.subject.item_uuid
        matches.append({"ref": ref, "id": ref_id, "kind": m.kind, "band": m.band, "score": m.score})
    return json.dumps(
        {
            "v": _REPORT_VERSION,
            "status": "complete",
            "exact": _layer_to_json(report.exact),
            "fingerprint": _layer_to_json(report.fingerprint),
            "matches": matches,
        }
    )


def duplicate_report_from_json(text: str) -> DuplicateReport | None:
    """Inverse of ``duplicate_report_to_json``; None for a failed report.
    Raises ValueError for anything in an unknown version or shape."""
    data = json.loads(text)  # JSONDecodeError is a ValueError
    if not isinstance(data, dict) or data.get("v") != _REPORT_VERSION:
        raise ValueError("unknown duplicate report version")
    status = data.get("status")
    if status == "failed":
        return None
    if status != "complete":
        raise ValueError("unknown duplicate report status")
    raw_matches = data.get("matches")
    if not isinstance(raw_matches, list):
        raise ValueError("malformed duplicate report matches")
    matches = []
    for m in raw_matches:
        if not isinstance(m, dict):
            raise ValueError("malformed duplicate report match")
        ref_id = m.get("id")
        if not isinstance(ref_id, str):
            raise ValueError("malformed duplicate report ref id")
        if m.get("ref") == "library_track":
            subject = TrackRef(ref_id)
        elif m.get("ref") == "staged_item":
            subject = StagedRef(ref_id)
        else:
            raise ValueError("unknown duplicate report ref")
        if not {"kind", "band", "score"} <= set(m):
            raise ValueError("malformed duplicate report match")
        matches.append(DuplicateMatch(subject, m["kind"], m["band"], m["score"]))
    return DuplicateReport(
        exact=_layer_from_json(data.get("exact")),
        fingerprint=_layer_from_json(data.get("fingerprint")),
        matches=tuple(matches),
    )
