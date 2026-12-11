"""The project's pytest settings that keep the disk from filling up."""

import pytest


def test_only_a_failed_tests_temp_folder_is_kept(request: pytest.FixtureRequest) -> None:
    assert request.config.getini("tmp_path_retention_policy") == "failed"
    assert request.config.getini("tmp_path_retention_count") == "1"
