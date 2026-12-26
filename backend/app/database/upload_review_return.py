"""The item of a failed commit on its way back to review."""

import json
from sqlite3 import Connection

from app.core.upload_states import HoldReason


def return_to_review_in(
    conn: Connection, owner: int, item_uuid: str, operation_uuid: str
) -> str | None:
    """Write the tags typed for the failed commit into the item's detected metadata, so
    that every device reviews and imports them, and answer the item's hold reason:
    ``HoldReason.IMPORT_FAILED`` (offered "Try again", which confirms without a review)
    for an item of Import without review with no typed tags, else None. Inside the
    caller's transaction."""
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
    if not typed:
        return HoldReason.IMPORT_FAILED.value if item["auto_import"] else None
    detected = json.loads(item["detected_metadata"])
    detected["tags"] = {**detected["tags"], **typed}
    # An accepted commit applies these under its own edits.
    detected["typed"] = typed
    conn.execute(
        "UPDATE upload_items SET detected_metadata = ? WHERE owner_id = ? AND item_uuid = ?",
        (json.dumps(detected), owner, item_uuid),
    )
    return None
