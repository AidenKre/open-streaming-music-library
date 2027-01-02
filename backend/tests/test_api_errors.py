"""One typed API error envelope helper.

Every new endpoint returns errors as
``{"detail": {"error": "<stable_snake_case_code>", "message": "<human text>",
"retryable": <bool>, ...code-specific fields}}`` built by ``api_error``. It
is a strict superset of the existing ``detail.error`` convention.
"""

from typing import NoReturn

import pytest
from fastapi import FastAPI, HTTPException
from fastapi.testclient import TestClient

from app.core.api_errors import ApiError, api_error


def test_builds_the_envelope_with_extra_fields() -> None:
    exc = api_error(
        409,
        "history_event_conflict",
        "An event with this id already exists with different values.",
        retryable=False,
        conflicting_event_uuids=["a", "b"],
    )
    assert isinstance(exc, HTTPException)
    assert exc.status_code == 409
    assert exc.detail == {
        "error": "history_event_conflict",
        "message": "An event with this id already exists with different values.",
        "retryable": False,
        "conflicting_event_uuids": ["a", "b"],
    }


def test_retryable_is_required_and_kept_as_bool() -> None:
    exc = api_error(503, "database_busy", "Try again.", retryable=True)
    assert exc.detail["retryable"] is True
    with pytest.raises(TypeError):
        api_error(503, "database_busy", "Try again.")  # retryable is keyword-only + required


def test_extra_fields_cannot_override_the_envelope_keys() -> None:
    with pytest.raises(ValueError):
        api_error(400, "bad_request", "m", retryable=False, error="other")


def test_round_trips_through_fastapi_as_detail() -> None:
    app = FastAPI()

    @app.get("/boom", response_model=None)
    def boom() -> NoReturn:
        raise api_error(409, "thing_conflict", "Conflict.", retryable=False, ids=[1])

    with TestClient(app) as client:
        response = client.get("/boom")
    assert response.status_code == 409
    assert response.json() == {
        "detail": {
            "error": "thing_conflict",
            "message": "Conflict.",
            "retryable": False,
            "ids": [1],
        }
    }


def test_a_wait_is_the_same_in_the_body_and_the_header() -> None:
    exc = api_error(503, "turn_not_come", "m", retryable=True, retry_after_s=7)

    assert exc.detail == {
        "error": "turn_not_come",
        "message": "m",
        "retryable": True,
        "retry_after_s": 7,
    }
    assert exc.headers == {"Retry-After": "7"}


def test_an_error_with_a_wait_keeps_its_other_headers() -> None:
    error = ApiError(
        503,
        "turn_not_come",
        "m",
        retryable=True,
        headers={"Cache-Control": "no-store"},
        retry_after_s=9,
    )

    exc = error.to_http()

    assert exc.detail == {
        "error": "turn_not_come",
        "message": "m",
        "retryable": True,
        "retry_after_s": 9,
    }
    assert exc.headers == {"Cache-Control": "no-store", "Retry-After": "9"}
