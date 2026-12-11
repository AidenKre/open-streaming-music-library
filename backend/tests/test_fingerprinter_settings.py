"""The fingerprinter is chosen by ``AUDIO_FINGERPRINT_BACKEND=auto|fpcalc|ffmpeg|off``
(default ``auto``) with an optional ``FPCALC_PATH``."""

from pathlib import Path

import pytest
from pydantic import ValidationError

from app.config import Settings

_ENV = ("AUDIO_FINGERPRINT_BACKEND", "FPCALC_PATH", "FPCALC_TIMEOUT_S")


@pytest.fixture(autouse=True)
def _clean_env(monkeypatch: pytest.MonkeyPatch) -> None:
    for var in _ENV:
        monkeypatch.delenv(var, raising=False)


def test_defaults_are_auto_with_no_fpcalc_path() -> None:
    settings = Settings(_env_file=None)

    assert settings.audio_fingerprint_backend == "auto"
    assert settings.fpcalc_path is None
    assert settings.fpcalc_timeout_s > 0


@pytest.mark.parametrize("mode", ["auto", "fpcalc", "ffmpeg", "off"])
def test_every_documented_mode_is_accepted_from_the_environment(
    monkeypatch: pytest.MonkeyPatch, mode: str
) -> None:
    monkeypatch.setenv("AUDIO_FINGERPRINT_BACKEND", mode)

    assert Settings(_env_file=None).audio_fingerprint_backend == mode


@pytest.mark.parametrize("mode", ["", "chromaprint", "FFMPEG-chromaprint", "none"])
def test_an_unknown_mode_is_rejected(monkeypatch: pytest.MonkeyPatch, mode: str) -> None:
    monkeypatch.setenv("AUDIO_FINGERPRINT_BACKEND", mode)

    with pytest.raises(ValidationError):
        Settings(_env_file=None)


def test_fpcalc_path_and_timeout_come_from_the_environment(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    monkeypatch.setenv("FPCALC_PATH", str(tmp_path / "bin" / "fpcalc"))
    monkeypatch.setenv("FPCALC_TIMEOUT_S", "12.5")

    settings = Settings(_env_file=None)

    assert settings.fpcalc_path == tmp_path / "bin" / "fpcalc"
    assert settings.fpcalc_timeout_s == 12.5


@pytest.mark.parametrize("blank", ["", "   "])
def test_a_blank_fpcalc_path_means_unset(monkeypatch: pytest.MonkeyPatch, blank: str) -> None:
    monkeypatch.setenv("FPCALC_PATH", blank)

    assert Settings(_env_file=None).fpcalc_path is None


@pytest.mark.parametrize("timeout", ["0", "-1"])
def test_a_non_positive_timeout_is_rejected(monkeypatch: pytest.MonkeyPatch, timeout: str) -> None:
    monkeypatch.setenv("FPCALC_TIMEOUT_S", timeout)

    with pytest.raises(ValidationError):
        Settings(_env_file=None)
