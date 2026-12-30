"""Account service: register, login and account deletion. No FastAPI imports."""

import contextlib
import logging
import threading
import time
from collections.abc import Iterator
from dataclasses import dataclass
from typing import TypedDict

from app.auth import signup_policy
from app.auth.passwords import (
    AuthBusy,
    hash_password,
    needs_rehash,
    validate_password,
    verify_against_dummy,
    verify_password,
)
from app.auth.sessions import SessionTokens, new_session_tokens
from app.auth.usernames import is_reserved_username, is_valid_username, username_key
from app.config import Settings
from app.database.database import Database
from app.library_folders import FolderChoice, choose_library_folder
from app.services.user_delete import (
    DeletePaths,
    DeleteRefused,
    check_delete_guards,
    require_disk_marks,
)

logger = logging.getLogger(__name__)

# The limit a deletion request states for the removal of the account's data.
ERASE_WITHIN_SECONDS = 3600

# Accounts whose deletion is being checked. The disk check blocks on a hung
# disk, so one account may not hold a second request thread with it.
_checking: set[int] = set()
_checking_lock = threading.Lock()


@contextlib.contextmanager
def _one_check_at_a_time(user_id: int) -> Iterator[None]:
    with _checking_lock:
        if user_id in _checking:
            raise AuthBusy("a deletion of this account is already being checked")
        _checking.add(user_id)
    try:
        yield
    finally:
        with _checking_lock:
            _checking.discard(user_id)


class InvalidUsername(Exception):
    """The username is malformed or reserved."""


class InvalidCredentials(Exception):
    """Unknown, disabled or deleting user, or a wrong password."""


class WrongPassword(Exception):
    """The password given to delete the signed-in account is not its password."""


class DeletionRefused(Exception):
    """The account cannot be deleted now; the reason is in the server log."""


class SignInEnded(Exception):
    """The sign-in that asked for the deletion is no longer live."""


@dataclass(frozen=True)
class AccountUser:
    id: int
    username: str
    is_admin: bool
    is_master_admin: bool


def account_user(row: dict) -> AccountUser:
    return AccountUser(
        id=row["id"],
        username=row["username"],
        is_admin=bool(row["is_admin"]),
        is_master_admin=bool(row["is_master_admin"]),
    )


@dataclass(frozen=True)
class AuthResult:
    tokens: SessionTokens
    user: AccountUser
    folder_choice: FolderChoice | None


def register(database: Database, settings: Settings, username: str, password: str) -> AuthResult:
    if not settings.osml_signup_enabled:
        raise signup_policy.SignupDisabled("signup is disabled")
    if not is_valid_username(username) or is_reserved_username(username):
        raise InvalidUsername("invalid username")
    password = validate_password(password)
    database.check_signup(lambda conn: signup_policy.check(conn, settings))
    password_hash = hash_password(settings, password)  # before the transaction
    key = username_key(username)
    tokens = new_session_tokens()
    chosen: list[FolderChoice] = []

    def choose_folder(folders: list[str]) -> str:
        choice = choose_library_folder(
            key,
            existing_folders=folders,
            music_library_dir=settings.music_library_dir,
            user_import_dir=settings.user_import_dir,
        )
        chosen.append(choice)
        return choice.folder

    user = database.register_user(
        username=username,
        username_key=key,
        password_hash=password_hash,
        created_at=int(time.time()),
        token_hash=tokens.token_hash,
        media_hash=tokens.media_hash,
        check=lambda conn: signup_policy.check(conn, settings),
        choose_folder=choose_folder,
    )
    return AuthResult(tokens=tokens, user=account_user(user), folder_choice=chosen[-1])


class _LoginSession(TypedDict):
    token_hash: str
    media_hash: str
    created_at: int


def _after_a_concurrent_rehash(
    database: Database, settings: Settings, user: dict, password: str, session: _LoginSession
) -> bool:
    """The session insert was refused: another sign-in may have stored its own
    rehash of this same password between our verify and our insert (whether or
    not we could rehash). Only when the stored hash changed to one at today's
    parameters, verify once more against it and start the session on it; a
    password reset (another password) still refuses."""
    current = database.get_user(user["id"])
    return (
        current is not None
        and current["password_hash"] != user["password_hash"]
        and not needs_rehash(settings, current["password_hash"])
        and verify_password(settings, current["password_hash"], password)
        and database.start_login_session(
            user_id=user["id"], verified_hash=current["password_hash"], new_hash=None, **session
        )
    )


def login(database: Database, settings: Settings, username: str, password: str) -> AuthResult:
    """Exactly one argon2 verify on every path, so timing tells nothing; a
    second one only when another sign-in changed the stored hash meanwhile."""
    user = None
    if is_valid_username(username):
        user = database.get_user_by_username_key(username_key(username))
    if user is None or not user["password_hash"]:  # empty: the account was closed
        verify_against_dummy(settings, password)
        raise InvalidCredentials("invalid credentials")
    ok = verify_password(settings, user["password_hash"], password)
    if not ok or user["disabled_at"] is not None or user["deleting_at"] is not None:
        raise InvalidCredentials("invalid credentials")
    new_hash = None
    if needs_rehash(settings, user["password_hash"]):
        with contextlib.suppress(AuthBusy):  # rehash on a later login
            new_hash = hash_password(settings, password)
    tokens = new_session_tokens()
    session: _LoginSession = {
        "token_hash": tokens.token_hash,
        "media_hash": tokens.media_hash,
        "created_at": int(time.time()),
    }
    if not database.start_login_session(
        user_id=user["id"], verified_hash=user["password_hash"], new_hash=new_hash, **session
    ) and not _after_a_concurrent_rehash(database, settings, user, password, session):
        raise InvalidCredentials("invalid credentials")
    return AuthResult(tokens=tokens, user=account_user(user), folder_choice=None)


def _refuse_deletion(user: dict, reason: object, *, exc_info: bool = False) -> DeletionRefused:
    # Not the operator logger: a reason may hold a folder's absolute path.
    logger.error(
        "The account of user %s was not deleted: %s", user["username"], reason, exc_info=exc_info
    )
    return DeletionRefused("account deletion refused")


def request_deletion(
    database: Database, settings: Settings, user: dict, typed_password: str, *, session_hash: str
) -> None:
    """Mark the signed-in ``user``'s account for deletion.
    ``typed_password`` is the password itself, as at login; only its hash is stored.
    Nothing is changed unless every check passes. ``AuthBusy`` while another request
    for the same account is still being checked."""
    if user["is_master_admin"]:
        raise _refuse_deletion(user, "the master admin is managed through .env")
    if user["deleting_at"] is not None:  # its password hash is cleared
        raise SignInEnded("the account is already closed")
    with _one_check_at_a_time(user["id"]):
        _check_and_close(database, settings, user, typed_password, session_hash=session_hash)


def _check_and_close(
    database: Database, settings: Settings, user: dict, typed_password: str, *, session_hash: str
) -> None:
    if not verify_password(settings, user["password_hash"], typed_password):
        raise WrongPassword("wrong password")
    paths = DeletePaths.from_settings(settings)
    try:
        require_disk_marks(database, paths)
        others = [u for u in database.list_user_folders() if u["id"] != user["id"]]
        check_delete_guards(user, paths, others=others)
    except DeleteRefused as exc:
        raise _refuse_deletion(user, exc) from None
    # A folder that cannot be examined (RuntimeError: a link loop) is not proven safe.
    except (OSError, RuntimeError) as exc:
        raise _refuse_deletion(user, exc, exc_info=True) from None
    if not database.close_account(user["id"], int(time.time()), session_hash=session_hash):
        raise SignInEnded("the sign-in ended during the checks")
