from collections.abc import Callable

from fastapi import APIRouter, Depends, HTTPException, Request, Response

from app.auth import accounts
from app.auth.login_limit import TooManyAttempts, limited
from app.auth.passwords import (
    MAX_PASSWORD_LENGTH,
    MIN_PASSWORD_LENGTH,
    AuthBusy,
    WeakPassword,
)
from app.auth.principal import Principal, auth_error, current_principal
from app.auth.sessions import revoke_session_hash
from app.auth.signup_policy import SignupDisabled, UserLimitReached
from app.config import Settings
from app.core.api_errors import api_error
from app.core.bounded_body import json_body
from app.core.invariant import not_none
from app.database.database import Database
from app.database.users import UsernameTaken
from app.models.auth import (
    AuthResponse,
    AuthUser,
    Credentials,
    DeleteAccountRequest,
    DeleteAccountResponse,
    MeResponse,
)
from app.services.account_removal import AccountRemovalWorker
from app.services.import_folders import prepare_signup_import_folder

router = APIRouter(prefix="/auth")

# A body of one of these routes must have arrived in full within this time.
SIGN_IN_BODY_SECONDS = 12

# How long a deletion waits for the account to be removed before it answers that
# it will be. The app gives a request 10 seconds.
REMOVAL_WAIT_SECONDS = 5

# exception -> (status, code, message, retryable); messages are fixed text.
_REFUSALS = {
    accounts.InvalidUsername: (422, "invalid_username", "That username is not allowed.", False),
    WeakPassword: (
        422,
        "weak_password",
        f"The password must be {MIN_PASSWORD_LENGTH}-{MAX_PASSWORD_LENGTH} characters.",
        False,
    ),
    UsernameTaken: (409, "username_taken", "That username is already taken.", False),
    SignupDisabled: (403, "signup_disabled", "Signup is disabled.", False),
    UserLimitReached: (403, "user_limit_reached", "The user limit has been reached.", False),
    accounts.InvalidCredentials: (401, "invalid_credentials", "Wrong username or password.", False),
    AuthBusy: (503, "auth_busy", "The server is busy. Try again shortly.", True),
    accounts.SignInEnded: (401, "invalid_token", "The session token is not valid.", False),
    TooManyAttempts: (
        429,
        "too_many_attempts",
        "Too many attempts. Try again in a few minutes.",
        True,
    ),
    # Never 401: the app signs out on any 401.
    accounts.WrongPassword: (403, "wrong_password", "Wrong password.", False),
    accounts.DeletionRefused: (
        409,
        "account_deletion_refused",
        "Your account could not be deleted. Ask the person who runs this server.",
        False,
    ),
}


def _refusal(exc: Exception) -> HTTPException:
    status, code, message, retryable = next(
        refusal for kind, refusal in _REFUSALS.items() if isinstance(exc, kind)
    )
    if not isinstance(exc, TooManyAttempts):
        return api_error(status, code, message, retryable=retryable)
    error = api_error(status, code, message, retryable=retryable, retry_after_s=exc.retry_after_s)
    error.headers = {"Retry-After": str(exc.retry_after_s)}
    return error


def _counts_sign_in(failure: Exception | None) -> bool:
    # Successes count too: each one costs a hash, so an account of one's own
    # would otherwise be enough to keep every hashing slot taken.
    return not isinstance(failure, AuthBusy)


def _counts_deletion(failure: Exception | None) -> bool:
    # A refusal comes after the hash, so repeating it costs as much as guessing.
    return isinstance(failure, (accounts.WrongPassword, accounts.DeletionRefused))


_credentials = json_body(Credentials, 16 * 1024, seconds=SIGN_IN_BODY_SECONDS)
_delete_account_body = json_body(DeleteAccountRequest, 16 * 1024, seconds=SIGN_IN_BODY_SECONDS)


def _auth_user(user: accounts.AccountUser) -> AuthUser:
    return AuthUser(
        id=user.id,
        username=user.username,
        is_admin=user.is_admin,
        is_master_admin=user.is_master_admin,
    )


def _auth_response(database: Database, result: accounts.AuthResult) -> AuthResponse:
    return AuthResponse(
        token=result.tokens.token,
        media_token=result.tokens.media_token,
        server_instance_id=database.get_server_instance_id(),
        user=_auth_user(result.user),
    )


def _run(
    request: Request,
    database: Database,
    credentials: Credentials,
    action: Callable[[Database, Settings, str, str], accounts.AuthResult],
    after: Callable[[accounts.AuthResult], None] | None = None,
) -> AuthResponse:
    settings = request.app.state.settings
    try:
        with limited(request, counts=_counts_sign_in):
            result = action(database, settings, credentials.username, credentials.password)
    except tuple(_REFUSALS) as exc:
        raise _refusal(exc) from None
    if after is not None:
        after(result)
    return _auth_response(database, result)


@router.post("/register", status_code=201, response_model=AuthResponse)
def register(request: Request, credentials: Credentials = Depends(_credentials)) -> AuthResponse:
    database = request.app.state.database
    state = request.app.state

    def prepare_import_folder(result: accounts.AuthResult) -> None:
        prepare_signup_import_folder(
            state.settings.user_import_dir,
            not_none(result.folder_choice, "the signup folder choice"),
            state.user_file_watcher,
            owner_id=result.user.id,
            database=database,
            waiting_work=state.waiting_work,
            floor=state.settings.storage_free_space_floor_bytes,
        )

    return _run(request, database, credentials, accounts.register, prepare_import_folder)


@router.post("/login", response_model=AuthResponse)
def login(request: Request, credentials: Credentials = Depends(_credentials)) -> AuthResponse:
    database = request.app.state.database
    return _run(request, database, credentials, accounts.login)


@router.post("/logout", status_code=204)
def logout(request: Request, principal: Principal = Depends(current_principal)) -> Response:
    revoke_session_hash(request.app.state.database, principal.session_hash)
    return Response(status_code=204)


@router.get("/me", response_model=MeResponse)
def me(request: Request, principal: Principal = Depends(current_principal)) -> MeResponse:
    database = request.app.state.database
    row = database.get_user(principal.user_id)
    if row is None:
        raise auth_error("auth_required")
    return MeResponse(
        user=_auth_user(accounts.account_user(row)),
        server_instance_id=database.get_server_instance_id(),
    )


def _removed_in_time(worker: AccountRemovalWorker, user_id: int) -> bool:
    try:
        return worker.request(user_id).result(REMOVAL_WAIT_SECONDS)
    except TimeoutError:
        return False


@router.post("/delete-account", response_model=DeleteAccountResponse)
def delete_account(
    request: Request,
    principal: Principal = Depends(current_principal),
    body: DeleteAccountRequest = Depends(_delete_account_body),
) -> DeleteAccountResponse:
    database = request.app.state.database
    user = database.get_user(principal.user_id)
    if user is None:
        raise auth_error("auth_required")
    try:
        with limited(request, counts=_counts_deletion):
            accounts.request_deletion(
                database,
                request.app.state.settings,
                user,
                body.password,
                session_hash=principal.session_hash,
            )
    except tuple(_REFUSALS) as exc:
        raise _refusal(exc) from None
    # After the block above: the wait is not part of the attempt.
    if _removed_in_time(request.app.state.account_removal_worker, user["id"]):
        return DeleteAccountResponse(status="deleted", within_seconds=0)
    return DeleteAccountResponse(status="deleting", within_seconds=accounts.ERASE_WITHIN_SECONDS)
