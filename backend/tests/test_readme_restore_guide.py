"""The Docker restore in backend/README.md empties nothing before the backup was tested.

Six numbered steps: the backup is tested in step 2, unpacked beside the live
data in step 3, swapped in by moves in step 4, and the old data is removed
only in step 6, after the server ran on the restored data in step 5.
"""

import re
from pathlib import Path

README = Path(__file__).resolve().parent.parent / "README.md"
SECTION = "### Backup and restore"

# `rm` as a command or an entrypoint, not `rmdir` and not docker's `--rm`.
_RM = re.compile(r"(?<![\w-])rm\b[^\n]*")


def _steps() -> dict[int, str]:
    """The commands of each numbered restore step."""
    section = README.read_text(encoding="utf-8").split(SECTION, 1)[1]
    restore = section.split("**Restore**", 1)[1].split("\n- **", 1)[0]
    parts = re.split(r"(?m)^(\d)\. ", restore)
    return {
        int(number): "\n".join(re.findall(r"```sh\n(.*?)```", body, re.S))
        for number, body in zip(parts[1::2], parts[2::2], strict=True)
    }


def test_the_restore_has_six_steps_each_with_a_command() -> None:
    steps = _steps()
    assert sorted(steps) == [1, 2, 3, 4, 5, 6]
    assert all(command.strip() for command in steps.values())


def test_the_backup_is_tested_before_the_data_volume_is_touched() -> None:
    steps = _steps()
    assert steps[1].strip() == "docker compose stop"
    assert "gzip -t /backup/osml-data.tar.gz" in steps[2]
    assert "tar -tzf /backup/osml-data.tar.gz" in steps[2]
    assert "osml_data" not in steps[2]


def test_the_backup_is_unpacked_beside_the_live_data() -> None:
    unpack = _steps()[3]
    assert re.findall(r"-C (\S+)", unpack) == ["/data/restore-new.part"]
    assert "/backup:ro" in unpack


def test_only_the_unpacked_copy_is_removed_before_the_server_runs_again() -> None:
    steps = _steps()
    for number in (1, 2, 4, 5):
        assert _RM.findall(steps[number]) == [], number
    inside_the_copy = steps[3].split("cd /data/restore-new.part", 1)
    assert _RM.findall(inside_the_copy[0]) == ["rm -rf /data/restore-new.part"]
    assert _RM.findall(inside_the_copy[1]) == [
        "rm -rf restore-new restore-new.part restore-old restore-old.part"
    ]


def test_the_swap_moves_the_old_data_aside() -> None:
    swap = _steps()[4]
    assert 'mv -- "$f" restore-old.part/' in swap
    assert "mv restore-old.part restore-old" in swap


def test_the_old_data_is_removed_only_after_the_server_was_started() -> None:
    steps = _steps()
    assert steps[5].strip() == "docker compose up -d"
    assert _RM.findall(steps[6]) == ["rm osml-server -rf /data/restore-old"]
