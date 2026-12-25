"""tools/check.py: the app's generated code, its lock and the steps that need it."""

from __future__ import annotations

import fcntl
import os
import re
from collections.abc import Iterator
from contextlib import contextmanager
from pathlib import Path

import pytest

from tools import check, check_codegen
from tools.tests.conftest import Checkout, Rule
from tools.tests.test_check_core import run

PUB_GET = ["flutter", "pub", "get"]
BUILD = ["dart", "run", "build_runner", "build", "--delete-conflicting-outputs"]
BUILDS: Rule = {"when": "build_runner", "creates": check_codegen.GENERATED}
FAILS: Rule = {"when": "build_runner", "exit": 1, "say": "conflict\n"}
FIX = ["dart", "fix", "--apply", "lib/util.dart"]
FORMAT = ["dart", "format", "lib/util.dart"]
ANALYZE = ["dart", "analyze", "--fatal-infos", "lib/util.dart"]
STALE = "check: the generated Dart code is stale, so {} was skipped; "


def ran(checkout: Checkout) -> list[list[str]]:
    return [c.argv for c in checkout.calls]


def stale(checkout: Checkout) -> bool:
    return check_codegen.codegen_stale(checkout.repo / "frontend")


@contextmanager
def held(checkout: Checkout, mode: int) -> Iterator[None]:
    """Another run holding the generated-code lock."""
    path = checkout.repo / "frontend" / check_codegen.CODEGEN_LOCK
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("a") as lock:
        fcntl.flock(lock, mode)
        yield


# --- codegen ------------------------------------------------------------------------


def test_codegen_fetches_missing_packages_builds_once_and_then_does_nothing(
    checkout: Checkout,
) -> None:
    checkout.rules(BUILDS)
    assert run("codegen") == check.OK
    assert [(c.argv, c.cwd.name, c.lock) for c in checkout.calls] == [
        (PUB_GET, "frontend", "exclusive"),
        (BUILD, "frontend", "exclusive"),
    ]
    assert not stale(checkout)
    (checkout.repo / "frontend/.dart_tool/package_config.json").write_text("{}")
    assert run("codegen") == check.OK
    assert len(checkout.calls) == 2


# A database library like the app's: one app file imported directly, one only through it.
DATABASE = {
    "frontend/lib/database/database.dart": (
        "import 'package:frontend/models/dto/client_track_dto.dart';\n"
        "import 'package:frontend/models/editable_fields.dart';\n"
        "part 'database.g.dart';\n"
        "@DriftDatabase(tables: [])\n"
        "class AppDatabase {}\n"
    ),
    "frontend/lib/models/dto/client_track_dto.dart": (
        "import 'package:frontend/services/local_resettable.dart';\n"
    ),
    "frontend/lib/models/editable_fields.dart": "class EditableFields {}\n",
    "frontend/lib/services/local_resettable.dart": "class LocalResettable {}\n",
}


@pytest.mark.parametrize(
    "name",
    [
        "lib/models/dto/client_track_dto.dart",
        "lib/models/editable_fields.dart",
        "lib/services/local_resettable.dart",
        "build.yaml",
        "pubspec.yaml",
        "pubspec.lock",
        "pubspec_overrides.yaml",
        "analysis_options.yaml",
        "drift_schemas/default/drift_schema_v1.json",
        "test/drift/default/migration_test.dart",
        "lib/database/tables.dart",
        "lib/database/new.dart",
    ],
)
def test_a_changed_input_makes_the_code_stale(checkout: Checkout, name: str) -> None:
    for path, text in DATABASE.items():
        checkout.write(path, text)
    checkout.generated()
    assert not stale(checkout)
    checkout.write(f"frontend/{name}")
    assert stale(checkout)
    checkout.rules(BUILDS)
    assert run("codegen") == check.OK
    assert ran(checkout) == [BUILD]
    assert not stale(checkout)


def test_other_files_leave_the_code_current_but_a_missing_output_does_not(
    checkout: Checkout,
) -> None:
    checkout.generated()
    checkout.write("frontend/lib/util.dart")
    checkout.write("frontend/lib/database/other.g.dart")
    assert not stale(checkout)
    (checkout.repo / "frontend" / check_codegen.GENERATED).unlink()
    assert stale(checkout)


def test_the_inputs_cover_what_the_database_library_imports() -> None:
    front = Path(__file__).resolve().parents[2] / "frontend"
    inputs = set(check_codegen.codegen_sources(front))
    assert front / "lib/database/database.dart" in inputs
    # reached only through the files database.dart imports
    assert front / "lib/models/dto/track_metadata_dto.dart" in inputs
    assert inputs != set(check_codegen._sources(front)), "fell back to every source"
    for path in inputs:
        if path.suffix != ".dart" or not path.is_file() or path.name.endswith(".g.dart"):
            continue
        text = path.read_text(encoding="utf-8")
        for name in re.findall(r"^import 'package:frontend/([^']+)'", text, re.M):
            assert front / "lib" / name in inputs, (path, name)
        for name in re.findall(r"^(?:import|export|part) '([^':]+)'", text, re.M):
            assert Path(os.path.normpath(path.parent / name)) in inputs, (path, name)


@pytest.mark.parametrize("failing", ["pub get", "build_runner"])
def test_a_failed_step_leaves_the_code_stale(checkout: Checkout, failing: str) -> None:
    checkout.generated()
    checkout.write("frontend/build.yaml")
    if failing == "pub get":
        (checkout.repo / "frontend/.dart_tool/package_config.json").unlink()
    checkout.rules({"when": failing, "exit": 1})
    assert run("codegen") == check.PROBLEMS
    assert stale(checkout)
    assert len(checkout.calls) == 1


def test_a_failed_build_is_stale_even_if_the_inputs_go_back(checkout: Checkout) -> None:
    checkout.generated()
    checkout.write("frontend/build.yaml")
    checkout.rules(FAILS)
    run("codegen")
    (checkout.repo / "frontend/build.yaml").unlink()
    assert stale(checkout)


def test_codegen_waits_for_readers_until_the_deadline(
    checkout: Checkout, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    monkeypatch.setenv("OSML_RUN_DEADLINE", str(checkout.now + 1))
    with held(checkout, fcntl.LOCK_SH):
        assert run("codegen") == check.OUT_OF_TIME
    assert checkout.calls == []
    assert capsys.readouterr().out == "check: out of time\n"


def test_what_another_run_generated_meanwhile_is_not_built_again(checkout: Checkout) -> None:
    checkout.generated()
    checkout.write("frontend/build.yaml")
    path = checkout.repo / "frontend" / check_codegen.CODEGEN_LOCK
    with path.open("a") as other:
        fcntl.flock(other, fcntl.LOCK_EX)

        def finish() -> None:
            checkout.generated()
            fcntl.flock(other, fcntl.LOCK_UN)

        checkout.on_sleep = finish
        assert run("codegen") == check.OK
    assert checkout.calls == []


# --- the steps that read the generated code -----------------------------------------


@pytest.mark.parametrize(
    ("args", "step"),
    [
        (("fast", "--base", "HEAD"), ANALYZE),
        (("fix", "--base", "HEAD"), FIX),
        (("tests", "--base", "HEAD"), ["flutter", "test"]),
    ],
)
def test_stale_code_is_regenerated_before_a_step_that_reads_it(
    checkout: Checkout, args: tuple[str, ...], step: list[str]
) -> None:
    checkout.enable("lint", "tests")
    checkout.generated()
    (checkout.repo / "frontend" / check_codegen.GENERATED).unlink()
    checkout.write("frontend/lib/util.dart")
    # the test named after it, for `tests` to select
    (checkout.repo / "frontend/test").mkdir()
    (checkout.repo / "frontend/test/util_test.dart").write_text("")
    checkout.rules(BUILDS)
    assert run(*args) == check.OK
    build, reader = checkout.calls
    assert build.argv == BUILD
    assert (reader.argv[:2], reader.lock) == (step[:2], "shared")


@pytest.mark.parametrize(("command", "left"), [("fast", "the Dart analyzer"), ("fix", "dart fix")])
def test_a_commit_skips_the_step_instead_of_regenerating(
    checkout: Checkout, capsys: pytest.CaptureFixture[str], command: str, left: str
) -> None:
    checkout.enable("format", "lint")
    checkout.stage("frontend/lib/util.dart")
    for _ in range(2):
        checkout.calls.clear()
        assert run(command, "--staged") == check.OK
        assert capsys.readouterr().out.startswith(STALE.format(left))
        # not recorded as a pass, so the second run says it again
        assert [argv[1] for argv in ran(checkout)] == ["format"]


def test_a_failed_build_stops_the_analyzer_but_not_the_formatter(
    checkout: Checkout, capsys: pytest.CaptureFixture[str]
) -> None:
    checkout.enable("format", "lint")
    checkout.generated()
    checkout.write("frontend/build.yaml")
    checkout.write("frontend/lib/util.dart")
    checkout.rules(FAILS)
    assert run("fix", "--base", "HEAD") == check.PROBLEMS
    assert ran(checkout) == [BUILD, FORMAT]
    assert capsys.readouterr().out == "check: build_runner failed:\nconflict\n"
    checkout.calls.clear()
    assert run("fast", "--base", "HEAD") == check.PROBLEMS
    assert [argv[1] for argv in ran(checkout)] == ["format", "run"]


# --- dart fix -----------------------------------------------------------------------


@pytest.mark.parametrize(("takes", "fixed"), [(0.0, 20), (20.0, 2)])
def test_dart_fix_takes_one_file_a_run_within_its_limits(
    checkout: Checkout, takes: float, fixed: int
) -> None:
    checkout.enable("lint")
    checkout.generated()
    for i in range(25):
        checkout.write(f"frontend/lib/f{i:02}.dart")
    checkout.rules({"when": "dart fix", "takes": takes})
    assert run("fix", "--base", "HEAD") == check.OK
    assert ran(checkout) == [["dart", "fix", "--apply", f"lib/f{i:02}.dart"] for i in range(fixed)]


def test_fix_staged_stages_what_dart_fix_rewrote(checkout: Checkout) -> None:
    checkout.enable("lint")
    checkout.generated()
    checkout.stage("frontend/lib/util.dart")
    checkout.rules({"when": "dart fix", "rewrite": "// fixed\n"})
    assert run("fix", "--staged") == check.OK
    assert checkout.index["frontend/lib/util.dart"] == "x=1\n// fixed\n"


# --- coverage -----------------------------------------------------------------------


def test_coverage_imports_load_every_library_but_parts_and_generated_code(
    checkout: Checkout,
) -> None:
    checkout.generated()
    checkout.write("frontend/lib/database/database.dart", "part 'tables.dart';\n")
    checkout.write("frontend/lib/database/tables.dart", "part of 'database.dart';\n")
    checkout.write("frontend/lib/a.dart", "// part of the story\n")
    assert run("coverage-imports") == check.OK
    out = checkout.repo / "frontend/test_shards/coverage_imports_test.dart"
    assert out.read_text().splitlines()[1:] == [
        "import 'package:flutter_test/flutter_test.dart';",
        "import 'package:frontend/a.dart' as lib_0;",
        "import 'package:frontend/database/database.dart' as lib_1;",
        "import 'package:frontend/util.dart' as lib_2;",
        "",
        "void main() {",
        "  test('every library in lib/ loads', () {});",
        "}",
    ]


def lcov(checkout: Checkout, *sources: str) -> Path:
    path = checkout.repo / "frontend/coverage/lcov.info"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("".join(f"SF:{source}\nDA:1,0\nend_of_record\n" for source in sources))
    return path


def test_coverage_assert_names_the_changed_files_without_a_record(
    checkout: Checkout, capsys: pytest.CaptureFixture[str]
) -> None:
    for name in ("lib/util.dart", "lib/new.dart", "lib/x.g.dart", "test/x_test.dart"):
        checkout.write(f"frontend/{name}")
    checkout.diff.append("frontend/lib/deleted.dart")
    lcov(checkout, "lib/util.dart")
    assert run("coverage-assert", "--base", "main") == check.PROBLEMS
    assert capsys.readouterr().out == (
        "check: these changed files have no record in coverage/lcov.info:\nfrontend/lib/new.dart\n"
    )


# Files of which a coverage run records nothing.
DECLARING = {
    "exports": """
// The page.
export 'view/page.dart' show Page;
import 'a.dart' if (x) 'b.dart';
""",
    "commands": """
/// Calls `press() { … }`.
@immutable
abstract interface class AlbumCommands implements Base<int> {
  void press(String id, {bool twice = false});
  Future<void> /* later() => 1 */ refresh();
  @Deprecated('open() => shut()')
  int? get count;
  set count(int? value);
}
""",
    "values": """
library;
const limit = 500, codes = {'a': [1, 2], 'b': <int>[]};
const text = 'a => b; { $limit }';
typedef ServerFile = ({int? version, String? codec});
typedef Read<T> = T Function(int);
class Priority { static const int first = 100; static const all = {first}; }
mixin Marked {}
abstract class ViewModel<S> extends Notifier<S> {}
sealed class Kind = Base with Marked;
""",
    "enums": """
enum Sort { title, artist }
enum Box implements Look {
  @deprecated
  ticked(Sign.ticked, sizes: {1: 'a'}),
  empty(Sign.empty);

  const Box(this.sign, {this.sizes = const {}}) : wide = sign == Sign.ticked;
  const Box.small(Sign sign) : this(sign);
  final Sign sign;
  final Map<int, String> sizes;
  static const first = Box.ticked;
}
""",
}
# One line of code that can run, whatever is around it.
RUNNING = (
    "int one() => 1;",
    "void run() { stop(); }",
    "int get one { return 1; }",
    "final one = make();",
    "var ones = {1: 2};",
    "late final one = make();",
    "class A { const A(); }",
    "class A { A.named(this.a); final int a; }",
    "class A { factory A() = B; }",
    "class A { static final a = make(); }",
    "class A { final a = {1}; }",
    "class A { String get a => 'a'; }",
    "abstract class A { void a(); void b() {} }",
    "mixin A { int a() => 1; }",
    "enum A { a, b; String get text => 'a'; }",
    "enum A { a; static A? find() { return null; } }",
    "extension A on int { int get twice => this * 2; }",
    "extension type A(int a) {}",
    "class A { bool operator ==(Object other) => true; }",
    "const a = 1; int b() => a;",
    "typedef A = int; class B { void c() async {} }",
    "something the check does not know;",
)


def test_coverage_assert_passes_the_files_that_hold_only_declarations(
    checkout: Checkout, capsys: pytest.CaptureFixture[str]
) -> None:
    for name, text in DECLARING.items():
        checkout.write(f"frontend/lib/{name}.dart", text)
    checkout.write("frontend/lib/new.dart")
    lcov(checkout)
    assert run("coverage-assert", "--base", "main") == check.PROBLEMS
    assert capsys.readouterr().out == (
        "check: these changed files have no record in coverage/lcov.info:\nfrontend/lib/new.dart\n"
    )


@pytest.mark.parametrize("line", RUNNING)
def test_coverage_assert_names_a_new_file_with_one_line_that_can_run(
    checkout: Checkout, capsys: pytest.CaptureFixture[str], line: str
) -> None:
    for name, text in DECLARING.items():
        checkout.write(f"frontend/lib/{name}.dart", f"{text}{line}\n")
    checkout.write("frontend/lib/quiet.dart", DECLARING["values"])
    lcov(checkout)
    assert run("coverage-assert", "--base", "main") == check.PROBLEMS
    assert capsys.readouterr().out.splitlines()[1:] == [
        f"frontend/lib/{name}.dart" for name in DECLARING
    ]


def test_coverage_assert_writes_the_paths_as_git_names_them(checkout: Checkout) -> None:
    checkout.write("frontend/lib/util.dart")
    other = checkout.write("frontend/lib/other.dart")
    report = lcov(checkout, "lib/util.dart", str(other))
    for _ in range(2):
        assert run("coverage-assert", "--base", "main") == check.OK
        assert [line for line in report.read_text().splitlines() if line.startswith("SF:")] == [
            "SF:frontend/lib/util.dart",
            "SF:frontend/lib/other.dart",
        ]


def test_coverage_assert_needs_the_report(
    checkout: Checkout, capsys: pytest.CaptureFixture[str]
) -> None:
    assert run("coverage-assert", "--base", "main") == check.PROBLEMS
    assert "frontend/coverage/lcov.info is missing" in capsys.readouterr().out
