"""A running app finishes the files an edit left, whatever the audio analysis does."""

import errno
import os
from pathlib import Path
from typing import NoReturn

import pytest

from app.core.owner import ANY_OWNER
from app.services.identity_worker import AudioIdentityWorker
from tests.batch_edit_rig import FileRig, written
from tests.conftest import OpenAppClient


def _refuse(*_paths: object) -> NoReturn:
    raise OSError(errno.EIO, "refused")


@pytest.mark.parametrize("analysis", ["true", "false"], ids=["analysis busy", "analysis off"])
def test_the_files_an_edit_left_are_finished_before_the_waiting_analysis(
    open_app_client: OpenAppClient,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    analysis: str,
) -> None:
    # The analysis never gets to the end of its queue.
    monkeypatch.setattr(AudioIdentityWorker, "run_step", lambda _worker: 3600.0)
    with open_app_client(env={"ENABLE_IDENTITY_WORKER": analysis}) as client:
        rig = FileRig(client, tmp_path, monkeypatch)
        left = [rig.add_file(name) for name in ("Airbag", "Lucky")]
        rig.add_file("Let Down", album="Live")
        with monkeypatch.context() as patch:
            patch.setattr(os, "replace", _refuse)
            assert set(written(rig.write(left, genre="Rock"))) == {t.uuid_id for t in left}
        assert [rig.tags(t) for t in left] == [{}, {}]

        finisher = client.app.state.journal_finisher
        assert finisher.is_alive()
        finisher.run_step()

        assert [rig.tags(t)["genre"] for t in left] == ["Rock", "Rock"]
        assert rig.staged() == []
        assert rig.db.next_identity_work(4_000_000_000, skip={}, owner_id=ANY_OWNER)
    assert not finisher.is_alive()
