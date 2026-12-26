"""The tags typed for an upload, from the journal of a commit to the item's review."""

import json
from sqlite3 import Connection

from app.core.upload_states import HoldReason
from app.database.tracks import normalize_edit_fields


def reviewed_fields(journaled: str) -> dict:
    """The journaled edits with year and date in agreement. A year typed beside an
    emptied date is an edit of the year alone: the emptied date would empty it too."""
    edits = json.loads(journaled)
    if edits.get("year") is not None and edits.get("date") is None:
        edits.pop("date", None)
    return normalize_edit_fields(edits)


def keep_typed_tags_in(
    conn: Connection, owner: int, item_uuid: str, operation_uuid: str
) -> str | None:
    """For an item whose commit failed back to review or ended in a duplicate conflict:
    write the tags typed for the commit into its detected metadata, so that every device
    reviews and imports them, and answer the hold reason of a failed item:
    ``HoldReason.IMPORT_FAILED`` (offered "Try again", which confirms without a review)
    for an item of Import without review that never had typed tags, else None. Inside
    the caller's transaction."""
    item = conn.execute(
        "SELECT auto_import, detected_metadata FROM upload_items"
        " WHERE owner_id = ? AND item_uuid = ?",
        (owner, item_uuid),
    ).fetchone()
    journal = conn.execute(
        "SELECT edits FROM upload_commit_journal WHERE owner_id = ? AND operation_uuid = ?",
        (owner, operation_uuid),
    ).fetchone()
    typed = json.loads(journal["edits"])
    detected = json.loads(item["detected_metadata"])
    if not typed:
        # "Try again" would import the earlier typed tags, which this commit left out.
        offers_retry = item["auto_import"] and "typed_tags" not in detected
        return HoldReason.IMPORT_FAILED.value if offers_retry else None
    detected["tags"] = {**detected["tags"], **reviewed_fields(journal["edits"])}
    # An accepted commit applies these under its own edits.
    detected["typed_tags"] = typed
    conn.execute(
        "UPDATE upload_items SET detected_metadata = ? WHERE owner_id = ? AND item_uuid = ?",
        (json.dumps(detected), owner, item_uuid),
    )
    return None
