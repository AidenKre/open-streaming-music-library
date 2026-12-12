"""Shared seeding for the default-streaming-quality tests, moved out of
``tests/test_default_quality.py``: a user's stored setting, written with plain SQL."""

import sqlite3
from typing import Any, Protocol


class AppClient(Protocol):
    app: Any


def _store_quality(client: AppClient, value: str, user_id: int | None = None) -> None:
    user_id = client.app.state.admin_user_id if user_id is None else user_id
    conn = sqlite3.connect(client.app.state.database.context.database_path)
    try:
        conn.execute(
            "INSERT OR REPLACE INTO user_settings (user_id, key, value) "
            "VALUES (?, 'default_streaming_quality', ?)",
            (user_id, value),
        )
        conn.commit()
    finally:
        conn.close()
