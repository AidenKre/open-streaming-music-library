"""What check.py asks git, and the record of the trees that passed."""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import tempfile
from collections.abc import Callable, Sequence
from pathlib import Path

from tools.check_session import PROBLEMS, Session, Stop

# --- git -------------------------------------------------------------------------


def git(root: Path, *args: str, env: dict[str, str] | None = None) -> str:
    proc = subprocess.run(
        ["git", *args],
        cwd=root,
        env=env,
        capture_output=True,
        text=True,
        errors="surrogateescape",
        check=False,
    )
    if proc.returncode != 0:
        raise Stop(PROBLEMS, f"check: git {' '.join(args)} failed: {proc.stderr.strip()}")
    return proc.stdout


def _names(output: str) -> list[str]:
    return [name for name in output.split("\0") if name]


def changed(root: Path, base: str) -> list[str]:
    """Files changed since the merge base with base, untracked ones included."""
    # Not `diff --merge-base`: it stops when base moved during a CI run and left two.
    fork = git(root, "merge-base", "HEAD", base).strip()
    diff = git(root, "diff", "-z", "--name-only", "--diff-filter=ACMR", fork)
    untracked = git(root, "ls-files", "-z", "--others", "--exclude-standard")
    return _names(diff) + _names(untracked)


def staged(root: Path) -> list[str]:
    return _names(git(root, "diff", "-z", "--cached", "--name-only", "--diff-filter=ACMR"))


def inside(real_root: str, path: str) -> list[str]:
    """path from the root, or nothing when it lies outside the checkout."""
    rel = os.path.relpath(os.path.realpath(path), real_root)
    return [] if rel == os.pardir or rel.startswith(os.pardir + os.sep) else [Path(rel).as_posix()]


def present(root: Path, paths: Sequence[str]) -> list[str]:
    """The paths that still exist, each once: the tools stop on a missing one."""
    return [path for path in dict.fromkeys(paths) if (root / path).is_file()]


def own_index(root: Path) -> bool:
    """False while `git commit FILE` runs a hook on a temporary index
    (next-index-*.lock). `git commit -a` gives the hook index.lock: that is the real
    index being written, and git reads it again after the hook, so staging there is
    kept."""
    given = os.environ.get("GIT_INDEX_FILE")
    if not given:
        return True
    env = {k: v for k, v in os.environ.items() if k != "GIT_INDEX_FILE"}
    own = os.path.realpath(root / git(root, "rev-parse", "--git-path", "index", env=env).strip())
    return os.path.realpath(root / given) in (own, own + ".lock")


# --- passed trees ------------------------------------------------------------------


def git_path(root: Path, name: str) -> Path:
    """Where git keeps name for this checkout; a linked worktree has its own."""
    return root / git(root, "rev-parse", "--git-path", name).strip()


def tree_hash(root: Path) -> str:
    """The hash of the working tree's content, untracked files included, taken on a
    copy of the index so the real one is not touched."""
    index = root / (os.environ.get("GIT_INDEX_FILE") or git_path(root, "index"))
    with tempfile.TemporaryDirectory() as tmp:
        copy = Path(tmp) / "index"
        if index.exists():
            # copy2 keeps the index's time, so git still re-reads a file edited in
            # the same second as the index was written
            shutil.copy2(index, copy)
        env = {**os.environ, "GIT_INDEX_FILE": str(copy)}
        git(root, "add", "-A", env=env)
        return git(root, "write-tree", env=env).strip()


def passed_files(record: Path, tree: str) -> set[str] | None:
    """The files that have passed against this tree, or None when it has not passed."""
    try:
        found = json.loads(record.read_text())
    except (OSError, ValueError):
        return None
    return set(found["files"]) if found.get("tree") == tree else None


def once_per_tree(
    session: Session, name: str, files: Sequence[str], checks: Callable[[], None]
) -> None:
    """Runs checks, unless all these files already passed them with the working tree
    as it is now. Only a run with nothing failed, missing or skipped is recorded."""
    record = git_path(session.root, f"osml-{name}-passed")
    tree = tree_hash(session.root)
    done = passed_files(record, tree)
    if done is not None and done.issuperset(files):
        return
    checks()
    if session.passed():
        passed = sorted((done or set()).union(files))
        record.write_text(json.dumps({"tree": tree, "files": passed}) + "\n")
