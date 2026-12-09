"""A per-user cap on receiving transfers (default 1), capped by its
server-wide counterpart and advertised in ``uploads.limits``; a busy transfer
slot answers 503 ``upload_slots_busy`` (retryable, with ``Retry-After``)."""

from typing import NoReturn

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient
from pydantic import ValidationError

from app.config import Settings
from app.services.upload_errors import UploadError, upload_slots_busy
from app.services.upload_limits import effective_upload_limits
from tests.conftest import OpenAppClient

GiB = 1024**3


def _settings(**overrides) -> Settings:
    return Settings(_env_file=None, **overrides)


def _effective(**overrides) -> dict:
    return effective_upload_limits(_settings(**overrides)).model_dump()


@pytest.fixture(autouse=True)
def _no_upload_env(monkeypatch: pytest.MonkeyPatch) -> None:
    for name in ("UPLOAD_MAX_RECEIVES_PER_DEVICE",):
        monkeypatch.delenv(name, raising=False)


def test_the_per_sign_in_setting_defaults_to_four_receives() -> None:
    settings = _settings()

    assert settings.upload_max_receives_per_device == 4


def test_the_per_sign_in_setting_is_read_from_the_environment(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setenv("UPLOAD_MAX_RECEIVES_PER_DEVICE", "2")

    settings = _settings()

    assert settings.upload_max_receives_per_device == 2


def test_the_per_sign_in_limit_must_be_at_least_one() -> None:
    with pytest.raises(ValidationError) as caught:
        _settings(upload_max_receives_per_device=0)
    [error] = caught.value.errors()
    assert (error["loc"], error["type"]) == (
        ("upload_max_receives_per_device",),
        "greater_than_equal",
    )


def test_the_receipt_runtime_counts_per_sign_in_with_the_setting(
    open_app_client: OpenAppClient,
) -> None:
    with open_app_client(env={"UPLOAD_MAX_RECEIVES_PER_DEVICE": "2"}) as client:
        slots = client.app.state.upload_receipt.slots

        assert slots.try_acquire("a" * 64) is not None
        assert slots.try_acquire("a" * 64) is not None
        assert slots.try_acquire("a" * 64) is None
        assert slots.try_acquire("b" * 64) is not None


def test_the_effective_per_sign_in_defaults() -> None:
    limits = _effective()

    assert limits["receives_per_device"] == 4
    assert not {"receives", "receives_per_user"} & set(limits)
    assert "user_staged_quota_bytes" not in limits
    assert (limits["max_batch_bytes"], limits["max_file_bytes"]) == (2 * GiB, None)


def test_the_effective_count_per_sign_in_is_the_setting() -> None:
    limits = _effective(upload_max_receives_per_device=7)

    assert limits["receives_per_device"] == 7


def test_the_byte_caps_follow_their_own_settings_and_not_a_quota() -> None:
    limits = _effective(upload_max_batch_bytes=800, upload_max_file_bytes=900)

    # A batch is its own setting and a file limit is passed through.
    # What a user may store is the ledger's.
    assert {k: limits[k] for k in ("max_batch_bytes", "max_file_bytes")} == {
        "max_batch_bytes": 800,
        "max_file_bytes": 900,
    }
    assert not {"staged_quota_bytes", "user_staged_quota_bytes"} & set(limits)


def test_app_info_advertises_the_transfers_per_device(open_app_client: OpenAppClient) -> None:
    with open_app_client(env={"UPLOAD_MAX_RECEIVES_PER_DEVICE": "3"}) as client:
        limits = client.get("/app/info").json()["uploads"]["limits"]

    assert limits["receives_per_device"] == 3
    assert not {"receives", "receives_per_user"} & set(limits)
    assert not {"staged_quota_bytes", "user_staged_quota_bytes"} & set(limits)


# ── 503 upload_slots_busy ───────────────────────────────────────────────────


def test_slots_busy_is_a_retryable_503_with_retry_after() -> None:
    error = upload_slots_busy(retry_after_s=7)

    assert isinstance(error, UploadError)
    http = error.to_http()
    assert http.status_code == 503
    assert http.detail == {
        "error": "upload_slots_busy",
        "message": http.detail["message"],
        "retryable": True,
        "retry_after_s": 7,
    }
    assert http.detail["message"]
    assert http.headers == {"Retry-After": "7"}


@pytest.mark.parametrize("bad", [0, -1])
def test_slots_busy_needs_a_positive_delay(bad: int) -> None:
    with pytest.raises(ValueError):
        upload_slots_busy(retry_after_s=bad)


def test_slots_busy_reaches_the_client_as_an_sc22_envelope_with_the_header() -> None:
    app = FastAPI()

    @app.put("/probe")
    def probe() -> NoReturn:
        raise upload_slots_busy(retry_after_s=3).to_http()

    response = TestClient(app).put("/probe")

    assert response.status_code == 503
    assert response.headers["Retry-After"] == "3"
    detail = response.json()["detail"]
    assert (detail["error"], detail["retryable"], detail["retry_after_s"]) == (
        "upload_slots_busy",
        True,
        3,
    )
