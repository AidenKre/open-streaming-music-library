"""tools/codemods/wrap_optional_in_must.py on source text and pyright output."""

from __future__ import annotations

import json

from tools.codemods import wrap_optional_in_must as codemod

SUBSCRIPT = "reportOptionalSubscript"
MEMBER = "reportOptionalMemberAccess"
CALL = "reportOptionalCall"
IMPORT = "from tests.rows import must\n"


def report(text: str, rule: str, snippet: str, *, nth: int = 0) -> codemod.Report:
    """A report on the `nth` occurrence of `snippet` in `text`."""
    at = -1
    for _ in range(nth + 1):
        at = text.index(snippet, at + 1)
    line = text.count("\n", 0, at)
    start = at - (text.rfind("\n", 0, at) + 1)
    return codemod.Report(rule, (line, start), (line, start + len(snippet)))


def wrap(text: str, *reports: codemod.Report) -> str:
    return codemod.edit(text, reports).text


def test_a_subscripted_call_is_wrapped_and_the_helper_imported() -> None:
    text = "import os\n\n\ndef test_a(db):\n    assert db.get(1)['status'] == 'done'\n"
    new = wrap(text, report(text, SUBSCRIPT, "db.get(1)"))
    assert new == (
        f"import os\n{IMPORT.rstrip()}\n\n\ndef test_a(db):\n"
        "    assert must(db.get(1))['status'] == 'done'\n"
    )


def test_the_import_goes_before_the_first_tests_import() -> None:
    text = "import os\nfrom tests.a import x\n\n\ndef test_a(db):\n    db.get()['k']\n"
    new = wrap(text, report(text, SUBSCRIPT, "db.get()"))
    assert new.splitlines()[:3] == [
        "import os",
        "from tests.rows import must",
        "from tests.a import x",
    ]


def test_an_import_after_code_is_not_used_for_the_placement() -> None:
    text = (
        "import os\n\nos.environ\n\nfrom tests.a import x\n\n\ndef test_a(db):\n    db.get()['k']\n"
    )
    new = wrap(text, report(text, SUBSCRIPT, "db.get()"))
    assert new.splitlines()[:3] == ["import os", "from tests.rows import must", ""]


def test_an_existing_import_is_kept_and_not_repeated() -> None:
    text = "from tests.rows import must, track_of\n\n\ndef test_a(db):\n    db.get()['k']\n"
    new = wrap(text, report(text, SUBSCRIPT, "db.get()"))
    assert new.count("import") == 1
    assert "must(db.get())['k']" in new


def test_the_helper_module_does_not_import_itself() -> None:
    text = "def f(db):\n    return db.get()['k']\n"
    result = codemod.edit(text, [report(text, SUBSCRIPT, "db.get()")], module_is_helper=True)
    assert result.text == "def f(db):\n    return must(db.get())['k']\n"


def test_a_member_access_wraps_the_object_before_the_dot() -> None:
    text = "def test_a(db):\n    assert db.get_track(1).title == 'x'\n"
    new = wrap(text, report(text, MEMBER, "title"))
    assert "assert must(db.get_track(1)).title == 'x'" in new


def test_a_call_that_may_be_none_wraps_the_callee() -> None:
    text = "def test_a(hook):\n    hook(1, 2)\n"
    new = wrap(text, report(text, CALL, "hook(1, 2)"))
    assert "    must(hook)(1, 2)\n" in new


def test_a_name_is_wrapped_at_its_nearest_earlier_assignment() -> None:
    text = (
        "def test_a(db):\n    job = db.get(1)\n    assert job['a'] == 1\n    assert job['b'] == 2\n"
    )
    new = wrap(
        text,
        report(text, SUBSCRIPT, "job", nth=1),
        report(text, SUBSCRIPT, "job", nth=2),
    )
    assert "    job = must(db.get(1))\n" in new
    assert new.count("must(") == 1


def test_a_reassigned_name_is_wrapped_at_each_assignment() -> None:
    text = (
        "def test_a(db):\n    job = db.get(1)\n    assert job['a']\n"
        "    job = db.get(2)\n    assert job['b']\n"
    )
    new = wrap(
        text,
        report(text, SUBSCRIPT, "job", nth=1),
        report(text, SUBSCRIPT, "job", nth=3),
    )
    assert "job = must(db.get(1))" in new
    assert "job = must(db.get(2))" in new


def test_a_name_without_an_assignment_is_wrapped_where_it_is_used() -> None:
    text = "def test_a(job):\n    assert job['a']\n"
    new = wrap(text, report(text, SUBSCRIPT, "job", nth=1))
    assert "assert must(job)['a']" in new


def test_an_assignment_of_none_is_not_wrapped() -> None:
    text = "def test_a(db):\n    job = None\n    if db:\n        job = db.get(1)\n    job['a']\n"
    new = wrap(text, report(text, SUBSCRIPT, "job", nth=2))
    assert "job = None\n" in new
    assert "job = must(db.get(1))" in new


def test_an_assignment_that_already_has_the_helper_is_left_and_the_use_wrapped() -> None:
    text = "def test_a(db):\n    job = must(db.get(1))\n    job['a']\n"
    new = wrap(text, report(text, SUBSCRIPT, "job", nth=1))
    assert "job = must(db.get(1))\n" in new
    assert "must(job)['a']" in new


def test_the_same_value_reported_twice_is_wrapped_once() -> None:
    text = "def test_a(db):\n    x = db.get()['a'] + db.get()['b']\n"
    first = report(text, SUBSCRIPT, "db.get()")
    new = wrap(text, first, first)
    assert new.count("must(db.get())") == 1


def test_reports_of_other_rules_and_no_reports_change_nothing() -> None:
    text = "def test_a(db):\n    assert db.get(1)['a'] is None\n"
    other = report(text, "reportAttributeAccessIssue", "db.get(1)")
    assert wrap(text, other) == text
    assert wrap(text) == text


def test_a_report_matching_no_expression_is_noted_and_skipped() -> None:
    text = "def test_a(db):\n    db.get(1)['a']\n"
    result = codemod.edit(text, [codemod.Report(SUBSCRIPT, (1, 6), (1, 9))])
    assert result.text == text
    assert result.notes == [f"2: kept ({SUBSCRIPT}: no matching expression)"]


def test_the_result_is_stable_when_nothing_is_reported_again() -> None:
    text = "def test_a(db):\n    assert db.get(1)['a']\n"
    once = wrap(text, report(text, SUBSCRIPT, "db.get(1)"))
    assert wrap(once) == once


def test_non_ascii_text_before_the_value_keeps_the_positions() -> None:
    text = "def test_a(db):\n    assert 'é' == db.get(1)['a']\n"
    new = wrap(text, report(text, SUBSCRIPT, "db.get(1)"))
    assert "'é' == must(db.get(1))['a']" in new


def test_pyright_output_is_read_per_file_and_only_for_the_optional_rules() -> None:
    output = json.dumps(
        {
            "generalDiagnostics": [
                {
                    "file": "/x/tests/test_a.py",
                    "rule": SUBSCRIPT,
                    "range": {
                        "start": {"line": 3, "character": 4},
                        "end": {"line": 3, "character": 9},
                    },
                },
                {
                    "file": "/x/tests/test_a.py",
                    "rule": "reportCallIssue",
                    "range": {
                        "start": {"line": 5, "character": 0},
                        "end": {"line": 5, "character": 1},
                    },
                },
            ]
        }
    )
    assert codemod.read_reports(output) == {
        "/x/tests/test_a.py": [codemod.Report(SUBSCRIPT, (3, 4), (3, 9))]
    }
