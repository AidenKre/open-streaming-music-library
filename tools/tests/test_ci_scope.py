"""tools/ci_scope.py: which macOS jobs a pull request needs, with git faked."""

from __future__ import annotations

import re
import subprocess
from collections.abc import Sequence
from pathlib import Path

import pytest

from tools import ci_scope

REPO = Path(__file__).resolve().parents[2]
SERVER_ONLY = "backend/app/routers/uploads.py"
MAC_ONLY = "backend/app/core/durable_fs.py"


class FakeGit:
    def __init__(self, changed: Sequence[str] | None) -> None:
        self.changed = changed
        self.calls: list[list[str]] = []

    def __call__(self, args: Sequence[str]) -> subprocess.CompletedProcess[str]:
        self.calls.append(list(args))
        if self.changed is None:
            return subprocess.CompletedProcess(args, 128, "", "fatal: bad revision")
        if args[0] == "merge-base":
            return subprocess.CompletedProcess(args, 0, "fork-point\n", "")
        return subprocess.CompletedProcess(args, 0, "".join(f"{n}\0" for n in self.changed), "")


def put(root: Path, name: str, text: str = "x = 1\n") -> None:
    path = root / name
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)


@pytest.fixture
def root(tmp_path: Path) -> Path:
    put(tmp_path, SERVER_ONLY)
    put(tmp_path, MAC_ONLY)
    put(tmp_path, "frontend/test/helpers/keys.dart", "File('../backend/tests/contracts/k.json');\n")
    put(tmp_path, "frontend/test/models/keys_test.dart", "import '../helpers/keys.dart';\n")
    put(tmp_path, "frontend/test/sql_test.dart", 'File("../backend/app/database/init.sql");\n')
    put(tmp_path, "frontend/test/ui/page_test.dart", "import 'package:frontend/ui.dart';\n")
    return tmp_path


def run(root: Path, *changed: str, event: str = "pull_request") -> ci_scope.Scope:
    return ci_scope.scope(event, "origin/main", root, FakeGit(changed))


def test_the_diff_is_the_whole_pull_request_with_deletions_and_both_sides_of_a_rename() -> None:
    git = FakeGit(["a.py", "b.py"])
    assert ci_scope.changed_files("origin/main", git) == ["a.py", "b.py"]
    assert git.calls == [
        ["merge-base", "origin/main", "HEAD"],
        ["diff", "-z", "--name-only", "--no-renames", "fork-point", "HEAD"],
    ]


def test_a_push_checks_everything_without_asking_git(root: Path) -> None:
    git = FakeGit(["README.md"])
    found = ci_scope.scope("push", "origin/main", root, git)
    assert (found.frontend, found.backend_macos) == ("mac", "mac")
    assert git.calls == []


@pytest.mark.parametrize("changed", [None, []], ids=["git-failed", "nothing-changed"])
def test_a_diff_it_cannot_use_checks_everything(root: Path, changed: list[str] | None) -> None:
    found = ci_scope.scope("pull_request", "origin/main", root, FakeGit(changed))
    assert (found.frontend, found.backend_macos) == ("mac", "mac")


@pytest.mark.parametrize("name", sorted(ci_scope.RUN_ALL))
def test_a_change_to_the_checks_themselves_checks_everything(root: Path, name: str) -> None:
    found = run(root, "README.md", name)
    assert (found.frontend, found.backend_macos) == ("mac", "mac")


def test_a_change_to_an_action_of_the_workflows_checks_everything(root: Path) -> None:
    found = run(root, "README.md", ".github/actions/dart-codegen/action.yml")
    assert (found.frontend, found.backend_macos) == ("mac", "mac")


def test_every_local_action_the_checks_use_is_under_the_listed_folders() -> None:
    workflow = (REPO / ".github/workflows/checks.yml").read_text()
    used = re.findall(r"uses: \./(\S+)", workflow)
    assert used
    assert all(f"{name}/".startswith(ci_scope.RUN_ALL_DIRS) for name in used)


def test_every_module_of_the_check_script_is_one_of_the_checks_themselves() -> None:
    modules = {f"tools/{path.name}" for path in (REPO / "tools").glob("check_*.py")}
    assert modules
    assert modules <= ci_scope.RUN_ALL


def test_a_change_outside_the_app_and_the_server_needs_no_mac(root: Path) -> None:
    found = run(root, "README.md", "tools/floor_guard.py", ".github/workflows/guard.yml")
    assert found == ci_scope.Scope("none", "none", (), found.reasons)
    assert all("without a Mac" in r for r in found.reasons)


def test_an_app_change_runs_the_app_job_on_a_mac(root: Path) -> None:
    found = run(root, "frontend/lib/main.dart")
    assert (found.frontend, found.backend_macos, found.contract_tests) == ("mac", "none", ())


def test_a_server_change_runs_the_app_tests_that_read_server_files_on_linux(root: Path) -> None:
    found = run(root, SERVER_ONLY)
    assert (found.frontend, found.backend_macos) == ("contracts", "none")
    assert found.contract_tests == ("test/models/keys_test.dart", "test/sql_test.dart")


def test_a_server_change_with_no_such_tests_found_runs_the_app_job_on_a_mac(root: Path) -> None:
    (root / "frontend/test/helpers/keys.dart").write_text("// moved\n")
    (root / "frontend/test/sql_test.dart").write_text("// moved\n")
    found = run(root, SERVER_ONLY)
    assert (found.frontend, found.contract_tests) == ("mac", ())


def test_a_test_path_with_a_space_runs_the_app_job_on_a_mac(root: Path) -> None:
    put(root, "frontend/test/a b_test.dart", "File('../backend/x');\n")
    assert run(root, SERVER_ONLY).frontend == "mac"


@pytest.mark.parametrize(
    "name",
    [MAC_ONLY, "backend/uv.lock", "backend/tests/conftest.py", "backend/tests/test_import_dirs.py"],
)
def test_a_listed_server_file_runs_backend_macos_on_a_mac(root: Path, name: str) -> None:
    found = run(root, name)
    assert (found.frontend, found.backend_macos) == ("contracts", "mac")


def test_a_deleted_listed_file_still_counts(root: Path) -> None:
    (root / MAC_ONLY).unlink()
    assert run(root, MAC_ONLY).backend_macos == "mac"


@pytest.mark.parametrize(
    "text", ["if sys.platform == 'darwin':\n", "os.path.samefile(a, b)\n", "n.casefold()\n"]
)
def test_unlisted_server_code_that_names_the_platform_runs_on_a_mac(root: Path, text: str) -> None:
    put(root, "backend/app/services/new_module.py", text)
    assert run(root, "backend/app/services/new_module.py").backend_macos == "mac"


def test_a_marker_outside_the_server_code_does_not_count(root: Path) -> None:
    put(root, "backend/scripts/tool.py", "sys.platform\n")
    assert run(root, "backend/scripts/tool.py").backend_macos == "none"


def test_an_unreadable_file_checks_everything(root: Path) -> None:
    (root / SERVER_ONLY).write_bytes(b"\xff\xfe")
    found = run(root, SERVER_ONLY)
    assert (found.frontend, found.backend_macos) == ("mac", "mac")


def test_main_appends_the_outputs_and_the_summary(
    root: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    monkeypatch.chdir(root)
    monkeypatch.setattr(ci_scope, "run_git", FakeGit([SERVER_ONLY]))
    (root / "out").write_text("before=1\n")
    code = ci_scope.main(
        ["--event", "pull_request", "--base", "origin/main", "--output", "out", "--summary", "sum"]
    )
    assert code == 0
    assert (root / "out").read_text() == (
        "before=1\nfrontend=contracts\nbackend_macos=none\n"
        "contract_tests=test/models/keys_test.dart test/sql_test.dart\n"
    )
    assert "without a Mac" in (root / "sum").read_text()
    assert "frontend=contracts" in capsys.readouterr().out


def test_every_listed_file_exists() -> None:
    missing = sorted(n for n in ci_scope.MAC_SERVER if not (REPO / n).is_file())
    assert missing == []


def test_the_list_holds_every_test_file_backend_macos_runs() -> None:
    workflow = (REPO / ".github/workflows/checks.yml").read_text()
    job = workflow[workflow.index("  backend-macos:") :]
    runs = {f"backend/{name}" for name in re.findall(r"tests/test_\w+\.py", job)}
    assert runs
    assert runs <= ci_scope.MAC_SERVER
