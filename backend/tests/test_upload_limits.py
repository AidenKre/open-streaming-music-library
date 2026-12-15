"""Upload limits come from settings with their defaults, and one function turns
them into the values the server really enforces (after caps). Everything
that checks or advertises a limit reads those effective values."""

from typing import NoReturn

import pytest
from pydantic import ValidationError

from app.config import Settings
from app.models.api_return_models import UploadLimitsInfo
from app.services.upload_errors import UploadError
from app.services.upload_limits import effective_upload_limits
from tests.conftest import AppClient, OpenAppClient
from tests.upload_limit_values import EFFECTIVE_DEFAULTS, GiB, MiB

SPEC_DEFAULTS = {
    "upload_max_files_per_batch": 100,
    "upload_max_batch_bytes": 2 * GiB,
    "archive_max_entries": 100_000,
    "archive_max_compression_ratio": 100,
    "upload_max_receives_per_device": 4,
    "storage_free_space_floor_bytes": 256 * MiB,
}


def _settings(**overrides: object) -> Settings:
    return Settings(_env_file=None, **overrides)


def _effective(**overrides: object) -> dict[str, int | None]:
    return effective_upload_limits(_settings(**overrides)).model_dump()


@pytest.fixture(autouse=True)
def _no_upload_env(monkeypatch: pytest.MonkeyPatch) -> None:
    for name in [
        *SPEC_DEFAULTS,
        "upload_max_file_bytes",
        "upload_max_receives",
        "upload_max_receives_per_user",
    ]:
        monkeypatch.delenv(name.upper(), raising=False)


def test_the_settings_default_to_the_spec_values() -> None:
    settings = _settings()

    assert {name: getattr(settings, name) for name in SPEC_DEFAULTS} == SPEC_DEFAULTS


def test_the_per_file_limit_defaults_to_none_and_is_read_from_its_environment_variable(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    assert _settings().upload_max_file_bytes is None

    monkeypatch.setenv("UPLOAD_MAX_FILE_BYTES", "7")

    assert _settings().upload_max_file_bytes == 7


@pytest.mark.parametrize("value", [0, -1])
def test_the_per_file_limit_when_set_must_be_positive(value: int) -> None:
    with pytest.raises(ValidationError) as caught:
        _settings(upload_max_file_bytes=value)

    [error] = caught.value.errors()
    assert (error["loc"], error["type"]) == (("upload_max_file_bytes",), "greater_than_equal")


@pytest.mark.parametrize("name", sorted(SPEC_DEFAULTS))
def test_each_setting_is_read_from_its_environment_variable(
    monkeypatch: pytest.MonkeyPatch, name: str
) -> None:
    monkeypatch.setenv(name.upper(), "7")

    assert getattr(_settings(), name) == 7


@pytest.mark.parametrize("name", sorted(set(SPEC_DEFAULTS) - {"storage_free_space_floor_bytes"}))
@pytest.mark.parametrize("value", [0, -1])
def test_a_limit_must_be_positive(name: str, value: int) -> None:
    with pytest.raises(ValidationError) as caught:
        _settings(**{name: value})

    [error] = caught.value.errors()
    assert (error["loc"], error["type"]) == ((name,), "greater_than_equal")


def test_the_free_space_floor_may_be_zero_but_not_negative() -> None:
    assert _settings(storage_free_space_floor_bytes=0).storage_free_space_floor_bytes == 0
    with pytest.raises(ValidationError) as caught:
        _settings(storage_free_space_floor_bytes=-1)
    [error] = caught.value.errors()
    assert error["type"] == "greater_than_equal"


def test_the_effective_defaults_are_the_spec_values() -> None:
    limits = effective_upload_limits(_settings())

    assert isinstance(limits, UploadLimitsInfo)
    assert limits.model_dump() == EFFECTIVE_DEFAULTS


def test_a_file_limit_is_passed_through_uncapped_by_its_batch() -> None:
    limits = _effective(upload_max_file_bytes=900, upload_max_batch_bytes=500)

    assert (limits["max_file_bytes"], limits["max_batch_bytes"]) == (900, 500)


def test_without_a_file_limit_none_is_passed_through() -> None:
    assert _effective(upload_max_batch_bytes=500)["max_file_bytes"] is None


def test_a_batch_is_its_own_setting_and_does_not_cap_its_files() -> None:
    limits = _effective(upload_max_file_bytes=900, upload_max_batch_bytes=800)

    assert (limits["max_file_bytes"], limits["max_batch_bytes"]) == (900, 800)
    assert "staged_quota_bytes" not in limits


REMOVED_SETTINGS = (
    "upload_max_expanded_member_bytes",
    "upload_max_expanded_bytes_per_batch",
    "upload_max_audio_items_per_batch",
    "upload_max_archive_members",
    "import_archive_max_entries",
    "upload_max_compression_ratio",
)


@pytest.mark.parametrize("name", REMOVED_SETTINGS)
def test_a_removed_archive_setting_is_unknown_to_the_settings(name: str) -> None:
    assert name not in Settings.model_fields
    with pytest.raises(ValidationError):
        _settings(**{name: 5})


def test_the_archive_settings_reach_both_kinds_and_the_advertised_limits() -> None:
    from app.services.upload_zip import archive_limits

    settings = _settings(archive_max_entries=11, archive_max_compression_ratio=7)

    limits = archive_limits(settings)
    advertised = effective_upload_limits(settings)
    assert (limits.max_archive_entries, limits.max_compression_ratio) == (11, 7)
    assert (advertised.max_archive_entries, advertised.max_compression_ratio) == (11, 7)


def test_limits_below_their_caps_are_kept_as_configured() -> None:
    limits = _effective(
        upload_max_files_per_batch=3,
        upload_max_file_bytes=10,
        upload_max_batch_bytes=20,
        archive_max_entries=6,
        archive_max_compression_ratio=7,
        upload_max_receives_per_device=1,
    )

    assert limits == {
        "max_files_per_batch": 3,
        "max_file_bytes": 10,
        "max_batch_bytes": 20,
        "max_archive_entries": 6,
        "max_compression_ratio": 7,
        "receives_per_device": 1,
    }


def test_each_call_returns_its_own_limits() -> None:
    first = effective_upload_limits(_settings())
    first.max_files_per_batch = 1

    assert effective_upload_limits(_settings()).max_files_per_batch == 100


# ── The allocation body cap, the limit messages and the length range ─────────


def _allocation_body(count: int, *, name_length: int = 255, size: int = 10) -> dict:
    import hashlib
    import uuid

    items = [
        {
            "item_uuid": str(uuid.UUID(int=(0xABCDEF << 96) + n, version=4)),
            "filename": str(n).zfill(name_length),
            "byte_length": size,
            "sha256": hashlib.sha256(str(n).encode()).hexdigest(),
        }
        for n in range(count)
    ]
    return {
        "batch_uuid": str(uuid.UUID(int=(0xABCDEF << 96) + (2 << 64), version=4)),
        "items": items,
    }


def test_an_allocation_of_the_configured_file_limit_is_not_refused_by_the_body_cap(
    open_app_client: OpenAppClient,
) -> None:
    body = _allocation_body(2000)

    with open_app_client(env={"UPLOAD_MAX_FILES_PER_BATCH": "2000"}) as client:
        response = client.post("/tracks/uploads", json=body)

    assert response.status_code == 201, response.text[:300]
    assert len(response.json()["items"]) == 2000


def test_the_default_allocation_body_cap_stays_256_kib(app_client: AppClient) -> None:
    response = app_client.post(
        "/tracks/uploads",
        content=b" " * (256 * 1024 + 1),
        headers={"Content-Type": "application/json"},
    )

    assert response.status_code == 413


def test_a_body_far_above_what_the_configured_file_limit_could_need_is_still_refused(
    open_app_client: OpenAppClient,
) -> None:
    with open_app_client(env={"UPLOAD_MAX_FILES_PER_BATCH": "2000"}) as client:
        response = client.post(
            "/tracks/uploads",
            content=b" " * (8 * 1024 * 1024),
            headers={"Content-Type": "application/json"},
        )

    assert response.status_code == 413


def test_the_file_and_batch_limit_messages_use_units() -> None:
    from app.core.byte_sizes import format_bytes
    from app.services.upload_errors import UploadError
    from app.services.upload_limits import effective_upload_limits
    from app.services.uploads import _check_limits

    limits = effective_upload_limits(
        _settings(upload_max_file_bytes=3 * MiB, upload_max_batch_bytes=5 * MiB)
    )

    def refusal(sizes: list[int]) -> UploadError:
        request = type(
            "Request",
            (),
            {
                "items": [
                    type("Item", (), {"byte_length": size, "item_uuid": "u"})() for size in sizes
                ]
            },
        )()
        with pytest.raises(UploadError) as caught:
            _check_limits(limits, request)
        return caught.value

    too_big = refusal([4 * MiB + 512 * 1024])
    assert format_bytes(3 * MiB) in too_big.message
    assert "3145728" not in too_big.message
    assert too_big.extra["limit_value"] == 3 * MiB

    too_many = refusal([2 * MiB, 2 * MiB, 2 * MiB])
    assert format_bytes(6 * MiB) in too_many.message
    assert format_bytes(5 * MiB) in too_many.message
    assert "6291456" not in too_many.message and "5242880" not in too_many.message
    assert too_many.extra["limit_value"] == 5 * MiB


def test_a_byte_length_beyond_a_signed_64_bit_integer_is_422_for_an_allocation(
    app_client: AppClient,
) -> None:
    body = _allocation_body(1, size=2**63)

    response = app_client.post("/tracks/uploads", json=body)

    assert response.status_code == 422
    assert isinstance(response.json()["detail"], list)


def test_the_largest_signed_64_bit_byte_length_passes_the_model() -> None:
    from app.models.uploads import AllocationItem, KnownFileIn

    assert (
        AllocationItem(**_allocation_body(1, size=2**63 - 1)["items"][0]).byte_length == 2**63 - 1
    )
    assert KnownFileIn(sha256="a" * 64, byte_length=2**63 - 1).byte_length == 2**63 - 1


def _batch_refusal(limits: UploadLimitsInfo, sizes: list[int]) -> UploadError:
    from app.services.upload_errors import UploadError
    from app.services.uploads import _check_limits

    request = type(
        "Request",
        (),
        {"items": [type("Item", (), {"byte_length": size, "item_uuid": "u"})() for size in sizes]},
    )()
    with pytest.raises(UploadError) as caught:
        _check_limits(limits, request)
    return caught.value


@pytest.mark.parametrize("excess, shown", [(1, "1 byte"), (MiB, "1.0 MB")])
def test_a_batch_message_shows_an_excess_that_the_rounded_figures_hide(
    excess: int, shown: str
) -> None:
    limit = 3 * GiB
    limits = effective_upload_limits(
        _settings(upload_max_batch_bytes=limit, upload_max_file_bytes=limit)
    )

    refusal = _batch_refusal(limits, [limit // 2, limit - limit // 2 + excess])

    assert shown in refusal.message
    assert refusal.extra["limit_value"] == limit


def test_a_batch_message_with_distinct_rounded_figures_says_no_more() -> None:
    limits = effective_upload_limits(_settings(upload_max_batch_bytes=3 * MiB))

    refusal = _batch_refusal(limits, [2 * MiB, 2 * MiB])

    assert refusal.message == "This upload totals 4.0 MB; the limit is 3.0 MB."


def test_a_limit_of_one_byte_does_not_read_as_zero() -> None:
    limits = effective_upload_limits(_settings(upload_max_batch_bytes=1))

    refusal = _batch_refusal(limits, [1, 1])

    assert "1 byte" in refusal.message


def test_a_declared_length_far_above_the_cap_is_refused_before_the_body_is_read() -> None:
    import asyncio
    from types import SimpleNamespace

    from fastapi import HTTPException
    from starlette.requests import Request

    from app.routers.uploads import _allocation_body

    async def receive() -> NoReturn:
        raise AssertionError("the body was read")

    app = SimpleNamespace(state=SimpleNamespace(settings=_settings()))
    scope = {
        "type": "http",
        "method": "POST",
        "path": "/tracks/uploads",
        "query_string": b"",
        "app": app,
        "headers": [(b"content-length", str(10**12).encode())],
    }

    with pytest.raises(HTTPException) as caught:
        asyncio.run(_allocation_body(Request(scope, receive)))

    assert caught.value.status_code == 413
    assert caught.value.detail["error"] == "request_too_large"
