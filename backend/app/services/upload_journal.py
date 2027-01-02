"""The journal fields of an accepted upload commit, its edits, and the master's extension."""

import json
from pathlib import Path

from app.services.metadata import is_wav, limited_tags
from app.services.upload_errors import upload_item_not_committable
from app.services.upload_receipt import _item_dir

_EXTENSIONS = {
    "flac": ".flac",
    "mp3": ".mp3",
    "wav": ".wav",
    "mov,mp4,m4a,3gp,3g2,mj2": ".m4a",
}


def writes_tags(claimed: dict) -> bool:
    """Whether the claimed import writes tags into its copy of the file."""
    return bool(claimed["write_tags"] and json.loads(claimed["edits"]))


def copy_needs_no_decode(claimed: dict) -> bool:
    """An import that writes no tags, whose staged exact hash is current and
    whose received SHA-256 is known: comparing its byte copy with that is enough."""
    staged_row = claimed["identity"]
    return (
        not writes_tags(claimed)
        and (staged_row["exact_state"] if staged_row is not None else None) == "current"
        and claimed["received_sha256"] is not None
    )


def validated_extension(detected: dict | None) -> str | None:
    """The master's file extension from the probed container, or None."""
    if not detected:
        return None
    container = detected.get("container")
    return None if container is None else _EXTENSIONS.get(container)


def with_limited_tags(detected: dict) -> dict:
    """A stored check result, its tags within the limits of the tags read from a file."""
    tags = detected.get("tags")
    return {**detected, "tags": limited_tags(tags)} if isinstance(tags, dict) else detected


def tag_write_supported(detected: dict | None) -> bool | None:
    extension = validated_extension(detected)
    if extension is None:
        return None
    return not is_wav(Path("x" + extension))


def with_typed_tags(row: dict, edits: dict) -> dict:
    """``edits`` over the tags typed for an earlier, failed commit of the item; an edit of
    year or date replaces both."""
    stored = row["detected_metadata"]
    typed = {} if stored is None else json.loads(stored).get("typed_tags", {})
    if edits.keys() & {"year", "date"}:
        typed = {k: v for k, v in typed.items() if k not in ("year", "date")}
    return {**typed, **edits}


def commit_journal_fields(
    row: dict,
    *,
    owner_id: int,
    uploads_root: Path,
    operation_uuid: str,
    edits: dict,
    write_tags: bool,
    acknowledged: dict,
    new_uuid: str,
) -> dict:
    """The journal fields an accepted commit freezes, whoever made the commit. ``row`` is the item
    with its private ``source_path`` and ``detected_metadata``; ``acknowledged`` holds the
    ``library_tracks`` and ``staged_items`` UUIDs the commit acknowledged (none when absent);
    ``new_uuid`` is the track UUID reserved for the result."""
    detected = None if row["detected_metadata"] is None else json.loads(row["detected_metadata"])
    extension = validated_extension(detected)
    if extension is None:
        raise upload_item_not_committable(row["state"])
    return {
        "base_review_version": row["review_version"],
        "reserved_track_uuid": new_uuid,
        "edits": json.dumps(edits),
        "write_tags": 1 if write_tags else 0,
        "acknowledged_duplicates": json.dumps(
            {
                "library_tracks": sorted(str(u) for u in acknowledged.get("library_tracks", ())),
                "staged_items": sorted(str(u) for u in acknowledged.get("staged_items", ())),
            }
        ),
        "source_path": row["source_path"],
        "work_path": str(
            _item_dir(uploads_root, owner_id, row) / f"work-{operation_uuid}{extension}"
        ),
    }
