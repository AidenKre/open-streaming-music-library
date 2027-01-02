"""Typed API error envelope, and the error carrier the services raise."""

from collections.abc import Iterator, Mapping
from contextlib import contextmanager

from fastapi import HTTPException, Request, Response
from fastapi.exception_handlers import http_exception_handler

from app.core.sqlite_busy import is_sqlite_busy


def api_error(
    status: int,
    code: str,
    message: str,
    *,
    retryable: bool,
    retry_after_s: int | None = None,
    **extra: object,
) -> HTTPException:
    """``retry_after_s`` is answered in the body and as ``Retry-After``."""
    if {"error", "message", "retryable"}.intersection(extra):
        raise ValueError("Extra fields cannot override error envelope keys")
    detail = {"error": code, "message": message, "retryable": retryable, **extra}
    headers = None
    if retry_after_s is not None:
        detail["retry_after_s"] = retry_after_s
        headers = {"Retry-After": str(retry_after_s)}
    return HTTPException(status_code=status, detail=detail, headers=headers)


class ApiError(Exception):
    """A typed API error a service raises. Each feature has its own subclass
    (UploadError, DeletionError, LastfmError) and its own codes; one of no single
    feature is an ApiError itself. A route turns it into its HTTP answer with
    ``to_http()``, usually through ``answer_errors``."""

    def __init__(
        self,
        status: int,
        code: str,
        message: str,
        *,
        retryable: bool,
        headers: Mapping[str, str] | None = None,
        retry_after_s: int | None = None,
        **extra: object,
    ) -> None:
        super().__init__(message)
        self.status = status
        self.code = code
        self.message = message
        self.retryable = retryable
        self.headers = headers
        self.retry_after_s = retry_after_s
        self.extra = extra

    def to_http(self) -> HTTPException:
        exc = api_error(
            self.status,
            self.code,
            self.message,
            retryable=self.retryable,
            retry_after_s=self.retry_after_s,
            **self.extra,
        )
        if self.headers:
            exc.headers = {**(exc.headers or {}), **self.headers}
        return exc


def operation_conflict[E: ApiError](
    kind: type[E],
    message: str = "This operation ID was already used for a different request.",
) -> E:
    """The one answer for an operation uuid reused for a different request, as an
    error of the feature that met it."""
    return kind(409, "operation_conflict", message, retryable=False)


@contextmanager
def answer_errors(kind: type[ApiError], *, keep_cause: bool = True) -> Iterator[None]:
    """Run a route's service call: an error of ``kind`` leaves as its typed HTTP
    answer. With ``keep_cause=False`` the service error is not chained to it."""
    try:
        yield
    except kind as exc:
        if keep_cause:
            raise exc.to_http() from exc
        raise exc.to_http() from None


def database_busy_error() -> HTTPException:
    """The one answer for a database that stayed locked past the busy timeout."""
    return api_error(
        503,
        "database_busy",
        "The server is busy. Try again in a moment.",
        retryable=True,
        retry_after_s=1,
    )


def server_busy() -> ApiError:
    """The answer to a request whose turn did not come in time."""
    return ApiError(
        503,
        "server_busy",
        "The server is busy. Nothing was changed.",
        retryable=True,
        retry_after_s=5,
    )


def cover_art_not_found() -> HTTPException:
    """The one answer for a picture that is not there."""
    return HTTPException(status_code=404, detail="Cover art not found")


async def database_busy_handler(request: Request, exc: Exception) -> Response:
    """Answer a busy database; any other database fault is raised again, so the
    server logs it and answers its plain 500."""
    if not is_sqlite_busy(exc):
        raise exc
    return await http_exception_handler(request, database_busy_error())
