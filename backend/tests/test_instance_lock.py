"""Single-instance guard.

The backend takes an exclusive ``flock`` on ``APP_DATA_DIR/osml.lock`` before
any migration runs and holds it for the process lifetime. A second process
(or a second ``uvicorn --workers N`` worker) must refuse to start instead of
running startup/migrations concurrently.

flock locks belong to the open file description, so two independent opens in
one test process conflict exactly like two processes would.
"""

import logging
from pathlib import Path

import pytest
from fastapi.testclient import TestClient

from app.core.instance_lock import InstanceLockHeld, acquire_instance_lock
from tests.conftest import ConfigureApp
from tests.rows import must


def test_acquire_creates_lock_file_and_second_acquire_is_refused(tmp_path: Path) -> None:
    first = acquire_instance_lock(tmp_path)
    try:
        assert (tmp_path / "osml.lock").exists()
        with pytest.raises(InstanceLockHeld) as excinfo:
            acquire_instance_lock(tmp_path)
        # The text is shown by the server's traceback as well as by tools: it gives
        # no path and no advice that is untrue when an admin command holds the lock.
        assert "--workers" not in str(excinfo.value)
        assert str(tmp_path) not in str(excinfo.value)
        assert str(excinfo.value) == "Another OSML process holds the data folder's lock."
    finally:
        first.release()


def test_a_refused_acquire_logs_nothing_its_caller_says_it_once(
    tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    # The admin tool prints its own one line; a line logged here as well
    # would reach the tool's standard error as a second one.
    first = acquire_instance_lock(tmp_path)
    try:
        with caplog.at_level(logging.DEBUG), pytest.raises(InstanceLockHeld):
            acquire_instance_lock(tmp_path)
    finally:
        first.release()

    assert caplog.records == []


def test_a_start_refused_by_the_lock_logs_one_error_line(
    tmp_path: Path, configure_app: ConfigureApp, caplog: pytest.LogCaptureFixture
) -> None:
    data_dir = tmp_path / "data"
    data_dir.mkdir()
    other_instance = acquire_instance_lock(data_dir)
    try:
        main = configure_app()
        with caplog.at_level(logging.DEBUG), pytest.raises(InstanceLockHeld), TestClient(main.app):
            pass
    finally:
        other_instance.release()

    refusals = [r for r in caplog.records if "osml.lock" in r.getMessage()]
    assert [r.levelno for r in refusals] == [logging.ERROR]
    # An operator line names the lock, not the folder it lies in.
    assert str(tmp_path) not in refusals[0].getMessage()
    assert str(tmp_path.resolve()) not in refusals[0].getMessage()


def test_release_allows_reacquire(tmp_path: Path) -> None:
    first = acquire_instance_lock(tmp_path)
    first.release()
    second = acquire_instance_lock(tmp_path)
    second.release()


def test_release_is_idempotent(tmp_path: Path) -> None:
    lock = acquire_instance_lock(tmp_path)
    lock.release()
    lock.release()  # must not raise
    acquire_instance_lock(tmp_path).release()


def test_startup_refuses_while_another_instance_holds_the_lock(
    tmp_path: Path, configure_app: ConfigureApp
) -> None:
    data_dir = tmp_path / "data"
    data_dir.mkdir()
    other_instance = acquire_instance_lock(data_dir)
    try:
        main = configure_app()
        with pytest.raises(InstanceLockHeld), TestClient(main.app):
            pass
        # Refused BEFORE migrations: the database was never created.
        assert not (data_dir / "database" / "database.db").exists()
    finally:
        other_instance.release()


def test_running_instance_holds_the_lock_and_shutdown_releases_it(
    tmp_path: Path, configure_app: ConfigureApp
) -> None:
    main = configure_app()
    data_dir = tmp_path / "data"
    with TestClient(main.app), pytest.raises(InstanceLockHeld):
        acquire_instance_lock(data_dir)
    # After shutdown the lock is free again (restart in the same data dir).
    acquire_instance_lock(data_dir).release()


def test_restart_in_same_data_dir_succeeds(tmp_path: Path, configure_app: ConfigureApp) -> None:
    main = configure_app()
    with TestClient(main.app) as c:
        assert c.get("/").status_code == 200
    with TestClient(main.app) as c:
        assert c.get("/").status_code == 200


@pytest.mark.integration
def test_the_lock_is_free_once_a_killed_holder_is_gone(tmp_path: Path) -> None:
    # The kernel drops the flock when the holder dies; nothing has to clean up
    # after it. The child reports "locked" once it holds the lock, then blocks
    # on stdin forever.
    import signal
    import subprocess
    import sys
    from pathlib import Path

    code = (
        "import sys\n"
        "from pathlib import Path\n"
        "from app.core.instance_lock import acquire_instance_lock\n"
        "lock = acquire_instance_lock(Path(sys.argv[1]))\n"
        "print('locked', flush=True)\n"
        "sys.stdin.read()\n"
    )
    holder = subprocess.Popen(
        [sys.executable, "-c", code, str(tmp_path)],
        cwd=Path(__file__).resolve().parents[1],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        text=True,
    )
    try:
        assert must(holder.stdout).readline().strip() == "locked"
        with pytest.raises(InstanceLockHeld):
            acquire_instance_lock(tmp_path)

        holder.send_signal(signal.SIGKILL)
        assert holder.wait(timeout=30) == -signal.SIGKILL
    finally:
        if holder.poll() is None:
            holder.kill()
            holder.wait()
        must(holder.stdin).close()
        must(holder.stdout).close()

    acquire_instance_lock(tmp_path).release()  # no stale lock left behind


def test_a_start_refused_by_the_lock_says_another_process_is_using_the_data_folder(
    tmp_path: Path, configure_app: ConfigureApp, caplog: pytest.LogCaptureFixture
) -> None:
    data_dir = tmp_path / "data"
    data_dir.mkdir()
    other_instance = acquire_instance_lock(data_dir)
    try:
        main = configure_app()
        with caplog.at_level(logging.DEBUG), pytest.raises(InstanceLockHeld), TestClient(main.app):
            pass
    finally:
        other_instance.release()

    errors = [r.getMessage() for r in caplog.records if r.levelno == logging.ERROR]
    assert errors == [
        "Startup refused: another OSML process is using this data folder (it holds "
        "osml.lock): a running server, or an admin command that is still working. Stop "
        "it or wait for it to finish, then start the server again."
    ]
    assert "--workers" not in errors[0]
