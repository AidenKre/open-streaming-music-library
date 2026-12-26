"""Configured directories are absolute after loading, so stored file paths
and journal paths are absolute and recovery's string compares stay valid."""

from pathlib import Path

import pytest
from pydantic import ValidationError

from app.config import Settings
from tests.cli_fixtures import cli_settings

_DIRS = {
    "IMPORT_DIR": "import_dir",
    "MUSIC_LIBRARY_DIR": "music_library_dir",
    "APP_DATA_DIR": "app_data_dir",
    "USER_IMPORT_DIR": "user_import_dir",
}


@pytest.fixture
def in_tmp(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    monkeypatch.chdir(tmp_path)
    for var in _DIRS:
        monkeypatch.delenv(var, raising=False)
    return tmp_path


def test_relative_directories_resolve_against_the_working_directory(
    in_tmp: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    for var in _DIRS:
        monkeypatch.setenv(var, f"./nested/../{var.lower()}")

    settings = Settings(_env_file=None)

    for var, field in _DIRS.items():
        value = getattr(settings, field)
        assert value.is_absolute()
        assert value == in_tmp / var.lower()


def test_default_directories_are_absolute(in_tmp: Path) -> None:
    settings = Settings(_env_file=None)

    assert settings.import_dir == in_tmp / "import"
    assert settings.music_library_dir == in_tmp / "music"
    assert settings.app_data_dir == in_tmp / "data"
    assert settings.user_import_dir == in_tmp / "import-users"


def test_the_listen_address_is_not_a_setting() -> None:
    # uvicorn's --host and --port choose where the server listens.
    assert not {"host", "port", "debug"} & set(Settings.model_fields)


@pytest.mark.parametrize("var", ["WORK_POOL_MAX_SLOTS", "WORK_POOL_SLOTS"])
def test_work_pool_settings_refuse_zero(
    in_tmp: Path, monkeypatch: pytest.MonkeyPatch, var: str
) -> None:
    monkeypatch.setenv(var, "0")

    with pytest.raises(ValidationError) as caught:
        Settings(_env_file=None)

    assert [error["loc"] for error in caught.value.errors()] == [(var.lower(),)]
    assert caught.value.errors()[0]["type"] == "greater_than_equal"


def test_work_pool_settings_default_to_none(in_tmp: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.delenv("WORK_POOL_MAX_SLOTS", raising=False)
    monkeypatch.delenv("WORK_POOL_SLOTS", raising=False)

    settings = Settings(_env_file=None)

    assert settings.work_pool_max_slots is None
    assert settings.work_pool_slots is None


def test_work_pool_settings_are_read_from_the_environment(
    in_tmp: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setenv("WORK_POOL_MAX_SLOTS", "4")
    monkeypatch.setenv("WORK_POOL_SLOTS", "2")

    settings = Settings(_env_file=None)

    assert settings.work_pool_max_slots == 4
    assert settings.work_pool_slots == 2


def test_the_prefetch_threads_are_unset_by_default(
    in_tmp: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.delenv("ENCODED_CACHE_PREFETCH_WORKERS", raising=False)

    assert Settings(_env_file=None).encoded_cache_prefetch_workers is None


def test_the_prefetch_threads_refuse_zero(in_tmp: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("ENCODED_CACHE_PREFETCH_WORKERS", "0")

    with pytest.raises(ValidationError) as caught:
        Settings(_env_file=None)

    assert [error["loc"] for error in caught.value.errors()] == [
        ("encoded_cache_prefetch_workers",)
    ]
    assert caught.value.errors()[0]["type"] == "greater_than_equal"


def test_the_prefetch_threads_are_read_from_the_environment(
    in_tmp: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setenv("ENCODED_CACHE_PREFETCH_WORKERS", "3")

    assert Settings(_env_file=None).encoded_cache_prefetch_workers == 3


def test_the_default_storage_limit_is_100_gib(
    in_tmp: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.delenv("STORAGE_LIMIT_DEFAULT_BYTES", raising=False)

    assert Settings(_env_file=None).storage_limit_default_bytes == 107374182400


@pytest.mark.parametrize(
    ("text", "expected"),
    [("none", None), ("500G", 500 * 1024**3), (" 1.5T ", int(1.5 * 1024**4)), ("4096", 4096)],
)
def test_the_storage_limit_default_is_read_by_the_size_parser(
    in_tmp: Path, monkeypatch: pytest.MonkeyPatch, text: str, expected: int | None
) -> None:
    monkeypatch.setenv("STORAGE_LIMIT_DEFAULT_BYTES", text)

    assert Settings(_env_file=None).storage_limit_default_bytes == expected


@pytest.mark.parametrize("text", ["0", "abc", "10GB", "-1"])
def test_a_storage_limit_default_that_is_not_a_size_stops_settings(
    in_tmp: Path, monkeypatch: pytest.MonkeyPatch, text: str
) -> None:
    monkeypatch.setenv("STORAGE_LIMIT_DEFAULT_BYTES", text)

    with pytest.raises(ValidationError) as caught:
        Settings(_env_file=None)

    assert [error["loc"] for error in caught.value.errors()] == [("storage_limit_default_bytes",)]


@pytest.mark.parametrize("name", ["UPLOAD_STAGED_QUOTA_BYTES", "UPLOAD_USER_STAGED_QUOTA_BYTES"])
def test_an_env_file_naming_a_removed_setting_stops_settings(
    in_tmp: Path, monkeypatch: pytest.MonkeyPatch, name: str
) -> None:
    scratch_env = in_tmp / "scratch.env"
    scratch_env.write_text(f"{name}=1000\n")
    monkeypatch.delenv(name, raising=False)

    with pytest.raises(ValidationError) as caught:
        Settings(_env_file=scratch_env)

    assert "Extra inputs are not permitted" in str(caught.value)
    assert name.lower() in str(caught.value)


@pytest.mark.parametrize("name", ["UPLOAD_STAGED_QUOTA_BYTES", "UPLOAD_USER_STAGED_QUOTA_BYTES"])
def test_an_environment_variable_naming_a_removed_setting_is_ignored(
    in_tmp: Path, monkeypatch: pytest.MonkeyPatch, name: str
) -> None:
    monkeypatch.setenv(name, "1000")

    settings = Settings(_env_file=None)

    assert name.lower() not in Settings.model_fields
    assert not hasattr(settings, name.lower())


@pytest.mark.parametrize("name", ["UPLOAD_MAX_RECEIVES", "UPLOAD_MAX_RECEIVES_PER_USER"])
def test_the_server_wide_and_per_user_receive_counts_are_no_longer_settings(
    in_tmp: Path, monkeypatch: pytest.MonkeyPatch, name: str
) -> None:
    monkeypatch.setenv(name, "3")

    settings = Settings(_env_file=None)

    assert name.lower() not in Settings.model_fields
    assert not hasattr(settings, name.lower())
    assert Settings.model_fields["upload_max_receives_per_device"].default == 4


@pytest.mark.parametrize("value", ["0", "-1", "inf"])
def test_the_encoded_cache_size_must_be_a_finite_number_above_zero(
    in_tmp: Path, monkeypatch: pytest.MonkeyPatch, value: str
) -> None:
    monkeypatch.setenv("ENCODED_CACHE_SIZE_GB", value)

    with pytest.raises(ValidationError) as caught:
        Settings(_env_file=None)

    assert [error["loc"] for error in caught.value.errors()] == [("encoded_cache_size_gb",)]


def test_a_half_gigabyte_encoded_cache_is_accepted(
    in_tmp: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setenv("ENCODED_CACHE_SIZE_GB", "0.5")

    assert Settings(_env_file=None).encoded_cache_size_gb == 0.5


def test_pre_encoding_leaves_its_reserve_free_on_top_of_the_floor_of_uploads(
    tmp_path: Path,
) -> None:
    settings = cli_settings(
        tmp_path,
        storage_free_space_floor_bytes=3 * 1024**3,
        pre_encode_free_space_reserve_bytes=2 * 1024**3,
    )

    assert settings.pre_encode_free_space_floor_bytes == 5 * 1024**3


def test_pre_encoding_refuses_a_reserve_too_small_for_uploads(tmp_path: Path) -> None:
    with pytest.raises(ValidationError) as caught:
        cli_settings(tmp_path, pre_encode_free_space_reserve_bytes=1024**3 - 1)

    assert [(error["loc"], error["type"]) for error in caught.value.errors()] == [
        (("pre_encode_free_space_reserve_bytes",), "greater_than_equal")
    ]
