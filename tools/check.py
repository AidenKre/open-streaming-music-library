"""The one script behind OSML's code checks.

  file PATH                       format and auto-fix one file
  fix (--base B | --staged)       rewrite the changed files; --format-only: formatters only
  fast (--base B | --staged | --files-from F)
                                  format, lint, types and floor guard on those files
  tests (--base B | --files-from F) [--workers N]
                                  the tests named after those files
  codegen                         regenerate the app's generated Dart code, if stale
  coverage-imports                write a test that loads every library in lib/
  coverage-assert --base B        fail when a changed lib/ file has no coverage record
  enabled NAME                    exit 0 when that check is switched on, 1 when not

Runs the checks named in ENABLED (the files in tools/ are always checked), prints
only problems, at most 30 lines a tool, and exits 0 clean, 2 something to fix,
64 a bad command line, 69 a tool is missing, 75 OSML_RUN_DEADLINE (a Unix time)
ran out. A tree that passed `fast` or `tests` is not checked again until it changes.
Stale generated Dart code is regenerated before `dart fix`, the analyzer and the app's
tests; with --staged those steps are skipped instead.
"""

from __future__ import annotations

import argparse
import fcntl
import hashlib
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from collections.abc import Callable, Iterator, Sequence
from contextlib import contextmanager, suppress
from pathlib import Path
from types import FrameType
from typing import NamedTuple, NoReturn

# A check is added here in the same change that makes CI enforce it.
ENABLED: list[str] = []
CHECKS = ("format", "floor-guard", "tests", "lint", "types", "annotations", "coverage")

OK = 0
PROBLEMS = 2
USAGE = 64
MISSING = 69
OUT_OF_TIME = 75
MAX_LINES = 30
OUT_OF_TIME_LINE = "check: out of time"
FULL_SUITE = "check: this change needs the full suite; CI runs it"
NO_TEST = "check: no test is named after {}; CI runs the suite"
MAX_NOTES = 5
FLOOR_GUARD = "tools/floor_guard.py"
# What build_runner builds from, in frontend/: the database library, the files it
# imports, and the builder's settings and versions.
CODEGEN_INPUTS = (
    "lib/database",
    "lib/models/dto/client_track_dto.dart",
    "lib/models/editable_fields.dart",
    "lib/services/local_resettable.dart",
    "build.yaml",
    "pubspec.lock",
)
GENERATED = "lib/database/database.g.dart"
STAMP = ".dart_tool/osml-codegen-stamp"
CODEGEN_LOCK = ".dart_tool/osml-codegen.lock"
LOCK_POLL = 0.2
# `dart fix` takes one file a run, so it is limited; the analyzer reports the rest.
MAX_DART_FIX = 20
DART_FIX_BUDGET = 30.0
PART_OF = re.compile(r"^part\s+of\b", re.M)
# Git sets these while a hook runs; in a child they point its own git calls at the
# wrong repository.
GIT_HOOK_VARIABLES = ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE")
# `uv run` exits 2 with this line when its environment lacks the tool.
UV_NOT_FOUND = re.compile(r"^error: Failed to spawn: `([^`]+)`")
_children: list[subprocess.Popen[bytes]] = []


class Stop(Exception):
    """Ends the run at once with this exit status and line."""

    def __init__(self, code: int, line: str) -> None:
        super().__init__(line)
        self.code = code
        self.line = line


class Session:
    """One run: where the checkout is, what was found, and the run deadline."""

    def __init__(self, root: Path) -> None:
        self.root = root
        self.front = root / "frontend"
        self.failed = False
        self.missing: list[str] = []
        # part of the change was left to CI, so the run is not recorded as a pass
        self.skipped = False
        self.deadline: float | None = None

    def say(self, line: str) -> None:
        sys.stdout.write(line + "\n")
        sys.stdout.flush()

    def problem(self, label: str, lines: Sequence[str] = (), tail: bool = False) -> None:
        """Reports a problem under a heading, at most MAX_LINES lines of it: the first
        ones, or with tail the last, where a test run puts its summary."""
        self.failed = True
        shown = list(lines)
        if len(shown) > MAX_LINES:
            cut = f"... {len(shown) - MAX_LINES} more lines"
            shown = [cut, *shown[-MAX_LINES:]] if tail else [*shown[:MAX_LINES], cut]
        self.say("\n".join([f"check: {label}", *shown]))

    def lacks(self, tool: str) -> None:
        if tool not in self.missing:
            self.missing.append(tool)

    def have(self, tool: str) -> bool:
        if shutil.which(tool):
            return True
        self.lacks(tool)
        return False

    def run(
        self,
        label: str,
        argv: list[str],
        cwd: Path,
        ok: Sequence[int] = (0,),
        *,
        tail: bool = False,
        notes: bool = False,
        hook_env: bool = False,
    ) -> bool:
        """Runs one tool and reports its output if it fails, or with notes also when
        it passes. hook_env leaves git's hook variables in the tool's environment.
        Raises Stop when the run deadline passes."""
        timeout = None
        if self.deadline is not None:
            timeout = self.deadline - time.time()
            if timeout <= 0:
                raise Stop(OUT_OF_TIME, OUT_OF_TIME_LINE)
        proc = subprocess.Popen(
            argv,
            cwd=cwd,
            env=None if hook_env else child_env(),
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            # its own process group, so stopping it stops everything it started
            start_new_session=True,
        )
        _children.append(proc)
        try:
            out, _ = proc.communicate(timeout=timeout)
        except subprocess.TimeoutExpired:
            # whoever set the deadline may be close to a limit of their own
            _stop(proc, wait=2.0)
            raise Stop(OUT_OF_TIME, OUT_OF_TIME_LINE) from None
        except SystemExit:
            # _forward has passed the signal on; wait for the tool to go
            _stop(proc)
            raise
        finally:
            _children.remove(proc)
        lines = out.decode(errors="replace").splitlines()
        if proc.returncode in ok:
            if notes and lines:
                self.say("\n".join(lines[:MAX_LINES]))
            return True
        absent = [found.group(1) for found in map(UV_NOT_FOUND.match, lines) if found]
        if absent:
            self.lacks(absent[0])
        else:
            self.problem(f"{label} failed:", lines, tail)
        return False

    def passed(self) -> bool:
        return not (self.failed or self.missing or self.skipped)

    def finish(self) -> int:
        if self.failed:
            for tool in self.missing:
                self.say(f"check: {tool} is not installed, so the checks that need it did not run")
            return PROBLEMS
        for tool in self.missing:
            self.say(f"check: missing tool: {tool}")
        return MISSING if self.missing else OK


def _seconds(name: str) -> float | None:
    value = os.environ.get(name)
    if not value:
        return None
    try:
        return float(value)
    except ValueError:
        raise Stop(USAGE, f"check: {name} must be a number of seconds, not {value!r}") from None


def _signal(proc: subprocess.Popen[bytes], signum: int) -> None:
    # macOS answers "not permitted" for a group whose members have all exited
    with suppress(ProcessLookupError, PermissionError):
        os.killpg(proc.pid, signum)


def _stop(proc: subprocess.Popen[bytes], wait: float = 10.0) -> None:
    """Stops the tool's process group: SIGTERM, then SIGKILL after wait seconds."""
    for signum in (signal.SIGTERM, signal.SIGKILL):
        _signal(proc, signum)
        try:
            proc.communicate(timeout=wait)
            return
        except subprocess.TimeoutExpired:
            continue


def _forward(signum: int, _frame: FrameType | None) -> None:
    for proc in _children:
        _signal(proc, signum)
    raise SystemExit(128 + signum)


def child_env() -> dict[str, str]:
    """This process's environment without the variables git sets for its hooks."""
    return {k: v for k, v in os.environ.items() if k not in GIT_HOOK_VARIABLES}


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
    diff = git(root, "diff", "-z", "--name-only", "--diff-filter=ACMR", "--merge-base", base)
    untracked = git(root, "ls-files", "-z", "--others", "--exclude-standard")
    return _names(diff) + _names(untracked)


def staged(root: Path) -> list[str]:
    return _names(git(root, "diff", "-z", "--cached", "--name-only", "--diff-filter=ACMR"))


def listed(root: Path, listing: str) -> list[str]:
    """The files named one a line in listing, as paths from the root."""
    try:
        text = Path(listing).read_text(encoding="utf-8", errors="surrogateescape")
    except OSError as error:
        raise Stop(USAGE, f"check: cannot read {listing}: {error.strerror}") from None
    real_root = os.path.realpath(root)
    return [path for line in text.splitlines() if line for path in inside(real_root, line)]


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


# --- which files go to which tool --------------------------------------------------


class PyGroup(NamedTuple):
    """Python files that share a folder to run from and a configuration. The files
    in tools/ (own) are checked in full, whatever ENABLED says."""

    cwd: Path
    uv: list[str]
    paths: list[str]
    own: bool = False

    def formats(self) -> bool:
        return self.own or "format" in ENABLED

    def lint(self) -> list[str] | None:
        """The ruff arguments for this group, or None when ruff check is off."""
        return [] if self.own else ruff_rules()

    def types(self) -> bool:
        return self.own or "types" in ENABLED

    def pyright(self) -> list[str]:
        return ["-p", "tools/pyrightconfig.json"] if self.own else []


def python_file(path: str) -> bool:
    return path.startswith(("backend/", "tools/")) and path.endswith(".py")


def python_groups(root: Path, files: Sequence[str]) -> list[PyGroup]:
    """The server's files run from backend/ with its settings; tools/ runs from the
    root, where ruff picks up tools/ruff.toml."""
    python = [f for f in files if python_file(f)]
    back = [f[len("backend/") :] for f in python if f.startswith("backend/")]
    tools = [f for f in python if f.startswith("tools/")]
    groups: list[PyGroup] = []
    if back:
        groups.append(PyGroup(root / "backend", ["uv", "run", "--frozen"], back))
    if tools:
        uv = ["uv", "run", "--project", "backend", "--frozen"]
        groups.append(PyGroup(root, uv, tools, own=True))
    return groups


def dart_files(files: Sequence[str]) -> list[str]:
    """The app's hand-written Dart files, from frontend/."""
    return [
        f[len("frontend/") :]
        for f in files
        if f.startswith("frontend/") and f.endswith(".dart") and not f.endswith(".g.dart")
    ]


def ruff_rules() -> list[str] | None:
    """Arguments that limit `ruff check` to the enabled checks, or None when
    neither lint nor annotations is on."""
    lint, annotations = "lint" in ENABLED, "annotations" in ENABLED
    if not lint and not annotations:
        return None
    if not lint:
        return ["--select", "ANN"]
    return [] if annotations else ["--extend-ignore", "ANN"]


def ruff_fix(session: Session, group: PyGroup, rules: list[str]) -> None:
    # F401 is reported, never fixed: the fix deletes a re-export that has no
    # __all__, and an import often arrives before the code that uses it
    fix = [*group.uv, "ruff", "check", "--fix", "--unfixable", "F401", *rules, *group.paths]
    session.run("ruff check --fix", fix, group.cwd, ok=(0, 1))


# --- generated Dart code -----------------------------------------------------------


def inputs_hash(front: Path) -> str:
    """A hash of every build_runner input, by path and content."""
    digest = hashlib.sha256()
    for name in CODEGEN_INPUTS:
        base = front / name
        found = sorted(base.rglob("*")) if base.is_dir() else [base]
        for path in found:
            if path.is_file() and not path.name.endswith(".g.dart"):
                digest.update(path.relative_to(front).as_posix().encode() + b"\0")
                digest.update(path.read_bytes() + b"\0")
    return digest.hexdigest()


def codegen_stale(front: Path) -> bool:
    """Contents decide, not dates: a checkout or a branch switch sets those arbitrarily."""
    stamp = front / STAMP
    if not (front / GENERATED).is_file() or not stamp.is_file():
        return True
    return stamp.read_text().strip() != inputs_hash(front)


@contextmanager
def codegen_lock(session: Session, mode: int) -> Iterator[None]:
    """This checkout's lock: fcntl.LOCK_EX while build_runner writes the generated
    code, fcntl.LOCK_SH while a tool reads it."""
    path = session.front / CODEGEN_LOCK
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("a") as lock:
        while True:
            try:
                fcntl.flock(lock, mode | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                if session.deadline is not None and time.time() >= session.deadline:
                    raise Stop(OUT_OF_TIME, OUT_OF_TIME_LINE) from None
                time.sleep(LOCK_POLL)
        yield


def generate(session: Session) -> bool:
    """Fetches the packages if they never were, then runs build_runner if the generated
    code is stale. False when that could not be done."""
    front = session.front
    fetch = not (front / ".dart_tool/package_config.json").is_file()
    if not fetch and not codegen_stale(front):
        return True
    if not session.have("dart") or (fetch and not session.have("flutter")):
        return False
    with codegen_lock(session, fcntl.LOCK_EX):
        if fetch and not session.run("flutter pub get", ["flutter", "pub", "get"], front):
            return False
        # another run may have generated it while this one waited for the lock
        if not codegen_stale(front):
            return True
        stamp = front / STAMP
        # taken before the build, so an input edited during it leaves the code stale
        digest = inputs_hash(front)
        # a build that stops halfway must not look current
        stamp.unlink(missing_ok=True)
        build = ["dart", "run", "build_runner", "build", "--delete-conflicting-outputs"]
        if not session.run("build_runner", build, front):
            return False
        stamp.write_text(digest + "\n")
    return True


def generated_code_ready(session: Session, staged_only: bool, what: str) -> bool:
    """True when `what` can read the generated code, regenerating it if stale. A commit
    does not wait for that, so with staged_only the step is skipped with a note."""
    if not codegen_stale(session.front):
        return True
    if staged_only:
        session.say(
            f"check: the generated Dart code is stale, so {what} was skipped; "
            "`python3 tools/check.py codegen` regenerates it"
        )
        session.skipped = True
        return False
    return generate(session)


# --- test selection ----------------------------------------------------------------


class Selection(NamedTuple):
    """The test files for a change, from the side's folder; whether the change needs
    that whole suite instead; and the changed files no test is named after."""

    tests: list[str]
    full: bool
    untested: list[str]


def python_test(path: str) -> bool:
    name = Path(path).name
    return path.startswith("tests/") and (
        (name.startswith("test_") and name.endswith(".py")) or name.endswith("_test.py")
    )


def python_selection(root: Path, files: Sequence[str]) -> Selection:
    """The changed server tests, and test_<stem>.py or test_<stem>_*.py for every
    other changed Python file."""
    back = root / "backend"
    ours = [f[len("backend/") :] for f in files if f.startswith("backend/")]
    if any(
        f in ("pyproject.toml", "uv.lock")
        or Path(f).name == "conftest.py"
        or (f.startswith("tests/") and not f.endswith(".py"))
        for f in ours
    ):
        return Selection([], True, [])
    found = (p.relative_to(back).as_posix() for p in (back / "tests").rglob("*.py"))
    tests = [t for t in found if python_test(t)]
    chosen = {t for t in tests if t in ours}
    untested: list[str] = []
    for source in ours:
        stem = Path(source).stem
        if not source.endswith(".py") or python_test(source) or stem == "__init__":
            continue
        named = [
            t
            for t in tests
            if Path(t).name == f"test_{stem}.py" or Path(t).name.startswith(f"test_{stem}_")
        ]
        chosen.update(named)
        if not named:
            untested.append(f"backend/{source}")
    return Selection(sorted(chosen), False, untested)


def dart_selection(root: Path, files: Sequence[str]) -> Selection:
    """The changed app tests, and <stem>_test.dart for every other changed Dart file.
    The architecture tests read lib/ from disk and the database tests hold the schema
    checks, so a change there adds them."""
    front = root / "frontend"
    ours = [f[len("frontend/") :] for f in files if f.startswith("frontend/")]
    if any(
        f in ("pubspec.yaml", "pubspec.lock", "build.yaml")
        or Path(f).name == "flutter_test_config.dart"
        or (f.startswith("test/") and not f.endswith(".dart"))
        for f in ours
    ):
        return Selection([], True, [])
    tests = [p.relative_to(front).as_posix() for p in (front / "test").rglob("*_test.dart")]
    chosen = {t for t in tests if t in ours}
    database: set[str] = set()
    if any(f.startswith("lib/") for f in ours):
        chosen.update(t for t in tests if t.startswith("test/architecture/"))
    if any(f.startswith("lib/database/") for f in ours):
        database = {t for t in tests if t.startswith("test/database/")}
        chosen.update(database)
    untested: list[str] = []
    for source in dart_files(files):
        if source.startswith("test/") and source.endswith("_test.dart"):
            continue
        named = [t for t in tests if Path(t).name == f"{Path(source).stem}_test.dart"]
        chosen.update(named)
        if not named and not (database and source.startswith("lib/database/")):
            untested.append(f"frontend/{source}")
    return Selection(sorted(chosen), False, untested)


# --- subcommands -------------------------------------------------------------------


def cmd_file(session: Session, args: argparse.Namespace) -> None:
    files = present(session.root, inside(os.path.realpath(session.root), args.path))
    groups = [g for g in python_groups(session.root, files) if g.formats() or g.lint() is not None]
    if groups and session.have("uv"):
        for g in groups:
            if g.formats():
                session.run("ruff format", [*g.uv, "ruff", "format", *g.paths], g.cwd)
            rules = g.lint()
            if rules is not None:
                ruff_fix(session, g, rules)
                # RUF100 goes with F401: with F401 off, its `noqa` would look unused
                check = ["ruff", "check", "--output-format", "concise", "--ignore", "F401,RUF100"]
                session.run("ruff check", [*g.uv, *check, *rules, *g.paths], g.cwd)
    dart = dart_files(files)
    if dart and "format" in ENABLED and session.have("dart"):
        session.run("dart format", ["dart", "format", *dart], session.front)


def scope(session: Session, args: argparse.Namespace) -> list[str]:
    root = session.root
    if getattr(args, "staged", False):
        files = staged(root)
    elif getattr(args, "files_from", None) is not None:
        files = listed(root, args.files_from)
    else:
        files = changed(root, args.base)
    return present(root, files)


def _digest(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def cmd_fix(session: Session, args: argparse.Namespace) -> None:
    root = session.root
    formats = args.format_only or "format" in ENABLED
    lint = not args.format_only and "lint" in ENABLED
    files = scope(session, args)

    def rewrites(path: str) -> bool:
        if path.startswith("tools/") and path.endswith(".py"):
            return True
        return (formats or lint) and (python_file(path) or bool(dart_files([path])))

    if args.staged:
        # re-staging a rewritten file would also stage the part that was left out
        unstaged = set(_names(git(root, "diff", "-z", "--name-only")))
        partly = [f for f in files if f in unstaged and rewrites(f)]
        for path in partly:
            session.problem(
                f"{path} is only partly staged, so it was not rewritten; stage all of it or none"
            )
        files = [f for f in files if f not in partly]
    before = {f: _digest(root / f) for f in files}
    try:
        rewrite(session, files, formats, lint, args.staged, args.format_only)
    finally:
        # also when the deadline cut the run short, or the index would keep the old
        # text of a file that was already rewritten
        if args.staged:
            restage(session, files, before)


def dart_fix(session: Session, dart: Sequence[str]) -> None:
    started = time.time()
    with codegen_lock(session, fcntl.LOCK_SH):
        for path in dart[:MAX_DART_FIX]:
            if time.time() - started >= DART_FIX_BUDGET:
                break
            session.run("dart fix", ["dart", "fix", "--apply", path], session.front)


def rewrite(
    session: Session,
    files: Sequence[str],
    formats: bool,
    lint: bool,
    staged_only: bool,
    format_only: bool,
) -> None:
    """Runs the formatters, and with lint the safe fixes, over these files."""
    groups = [g for g in python_groups(session.root, files) if formats or lint or g.own]
    if groups and session.have("uv"):
        for g in groups:
            if formats or g.own:
                session.run("ruff format", [*g.uv, "ruff", "format", *g.paths], g.cwd)
            rules = g.lint()
            if (lint or (g.own and not format_only)) and rules is not None:
                ruff_fix(session, g, rules)
    dart = dart_files(files)
    if dart and (formats or lint) and session.have("dart"):
        # on stale generated code `dart fix` removes imports only the generated parts
        # use; it runs before the formatter, which lays out what it changed
        if lint and generated_code_ready(session, staged_only, "dart fix"):
            dart_fix(session, dart)
        if formats:
            session.run("dart format", ["dart", "format", *dart], session.front)


def restage(session: Session, files: Sequence[str], before: dict[str, str]) -> None:
    """Stages the files the fixers rewrote, where the commit will read them."""
    root = session.root
    rewritten = [f for f in files if (root / f).is_file() and _digest(root / f) != before[f]]
    if not rewritten:
        return
    if own_index(root):
        git(root, "add", "--", *rewritten)
        return
    # staging into the temporary index would leave the real one holding the old text
    for path in rewritten:
        session.problem(
            f"{path} was rewritten; run `git add` on it, then `git commit` or "
            "`git commit -a` without file names"
        )


def python_checks(session: Session, files: Sequence[str]) -> None:
    groups = [
        g
        for g in python_groups(session.root, files)
        if g.formats() or g.lint() is not None or g.types()
    ]
    if not groups or not session.have("uv"):
        return
    for g in groups:
        if g.formats():
            check = [*g.uv, "ruff", "format", "--check", *g.paths]
            session.run("ruff format --check", check, g.cwd)
        rules = g.lint()
        if rules is not None:
            lint = [*g.uv, "ruff", "check", "--output-format", "concise", *rules, *g.paths]
            session.run("ruff check", lint, g.cwd)
    for g in groups:
        if g.types():
            session.run("pyright", [*g.uv, "pyright", *g.pyright(), *g.paths], g.cwd)


def guard_base(session: Session, args: argparse.Namespace) -> str:
    if args.base is not None:
        return args.base
    root = session.root
    # While a merge of main is committed, the index already holds main's changes:
    # measuring from the merged branch keeps them out of this branch's diff.
    merging = args.staged and git_path(root, "MERGE_HEAD").is_file()
    return git(root, "merge-base", "MERGE_HEAD" if merging else "HEAD", "origin/main").strip()


def floor_guard(session: Session, args: argparse.Namespace, files: Sequence[str]) -> None:
    """The guard reads the whole diff, so a moved file is matched as a rename. Given a
    list of files, it reports only what it finds in those."""
    if "floor-guard" not in ENABLED or not (session.root / FLOOR_GUARD).is_file():
        return
    guard = [sys.executable, FLOOR_GUARD, "--base", guard_base(session, args)]
    with tempfile.TemporaryDirectory() as tmp:
        if args.base is None:
            listing = Path(tmp) / "files"
            text = "".join(f"{f}\n" for f in files)
            listing.write_text(text, encoding="utf-8", errors="surrogateescape")
            guard += ["--files-from", str(listing)]
        # with git's hook variables, the guard reads the same index as the commit
        session.run("floor guard", guard, session.root, notes=True, hook_env=True)


def dart_checks(session: Session, files: Sequence[str], staged_only: bool) -> None:
    dart = dart_files(files)
    formats, lint = "format" in ENABLED, "lint" in ENABLED
    if not dart or not (formats or lint) or not session.have("dart"):
        return
    if formats:
        check = ["dart", "format", "--output=none", "--set-exit-if-changed", *dart]
        session.run("dart format", check, session.front)
    if lint and generated_code_ready(session, staged_only, "the Dart analyzer"):
        analyze = ["dart", "analyze", "--fatal-infos", *dart]
        with codegen_lock(session, fcntl.LOCK_SH):
            session.run("dart analyze", analyze, session.front)


def cmd_fast(session: Session, args: argparse.Namespace) -> None:
    files = scope(session, args)

    def checks() -> None:
        python_checks(session, files)
        floor_guard(session, args, files)
        dart_checks(session, files, args.staged)

    once_per_tree(session, "fast", files, checks)


def cmd_tests(session: Session, args: argparse.Namespace) -> None:
    if "tests" not in ENABLED:
        return
    files = scope(session, args)

    def checks() -> None:
        python = python_selection(session.root, files)
        dart = dart_selection(session.root, files)
        if python.full or dart.full:
            session.say(FULL_SUITE)
            session.skipped = True
        untested = [*python.untested, *dart.untested]
        if untested:
            session.skipped = True
            for path in untested[:MAX_NOTES]:
                session.say(NO_TEST.format(path))
            if len(untested) > MAX_NOTES:
                session.say(f"check: and {len(untested) - MAX_NOTES} more such files")
        workers = str(args.workers)
        # without ffmpeg the server's tests that need it would be skipped, not run
        if python.tests and session.have("uv") and session.have("ffmpeg"):
            pytest = ["uv", "run", "--frozen", "pytest", "-n", workers, *python.tests]
            # 5: the selected files hold no tests
            session.run("pytest", pytest, session.root / "backend", ok=(0, 5), tail=True)
        if (
            dart.tests
            and session.have("flutter")
            and generated_code_ready(session, False, "flutter test")
        ):
            flutter = ["flutter", "test", f"--concurrency={workers}", "--timeout", "15s"]
            with codegen_lock(session, fcntl.LOCK_SH):
                session.run("flutter test", [*flutter, *dart.tests], session.front, tail=True)

    once_per_tree(session, "tests", files, checks)


def cmd_codegen(session: Session, _args: argparse.Namespace) -> None:
    generate(session)


# --- coverage ----------------------------------------------------------------------


def library_files(front: Path) -> list[str]:
    """Every library in lib/, from frontend/: generated and part files are not one."""
    found = sorted(p.relative_to(front).as_posix() for p in (front / "lib").rglob("*.dart"))
    return [
        f
        for f in found
        if not f.endswith(".g.dart") and not PART_OF.search((front / f).read_text(errors="replace"))
    ]


def cmd_coverage_imports(session: Session, _args: argparse.Namespace) -> None:
    """A coverage run records only what a test loaded, so without this test a file no
    test imports would be absent from lcov.info instead of uncovered."""
    imports = [
        f"import 'package:frontend/{path[len('lib/') :]}' as lib_{i};"
        for i, path in enumerate(library_files(session.front))
    ]
    # analysis_options.yaml excludes test_shards/, so the unused imports pass
    lines = [
        "// Written by tools/check.py coverage-imports; not committed.",
        "import 'package:flutter_test/flutter_test.dart';",
        *imports,
        "",
        "void main() {",
        "  test('every library in lib/ loads', () {});",
        "}",
    ]
    out = session.front / "test_shards" / "coverage_imports_test.dart"
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text("".join(f"{line}\n" for line in lines))


def git_paths(root: Path, lcov: Path) -> set[str]:
    """Rewrites lcov.info's SF: paths as git names them (frontend/lib/...) and returns
    them. A second run changes nothing."""
    real_root = os.path.realpath(root)
    lines = lcov.read_text().splitlines()
    names: set[str] = set()
    for i, line in enumerate(lines):
        if not line.startswith("SF:"):
            continue
        path = line[len("SF:") :]
        if os.path.isabs(path):
            path = "".join(inside(real_root, path)) or path
        elif path.startswith("lib/"):
            path = "frontend/" + path
        names.add(path)
        lines[i] = "SF:" + path
    lcov.write_text("".join(f"{line}\n" for line in lines))
    return names


def cmd_coverage_assert(session: Session, args: argparse.Namespace) -> None:
    root = session.root
    lcov = session.front / "coverage" / "lcov.info"
    if not lcov.is_file():
        session.problem("frontend/coverage/lcov.info is missing; run flutter test --coverage first")
        return
    recorded = git_paths(root, lcov)
    unrecorded = [
        f
        for f in present(root, changed(root, args.base))
        if f.startswith("frontend/lib/")
        and f.endswith(".dart")
        and not f.endswith(".g.dart")
        and f not in recorded
    ]
    if unrecorded:
        session.problem("these changed files have no record in coverage/lcov.info:", unrecorded)


# --- command line ------------------------------------------------------------------


class _Parser(argparse.ArgumentParser):
    def error(self, message: str) -> NoReturn:
        self.print_usage(sys.stderr)
        sys.stderr.write(f"check: {message}\n")
        sys.exit(USAGE)


def parse(argv: Sequence[str]) -> argparse.Namespace:
    parser = _Parser(prog="check.py", description=__doc__.split("\n\n")[0] if __doc__ else None)
    sub = parser.add_subparsers(dest="command", required=True, parser_class=_Parser)
    one = sub.add_parser("file")
    one.add_argument("path")
    one.set_defaults(run=cmd_file)
    fix = sub.add_parser("fix")
    group = fix.add_mutually_exclusive_group(required=True)
    group.add_argument("--base")
    group.add_argument("--staged", action="store_true")
    fix.add_argument("--format-only", action="store_true")
    fix.set_defaults(run=cmd_fix)
    fast = sub.add_parser("fast")
    group = fast.add_mutually_exclusive_group(required=True)
    group.add_argument("--base")
    group.add_argument("--staged", action="store_true")
    group.add_argument("--files-from")
    fast.set_defaults(run=cmd_fast)
    tests = sub.add_parser("tests")
    group = tests.add_mutually_exclusive_group(required=True)
    group.add_argument("--base")
    group.add_argument("--files-from")
    tests.add_argument("--workers", type=int, default=2)
    tests.set_defaults(run=cmd_tests)
    sub.add_parser("codegen").set_defaults(run=cmd_codegen)
    sub.add_parser("coverage-imports").set_defaults(run=cmd_coverage_imports)
    assert_ = sub.add_parser("coverage-assert")
    assert_.add_argument("--base", required=True)
    assert_.set_defaults(run=cmd_coverage_assert)
    sub.add_parser("enabled").add_argument("name", choices=CHECKS)
    return parser.parse_args(argv)


def main(argv: Sequence[str]) -> int:
    args = parse(argv)
    unknown = [name for name in ENABLED if name not in CHECKS]
    if unknown:
        sys.stderr.write(f"check: unknown check in ENABLED: {', '.join(unknown)}\n")
        return USAGE
    if args.command == "enabled":
        if args.name in ENABLED:
            return OK
        sys.stdout.write(f"check: {args.name} is not enforced yet, skipped\n")
        return 1
    for signum in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
        signal.signal(signum, _forward)
    try:
        session = Session(Path(git(Path.cwd(), "rev-parse", "--show-toplevel").strip()))
    except Stop as stop:
        sys.stderr.write(stop.line + "\n")
        return stop.code
    try:
        session.deadline = _seconds("OSML_RUN_DEADLINE")
        args.run(session, args)
    except Stop as stop:
        if session.failed:
            # problems found before the stop are real; send them back, not the stop
            session.say(f"check: the remaining checks did not run ({stop.line.split(': ')[-1]})")
            return PROBLEMS
        session.say(stop.line)
        return stop.code
    return session.finish()


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
