"""One version constant, sent as ``User-Agent: OSML/<version>``."""

import tomllib
from pathlib import Path


def test_the_version_constant_equals_the_project_version() -> None:
    from app.version import OSML_VERSION

    pyproject = tomllib.loads(
        (Path(__file__).resolve().parents[1] / "pyproject.toml").read_text(encoding="utf-8")
    )
    assert pyproject["project"]["version"] == OSML_VERSION
