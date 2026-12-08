"""The floor guard's attention flags (bar files, tests kept, measured counts) and
its one-way ratchets, with git faked."""

from __future__ import annotations

import unittest
from collections.abc import Mapping

from tools import floor_guard
from tools.tests.test_floor_guard_lines import Files, GuardTest

CHECK = "ENABLED: list[str] = [%s]\n"
BEFORE_STEP = {"tools/check.py": CHECK % '"format"'}
REASON = "# Reason: the stub returns an untyped mapping here\n"


def step(name: str) -> dict[str, str]:
    return {"tools/check.py": CHECK % f'"format", "{name}"'}


class RatchetTest(GuardTest):
    def flags(
        self, before: Files, after: Files, renames: Mapping[str, str] = {}, ci: bool = True
    ) -> list[str]:
        """The attention flags of a change that fails nothing."""
        code, out = self.guard(before, after, renames=renames, ci=ci)
        self.assertEqual(code, 0, out)
        prefix = "attention: " if ci else "floor_guard: note: attention: "
        return [x[len(prefix) :] for x in out.splitlines() if x.startswith(prefix)]

    def assertAllowed(self, before: Files, after: Files) -> None:
        code, out = self.guard(before, after)
        self.assertEqual(code, 0, out)

    def assertRefused(self, before: Files, after: Files, *expected: str) -> None:
        """Exit 2 in CI; a note without it, where the change may be incomplete."""
        self.assertFails(self.guard(before, after), *expected)
        code, out = self.guard(before, after, ci=False)
        self.assertEqual(code, 0, out)
        for text in expected:
            self.assertIn(text, out)


class BarFiles(RatchetTest):
    PYPROJECT = (
        '[project]\nname = "b"\n\n[tool.ruff.lint]\nselect = ["E"]\n\n'
        '[tool.pytest.ini_options]\naddopts = "-n 0"\n'
    )
    PUBSPEC = "name: f\nenvironment:\n  sdk: ^3.11.0\ndev_dependencies:\n  flutter_lints: ^6.0.0\n"
    CONFTEST = (
        "pytest_plugins = ['a']\n\n\ndef pytest_configure(config):\n    config.x = 1\n\n\n"
        "def db():\n    return 1\n"
    )

    def test_whole_files(self) -> None:
        for path in [
            "ruff.toml",
            "backend/pyrightconfig.json",
            "frontend/analysis_options.yaml",
            "frontend/build.yaml",
            "Makefile",
            ".gitattributes",
            ".gitleaksignore",
            ".gitleaks.toml",
            "backend/setup.cfg",
            "frontend/test/flutter_test_config.dart",
            "tools/check.py",
            ".githooks/pre-commit",
            ".github/workflows/checks.yml",
            "CONSTRAINTS.md",
            "frontend/tool/gen_test_shards.dart",
        ]:
            with self.subTest(path=path):
                self.assertEqual(self.flags({path: "a\n"}, {path: "b\n"}), [f"bar file {path}"])
        self.assertEqual(self.flags({"Makefile": "a\n"}, {}), ["bar file Makefile"])
        self.assertEqual(
            self.flags({"tools/a.py": "x = 1\n"}, {"a.py": "x = 1\n"}, {"tools/a.py": "a.py"}),
            ["bar file tools/a.py (renamed to a.py)"],
        )
        self.assertEqual(
            self.flags({}, {"Makefile": "a\n"}, ci=False),
            ["bar file Makefile"],
        )

    def test_parts_of_settings_files(self) -> None:
        py, pub, conf = "backend/pyproject.toml", "frontend/pubspec.yaml", "backend/conftest.py"
        for path, text, old, new, part in [
            (py, self.PYPROJECT, '["E"]', '["E", "F"]', "tool.ruff.lint.select"),
            (py, self.PYPROJECT, "-n 0", "-n 4", "tool.pytest.ini_options.addopts"),
            (pub, self.PUBSPEC, "^6.0.0", "^5.0.0", "dev_dependencies: flutter_lints"),
            (pub, self.PUBSPEC, "^3.11.0", "^3.12.0", "environment"),
            (conf, self.CONFTEST, "['a']", "['b']", "pytest plugins, hooks or collection"),
            (conf, self.CONFTEST, "x = 1", "x = 2", "pytest plugins, hooks or collection"),
            (
                conf,
                self.CONFTEST,
                "def db",
                "if X:\n    collect_ignore = ['a.py']\n\n\ndef db",
                "pytest plugins, hooks or collection",
            ),
        ]:
            with self.subTest(new=new):
                _, out = self.guard({path: text}, {path: text.replace(old, new)})
                self.assertIn(f"attention: bar file {path} ({part})\n", out)
        for path, text, old, new in [
            (py, self.PYPROJECT, '"b"', '"c"'),
            (pub, self.PUBSPEC, "name: f", "name: g"),
            (conf, self.CONFTEST, "return 1", "return 2"),
        ]:
            with self.subTest(new=new):
                self.assertClean(self.guard({path: text}, {path: text.replace(old, new)}))

    def test_flags_follow_the_paths_given(self) -> None:
        files = {"Makefile": "a\n", "tools/a.py": "x = 1\n"}
        _, out = self.guard({}, files, "--", f"{self.root}/Makefile")
        self.assertEqual(out, "attention: bar file Makefile\n")


class TestsKept(RatchetTest):
    PY = "def test_a():\n    assert f()\n    with pytest.raises(E):\n        g()\n"
    DART = "void main() {\n  test('a', () {\n    expect(f(), 1);\n    verify(m.g());\n  });\n}\n"
    HELPER = "def check():\n    assert f()\n    assert g()\n"

    def test_a_removed_or_renamed_test(self) -> None:
        py, dart = "backend/tests/test_a.py", "frontend/test/a_test.dart"
        self.assertEqual(self.flags({py: self.PY}, {}), [f"test removed {py}::test_a"])
        self.assertEqual(self.flags({dart: self.DART}, {}), [f"test removed {dart}::a"])
        renamed = {py: self.PY.replace("test_a", "test_b")}
        self.assertEqual(self.flags({py: self.PY}, renamed), [f"test removed {py}::test_a"])
        in_class = "class T:\n    def test_a(self):\n        assert f()\n"
        self.assertEqual(self.flags({py: in_class}, {}), [f"test removed {py}::T.test_a"])
        helpers = "backend/tests/helpers.py"
        self.assertEqual(
            self.flags({py: self.PY}, {helpers: self.PY}, {py: helpers}),
            [f"test removed {py}::test_a"],
        )

    def test_a_moved_test_is_kept(self) -> None:
        a, b = "backend/tests/test_a.py", "backend/tests/test_b.py"
        other = self.PY.replace("test_a", "test_b")
        self.assertEqual(self.flags({a: self.PY + other}, {a: self.PY, b: other}), [])
        self.assertEqual(self.flags({a: self.PY}, {b: self.PY}, {a: b}), [])

    def test_fewer_assertions(self) -> None:
        py, dart = "backend/tests/test_a.py", "frontend/test/a_test.dart"
        weaker = self.PY.replace("    assert f()\n", "")
        self.assertEqual(
            self.flags({py: self.PY}, {py: weaker}),
            [f"assertions fell {py}::test_a from 2 to 1"],
        )
        self.assertEqual(
            self.flags({dart: self.DART}, {dart: self.DART.replace("verify(m.g());", "")}),
            [f"assertions fell {dart}::a from 2 to 1"],
        )
        helpers = "backend/tests/helpers.py"
        self.assertEqual(
            self.flags({helpers: self.HELPER}, {helpers: "def check():\n    assert f()\n"}),
            [f"assertions fell outside tests in {helpers}, from 2 to 1 over the change"],
        )

    def test_a_commented_out_assertion_fails_and_is_flagged_as_removed(self) -> None:
        for path, text, name, line, at in [
            ("backend/tests/test_a.py", self.PY, "test_a", "assert f()", "2"),
            ("frontend/test/a_test.dart", self.DART, "a", "verify(m.g());", "4"),
        ]:
            with self.subTest(path=path):
                marker = "# " if path.endswith(".py") else "// "
                after = {path: text.replace(line, marker + line)}
                self.assertFails(
                    self.guard({path: text}, after),
                    f"floor_guard: {path}:{at}: commented-out code\n",
                    f"attention: assertions fell {path}::{name} from 2 to 1\n",
                )

    def test_an_assertion_moved_to_or_from_a_helper_is_kept(self) -> None:
        py, helpers = "backend/tests/test_a.py", "backend/tests/helpers.py"
        inline = {py: "def test_a():\n    assert f()\n    assert g()\n"}
        extracted = {py: "def test_a():\n    check()\n", helpers: self.HELPER}
        self.assertEqual(self.flags(inline, extracted), [])
        self.assertEqual(self.flags(extracted, inline), [])

    def test_a_generated_test_file_is_left_out(self) -> None:
        text = "# Generated. DO NOT EDIT.\n" + self.PY
        self.assertEqual(self.flags({"test_a.py": text}, {}), [])


class Measured(RatchetTest):
    DOC = (
        "# C\n\n## Enforced\n\n| a | n |\n|---|---|\n| cover | 80 |\n\n## Measured\n\n"
        "```\n# not a heading\n```\n| check | app |\n|---|---:|\n| ANN | 1,517 |\n| types | 240 |\n"
    )

    def test_a_rising_count_is_flagged_and_does_not_fail(self) -> None:
        bar = "bar file CONSTRAINTS.md"
        for old, new, what in [
            ("1,517", "1,518", "raised: ANN / app"),
            ("| 240 |", "| some |", "no longer a number: types / app"),
            ("| types |", "| pyright |", "added: pyright / app"),
        ]:
            with self.subTest(what=what):
                after = {"CONSTRAINTS.md": self.DOC.replace(old, new)}
                self.assertEqual(
                    self.flags({"CONSTRAINTS.md": self.DOC}, after),
                    [bar, f"measured count {what}"],
                )
        for old, new in [("1,517", "1,200"), ("| types | 240 |\n", ""), ("| 80 |", "| 90 |")]:
            with self.subTest(new=new):
                after = {"CONSTRAINTS.md": self.DOC.replace(old, new)}
                self.assertEqual(self.flags({"CONSTRAINTS.md": self.DOC}, after), [bar])
        gone = {"CONSTRAINTS.md": self.DOC.replace("## Measured", "## Counted")}
        self.assertIn("measured counts removed", self.flags({"CONSTRAINTS.md": self.DOC}, gone))


class Exemptions(RatchetTest):
    PYPROJECT = "backend/pyproject.toml"
    RUFF = '[tool.ruff.lint.per-file-ignores]\n"%s" = ["%s"]\n'
    APP = "frontend/analysis_options.yaml"
    FOLDER = "frontend/lib/ui/analysis_options.yaml"
    DART = "include: package:lints/core.yaml\nlinter:\n  rules:\n    - avoid_print\n"
    OFF = "include: ../../analysis_options.yaml\nlinter:\n  rules:\n    %s: false\n"
    JSON = "backend/pyrightconfig.json"

    def test_adding_one_is_refused_and_removing_one_is_not(self) -> None:
        strict = "include: ../../analysis_options.yaml\nanalyzer:\n  language:\n    %s: false\n"
        extend = 'extend = "../pyproject.toml"\n'
        for after, expected in [
            ({self.PYPROJECT: self.RUFF % ("a.py", "S101")}, "ruff exemption added: backend: a.py"),
            ({"backend/app/ruff.toml": '[lint]\nselect = ["E"]\n'}, "backend/app: ** ALL"),
            ({"backend/app/ruff.toml": extend + 'ignore = ["B"]\n'}, "backend/app: ** B"),
            ({self.JSON: '{"ignore": ["a"]}\n'}, "pyright ignore added: backend: a"),
            ({self.FOLDER: self.OFF % "x"}, f"analyzer exemption added: {self.FOLDER}: x"),
            ({self.FOLDER: strict % "strict-casts"}, "strict-casts"),
            ({self.FOLDER: "include: package:lints/core.yaml\n"}, "include package:lints"),
            ({self.APP: "analyzer:\n  exclude:\n    - gen/**\n"}, "exclude gen/**"),
        ]:
            with self.subTest(expected=expected):
                self.assertRefused({}, after, expected)
                self.assertAllowed(after, {})
        self.assertAllowed({}, {"tools/ruff.toml": '[lint]\nselect = ["E"]\nignore = ["E501"]\n'})

    def test_lint_and_annotations_allow_their_ruff_codes(self) -> None:
        for name, code, ok in [
            ("lint", "S101", True),
            ("lint", "ANN001", False),
            ("lint", "ALL", False),
            ("annotations", "ANN001", True),
            ("annotations", "S101", False),
            ("types", "S101", False),
        ]:
            with self.subTest(name=name, code=code):
                after = {self.PYPROJECT: self.RUFF % ("tests/**", code), **step(name)}
                if ok:
                    self.assertAllowed(BEFORE_STEP, after)
                else:
                    self.assertRefused(BEFORE_STEP, after, f"backend: tests/** {code}")

    def test_a_check_already_on_allows_nothing(self) -> None:
        before = step("lint")
        after = {self.PYPROJECT: self.RUFF % ("a.py", "S101"), "tools/check.py": CHECK % '"lint"'}
        self.assertRefused(before, after, "ruff exemption added")

    def test_a_newly_selected_prefix_allows_its_codes(self) -> None:
        select = (
            '[tool.ruff.lint]\nselect = [%s]\n[tool.ruff.lint.per-file-ignores]\n"a" = ["%s"]\n'
        )
        base = {self.PYPROJECT: '[tool.ruff.lint]\nselect = ["E"]\n'}
        for prefix, code, ok in [("S", "S101", True), ("S", "SIM101", False), ("PL", "PLR1", True)]:
            with self.subTest(code=code):
                after = {self.PYPROJECT: select % (f'"E", "{prefix}"', code)}
                if ok:
                    self.assertAllowed(base, after)
                else:
                    self.assertRefused(base, after, "ruff exemption added")

    def test_types_allows_a_pyright_ignore(self) -> None:
        ignore = {self.JSON: '{\n  // read as pyright does\n  "ignore": ["a"],\n}\n'}
        self.assertAllowed(BEFORE_STEP, {**ignore, **step("types")})
        self.assertRefused(BEFORE_STEP, {**ignore, **step("lint")}, "pyright ignore added")

    def test_a_dart_rule_switched_on_or_a_new_include_allows_it(self) -> None:
        base = {self.APP: self.DART}
        on = self.DART + "    - prefer_x\n"
        switched = self.DART.replace("lints/core", "flutter_lints/flutter")
        self.assertAllowed(base, {self.APP: on, self.FOLDER: self.OFF % "prefer_x"})
        self.assertAllowed(base, {self.APP: switched, self.FOLDER: self.OFF % "any_rule"})
        self.assertRefused(base, {self.APP: on, self.FOLDER: self.OFF % "other"}, "other")
        self.assertRefused(
            base, {self.APP: self.DART + "\n", self.FOLDER: self.OFF % "any_rule"}, "any_rule"
        )
        mode = "include: ../../analysis_options.yaml\nanalyzer:\n  language:\n    %s: false\n"
        self.assertRefused(
            base, {self.APP: switched, self.FOLDER: mode % "strict-casts"}, "strict-casts"
        )

    def test_narrowing_is_free(self) -> None:
        wide = {self.PYPROJECT: self.RUFF % ("app/**", "S1")}
        self.assertAllowed(wide, {self.PYPROJECT: self.RUFF % ("app/api/**", "S101")})
        self.assertRefused(wide, {self.PYPROJECT: self.RUFF % ("**", "S101")}, "added")
        self.assertRefused(wide, {self.PYPROJECT: self.RUFF % ("app/api/**", "S")}, "added")
        self.assertAllowed({self.JSON: '{"ignore": ["a"]}'}, {self.JSON: '{"ignore": ["a/b.py"]}'})
        folder = "frontend/lib/analysis_options.yaml"
        rules = "include: ../analysis_options.yaml\nlinter:\n  rules:\n    x: false\n"
        self.assertAllowed({folder: rules}, {self.FOLDER: self.OFF % "x"})
        self.assertRefused({self.FOLDER: self.OFF % "x"}, {folder: rules}, "added")

    def test_narrowing_shapes(self) -> None:
        for new, old, ok in [
            ("app/api/**/*.py", "app/**/*.py", True),
            ("app/x.py", "app/**/*.py", True),
            ("tests/test_a*.py", "tests/test_*.py", True),
            ("tests/test_a.py", "tests/test_[ab].py", True),
            ("tests/a/test_*.py", "tests/test_*.py", False),
            ("app/api*/**/*.py", "app/**/*.py", False),
            ("app/x.txt", "app/**/*.py", False),
        ]:
            with self.subTest(new=new, old=old):
                self.assertEqual(floor_guard.narrows(new, [old]), ok)

    def test_the_strict_list_may_only_grow_even_without_ci(self) -> None:
        one = {self.PYPROJECT: '[tool.pyright]\nstrict = ["app/core"]\n'}
        two = {self.PYPROJECT: '[tool.pyright]\nstrict = ["app/core", "app/api"]\n'}
        self.assertAllowed(one, two)
        for ci in (True, False):
            self.assertFails(
                self.guard(two, one, ci=ci), "pyright strict folder removed: backend: app/api"
            )


class WholeFile(RatchetTest):
    def test_only_in_its_enabling_change(self) -> None:
        path = "backend/app/m.py"
        for text, what, name in [
            ("# ruff: noqa: S101\n", "ruff noqa S101", "lint"),
            ("# ruff: noqa: ANN001\n", "ruff noqa ANN001", "annotations"),
            ("# pyright: basic\n", "pyright basic", "types"),
            ("# isort: skip_file\n", "isort skip_file I001", "lint"),
        ]:
            with self.subTest(what=what):
                after = {path: REASON + text}
                self.assertRefused(
                    BEFORE_STEP, after, f"{path}:2: whole-file suppression added: {what}"
                )
                self.assertAllowed(BEFORE_STEP, {**after, **step(name)})
        blanket = {path: REASON + "# ruff: noqa\n", **step("lint")}
        self.assertRefused(BEFORE_STEP, blanket, "ruff noqa ALL")
        dart = {"frontend/lib/a.dart": "// " + REASON[2:] + "// coverage:ignore-file\n"}
        self.assertRefused(BEFORE_STEP, dart, "coverage ignore-file")
        self.assertAllowed(BEFORE_STEP, {**dart, **step("coverage")})
        app = "frontend/analysis_options.yaml"
        ignore = {"frontend/lib/a.dart": "// " + REASON[2:] + "// ignore_for_file: prefer_x\n"}
        on = "linter:\n  rules:\n    - prefer_x\n"
        self.assertAllowed({app: ""}, {app: on, **ignore})
        self.assertRefused({}, ignore, "ignore_for_file prefer_x")

    def test_one_moved_between_files_is_not_new(self) -> None:
        text = REASON + "# ruff: noqa: E501\nx = 1\n"
        self.assertAllowed({"a.py": text}, {"b.py": text})
        self.assertFails(
            self.guard({"a.py": text}, {"b.py": text, "c.py": text}), "whole-file suppression"
        )


class Baselines(RatchetTest):
    def test_entries_may_only_be_removed_or_lowered(self) -> None:
        for path in floor_guard.BASELINES:
            old = {path: '{"a.py": {"long": 3, "deep": 1}, "files": ["x", "y"]}'}
            lower = {path: '{"a.py": {"long": 2}, "files": ["y"]}'}
            with self.subTest(path=path):
                self.assertAllowed(old, lower)
                self.assertAllowed(old, {})
                for new in [
                    '{"a.py": {"long": 4}}',
                    '{"b.py": {"long": 1}}',
                    '{"files": ["x", "x"]}',
                    '{"a.py": {"long": "3"}}',
                ]:
                    self.assertRefused(old, {path: new}, f"{path}: baseline entry added or raised")
                self.assertRefused(old, {path: "{"}, "baseline is not valid JSON")

    def test_entries_in_a_list_of_objects(self) -> None:
        path = "tools/shape_baseline.json"
        old = {path: '[{"file": "a", "lines": 90}, {"file": "b", "lines": 80}]'}
        self.assertAllowed(old, {path: '[{"file": "b", "lines": 70}]'})
        self.assertRefused(old, {path: '[{"file": "b", "lines": 81}]'}, "raised")
        self.assertRefused(old, {path: '[{"file": "c", "lines": 1}]'}, "raised")

    def test_each_grows_only_in_its_enabling_change(self) -> None:
        for path, name in [
            ("tools/shape_baseline.json", "shape"),
            ("tools/pyright_baseline.json", "types"),
        ]:
            new = {path: '{"a.py": 1}'}
            with self.subTest(path=path):
                self.assertRefused(BEFORE_STEP, new, "baseline entry added or raised: a.py")
                self.assertAllowed(BEFORE_STEP, {**new, **step(name)})
                self.assertRefused(BEFORE_STEP, {**new, **step("lint")}, "baseline entry")


if __name__ == "__main__":
    unittest.main()
