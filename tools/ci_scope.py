"""Which macOS jobs of the checks workflow a pull request needs, and whether it needs
the server jobs.

Usage: ci_scope.py --event NAME --base REF [--output FILE] [--summary FILE]

Compares the merge base of REF and HEAD with HEAD and prints, and appends to
--output (the step's GitHub outputs):
  frontend=mac|contracts|none   the app's checks in full, on Linux, and its macOS
                                build on a Mac; only the app tests that read server
                                files, on Linux; or nothing
  backend_macos=mac|none        the server tests that need macOS
  contract_tests=PATHS          those app tests, from frontend/, space-separated
  server=run|none               the backend and large-archive jobs' steps, or none
                                when every changed file is documentation
--summary gets the same decision in Markdown. Anything it cannot read runs on the Mac,
and runs the server jobs.
"""

from __future__ import annotations

import argparse
import re
import subprocess
import sys
from collections.abc import Callable, Sequence
from pathlib import Path
from typing import NamedTuple

MAC = "mac"
CONTRACTS = "contracts"
NONE = "none"
RUN = "run"

RUN_ALL = frozenset(
    {
        ".github/workflows/checks.yml",
        "Makefile",
        "tools/check.py",
        "tools/check_codegen.py",
        "tools/check_coverage.py",
        "tools/check_git.py",
        "tools/check_select.py",
        "tools/check_session.py",
        "tools/ci_scope.py",
        "tools/tests/test_ci_scope.py",
    }
)

# The workflows' own actions are part of the checks too.
RUN_ALL_DIRS = (".github/actions/",)

# Documentation: a Markdown file outside the server, the tools, the workflows and the
# files built into the app, other than the rules file the floor guard reads.
# tools/tests/test_ci_scope.py lists every server, tool and app source file that names a
# .md file, and checks that what it reads is not documentation here.
NOT_DOCUMENTATION_DIRS = ("backend/", "frontend/assets/", "tools/", ".github/", ".githooks/")
NOT_DOCUMENTATION = frozenset({"CONSTRAINTS.md"})

# The backend-macos job's test files, the test helpers and app modules their
# macOS-only tests execute (case-insensitive disk, F_FULLFSYNC), and what installs
# the server.
MAC_SERVER = frozenset(
    {
        "backend/.python-version",
        "backend/pyproject.toml",
        "backend/uv.lock",
        "backend/tests/test_import_dirs.py",
        "backend/tests/test_journal_edit_fence.py",
        "backend/tests/test_master_replace_faults.py",
        "backend/tests/test_staged_file_flush.py",
        "backend/tests/test_track_editor_case_rename.py",
        "backend/tests/conftest.py",
        "backend/tests/conversion_fixtures.py",
        "backend/tests/crash.py",
        "backend/tests/database_fixtures.py",
        "backend/tests/identity_editor_fixtures.py",
        "backend/tests/matching_helper_stand_in.py",
        "backend/tests/owned_database.py",
        "backend/tests/recovery_steps.py",
        "backend/tests/replace_matrix_rig.py",
        "backend/tests/rows.py",
        "backend/tests/schema_fixtures.py",
        "backend/tests/sqlite_helpers.py",
        "backend/tests/tool_call_capture.py",
        "backend/tests/track_editor_fixtures.py",
        "backend/tests/track_paths.py",
        "backend/tests/track_removal.py",
        "backend/app/auth/middleware.py",
        "backend/app/config.py",
        "backend/app/core/access_log.py",
        "backend/app/core/byte_sizes.py",
        "backend/app/core/disk_full.py",
        "backend/app/core/disk_room.py",
        "backend/app/core/durable_fs.py",
        "backend/app/core/instance_lock.py",
        "backend/app/core/internal_dirs.py",
        "backend/app/core/media_types.py",
        "backend/app/core/owner.py",
        "backend/app/core/permission_refusal.py",
        "backend/app/database/conversion_jobs.py",
        "backend/app/database/conversion_queue.py",
        "backend/app/database/core.py",
        "backend/app/database/deletion.py",
        "backend/app/database/identity.py",
        "backend/app/database/init.sql",
        "backend/app/database/schema.py",
        "backend/app/database/storage.py",
        "backend/app/database/tracks.py",
        "backend/app/database/users.py",
        "backend/app/library.py",
        "backend/app/main.py",
        "backend/app/models/track.py",
        "backend/app/models/track_meta_data.py",
        "backend/app/routers/tracks.py",
        "backend/app/services/audio_identity.py",
        "backend/app/services/conversion.py",
        "backend/app/services/ffmpeg_runner.py",
        "backend/app/services/file_ops.py",
        "backend/app/services/file_watcher.py",
        "backend/app/services/journal_recovery.py",
        "backend/app/services/journal_settle.py",
        "backend/app/services/keyed_locks.py",
        "backend/app/services/lastfm_accounts.py",
        "backend/app/services/lastfm_config.py",
        "backend/app/services/lastfm_now_playing.py",
        "backend/app/services/lastfm_state.py",
        "backend/app/services/master_replace.py",
        "backend/app/services/media_input.py",
        "backend/app/services/metadata.py",
        "backend/app/services/organizer.py",
        "backend/app/services/path_sanitize.py",
        "backend/app/services/storage_ledger.py",
        "backend/app/services/track_editor.py",
        "backend/app/services/upload_zip.py",
        "backend/app/services/user_cooldown.py",
        "backend/app/services/work_pool.py",
    }
)
# Server code that names the platform or folds case is taken as macOS-specific
# wherever it lives.
MAC_MARKERS = re.compile(r"sys\.platform|F_FULLFSYNC|fcntl|samefile|casefold|case.insensitive")
READS_SERVER = re.compile(r"""['"]\.\./backend/""")
RELATIVE_IMPORT = re.compile(r"""^\s*(?:import|export|part)\s+['"]([^'":]+)['"]""", re.MULTILINE)

Git = Callable[[Sequence[str]], "subprocess.CompletedProcess[str]"]


class Scope(NamedTuple):
    frontend: str
    backend_macos: str
    contract_tests: tuple[str, ...]
    reasons: tuple[str, ...]
    server: str = RUN


def everything(reason: str) -> Scope:
    return Scope(MAC, MAC, (), (reason,), RUN)


def is_documentation(name: str) -> bool:
    return (
        name.endswith(".md")
        and not name.startswith(NOT_DOCUMENTATION_DIRS)
        and name not in NOT_DOCUMENTATION
    )


def run_git(args: Sequence[str]) -> subprocess.CompletedProcess[str]:
    return subprocess.run(["git", *args], capture_output=True, text=True, check=False)


def changed_files(base: str, git: Git = run_git) -> list[str] | None:
    """Every path the pull request adds, changes or deletes; a rename counts as both
    of its paths. None when git cannot tell."""
    # Not `diff --merge-base`: it stops when base moved during the run and left two.
    fork = git(["merge-base", base, "HEAD"])
    if fork.returncode != 0:
        return None
    done = git(["diff", "-z", "--name-only", "--no-renames", fork.stdout.strip(), "HEAD"])
    if done.returncode != 0:
        return None
    return [name for name in done.stdout.split("\0") if name]


def contract_tests(root: Path) -> list[str]:
    """The app's test files that read server files, themselves or through a helper
    under test/, as paths from frontend/."""
    test_dir = root / "frontend" / "test"
    files = {path.resolve(): path.read_text(encoding="utf-8") for path in test_dir.rglob("*.dart")}
    readers = {path for path, text in files.items() if READS_SERVER.search(text)}
    grew = True
    while grew:
        grew = False
        for path, text in files.items():
            if path in readers:
                continue
            imported = {(path.parent / rel).resolve() for rel in RELATIVE_IMPORT.findall(text)}
            if imported & readers:
                readers.add(path)
                grew = True
    front = (root / "frontend").resolve()
    return sorted(
        path.relative_to(front).as_posix() for path in readers if path.name.endswith("_test.dart")
    )


def names_the_platform(root: Path, name: str) -> bool:
    path = root / name
    if not (name.startswith("backend/app/") and name.endswith(".py") and path.is_file()):
        return False
    return bool(MAC_MARKERS.search(path.read_text(encoding="utf-8")))


def decide(event: str, changed: Sequence[str] | None, root: Path) -> Scope:
    if event != "pull_request":
        return everything(f"a {event or 'unknown'} run checks everything")
    if changed is None:
        return everything("the comparison with the base failed")
    if not changed:
        return everything("the comparison with the base found no changed files")
    run_all = sorted(n for n in changed if n in RUN_ALL or n.startswith(RUN_ALL_DIRS))
    if run_all:
        return everything(f"{run_all[0]} changed: the checks themselves")

    reasons: list[str] = []
    code = [n for n in changed if not is_documentation(n)]
    if code:
        server = RUN
        reasons.append(f"backend and large-archive run: {code[0]} is not documentation")
    else:
        server = NONE
        reasons.append("backend and large-archive run nothing: every changed file is documentation")
    mac_server = [n for n in changed if n in MAC_SERVER or names_the_platform(root, n)]
    if mac_server:
        backend_macos = MAC
        reasons.append(f"backend-macos on a Mac: {mac_server[0]} changed")
    else:
        backend_macos = NONE
        reasons.append("backend-macos without a Mac: no macOS-specific server file changed")

    tests: list[str] = []
    app = [n for n in changed if n.startswith("frontend/") and not is_documentation(n)]
    if app:
        frontend = MAC
        reasons.append(f"frontend in full, with the macOS build: {app[0]} changed")
    elif any(n.startswith("backend/") for n in changed):
        tests = contract_tests(root)
        if tests and not any(re.search(r"\s", t) for t in tests):
            frontend = CONTRACTS
            reasons.append(
                "frontend without a Mac: the server changed, so the app's tests that"
                f" read server files run on Linux ({len(tests)} files)"
            )
        else:
            frontend = MAC
            tests = []
            reasons.append(
                "frontend in full, with the macOS build: the app's tests that read"
                " server files not found"
            )
    else:
        frontend = NONE
        reasons.append("frontend without a Mac: neither the app nor the server changed")
    return Scope(frontend, backend_macos, tuple(tests), tuple(reasons), server)


def scope(event: str, base: str, root: Path, git: Git = run_git) -> Scope:
    try:
        changed = changed_files(base, git) if event == "pull_request" else []
        return decide(event, changed, root)
    except (OSError, ValueError) as error:
        return everything(f"the changed files could not be read ({type(error).__name__})")


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Which macOS jobs of the checks workflow a pull request needs."
    )
    parser.add_argument("--event", required=True)
    parser.add_argument("--base", required=True)
    parser.add_argument("--output")
    parser.add_argument("--summary")
    args = parser.parse_args(argv)

    found = scope(args.event, args.base, Path.cwd(), run_git)
    outputs = (
        f"frontend={found.frontend}\n"
        f"backend_macos={found.backend_macos}\n"
        f"contract_tests={' '.join(found.contract_tests)}\n"
        f"server={found.server}\n"
    )
    summary = "### Mac and server checks\n\n" + "".join(f"- {r}\n" for r in found.reasons)
    sys.stdout.write(outputs + "".join(f"{r}\n" for r in found.reasons))
    for name, text in ((args.output, outputs), (args.summary, summary)):
        if name:
            with open(name, "a", encoding="utf-8") as out:
                out.write(text)
    return 0


if __name__ == "__main__":
    sys.exit(main())
