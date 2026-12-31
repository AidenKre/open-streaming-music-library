"""The two sign-up refusals that settings decide: sign-up switched off, and the
user limit, which counts every row in ``users``: the admin, disabled and deleting
users included."""

import sqlite3

from app.config import Settings


class SignupDisabled(Exception):
    """Signup is switched off."""


class UserLimitReached(Exception):
    """The user limit is reached."""


def check_user_limit(conn: sqlite3.Connection, settings: Settings) -> None:
    count = conn.execute("SELECT count(*) FROM users").fetchone()[0]
    if count >= settings.osml_max_users:
        raise UserLimitReached("the user limit has been reached")
