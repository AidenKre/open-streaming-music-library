"""An upload of Import without review: the check result the server decides on, what it
does with the file, and the steps ``finish_upload_validation`` runs for it."""

import json
from collections.abc import Callable, Mapping, Sequence
from pathlib import Path
from typing import Any

from app.core.auto_import import AutoImportDecision, Decide, ExactMatchTags, UploadCheckResult
from app.core.upload_states import HoldReason
from app.database.core import tag_match_key
from app.database.database import Database
from app.services.duplicate_detection import DuplicateReport, TrackRef
from app.services.duplicate_report_json import duplicate_report_to_json
from app.services.lost_tracks import gone_tracks_of
from app.services.upload_journal import (
    commit_journal_fields,
    validated_extension,
    with_typed_tags,
)

_CommitFields = Callable[[dict, str, str], dict]


def _exact_library_copies(report: DuplicateReport) -> tuple[str, ...]:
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
        exact_copies=() if report is None else _exact_library_copies(report),
    )


def decide_auto_import(
    *,
    exact_matches: Sequence[ExactMatchTags],
    detected_tags: Mapping[str, Any] | None,
    exact_state: str,
    report_ok: bool,
    extension: str | None,
    import_duplicates: bool,
    person_decides: bool = False,
) -> AutoImportDecision:
    """What to do with a checked file of an Import without review upload. A library track with
    the same audio, title, artist and album skips it; same audio with other tags, missing tags
    or an incomplete check holds it (``HoldReason``); anything else is imported. With
    ``import_duplicates`` no match counts; with ``person_decides`` it is always held."""
    if import_duplicates:
        exact_matches = ()
    tags = detected_tags or {}
    file_key = tuple(tag_match_key(tags.get(name)) for name in ("title", "artist", "album"))
    first_by_tags = {
        tuple(map(tag_match_key, (m.title, m.artist, m.album))): m for m in exact_matches[::-1]
    }
    same_tags = first_by_tags.get(file_key)
    if same_tags is not None and not person_decides:
        return AutoImportDecision("skip", track_uuid=same_tags.track_uuid)
    if exact_matches and same_tags is None:
        return AutoImportDecision("hold", hold_reason=HoldReason.SAME_AUDIO_OTHER_TAGS)
    if file_key[0] is None or (
        file_key[1] is None and tag_match_key(tags.get("album_artist")) is None
    ):
        return AutoImportDecision("hold", hold_reason=HoldReason.NEEDS_TAGS)
    if exact_state != "current" or not report_ok or extension is None:
        return AutoImportDecision("hold", hold_reason=HoldReason.CHECK_INCOMPLETE)
    return AutoImportDecision("hold" if person_decides else "commit")


def auto_import_steps(
    database: Database,
    claimed: dict,
    detected_json: str,
    stored: Mapping[str, Any],
    outside: tuple[object, DuplicateReport] | None,
    *,
    uploads_root: Path,
    music_library_dir: Path,
) -> tuple[Decide, _CommitFields]:
    """``decide`` runs ``decide_auto_import`` on what was found under the lock; a library
    track whose file is gone is no copy. ``commit_fields`` freezes a server-made commit:
    empty edits, no tags written, nothing acknowledged.

    The files are looked at here, before the transaction of the finish."""
    detected = json.loads(detected_json)
    exact = () if outside is None else _exact_library_copies(outside[1])
    gone = gone_tracks_of(database, music_library_dir, claimed["owner_id"], exact)

    def decide(
        exact_matches: Sequence[ExactMatchTags], result: UploadCheckResult
    ) -> AutoImportDecision:
        return decide_auto_import(
            exact_matches=[m for m in exact_matches if m.track_uuid not in gone],
            detected_tags=detected.get("tags"),
            exact_state=stored["exact_state"],
            report_ok=result.complete,
            extension=validated_extension(detected),
            import_duplicates=bool(claimed["import_duplicates"]),
            person_decides=not claimed["auto_import"],
        )

    def commit_fields(row: dict, operation_uuid: str, new_uuid: str) -> dict:
        return commit_journal_fields(
            row,
            owner_id=claimed["owner_id"],
            uploads_root=uploads_root,
            operation_uuid=operation_uuid,
            edits=with_typed_tags(row, {}),
            write_tags=False,
            acknowledged={},
            new_uuid=new_uuid,
        )

    return decide, commit_fields
