"""The library folder the storage ledger tests reserve space for."""

from pathlib import Path

import pytest


@pytest.fixture
def library_dir(tmp_path: Path) -> Path:
    path = tmp_path / "music"
    path.mkdir()
    return path
