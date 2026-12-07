"""The one script behind OSML's code checks.

  file PATH                       format and auto-fix one file
  fix (--base B | --staged)       rewrite the changed files; --format-only: formatters only
  enabled NAME                    exit 0 when that check is switched on, 1 when not

Runs the checks named in ENABLED (the files in tools/ are always checked), prints
only problems, at most 30 lines a tool, and exits 0 clean, 2 something to fix,
64 a bad command line, 69 a tool is missing, 75 OSML_RUN_DEADLINE (a Unix time)
ran out.
"""

from __future__ import annotations

import argparse
import hashlib
import os
import re
import shutil
import signal
import subprocess
import sys
import time
from collections.abc import Sequence
from contextlib import suppress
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
        self.deadline: float | None = None

    def say(self, line: str) -> None:
        sys.stdout.write(line + "\n")
        sys.stdout.flush()

    def problem(self, label: str, lines: Sequence[str] = ()) -> None:
        """Reports a problem under a heading, at most MAX_LINES lines of it."""
        self.failed = True
        shown = list(lines)
        if len(shown) > MAX_LINES:
            shown = [*shown[:MAX_LINES], f"... {len(shown) - MAX_LINES} more lines"]
        self.say("\n".join([f"check: {label}", *shown]))

    def lacks(self, tool: str) -> None:
        if tool not in self.missing:
            self.missing.append(tool)

    def have(self, tool: str) -> bool:
        if shutil.which(tool):
            return True
        self.lacks(tool)
        return False

    def run(self, label: str, argv: list[str], cwd: Path, ok: Sequence[int] = (0,)) -> bool:
        """Runs one tool and reports its output if it fails. Raises Stop when the
        run deadline passes."""
        timeout = None
        if self.deadline is not None:
            timeout = self.deadline - time.time()
            if timeout <= 0:
                raise Stop(OUT_OF_TIME, OUT_OF_TIME_LINE)
        proc = subprocess.Popen(
            argv,
            cwd=cwd,
            env=child_env(),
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
        if proc.returncode in ok:
            return True
        lines = out.decode(errors="replace").splitlines()
        absent = [found.group(1) for found in map(UV_NOT_FOUND.match, lines) if found]
        if absent:
            self.lacks(absent[0])
        else:
            self.problem(f"{label} failed:", lines)
        return False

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
    return present(root, staged(root) if args.staged else changed(root, args.base))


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
        return ((formats or lint) and python_file(path)) or (formats and bool(dart_files([path])))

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
        rewrite(session, files, formats, lint, args.format_only)
    finally:
        # also when the deadline cut the run short, or the index would keep the old
        # text of a file that was already rewritten
        if args.staged:
            restage(session, files, before)


def rewrite(
    session: Session, files: Sequence[str], formats: bool, lint: bool, format_only: bool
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
    # `dart fix` is not run: on stale generated code it removes imports that only
    # the generated parts use
    dart = dart_files(files)
    if dart and formats and session.have("dart"):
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
