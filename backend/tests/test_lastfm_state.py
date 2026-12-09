"""The Last.fm server state is held in memory and thread-safe. ``off`` is the
operator's decision; ``stopped`` is entered for an invalid configuration or at
run time, with the cause logged at ERROR on the operator logger, and lasts
until a restart."""

import logging
import threading
from collections.abc import Callable
from pathlib import Path

import pytest

from app.config import Settings
from app.core.operator_log import operator_logger
from app.services.lastfm_config import LastfmConfig
from app.services.lastfm_state import LastfmService, LastfmState, start_lastfm
from tests import lastfm_secrets as planted
from tests.lastfm_fake import make_config
from tests.lastfm_routes import clean_env
from tests.lastfm_secrets import assert_no_secret, valid_env
from tests.rows import must

OPERATOR = operator_logger.name
SettingsFromEnv = Callable[[dict[str, str]], Settings]


def _errors(caplog: pytest.LogCaptureFixture) -> list[logging.LogRecord]:
    return [r for r in caplog.records if r.levelno >= logging.ERROR]


@pytest.fixture
def settings_from_env(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> SettingsFromEnv:
    monkeypatch.chdir(tmp_path)

    def _build(env: dict[str, str]) -> Settings:
        clean_env(monkeypatch)
        for name, value in env.items():
            monkeypatch.setenv(name, value)
        return Settings(_env_file=None)

    return _build


# ── the holder ──────────────────────────────────────────────────────────────


def test_the_three_values_are_the_client_strings() -> None:
    assert [s.value for s in LastfmService] == ["off", "running", "stopped"]


def test_running_holds_itsmake_config() -> None:
    config = make_config()
    state = LastfmState(LastfmService.RUNNING, config)
    assert state.service is LastfmService.RUNNING
    assert state.is_running
    assert state.config is config


def test_stop_moves_running_to_stopped_and_logs_the_cause_once(
    caplog: pytest.LogCaptureFixture,
) -> None:
    caplog.set_level(logging.DEBUG)
    state = LastfmState(LastfmService.RUNNING, make_config())

    assert state.stop("Last.fm rejected the API key (error 10)") is True
    assert state.stop("ten rejected scrobble requests in a row") is False

    assert state.service is LastfmService.STOPPED
    assert not state.is_running
    errors = _errors(caplog)
    assert len(errors) == 1
    assert errors[0].name == OPERATOR
    assert "Last.fm rejected the API key (error 10)" in errors[0].getMessage()
    assert "stopped" in errors[0].getMessage()


def test_off_never_becomes_stopped(caplog: pytest.LogCaptureFixture) -> None:
    caplog.set_level(logging.DEBUG)
    state = LastfmState(LastfmService.OFF, None)

    assert state.stop("anything") is False

    assert state.service is LastfmService.OFF
    assert _errors(caplog) == []


def test_concurrent_stops_change_the_state_once_and_log_once(
    caplog: pytest.LogCaptureFixture,
) -> None:
    caplog.set_level(logging.DEBUG)
    state = LastfmState(LastfmService.RUNNING, make_config())
    barrier = threading.Barrier(32, timeout=10)
    results = []
    lock = threading.Lock()

    def worker(i: int) -> None:
        barrier.wait()
        changed = state.stop(f"cause {i}")
        with lock:
            results.append(changed)

    threads = [threading.Thread(target=worker, args=(i,)) for i in range(32)]
    for t in threads:
        t.start()
    for t in threads:
        t.join(timeout=10)

    assert not any(t.is_alive() for t in threads)  # a hang fails here, no thread leaks on
    assert results.count(True) == 1
    assert len(results) == 32
    assert len(_errors(caplog)) == 1
    assert state.service is LastfmService.STOPPED


def test_the_holder_never_shows_secrets() -> None:
    state = LastfmState(LastfmService.RUNNING, make_config())
    assert_no_secret(repr(state), "repr(LastfmState)")
    assert_no_secret(str(state), "str(LastfmState)")


# ── start_lastfm: resolve, log, hold ────────────────────────────────────────


def test_default_starts_off_and_quiet(
    settings_from_env: SettingsFromEnv,
    caplog: pytest.LogCaptureFixture,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    caplog.set_level(logging.DEBUG)
    # A complete configuration left in the process environment must not reach
    # the settings: building them starts from a clean environment.
    for name, value in valid_env().items():
        monkeypatch.setenv(name, value)

    state = start_lastfm(settings_from_env({}))
    assert state.service is LastfmService.OFF
    assert state.config is None
    assert [r for r in caplog.records if r.levelno >= logging.WARNING] == []


def test_a_non_boolean_switch_starts_off_with_an_error_naming_it(
    settings_from_env: SettingsFromEnv, caplog: pytest.LogCaptureFixture
) -> None:
    caplog.set_level(logging.DEBUG)
    value = "planted-not-a-bool"

    state = start_lastfm(settings_from_env(valid_env(LASTFM_ENABLED=value)))

    assert state.service is LastfmService.OFF
    assert state.config is None
    errors = _errors(caplog)
    assert len(errors) == 1
    assert errors[0].name == OPERATOR
    assert "LASTFM_ENABLED" in errors[0].getMessage()
    assert_no_secret(caplog.text, "captured logs", secrets=[value, *planted.ALL])


def test_an_invalid_configuration_starts_stopped_with_an_error_naming_the_setting(
    settings_from_env: SettingsFromEnv, caplog: pytest.LogCaptureFixture
) -> None:
    caplog.set_level(logging.DEBUG)
    bad_key = planted.API_KEY + "Z"

    state = start_lastfm(settings_from_env(valid_env(LASTFM_API_KEY=bad_key)))

    assert state.service is LastfmService.STOPPED
    assert state.config is None
    errors = _errors(caplog)
    assert len(errors) == 1
    assert errors[0].name == OPERATOR
    assert "LASTFM_API_KEY" in errors[0].getMessage()
    assert_no_secret(caplog.text, "captured logs", secrets=[bad_key, *planted.ALL])


def test_a_valid_configuration_starts_running(
    settings_from_env: SettingsFromEnv, caplog: pytest.LogCaptureFixture
) -> None:
    caplog.set_level(logging.DEBUG)

    state = start_lastfm(settings_from_env(valid_env()))

    assert state.service is LastfmService.RUNNING
    assert isinstance(state.config, LastfmConfig)
    assert _errors(caplog) == []
    assert_no_secret(caplog.text, "captured logs")


def test_the_simulator_seam_warns_at_startup(
    settings_from_env: SettingsFromEnv, caplog: pytest.LogCaptureFixture
) -> None:
    caplog.set_level(logging.DEBUG)

    state = start_lastfm(
        settings_from_env(valid_env(OSML_INSECURE_LASTFM_API_URL="http://127.0.0.1:8123/2.0/"))
    )

    assert state.service is LastfmService.RUNNING
    warnings = [r for r in caplog.records if r.levelno == logging.WARNING]
    assert len(warnings) == 1
    assert warnings[0].name == OPERATOR
    assert "OSML_INSECURE_LASTFM_API_URL" in warnings[0].getMessage()
    assert_no_secret(caplog.text, "captured logs")


def test_a_refused_simulator_url_starts_stopped(
    settings_from_env: SettingsFromEnv, caplog: pytest.LogCaptureFixture
) -> None:
    caplog.set_level(logging.DEBUG)

    state = start_lastfm(
        settings_from_env(valid_env(OSML_INSECURE_LASTFM_API_URL="http://10.0.0.1"))
    )

    assert state.service is LastfmService.STOPPED
    assert "OSML_INSECURE_LASTFM_API_URL" in _errors(caplog)[0].getMessage()
    assert "10.0.0.1" not in caplog.text


# ── LASTFM_APP_NAME at startup ──────────────────────────────────────────────


@pytest.mark.parametrize("value", ["planted-app-name\x01", "planted-app-name" + "z" * 120])
def test_a_bad_app_name_is_ignored_with_one_warning_naming_the_setting(
    settings_from_env: SettingsFromEnv, caplog: pytest.LogCaptureFixture, value: str
) -> None:
    # Ignored with a warning, never stopped.
    caplog.set_level(logging.DEBUG)

    state = start_lastfm(settings_from_env(valid_env(LASTFM_APP_NAME=value)))

    assert state.service is LastfmService.RUNNING
    assert state.config is not None and state.config.app_name is None
    assert _errors(caplog) == []
    warnings = [r for r in caplog.records if r.levelno == logging.WARNING]
    assert len(warnings) == 1
    assert warnings[0].name == OPERATOR
    message = warnings[0].getMessage()
    assert "LASTFM_APP_NAME" in message
    assert "ignored" in message
    assert "planted-app-name" not in caplog.text
    assert_no_secret(caplog.text, "captured logs", secrets=[value, *planted.ALL])


def test_a_valid_app_name_starts_running_and_is_never_logged(
    settings_from_env: SettingsFromEnv, caplog: pytest.LogCaptureFixture
) -> None:
    caplog.set_level(logging.DEBUG)

    state = start_lastfm(settings_from_env(valid_env(LASTFM_APP_NAME="Planted App Name 7")))

    assert state.service is LastfmService.RUNNING
    assert must(state.config).app_name == "Planted App Name 7"
    assert [r for r in caplog.records if r.levelno >= logging.WARNING] == []
    assert "Planted App Name 7" not in caplog.text
