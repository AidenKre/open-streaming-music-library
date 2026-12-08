"""The floor guard's diff reader and line rules, with git faked: a change is a set
of files before it, at HEAD and in the working tree."""

from __future__ import annotations

import contextlib
import difflib
import hashlib
import io
import os
import subprocess
import tempfile
import unittest
from collections.abc import Mapping
from pathlib import Path
from typing import ClassVar
from unittest import mock

from tools import floor_guard

REASON = "Reason: the stub returns an untyped mapping here"
FIVE = "the platform channel is not mocked"
Files = Mapping[str, str]


class FakeGit:
    """Answers the git commands the guard runs."""

    def __init__(
        self, root: str, trees: Mapping[str, Files], message: str, renames: Mapping[str, str]
    ) -> None:
        self.root, self.trees, self.message, self.renames = root, trees, message, renames
        self.blobs: dict[str, str] = {}
        self.calls: list[tuple[list[str], Mapping[str, str] | None]] = []

    def oid(self, text: str | None) -> str:
        if text is None:
            return "0" * 40
        oid = hashlib.sha256(text.encode()).hexdigest()[:40]
        self.blobs[oid] = text
        return oid

    def raw_diff(self, head: str) -> str:
        old, new = self.trees["base"], self.trees[head]
        pairs = list(self.renames.items())
        renamed = {p for pair in pairs for p in pair}
        pairs += [(p, p) for p in sorted({*old, *new} - renamed) if old.get(p) != new.get(p)]
        out = ""
        for was, now in pairs:
            status = "R090" if was != now else "A" if was not in old else "M"
            status = "D" if now not in new else status
            ids = f"{self.oid(old.get(was))} {self.oid(new.get(now))}"
            paths = f"{was}\0{now}" if was != now else now
            out += f":100644 100644 {ids} {status}\0{paths}\0"
        return out

    def answer(self, args: list[str], stdin: bytes) -> str:
        if args[:2] == ["rev-parse", "--show-toplevel"]:
            return self.root
        if args[0] == "rev-parse":
            return os.path.join(self.root, "index")
        if args[0] == "merge-base":
            if args[1] != "main":
                raise ValueError(args[1])
            return "base"
        if args[0] == "write-tree":
            return "worktree"
        if args[0] == "log":
            return self.message
        if args[:2] == ["diff", "--raw"]:
            return self.raw_diff(args[-1])
        if args[0] == "diff":
            old, new = (self.blobs[i].splitlines(True) for i in args[-2:])
            return "".join(difflib.unified_diff(old, new, n=0))
        if args[0] == "cat-file":
            texts = ((i, self.blobs[i]) for i in stdin.decode().split())
            return "".join(f"{i} blob {len(t.encode())}\n{t}\n" for i, t in texts)
        return ""

    def run(
        self,
        argv: list[str],
        env: Mapping[str, str] | None = None,
        input: bytes = b"",
        **_: bool,
    ) -> subprocess.CompletedProcess[bytes]:
        self.calls.append((argv[1:], env))
        try:
            out = self.answer(argv[1:], input)
        except ValueError:
            return subprocess.CompletedProcess(argv, 128, b"", b"fatal: bad revision")
        return subprocess.CompletedProcess(argv, 0, out.encode(), b"")


class GuardTest(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = os.path.realpath(tmp.name)
        self.addCleanup(os.chdir, os.getcwd())
        env = mock.patch.dict(os.environ)
        env.start()
        self.addCleanup(env.stop)
        os.environ.pop("GITHUB_STEP_SUMMARY", None)
        os.environ.pop("GIT_INDEX_FILE", None)

    def guard(
        self,
        before: Files,
        after: Files,
        *args: str,
        ci: bool = True,
        committed: Files | None = None,
        message: str = "change",
        renames: Mapping[str, str] = {},
    ) -> tuple[int, str]:
        """Run the guard on BEFORE changed to AFTER (committed, unless COMMITTED
        says what HEAD holds). Returns the exit code and the output."""
        head = after if committed is None else committed
        trees = {"base": before, "HEAD": head, "worktree": after}
        self.git = FakeGit(self.root, trees, message, renames)
        out = io.StringIO()
        argv = ["--base", "main", *(["--ci"] if ci else []), *args]
        fake = mock.patch.object(floor_guard.subprocess, "run", self.git.run)
        with fake, contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
            code = floor_guard.main(argv)
        return code, out.getvalue()

    def assertFails(self, result: tuple[int, str], *expected: str) -> None:
        code, out = result
        self.assertEqual(code, 2, out)
        for text in expected:
            self.assertIn(text, out)

    def assertClean(self, result: tuple[int, str]) -> None:
        self.assertEqual(result, (0, ""))


class ReasonLines(GuardTest):
    def test_python_suppressions_need_a_reason_line_directly_above(self) -> None:
        for text, line in [
            ("x = f()  # noqa: S101\n", 1),
            ("x = f()  # NOQA\n", 1),
            ("# ruff: noqa: E501\n", 1),
            ("x: int = f()  # pyright: ignore[reportAssignmentType]\n", 1),
            ("# pyright: basic\n", 1),
            ("# pyright: strict  # noqa\n", 1),
            ("def f() -> None:  # pragma: no cover\n    pass\n", 1),
            ("x = [1,2]  # fmt: skip\n", 1),
            ("# fmt: off\nx = [1,2]\n", 1),
            ("import b  # isort: skip\n", 1),
            ("# Reason: too short here\nx = f()  # noqa\n", 2),
            (f"# {REASON}\n\nx = f()  # noqa\n", 3),
            (f"# {REASON}\ny = 1\nx = f()  # noqa\n", 3),
            ("# the stub returns an untyped mapping\n# Reason:\nx = f()  # noqa\n", 3),
        ]:
            with self.subTest(text=text):
                self.assertFails(self.guard({}, {"a.py": text}), f"a.py:{line}: suppression")

    def test_a_reasoned_suppression_passes(self) -> None:
        for text in [
            f"# {REASON}\nx = f()  # noqa: S101\n",
            "def g():\n    # Reason: the stub returns\n    #   an untyped mapping\n"
            "    x = f()  # pyright: ignore[reportAssignmentType]\n",
            "# pyright: strict\n",
            'TEXT = "x = 1  # noqa: S101"\n',
            'TEXT = "unclosed\nx = 1  # a plain comment\n',
            '"""Docs mention # noqa and # pragma: no cover."""\n',
        ]:
            with self.subTest(text=text):
                self.assertClean(self.guard({}, {"a.py": text}))

    def test_dart_ignores_need_a_reason_line(self) -> None:
        for text in [
            "// ignore: avoid_print\nvoid f() => print(1);\n",
            "// ignore_for_file: avoid_print\n",
            "void f() => g(); // coverage:ignore-line\n",
            "// dart format off\nvar x = [1,2];\n",
        ]:
            with self.subTest(text=text):
                self.assertFails(self.guard({}, {"a.dart": text}), "a.dart:1: suppression")
        good = (
            f"// {REASON}\n// ignore: avoid_print\nvoid f() => print('// ignore: x');\n"
            "/* print(x); // ignore: avoid_print\n   final y = g(); */\nvoid h() {}\n"
        )
        self.assertClean(self.guard({}, {"a.dart": good}))

    def test_what_the_removed_lines_had_is_not_new(self) -> None:
        old = "x = call(1, 2)  # noqa: S101\n"
        reformatted = "import os\n\nx = call(\n    1, 2\n)  # noqa: S101\n"
        self.assertClean(self.guard({"a.py": old}, {"a.py": reformatted}))
        self.assertClean(self.guard({"a.py": old}, {"b.py": old}))
        self.assertClean(self.guard({"a.py": old}, {"b.py": old}, renames={"a.py": "b.py"}))
        twice = old + old.replace("x =", "y =")
        self.assertFails(self.guard({"a.py": old}, {"a.py": twice}), "a.py:2:")

    def test_a_finding_never_quotes_the_line(self) -> None:
        files = {
            "a.py": "x = 'hunter2'  # noqa: hunter2\n# key = 'hunter2'\n",
            "a.dart": "// login('hunter2');\n",
        }
        code, out = self.guard({}, files)
        self.assertEqual(code, 2, out)
        self.assertEqual(out.count("commented-out code"), 2, out)
        self.assertNotIn("hunter2", out)


class Skips(GuardTest):
    def test_python_skips_need_a_reason_of_five_words(self) -> None:
        bad = [
            "@pytest.mark.skip\n",
            '@pytest.mark.skip(reason="flaky")\n',
            '@pytest.mark.skipif("too many words but no reason at all")\n',
            "@pytest.mark.xfail(strict=True)\n",
            'pytestmark = pytest.mark.skip(reason="wip")\n',
            'pytest.skip("later")\n',
            "@pytest.mark.skip(\n",
            "@unittest.skip\n",
            '@unittest.skipIf(X, "not on mac")\n',
            f'@unittest.skipIf("{FIVE}")\n',
            '@unittest.skipUnless(f(a, "b c d e f"), "short")\n',
            "# Reason: flaky\n@unittest.expectedFailure\n",
            'from pytest import mark\n@mark.skip(reason="x")\n',
            'from unittest import skip\n@skip("x")\n',
            'from unittest import skipIf as si\n@si(X, "x")\n',
            'm = pytest.importorskip("not_there_module")\n',
            'from pytest import importorskip\nm = importorskip("not_there_module")\n',
        ]
        good = [
            f'@pytest.mark.skip("{FIVE}")\n',
            f'@pytest.mark.skipif(\n    X,\n    reason="{FIVE}",\n)\n',
            '@pytest.mark.xfail(reason=("the platform " "channel is not mocked"))\n',
            f'pytest.xfail("{FIVE}")\n',
            "item.add_marker(pytest.mark.skip(reason=SKIP_REASON))\n",
            "pytest.skip(msg)\n",
            "pytest.skip.Exception\n",
            'X = "pytest.mark.skip is fine inside a string"\n',
            f'@unittest.skipUnless(\n    f(a, b),\n    "{FIVE}",\n)\n',
            "@unittest.skipUnless(HAVE_GIT, GIT_REASON)\n",
            f"# {REASON}\n@unittest.expectedFailure\n",
            f'm = pytest.importorskip("m", reason="{FIVE}")\n',
            f'# {REASON}\nm = pytest.importorskip("m")\n',
            "from pytest import skip\nlater = skip\n",
        ]
        for text in bad:
            with self.subTest(text=text):
                self.assertFails(self.guard({}, {"test_a.py": text}), "test_a.py:", "without a ")
        for text in good:
            with self.subTest(text=text):
                self.assertClean(self.guard({}, {"test_a.py": text}))

    def test_dart_skips_need_a_reason_of_five_words(self) -> None:
        bad = [
            "test('a', skip: true, () {});\n",
            "test('a', skip: 'flaky', () {});\n",
            "@Skip()\nlibrary;\n",
            "@Skip('later')\nlibrary;\n",
        ]
        good = [
            f"test('a', skip: '{FIVE}', () {{}});\n",
            "test('a', skip: 'the platform '\n    'channel is not mocked', () {});\n",
            "test('a', skip: skipUnlessChmodDenies, () {});\n",
            "test('a', skip: false, () {});\n",
            f"@Skip('{FIVE}')\nlibrary;\n",
            "final s = 'skip: true';\n",
        ]
        for text in bad:
            with self.subTest(text=text):
                self.assertFails(self.guard({}, {"a_test.dart": text}), "a_test.dart:1: skip")
        for text in good:
            with self.subTest(text=text):
                self.assertClean(self.guard({}, {"a_test.dart": text}))
        self.assertClean(self.guard({}, {"page.dart": "query(skip: true);\n"}))


class CommentedOutCode(GuardTest):
    def assertReads(self, lang: str, as_code: bool, notes: list[str]) -> None:
        for note in notes:
            with self.subTest(note=note):
                self.assertEqual(floor_guard.looks_like_code(note, lang), as_code)

    def test_python_statements_are_code(self) -> None:
        self.assertReads(
            "py",
            True,
            [
                "# x = compute(1)",
                "#x=1",
                "# print(x)",
                "# self.items.append(item)",
                "# return None",
                "# import os",
                "# from a import b",
                "# x: int = 3",
                "# count += 1",
                "# raise ValueError(name)",
                "# assert result == 1",
                "# del cache[key]",
                "#     await client.close()",
                '#     name="x",',
                '# db.execute("CREATE TABLE t (id INTEGER)")',
            ],
        )

    def test_python_words_are_prose(self) -> None:
        self.assertReads(
            "py",
            False,
            [
                "#",
                "# TODO",
                "# retries",
                "# 42",
                "# Apples, pears",
                "# not yet",
                "# x is None",
                "# pre-commit",
                "# read/write",
                "# *reuse_address* parameter",
                "# This closes the file before the next test.",
                "# Note: something",
                "# Returns: the parsed value, or None",
                "# returns (x, y)",
                "# See https://docs.astral.sh/ruff/rules/",
                "# GET /tracks/{id}",
                "# e.g. foo(1)",
                "# yield",
                "# return",
                "# continue",
                "# type: int",
                "# type: ignore[attr-defined]",
                "# pragma: allowlist secret",
                "# noqa: E501",
                "#!/usr/bin/env python3",
                "# -*- coding: utf-8 -*-",
            ],
        )

    def test_dart_statements_are_code(self) -> None:
        self.assertReads(
            "dart",
            True,
            [
                "// final x = foo();",
                "//foo();",
                "// list.add(item);",
                "// x = 1;",
                "// final name = 'x';",
                "// const int limit = 3;",
                "// count += 2;",
                "// i++;",
                "// return x;",
                "// return (a, b);",
                "// break;",
                "// rethrow;",
                "// final int version;",
                "// late AppDatabase db;",
                "// static late final List<int>? ids;",
                "// if (ready) {",
                "// if (!mounted) return;",
                "// for (final x in xs) {",
                "// while (await it.moveNext()) {",
                "// switch (kind) {",
                "// }  else if (b) {",
                "// } catch (e) {",
                "// await player.play();",
                "// setState(() {});",
                "// late final Foo foo = Foo();",
                "// static const int limit = max(3, n);",
                "// expect(find.text('Sign in now'), findsOneWidget);",
                "// import 'dart:io';",
                "// import 'package:a/b.dart' as b show C, D;",
                "// export 'src/a.dart';",
                "// part 'a.g.dart';",
            ],
        )

    def test_dart_words_are_prose(self) -> None:
        self.assertReads(
            "dart",
            False,
            [
                "// Example:",
                "// }",
                "/// final x = foo();",
                "// The default is 5;",
                "// Note: x;",
                "// a == b holds here;",
                "// The {placeholder} is filled in later.",
                "// See https://dart.dev/tools/linter-rules (the list).",
                "// a no-op; then it stops the gate (best effort;",
                "// the store the way logout does (marker included) and goes to Log in;",
                "//    pair), no wipe;",
                '// Refactor (B.9): the "route unavailable" default is gone;',
                "// is empty, a bare `{}` included;",
                "// signing in again (review R2-1);",
                "//  * new tables `server_binding` (SC-01) and `sync_cursors` (SC-02);",
                "// - then reset(x) (see the store);",
                "// \u2022 call reset(store);",
                "// * call reset(store);",
                "// (then f(x) runs);",
                "// ('a', 'b') pairs come first;",
                "// a call to f(x) in setUp (once per file) {",
                "// GET /tracks/{id}",
                "// e.g. foo(bar);",
                "// part of the 'library';",
                "// import order matters here;",
                "// final answer is no;",
                "// late in the day;",
            ],
        )

    def test_new_commented_out_code_fails(self) -> None:
        files = {
            "a.py": "# Totals the rows.\ndef f():\n    # y = compute(x)\n    pass\n",
            "a.dart": "// Usage:\n// final y = compute(x);\nvoid f() {}\n",
        }
        result = self.guard({}, files)
        self.assertFails(result, "a.py:3: commented-out code", "a.dart:2: commented-out code")
        self.assertEqual(result[1].count("\n"), 2, result[1])

    def test_only_full_line_comments_are_read(self) -> None:
        files = {
            "a.py": 'x = 1  # y = 2\nTEXT = """\n# y = 2\n"""\n',
            "a.dart": "var x = 1; // y = 2;\n/*\n// y = 2;\n*/\n",
        }
        self.assertClean(self.guard({}, files))

    def test_an_encoding_line_is_not_code(self) -> None:
        files = {"a.py": "#!/usr/bin/env python3\n# coding=utf-8\n"}
        self.assertClean(self.guard({}, files))
        self.assertFails(self.guard({}, {"a.py": "\n\n# coding=utf8\n"}), "a.py:3:")

    def test_a_comment_that_was_already_there_is_not_new(self) -> None:
        for path, old, moved in [
            ("a.py", "#y = compute(x)\nx = 1\n", "def f():\n    x = 2\n    # y = compute(x)\n"),
            ("a.dart", "//g(x);\nvar x = 1;\n", "void f() {\n  var x = 2;\n  // g(x);\n}\n"),
        ]:
            with self.subTest(path=path):
                self.assertClean(self.guard({path: old}, {path: moved}))
                self.assertClean(self.guard({path: old}, {"sub/" + path: moved}))
                self.assertFails(self.guard({path: old}, {path: old + old}), "commented-out code")


class Generated(GuardTest):
    PY = "x = f()  # noqa\n# y = compute(x)\n"

    def test_generated_files_skip_the_line_rules(self) -> None:
        dart = "// ignore: avoid_print\n// g(x);\nvoid f() {}\n"
        files = {
            "a.g.dart": dart,
            "a.freezed.dart": dart,
            "a.steps.dart": dart,
            "gen.dart": "// GENERATED CODE - DO NOT MODIFY BY HAND\n\n" + dart,
            "gen.py": "# This file is generated.\n# Do not edit it by hand.\n" + self.PY,
        }
        self.assertClean(self.guard({}, files))

    def test_a_header_must_be_near_the_top_and_say_not_to_edit(self) -> None:
        for text in [
            "\n" * 5 + "# GENERATED, DO NOT EDIT\n" + self.PY,
            "# Generated from the schema by hand.\n" + self.PY,
        ]:
            with self.subTest(text=text):
                self.assertFails(self.guard({}, {"a.py": text}), "a.py:")

    def test_a_header_added_to_a_hand_written_file_changes_nothing(self) -> None:
        after = "# Generated. DO NOT EDIT.\n" + self.PY
        self.assertFails(self.guard({"a.py": "x = 1\n"}, {"a.py": after}), "a.py:2:")


class Dependencies(GuardTest):
    PYPROJECT = '[project]\nname = "b"\ndependencies = [\n    "httpx>=0.28",\n]\n'
    PUBSPEC = "name: f\ndependencies:\n  http: ^1.0.0\n"

    def test_a_dependency_change_needs_a_commit_message_line(self) -> None:
        optional = "\n[project.optional-dependencies]\nx = ['y']\n"
        for path, before, after in [
            ("b/pyproject.toml", self.PYPROJECT, self.PYPROJECT.replace("0.28", "0.29")),
            ("b/pyproject.toml", self.PYPROJECT, self.PYPROJECT + optional),
            ("b/uv.lock", "version = 1\n", "version = 2\n"),
            ("f/pubspec.lock", "a: 1\n", "a: 2\n"),
            ("f/pubspec.yaml", self.PUBSPEC, self.PUBSPEC.replace("1.0", "1.1")),
        ]:
            with self.subTest(after=after):
                change = ({path: before}, {path: after})
                self.assertFails(self.guard(*change), f"{path}: dependencies changed")
                why = "Add it.\n\nDependency: the server needs structured concurrency.\n"
                self.assertClean(self.guard(*change, message=why))
                self.assertFails(self.guard(*change, message="Add it.\n\nDependency: anyio.\n"))

    def test_other_changes_to_those_files_need_no_line(self) -> None:
        for path, before, after in [
            ("pyproject.toml", self.PYPROJECT, self.PYPROJECT.replace('"b"', '"backend"')),
            ("pubspec.yaml", self.PUBSPEC, "# a note\n" + self.PUBSPEC.replace(": f", ": g")),
        ]:
            with self.subTest(path=path):
                self.assertClean(self.guard({path: before}, {path: after}))
        moved = self.guard(
            {"uv.lock": "v\n"}, {"b/uv.lock": "v\n"}, renames={"uv.lock": "b/uv.lock"}
        )
        self.assertClean(moved)

    def test_without_ci_a_missing_line_is_a_note(self) -> None:
        code, out = self.guard({"uv.lock": "1\n"}, {"uv.lock": "2\n"}, ci=False)
        self.assertEqual(code, 0, out)
        self.assertIn("floor_guard: note: uv.lock: dependencies changed", out)


class CommandLine(GuardTest):
    BAD = "x = 1  # noqa\n"

    def test_ci_reads_head_and_otherwise_the_working_tree(self) -> None:
        change: tuple[Files, Files] = ({"a.py": "x = 1\n"}, {"a.py": self.BAD})
        self.assertClean(self.guard(*change, committed={"a.py": "x = 1\n"}))
        self.assertFails(self.guard(*change, committed={}, ci=False), "a.py:1:")

    def test_the_working_tree_is_staged_in_a_copy_of_the_index(self) -> None:
        index = Path(self.root, "index")
        index.write_bytes(b"real")
        self.guard({}, {}, ci=False)
        envs = [env for args, env in self.git.calls if args[0] in ("add", "write-tree")]
        self.assertEqual(len(envs), 2)
        for env in envs:
            self.assertNotEqual((env or {}).get("GIT_INDEX_FILE", str(index)), str(index))

    def test_a_diff_attribute_cannot_hide_added_lines(self) -> None:
        self.guard({"a.py": "x = 1\n"}, {"a.py": self.BAD})
        (diff,) = [args for args, _ in self.git.calls if args[:2] == ["diff", "-U0"]]
        self.assertIn("--text", diff)

    def test_only_a_newline_ends_a_diff_line(self) -> None:
        diff = "--- a\n+++ b\n@@ -1 +1,2 @@\n-a\n+b\x0c-c\u2028+d\n+e\n"
        self.assertEqual(floor_guard.hunks(diff), ({1}, {1, 2}))

    def test_paths_limit_what_is_reported(self) -> None:
        sub = Path(self.root, "sub")
        sub.mkdir()
        os.chdir(sub)
        files = {"my file.py": self.BAD, "b.py": self.BAD}
        code, out = self.guard({}, files, "--", f"{self.root}/my file.py", "../../outside.py")
        self.assertEqual(code, 2, out)
        self.assertIn("my file.py:1:", out)
        self.assertNotIn("b.py", out)
        os.chdir(sub)
        self.assertClean(self.guard({}, files, "--", "other.py"))

    def test_it_fails_closed_when_it_cannot_run(self) -> None:
        self.assertFails(self.guard({}, {}, "--base", "no-such-branch"), "floor_guard: cannot run")

    def test_the_guard_passes_its_own_rules(self) -> None:
        sources = [Path(floor_guard.__file__), *Path(__file__).parent.glob("test_floor_guard_*.py")]
        files = {f"tools/{p.name}": p.read_text(encoding="utf-8") for p in sources}
        code, out = self.guard({}, files)
        self.assertEqual(code, 0, out)
        for line in out.splitlines():
            self.assertTrue(line.startswith("attention: bar file tools/"), line)


class Attention(GuardTest):
    FLAGS: ClassVar = [
        floor_guard.Finding("tools/check.py", 0, "bar file tools/check.py"),
        floor_guard.Finding("test_x.py", 0, "test removed test_x.py::test_y"),
    ]

    def report(self, ci: bool) -> str:
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            floor_guard.report_attention(self.FLAGS, ci)
        return out.getvalue()

    def test_without_ci_the_flags_are_notes(self) -> None:
        summary = Path(self.root, "summary")
        os.environ["GITHUB_STEP_SUMMARY"] = str(summary)
        self.assertEqual(
            self.report(False),
            "floor_guard: note: attention: bar file tools/check.py\n"
            "floor_guard: note: attention: test removed test_x.py::test_y\n",
        )
        self.assertFalse(summary.exists())

    def test_with_ci_they_go_to_the_log_and_the_job_summary(self) -> None:
        summary = Path(self.root, "summary")
        summary.write_text("earlier\n")
        os.environ["GITHUB_STEP_SUMMARY"] = str(summary)
        self.assertEqual(
            self.report(True),
            "attention: bar file tools/check.py\nattention: test removed test_x.py::test_y\n",
        )
        self.assertEqual(
            summary.read_text(),
            "earlier\n### Floor guard: attention\n\n- `bar file tools/check.py`\n"
            "- `test removed test_x.py::test_y`\n",
        )

    def test_a_summary_that_cannot_be_written_does_not_fail(self) -> None:
        os.environ["GITHUB_STEP_SUMMARY"] = self.root
        self.assertIn("attention: bar file", self.report(True))
