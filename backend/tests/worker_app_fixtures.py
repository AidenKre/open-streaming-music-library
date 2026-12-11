"""Shared parts of the app tests of the background workers: whether the server
instance lock is held, and the stand-in commit worker with its ``fake_commit``
fixture."""

from concurrent.futures import Future
from typing import ClassVar

import pytest

from app.core.instance_lock import InstanceLockHeld, acquire_instance_lock
from app.services import upload_commit as upload_commit_mod


def _lock_is_held(data_dir) -> bool:
    try:
        acquire_instance_lock(data_dir).release()
    except InstanceLockHeld:
        return True
    return False


class FakeCommit:
    instances: ClassVar[list["FakeCommit"]] = []
    events: ClassVar[list[str]] = []

    def __init__(self, database, **kwargs):
        self.kwargs = kwargs
        self.done: Future = Future()
        self.alive = False
        self.join_ends_thread = True
        FakeCommit.instances.append(self)

    def start(self):
        FakeCommit.events.append("commit start")
        self.alive = True

    def request_stop(self):
        FakeCommit.events.append("commit request_stop")

    def wake(self):
        pass

    def join(self, timeout=None):
        FakeCommit.events.append("commit join")
        if self.join_ends_thread:
            self.finish()
        return not self.alive

    def finish(self):
        self.alive = False
        if not self.done.done():
            self.done.set_result(None)

    def stop(self, timeout=None):
        self.request_stop()
        return self.join(timeout)

    def is_alive(self):
        return self.alive


@pytest.fixture
def fake_commit(monkeypatch):
    FakeCommit.instances, FakeCommit.events = [], []
    monkeypatch.setattr(upload_commit_mod, "UploadCommitWorker", FakeCommit)
    return FakeCommit
