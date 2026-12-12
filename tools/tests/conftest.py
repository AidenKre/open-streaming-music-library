"""A scratch OSML folder for tools/check.py with every process faked: git answers
from what the test says has changed, and a tool records how it was called and does
what a rule scripts. Nothing is started and no time passes."""

from __future__ import annotations

import fcntl
import hashlib
import os
import signal
import subprocess
from collections.abc import Callable, Mapping, Sequence
from pathlib import Path
from types import FrameType, SimpleNamespace
from typing import NamedTuple, TypedDict

import pytest

from tools import check, check_codegen, check_git, check_session

HOOK_VARIABLES = ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE")
FILES = {
    "backend/app/models.py": "x = 1\n",
    "backend/app/other.py": "y = 1\n",
    "frontend/lib/util.dart": "int one() => 1;\n",
    "tools/helper.py": "z = 1\n",
    "README.md": "scratch\n",
    ".git/index": "index\n",
}
IGNORED = (".dart_tool/", ".g.dart", "test_shards/", "coverage/lcov.info")
Handler = Callable[[int, "FrameType | None"], None]


class Rule(TypedDict, total=False):
    """What a tool whose command line holds `when` does."""

    when: str
    exit: int
    say: str
    rewrite: str  # appended to every file it was given
    hang: bool  # runs until it is stopped
    ignore_term: bool
    signalled: int  # check.py gets this signal while the tool runs
    creates: str  # a file it writes, from its folder
    takes: float  # seconds on the faked clock


class Call(NamedTuple):
    """One run of a faked tool. git holds the hook variables it could see, lock how
    the generated-code lock was held meanwhile."""

    argv: list[str]
    cwd: Path
    git: list[str]
    own_group: bool
    lock: str


class Tool:
    """Stands in for the Popen of one tool."""

    def __init__(self, checkout: Checkout, argv: list[str], rule: Rule) -> None:
        self.checkout, self.args, self.rule = checkout, argv, rule
        self.pid = 100 + len(checkout.tools)
        self.returncode: int | None = None
        self.waits: list[float | None] = []

    def communicate(self, timeout: float | None = None) -> tuple[bytes, None]:
        self.waits.append(timeout)
        received = self.rule.get("signalled")
        if received and self.returncode is None:
            self.checkout.handlers[received](received, None)
        if self.returncode is None:
            if self.rule.get("hang"):
                assert timeout is not None, "this tool would be waited for without end"
                raise subprocess.TimeoutExpired(self.args, timeout)
            self.returncode = self.rule.get("exit", 0)
        return self.rule.get("say", "").encode(), None

    def kill(self, signum: int) -> None:
        if not (signum == signal.SIGTERM and self.rule.get("ignore_term")):
            self.returncode = -signum


class Checkout:
    def __init__(self, base: Path, monkeypatch: pytest.MonkeyPatch) -> None:
        self.base = base
        self.repo = (base / "osml").resolve()
        self.monkeypatch = monkeypatch
        # what the faked git reports
        self.diff: list[str] = []
        self.untracked: list[str] = []
        self.staged: list[str] = []
        self.unstaged: list[str] = []
        # what `git add` put into the index
        self.index: dict[str, str] = {}
        self.git_calls: list[list[str]] = []
        # the index `git add -A` was pointed at, and what that file held
        self.hashed_with: list[tuple[Path, str]] = []
        self.absent: set[str] = set()
        self.calls: list[Call] = []
        self.tools: list[Tool] = []
        self.kills: list[tuple[int, int]] = []
        self.handlers: dict[int, Handler] = {}
        self.now = 1000.0
        # called each time check.py waits
        self.on_sleep: Callable[[], None] = lambda: None
        self._rules: tuple[Rule, ...] = ()
        for name, text in FILES.items():
            self._put(name, text)
        for name in list(os.environ):
            if name.startswith(("GIT_", "OSML_")):
                monkeypatch.delenv(name)
        monkeypatch.chdir(self.repo)
        monkeypatch.setattr(check, "ENABLED", [])
        processes = SimpleNamespace(
            run=self._git,
            Popen=self._start,
            PIPE=subprocess.PIPE,
            STDOUT=subprocess.STDOUT,
            DEVNULL=subprocess.DEVNULL,
            TimeoutExpired=subprocess.TimeoutExpired,
        )
        signals = SimpleNamespace(
            SIGTERM=signal.SIGTERM,
            SIGINT=signal.SIGINT,
            SIGHUP=signal.SIGHUP,
            SIGKILL=signal.SIGKILL,
            signal=self.handlers.__setitem__,
        )
        clock = SimpleNamespace(time=lambda: self.now, sleep=self._sleep)
        # every module of check.py that imports one of these
        for module in (check_session, check_git):
            monkeypatch.setattr(module, "subprocess", processes)
        for module in (check, check_session):
            monkeypatch.setattr(module, "signal", signals)
        for module in (check, check_session, check_codegen):
            monkeypatch.setattr(module, "time", clock)
        monkeypatch.setattr(check_session.os, "killpg", self._kill)
        monkeypatch.setattr(
            check_session.shutil,
            "which",
            lambda name: None if name in self.absent else f"/bin/{name}",
        )

    def enable(self, *names: str) -> None:
        self.monkeypatch.setattr(check, "ENABLED", list(names))

    def rules(self, *rules: Rule) -> None:
        self._rules = rules

    def generated(self) -> None:
        """Leaves the app as after a codegen run."""
        front = self.repo / "frontend"
        # without the package's name every source file counts as an input
        self._put("frontend/pubspec.yaml", "name: frontend\n")
        self._put(f"frontend/{check_codegen.GENERATED}", "// generated\n")
        self._put("frontend/.dart_tool/package_config.json", "{}\n")
        self._put(f"frontend/{check_codegen.STAMP}", check_codegen.inputs_hash(front) + "\n")

    def lock_held(self) -> str:
        path = self.repo / "frontend" / check_codegen.CODEGEN_LOCK
        if path.is_file():
            for mode, held in ((fcntl.LOCK_EX, "free"), (fcntl.LOCK_SH, "shared")):
                with path.open("a") as lock:
                    try:
                        fcntl.flock(lock, mode | fcntl.LOCK_NB)
                    except BlockingIOError:
                        continue
                    return held
            return "exclusive"
        return "free"

    def _sleep(self, seconds: float) -> None:
        self.now += seconds
        self.on_sleep()

    def tree(self) -> str:
        """Stands for git's tree hash: it changes with any file git does not ignore."""
        files = sorted(p for p in self.repo.rglob("*") if p.is_file())
        digest = hashlib.sha256()
        for path in files:
            name = path.relative_to(self.repo).as_posix()
            if not name.startswith(".git/") and not any(part in name for part in IGNORED):
                digest.update(f"{name}\0".encode() + path.read_bytes() + b"\0")
        return digest.hexdigest()

    def _put(self, name: str, text: str) -> Path:
        path = self.repo / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
        return path

    def write(self, name: str, text: str = "changed = 1\n") -> Path:
        """Writes a file that git then reports as changed."""
        self.diff.append(name)
        return self._put(name, text)

    def stage(self, name: str, text: str = "x=1\n") -> None:
        self.write(name, text)
        self.staged.append(name)
        self.index[name] = text

    def argvs(self, tool: str) -> list[list[str]]:
        """What each run of the tool was given; for uv, from the tool it ran."""
        found = [c.argv for c in self.calls if c.argv[0] == tool or tool in c.argv[1:6]]
        return [argv[argv.index(tool) :] for argv in found]

    def _start(
        self,
        argv: list[str],
        cwd: Path,
        env: Mapping[str, str] | None,
        start_new_session: bool,
        **_: int,
    ) -> Tool:
        seen = os.environ if env is None else env
        hidden = sorted(k for k in seen if k in HOOK_VARIABLES)
        self.calls.append(Call(argv, Path(cwd), hidden, start_new_session, self.lock_held()))
        line = " ".join(argv)
        rule: Rule = next((r for r in self._rules if r.get("when", "") in line), {})
        if "rewrite" in rule:
            for path in (Path(cwd) / arg for arg in argv[1:]):
                if path.is_file():
                    path.write_text(path.read_text() + rule["rewrite"])
        if "creates" in rule:
            created = Path(cwd) / rule["creates"]
            created.parent.mkdir(parents=True, exist_ok=True)
            created.write_text("// written by the tool\n")
        self.now += rule.get("takes", 0.0)
        self.tools.append(Tool(self, argv, rule))
        return self.tools[-1]

    def _kill(self, pid: int, signum: int) -> None:
        self.kills.append((pid, signum))
        self.tools[pid - 100].kill(signum)

    def _git(
        self, argv: list[str], env: Mapping[str, str] | None = None, **_: object
    ) -> SimpleNamespace:
        args = argv[1:]
        self.git_calls.append(args)
        try:
            out = self._answer(args, os.environ if env is None else env)
        except LookupError:
            return SimpleNamespace(returncode=128, stdout="", stderr="fatal: bad revision")
        return SimpleNamespace(returncode=0, stdout=out, stderr="")

    def _answer(self, args: Sequence[str], env: Mapping[str, str]) -> str:
        names: list[str]
        if args[:2] == ["rev-parse", "--show-toplevel"]:
            return f"{self.repo}\n"
        if args[:2] == ["rev-parse", "--git-path"]:
            return f".git/{args[2]}\n"
        if args[:5] == ["diff", "-z", "--name-only", "--diff-filter=ACMR", "--merge-base"]:
            if args[5] not in ("HEAD", "main", "origin/main"):
                raise LookupError(args[5])
            names = self.diff
        elif args == ["diff", "-z", "--cached", "--name-only", "--diff-filter=ACMR"]:
            names = self.staged
        elif args == ["diff", "-z", "--name-only"]:
            names = self.unstaged
        elif args == ["ls-files", "-z", "--others", "--exclude-standard"]:
            names = self.untracked
        elif args == ["add", "-A"]:
            copy = Path(env["GIT_INDEX_FILE"])
            self.hashed_with.append((copy, copy.read_text()))
            names = []
        elif args == ["write-tree"]:
            assert Path(env["GIT_INDEX_FILE"]) == self.hashed_with[-1][0]
            return f"{self.tree()}\n"
        elif args[:1] == ["merge-base"] and args[2:] == ["origin/main"]:
            return f"{args[1]}-and-main\n"
        elif args[:2] == ["add", "--"]:
            self.index.update((name, (self.repo / name).read_text()) for name in args[2:])
            names = []
        else:
            raise AssertionError(f"git {' '.join(args)} is not faked")
        return "".join(f"{name}\0" for name in names)


@pytest.fixture
def checkout(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Checkout:
    return Checkout(tmp_path, monkeypatch)
