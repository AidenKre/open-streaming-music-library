"""The one script behind OSML's code checks.

  fix (--base B | --staged)       rewrite the changed files; --format-only: formatters only
  fast (--base B | --staged)      format, lint, shape, types and floor guard on them
  tests --base B [--workers N]    the tests named after those files
  codegen                         regenerate the app's generated Dart code, if stale
  codegen-key --versions FILE     the CI cache key of that code; FILE: `flutter --version --machine`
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
import signal
import sys
import time
from collections.abc import Sequence
from pathlib import Path
from typing import NamedTuple, NoReturn

if not __package__:  # run as a script: `tools` is imported from the folder above
    sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from tools.check_codegen import cmd_codegen_key, codegen_lock, generate, generated_code_ready
from tools.check_coverage import cmd_coverage_assert, cmd_coverage_imports
from tools.check_git import (
    _names,
    changed,
    git,
    git_path,
    once_per_tree,
    own_index,
    present,
    staged,
)
from tools.check_select import dart_files, dart_selection, python_selection
from tools.check_session import (
    MISSING,
    OK,
    OUT_OF_TIME,
    PROBLEMS,
    USAGE,
    Session,
    Stop,
    _forward,
    _seconds,
)
from tools.shape_check import measured_without_dart

# the exit codes it does not return itself are still read from here
__all__ = ["MISSING", "OUT_OF_TIME"]

# A check is added here in the same change that makes CI enforce it.
ENABLED: list[str] = [
    "format",
    "floor-guard",
    "tests",
    "lint",
    "shape",
    "types",
    "annotations",
    "coverage",
]
CHECKS = ("format", "floor-guard", "tests", "lint", "shape", "types", "annotations", "coverage")

FULL_SUITE = "check: this change needs the full suite; CI runs it"
NO_TEST = "check: no test is named after {}; CI runs the suite"
MAX_NOTES = 5
FLOOR_GUARD = "tools/floor_guard.py"
SHAPE_CHECK = "tools/shape_check.py"
PYRIGHT_BASELINE = "tools/pyright_baseline.py"
# `dart fix` takes one file a run, so it is limited; the analyzer reports the rest.
MAX_DART_FIX = 20
DART_FIX_BUDGET = 30.0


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
        """tools/ against its own settings, the server against its baseline."""
        if self.own:
            return [*self.uv, "pyright", "-p", "tools/pyrightconfig.json", *self.paths]
        return [*self.uv, "python", f"../{PYRIGHT_BASELINE}", *self.paths]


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


def scope(session: Session, args: argparse.Namespace) -> list[str]:
    root = session.root
    files = staged(root) if getattr(args, "staged", False) else changed(root, args.base)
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
            session.run("pyright", g.pyright(), g.cwd, notes=not g.own)


def guard_base(session: Session, args: argparse.Namespace) -> str:
    if args.base is not None:
        return args.base
    root = session.root
    # While a merge of main is committed, the index already holds main's changes:
    # measuring from the merged branch keeps them out of this branch's diff.
    merging = args.staged and git_path(root, "MERGE_HEAD").is_file()
    return git(root, "merge-base", "MERGE_HEAD" if merging else "HEAD", "origin/main").strip()


def floor_guard(session: Session, args: argparse.Namespace, files: Sequence[str]) -> None:
    """The guard reads the whole diff, so a moved file is matched as a rename. For the
    staged files, it reports only what it finds in those."""
    if "floor-guard" not in ENABLED or not (session.root / FLOOR_GUARD).is_file():
        return
    guard = [sys.executable, FLOOR_GUARD, "--base", guard_base(session, args)]
    if args.base is None:
        if not files:
            return
        guard += ["--", *files]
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


def packages_fetched(session: Session) -> bool:
    if (session.front / ".dart_tool/package_config.json").is_file():
        return True
    return session.have("flutter") and session.run(
        "flutter pub get", ["flutter", "pub", "get"], session.front
    )


def shape_checks(session: Session, args: argparse.Namespace, files: Sequence[str]) -> None:
    """The size and complexity limits, which tools/shape_check.py measures."""
    if "shape" not in ENABLED:
        return
    paths = [f for f in files if measured_without_dart(f)]
    dart = [f"frontend/{f}" for f in dart_files(files)]
    # the script runs under the server's Python, which can parse the server's code
    if not (paths or dart) or not session.have("uv"):
        return
    if dart and session.have("dart") and packages_fetched(session):
        paths += dart
    if paths:
        argv = ["uv", "run", "--project", "backend", "--frozen", "python", SHAPE_CHECK]
        argv += ["--base", guard_base(session, args), "--", *paths]
        session.run("shape", argv, session.root)


def cmd_fast(session: Session, args: argparse.Namespace) -> None:
    files = scope(session, args)

    def checks() -> None:
        python_checks(session, files)
        shape_checks(session, args, files)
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


# --- command line ------------------------------------------------------------------


class _Parser(argparse.ArgumentParser):
    def error(self, message: str) -> NoReturn:
        self.print_usage(sys.stderr)
        sys.stderr.write(f"check: {message}\n")
        sys.exit(USAGE)


def parse(argv: Sequence[str]) -> argparse.Namespace:
    parser = _Parser(prog="check.py", description=__doc__.split("\n\n")[0] if __doc__ else None)
    sub = parser.add_subparsers(dest="command", required=True, parser_class=_Parser)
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
    fast.set_defaults(run=cmd_fast)
    tests = sub.add_parser("tests")
    tests.add_argument("--base", required=True)
    tests.add_argument("--workers", type=int, default=2)
    tests.set_defaults(run=cmd_tests)
    sub.add_parser("codegen").set_defaults(run=cmd_codegen)
    key = sub.add_parser("codegen-key")
    key.add_argument("--versions", required=True)
    key.set_defaults(run=cmd_codegen_key)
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
