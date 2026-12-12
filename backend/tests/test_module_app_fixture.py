"""The module's shared app (``module_app_client``) runs without its work
monitor's and its size pass's threads: the monitor's first measurement is
taken once, before the first test, so nothing writes to the database while a
test runs."""

import json

from app.services.work_monitor import WORK_STATUS_KEY
from tests.conftest import AppClient


def test_the_work_monitor_thread_has_ended(module_app_client: AppClient) -> None:
    client = module_app_client
    assert not client.app.state.work_monitor.is_alive()


def test_the_size_pass_thread_has_ended(module_app_client: AppClient) -> None:
    client = module_app_client
    assert not client.app.state.size_pass.is_alive()


def test_the_stored_work_status_exists(module_app_client: AppClient) -> None:
    client = module_app_client
    raw = client.app.state.database.get_setting(WORK_STATUS_KEY)
    assert raw
    assert isinstance(json.loads(raw)["taken_at"], int)
