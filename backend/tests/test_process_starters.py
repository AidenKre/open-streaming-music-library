"""Which modules may start a process. With the matching helper, the one module
that imports ``multiprocessing`` (or the process executor) is
``services/matching_helper.py``; the one module that runs a subprocess is
``services/ffmpeg_runner.py``; every other module of ``app`` stays without.

Each module is read with ``ast``, so every shape of statement and every alias
counts: ``import os, multiprocessing``, ``from concurrent.futures import
ProcessPoolExecutor``, ``from concurrent import futures``, ``os.fork()``."""

import ast
import fnmatch
from pathlib import Path

import pytest

from tests.app_source import as_tree, clear_source_cache, source_and_tree

APP = Path(__file__).resolve().parent.parent / "app"
HELPER = APP / "services" / "matching_helper.py"

# The kinds of process start, and the modules (relative to ``app``) that may use each.
ALLOWED = {
    "multiprocessing": {"services/matching_helper.py"},
    "subprocess": {"services/ffmpeg_runner.py"},
}

_OS_STARTERS = ("fork", "spawn*", "posix_spawn*", "exec*")
_ASYNCIO_STARTERS = ("create_subprocess_*",)


def _is_os_starter(name: str) -> bool:
    return any(fnmatch.fnmatchcase(name, pattern) for pattern in _OS_STARTERS)


def _is_asyncio_starter(name: str) -> bool:
    return any(fnmatch.fnmatchcase(name, pattern) for pattern in _ASYNCIO_STARTERS)


def process_starts(source: "str | ast.Module") -> list[tuple[str, int]]:
    """Every way the source (text, or a parsed module) starts a process, as (kind, line)."""
    found: list[tuple[str, int]] = []
    os_names: set[str] = set()
    asyncio_names: set[str] = set()
    tree = as_tree(source)
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            for alias in node.names:
                parts = alias.name.split(".")
                if parts[0] == "multiprocessing":
                    found.append(("multiprocessing", node.lineno))
                elif parts[0] == "subprocess":
                    found.append(("subprocess", node.lineno))
                elif alias.name.startswith("concurrent.futures.process"):
                    found.append(("process executor", node.lineno))
                elif alias.name in ("os", "asyncio"):
                    bound = alias.asname or alias.name
                    (os_names if alias.name == "os" else asyncio_names).add(bound)
        elif isinstance(node, ast.ImportFrom):
            module = node.module or ""
            if node.level:
                continue
            parts = module.split(".")
            imported = [alias.name for alias in node.names]
            if parts[0] == "multiprocessing":
                found.append(("multiprocessing", node.lineno))
            elif parts[0] == "subprocess":
                found.append(("subprocess", node.lineno))
            elif (
                module == "concurrent.futures.process"
                or (
                    module == "concurrent.futures"
                    and (
                        "ProcessPoolExecutor" in imported
                        or "process" in imported
                        or "*" in imported
                    )
                )
                or (module == "concurrent" and ("futures" in imported or "*" in imported))
            ):
                found.append(("process executor", node.lineno))
            elif module == "os" and any(name == "*" or _is_os_starter(name) for name in imported):
                found.append(("os process start", node.lineno))
            elif module == "asyncio" and any(
                name == "*" or _is_asyncio_starter(name) for name in imported
            ):
                found.append(("asyncio subprocess", node.lineno))
        elif isinstance(node, ast.Attribute):
            if node.attr == "ProcessPoolExecutor":
                found.append(("process executor", node.lineno))
            elif isinstance(node.value, ast.Name):
                if node.value.id in os_names and _is_os_starter(node.attr):
                    found.append(("os process start", node.lineno))
                elif node.value.id in asyncio_names and _is_asyncio_starter(node.attr):
                    found.append(("asyncio subprocess", node.lineno))
    return found


def _kinds(source: "str | ast.Module") -> set[str]:
    return {kind for kind, _ in process_starts(source)}


def _offenders() -> list[str]:
    offenders = []
    for path in sorted(APP.rglob("*.py")):
        relative = path.relative_to(APP).as_posix()
        for kind, line in process_starts(source_and_tree(path)[1]):
            if relative in ALLOWED.get(kind, set()):
                continue
            offenders.append(f"{relative}:{line} {kind}")
    return offenders


def test_the_matching_helper_imports_multiprocessing() -> None:
    assert "multiprocessing" in _kinds(source_and_tree(HELPER)[1])


def test_no_other_module_of_the_app_starts_a_process() -> None:
    assert _offenders() == []


def test_a_plain_import_of_multiprocessing_is_seen() -> None:
    assert _kinds("import multiprocessing\n") == {"multiprocessing"}
    assert _kinds("import multiprocessing as mp\n") == {"multiprocessing"}
    assert _kinds("from multiprocessing import Pool\n") == {"multiprocessing"}
    assert _kinds("from multiprocessing.pool import Pool\n") == {"multiprocessing"}


def test_one_statement_importing_several_modules_is_seen() -> None:
    assert _kinds("import os, multiprocessing\n") == {"multiprocessing"}
    assert _kinds("import json, subprocess, os\n") == {"subprocess"}


def test_the_process_executor_is_seen_in_every_form() -> None:
    assert _kinds("from concurrent.futures import ProcessPoolExecutor\n") == {"process executor"}
    assert _kinds(
        "from concurrent.futures import ThreadPoolExecutor, ProcessPoolExecutor as P\n"
    ) == {"process executor"}
    assert _kinds("from concurrent.futures.process import ProcessPoolExecutor\n") == {
        "process executor"
    }
    assert _kinds("import concurrent.futures.process\n") == {"process executor"}
    assert _kinds("from concurrent import futures\n") == {"process executor"}
    assert _kinds("import concurrent.futures\nx = concurrent.futures.ProcessPoolExecutor()\n") == {
        "process executor"
    }


def test_a_thread_executor_and_futures_are_not_a_process_start() -> None:
    assert _kinds("from concurrent.futures import Future, ThreadPoolExecutor, wait\n") == set()
    assert (
        _kinds("import concurrent.futures\nx = concurrent.futures.ThreadPoolExecutor()\n") == set()
    )


def test_subprocess_is_seen_in_every_form() -> None:
    assert _kinds("import subprocess\n") == {"subprocess"}
    assert _kinds("import subprocess as sp\n") == {"subprocess"}
    assert _kinds("from subprocess import Popen, run\n") == {"subprocess"}


def test_os_fork_spawn_and_exec_are_seen_whatever_the_alias() -> None:
    assert _kinds("import os\nos.fork()\n") == {"os process start"}
    assert _kinds("import os\nos.spawnv(os.P_WAIT, 'x', [])\n") == {"os process start"}
    assert _kinds("import os\nos.posix_spawn('x', [], {})\n") == {"os process start"}
    assert _kinds("import os\nos.execv('x', [])\n") == {"os process start"}
    assert _kinds("import os as o\no.execvp('x', [])\n") == {"os process start"}
    assert _kinds("import sys, os\nos.fork()\n") == {"os process start"}
    assert _kinds("from os import fork\n") == {"os process start"}
    assert _kinds("from os import path, spawnl as s\n") == {"os process start"}
    assert _kinds("from os import posix_spawnp\n") == {"os process start"}
    assert _kinds("from os import *\n") == {"os process start"}


def test_ordinary_os_use_is_not_a_process_start() -> None:
    assert _kinds("import os\nos.nice(10)\nos.replace('a', 'b')\nos.environ\n") == set()
    assert _kinds("from os import path, replace\n") == set()


def test_asyncio_subprocesses_are_seen_whatever_the_alias() -> None:
    assert _kinds("import asyncio\nasyncio.create_subprocess_exec('x')\n") == {"asyncio subprocess"}
    assert _kinds("import asyncio\nasyncio.create_subprocess_shell('x')\n") == {
        "asyncio subprocess"
    }
    assert _kinds("import asyncio as aio\naio.create_subprocess_exec('x')\n") == {
        "asyncio subprocess"
    }
    assert _kinds("from asyncio import create_subprocess_exec\n") == {"asyncio subprocess"}
    assert _kinds("import json, asyncio\nasyncio.create_subprocess_exec('x')\n") == {
        "asyncio subprocess"
    }


def test_ordinary_asyncio_use_is_not_a_process_start() -> None:
    assert _kinds("import asyncio\nasyncio.sleep(1)\nasyncio.get_running_loop()\n") == set()
    assert _kinds("from asyncio import sleep\n") == set()


def test_a_line_number_is_reported() -> None:
    assert process_starts("import json\nimport os, multiprocessing\n") == [("multiprocessing", 2)]


# Every tool call names what it runs under. ``ffmpeg_runner.py`` makes the
# runner's own default; a ``ToolOptions(`` that is the direct argument of
# ``tool_options(...)`` merges into the outer value and so inherits its ``held``.
_HELD_EXEMPT = {"services/ffmpeg_runner.py"}


def _call_name(node: ast.Call) -> str | None:
    if isinstance(node.func, ast.Name):
        return node.func.id
    if isinstance(node.func, ast.Attribute):
        return node.func.attr
    return None


def tool_options_without_held(source: "str | ast.Module") -> list[int]:
    """The lines of every ``ToolOptions(`` that does not name ``held=``, the
    merge form inside ``tool_options(...)`` excepted."""
    tree = as_tree(source)
    merged: set[int] = set()
    for node in ast.walk(tree):
        if isinstance(node, ast.Call) and _call_name(node) == "tool_options":
            merged.update(id(arg) for arg in node.args)
    lines = []
    for node in ast.walk(tree):
        if (
            not isinstance(node, ast.Call)
            or _call_name(node) != "ToolOptions"
            or id(node) in merged
        ):
            continue
        if not any(keyword.arg == "held" for keyword in node.keywords):
            lines.append(node.lineno)
    return sorted(lines)


def _takes_tool_options(arguments: ast.arguments) -> tuple[int | None, bool] | None:
    """For a function with an ``options: ToolOptions`` parameter: its index among
    the positional parameters (None when keyword-only) and whether the first
    parameter is ``self`` or ``cls``. None for any other function."""
    positional = arguments.posonlyargs + arguments.args
    for index, arg in enumerate(positional):
        if (
            arg.arg == "options"
            and arg.annotation is not None
            and "ToolOptions" in ast.unparse(arg.annotation)
        ):
            bound = bool(positional) and positional[0].arg in ("self", "cls")
            return index, bound
    for arg in arguments.kwonlyargs:
        if (
            arg.arg == "options"
            and arg.annotation is not None
            and "ToolOptions" in ast.unparse(arg.annotation)
        ):
            return None, False
    return None


# A module's functions by name: for each definition, where ``options`` is taken
# (see ``_takes_tool_options``), or None when it takes no ``ToolOptions``.
Defs = dict[str, list[tuple[int | None, bool] | None]]


def definitions(source: "str | ast.Module") -> Defs:
    defs: Defs = {}
    for node in ast.walk(as_tree(source)):
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
            defs.setdefault(node.name, []).append(_takes_tool_options(node.args))
    return defs


def _module_of(relative: str) -> str:
    parts = ["app", *relative.removesuffix(".py").split("/")]
    return ".".join(parts[:-1] if parts[-1] == "__init__" else parts)


def _bindings(tree: ast.Module, module: str) -> dict[str, str]:
    """The names the source binds by import to a module or a member of one, as
    the dotted path they stand for."""
    bound: dict[str, str] = {}
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            for alias in node.names:
                if alias.asname:
                    bound[alias.asname] = alias.name
        elif isinstance(node, ast.ImportFrom):
            base = node.module or ""
            if node.level:
                package = module.split(".")[: len(module.split(".")) - node.level]
                base = ".".join(package + ([base] if base else []))
            for alias in node.names:
                bound[alias.asname or alias.name] = f"{base}.{alias.name}"
    return bound


def calls_without_options(
    source: "str | ast.Module", modules: dict[str, Defs], module: str = "planted"
) -> list[tuple[str, int]]:
    """Every call of a function that takes ``options: ToolOptions`` and is called
    without them, by keyword or by position, as (name, line). A call is matched
    to the functions it can reach: a bare name to this module's own definition
    or to what it was imported as; ``module.name`` to that module's definition;
    any other ``x.name`` to every definition of that name across the modules,
    and it is one only when each of them takes ``options``."""
    tree = as_tree(source)
    bound = _bindings(tree, module)
    own = modules.get(module) or definitions(source)
    found = []
    for node in ast.walk(tree):
        if not isinstance(node, ast.Call):
            continue
        name = _call_name(node)
        if name is None:
            continue
        candidates: list[tuple[int | None, bool] | None] = []
        if isinstance(node.func, ast.Name) and name in own:
            candidates = own[name]
        elif isinstance(node.func, ast.Name) and name in bound:
            target, _, member = bound[name].rpartition(".")
            candidates = modules.get(target, {}).get(member, [])
        elif (
            isinstance(node.func, ast.Attribute)
            and isinstance(node.func.value, ast.Name)
            and bound.get(node.func.value.id, node.func.value.id) in modules
        ):
            candidates = modules[bound.get(node.func.value.id, node.func.value.id)].get(name, [])
        else:
            candidates = [d for defs in modules.values() for d in defs.get(name, [])]
        if not candidates or any(c is None for c in candidates):
            continue
        if any(keyword.arg in ("options", None) for keyword in node.keywords):
            continue
        if any(isinstance(arg, ast.Starred) for arg in node.args):
            continue
        passed = False
        for index, method in candidates:
            if index is None:
                continue
            # Called through an attribute, a method's ``self`` is not written.
            position = index - 1 if method and isinstance(node.func, ast.Attribute) else index
            if len(node.args) > position:
                passed = True
        if not passed:
            found.append((name, node.lineno))
    return found


def _app_sources() -> dict[str, ast.Module]:
    return {
        path.relative_to(APP).as_posix(): source_and_tree(path)[1]
        for path in sorted(APP.rglob("*.py"))
    }


def test_every_tool_options_of_the_app_names_held() -> None:
    offenders = [
        f"{relative}:{line}"
        for relative, source in _app_sources().items()
        if relative not in _HELD_EXEMPT
        for line in tool_options_without_held(source)
    ]
    assert offenders == []


def test_no_function_of_the_app_taking_tool_options_is_called_without_them() -> None:
    sources = _app_sources()
    modules = {_module_of(relative): definitions(source) for relative, source in sources.items()}
    # The check reads something: the identity compute takes its options.
    assert modules["app.services.audio_identity"]["compute_identity"] == [(None, False)]
    offenders = [
        f"{relative}:{line} {name}"
        for relative, source in sources.items()
        for name, line in calls_without_options(source, modules, _module_of(relative))
    ]
    assert offenders == []


def test_a_tool_options_without_held_is_seen() -> None:
    assert tool_options_without_held("ToolOptions()\n") == [1]
    assert tool_options_without_held("x = 1\nToolOptions(registry=r, job_id=j)\n") == [2]
    assert tool_options_without_held("ffmpeg_runner.ToolOptions(low_priority=True)\n") == [1]
    assert tool_options_without_held("f(options=ToolOptions(\n    registry=r,\n))\n") == [1]


def test_a_tool_options_naming_held_or_merged_is_not_seen() -> None:
    assert tool_options_without_held("ToolOptions(held=slot)\n") == []
    assert tool_options_without_held("ToolOptions(registry=r, held=ToolLane.STARTUP)\n") == []
    assert (
        tool_options_without_held("with tool_options(ToolOptions(registry=r)):\n    pass\n") == []
    )
    assert (
        tool_options_without_held(
            "with metadata.tool_options(ToolOptions(registry=r)):\n    pass\n"
        )
        == []
    )
    # Only the direct argument merges: one nested deeper is seen.
    assert tool_options_without_held("with tool_options(wrap(ToolOptions())):\n    pass\n") == [1]


PLANTED_TAKERS = (
    "def probe(path, *, options: ToolOptions = NO_OPTIONS):\n    pass\n"
    "def run(cmd, timeout, options: ToolOptions = NO_OPTIONS):\n    pass\n"
    "class Worker:\n"
    "    def step(self, path, options: 'ToolOptions'):\n        pass\n"
    "def other(path, options=None):\n    pass\n"
)


PLANTED_TOOLS = {
    "app.tools": definitions(PLANTED_TAKERS),
    "app.other": definitions("def probe(conn, *, owner_id):\n    pass\n"),
}


def test_a_call_without_options_is_seen() -> None:
    modules = {"app.tools": definitions(PLANTED_TAKERS)}
    assert calls_without_options("probe(path)\n", modules) == [("probe", 1)]
    assert calls_without_options("x = 1\nworker.run(cmd, 5)\n", modules) == [("run", 2)]
    assert calls_without_options("worker.step(path)\n", modules) == [("step", 1)]
    assert calls_without_options("from app import tools\ntools.probe(path)\n", PLANTED_TOOLS) == [
        ("probe", 2)
    ]
    assert calls_without_options("from app.tools import probe as p\np(path)\n", PLANTED_TOOLS) == [
        ("p", 2)
    ]
    # The module's own definition is the one a bare name reaches.
    assert calls_without_options(PLANTED_TAKERS + "probe(path)\n", PLANTED_TOOLS) == [("probe", 10)]


def test_a_call_passing_options_by_keyword_or_position_is_not_seen() -> None:
    modules = {"app.tools": definitions(PLANTED_TAKERS)}
    assert calls_without_options("probe(path, options=opts)\n", modules) == []
    assert calls_without_options("run(cmd, 5, opts)\n", modules) == []
    assert calls_without_options("worker.step(path, opts)\n", modules) == []
    assert calls_without_options("probe(path, **kwargs)\n", modules) == []
    # A function whose ``options`` is not a ``ToolOptions`` is not one of them.
    assert calls_without_options("other(path)\n", modules) == []


def test_a_call_that_reaches_a_function_without_options_is_not_seen() -> None:
    # Its own module's function, or the one it imported, takes no options.
    own = "def probe(conn, *, owner_id):\n    pass\nprobe(conn, owner_id=1)\n"
    assert calls_without_options(own, PLANTED_TOOLS) == []
    assert (
        calls_without_options(
            "from app.other import probe\nprobe(conn, owner_id=1)\n", PLANTED_TOOLS
        )
        == []
    )
    assert (
        calls_without_options(
            "from app import other\nother.probe(conn, owner_id=1)\n", PLANTED_TOOLS
        )
        == []
    )
    # Through any other attribute, a name with a definition that takes none may be either.
    assert calls_without_options("ctx.probe(path)\n", PLANTED_TOOLS) == []


def test_the_live_guards_parse_each_app_file_once_for_all_their_passes(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    passes = (
        test_no_other_module_of_the_app_starts_a_process,
        test_every_tool_options_of_the_app_names_held,
        test_no_function_of_the_app_taking_tool_options_is_called_without_them,
    )
    for run_pass in passes:
        run_pass()  # the first run fills the cache
    parsed = []
    real_parse = ast.parse
    monkeypatch.setattr(
        ast, "parse", lambda *args, **kwargs: parsed.append(args) or real_parse(*args, **kwargs)
    )

    for run_pass in passes:
        run_pass()

    assert parsed == []


def _planted_module(tmp_path: Path, source: str) -> Path:
    path = tmp_path / "ordinary.py"
    clear_source_cache(path)
    path.write_text(source, encoding="utf-8")
    return path


def test_the_live_tree_and_planted_source_report_the_same_offenders_and_locations() -> None:
    # Every sixth module, and the two that may start a process: parsing the text again is the cost.
    sample = [*sorted(APP.rglob("*.py"))[::6], HELPER, APP / "services" / "ffmpeg_runner.py"]
    for path in sample:
        source, tree = source_and_tree(path)
        assert process_starts(tree) == process_starts(source), path
        assert tool_options_without_held(tree) == tool_options_without_held(source), path
        assert definitions(tree) == definitions(source), path


def test_a_process_starter_planted_in_an_ordinary_module_is_seen_from_its_tree(
    tmp_path: Path,
) -> None:
    source = "import json\nimport subprocess\n\n\ndef run():\n    return subprocess.run(['x'])\n"
    path = _planted_module(tmp_path, source)

    tree = source_and_tree(path)[1]
    assert process_starts(tree) == process_starts(source) == [("subprocess", 2)]
    # A changed source is read again only after the cache is cleared on purpose.
    path.write_text("import json\n", encoding="utf-8")
    clear_source_cache(path)
    assert process_starts(source_and_tree(path)[1]) == []
    clear_source_cache(path)


def test_an_optionless_call_planted_in_an_ordinary_module_is_seen_from_its_tree(
    tmp_path: Path,
) -> None:
    source = "from app.tools import probe\nprobe(path)\nToolOptions(registry=r)\n"
    path = _planted_module(tmp_path, source)

    tree = source_and_tree(path)[1]
    assert (
        calls_without_options(tree, PLANTED_TOOLS)
        == calls_without_options(source, PLANTED_TOOLS)
        == [("probe", 2)]
    )
    assert tool_options_without_held(tree) == tool_options_without_held(source) == [3]
    clear_source_cache(path)
