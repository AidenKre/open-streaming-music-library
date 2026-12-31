"""The duplicates an upload commit acknowledged, kept with the imported item."""

from sqlite3 import Connection


def record_acknowledgements_in(conn: Connection, owner: int, item_uuid: str, frozen: dict) -> None:
    """Keep the commit's acknowledged duplicates that still exist with the imported item."""
    for kind, table, column, refs in (
        ("library_track", "tracks", "uuid_id", frozen.get("library_tracks", ())),
        ("staged_item", "upload_items", "item_uuid", frozen.get("staged_items", ())),
    ):
        if refs:
            conn.execute(
                # Reason: Table and column come from the literal pairs of the loop; values
                # are bound.
                "INSERT OR IGNORE INTO upload_item_acknowledgements"  # noqa: S608
                " (owner_id, item_uuid, subject_kind, subject_ref)"
                f" SELECT ?, ?, ?, {column} FROM {table}"
                f" WHERE owner_id = ? AND {column} IN ({', '.join('?' * len(refs))})",
                (owner, item_uuid, kind, owner, *refs),
            )
