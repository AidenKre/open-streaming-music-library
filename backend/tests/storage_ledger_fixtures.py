"""The library folder the storage ledger tests reserve space for."""

import pytest


@pytest.fixture
def library_dir(tmp_path):
    path = tmp_path / "music"
    path.mkdir()
    return path
