"""tools/os_compare.py: the comparison of two JUnit XML reports, on small inline XML."""

from __future__ import annotations

from pathlib import Path

import pytest

from tools import os_compare

CASES = {
    "pass": '<testcase classname="t.a" name="{}"/>',
    "fail": (
        '<testcase classname="t.a" name="{}">'
        '<failure message="boom&#10;second line">trace</failure></testcase>'
    ),
    "error": '<testcase classname="t.a" name="{}"><error message="setup broke"/></testcase>',
    "skip": (
        '<testcase classname="t.a" name="{}">'
        '<skipped type="pytest.skip" message="{reason}"/></testcase>'
    ),
}


def report(tmp_path: Path, name: str, **tests: str) -> str:
    """A report file; each keyword is a test name and its value `pass`, `fail`, `error`,
    `skip` or `skip:REASON`."""
    cases = []
    for test, how in tests.items():
        kind, _, reason = how.partition(":")
        cases.append(CASES[kind].format(test, reason=reason))
    path = tmp_path / name
    path.write_text(f"<testsuites><testsuite>{''.join(cases)}</testsuite></testsuites>")
    return str(path)


def run(tmp_path: Path, linux: dict[str, str], macos: dict[str, str]) -> os_compare.Comparison:
    return os_compare.compare(
        os_compare.parse(report(tmp_path, "linux.xml", **linux)),
        os_compare.parse(report(tmp_path, "macos.xml", **macos)),
    )


def test_parse_reads_each_outcome_and_the_first_line_of_a_message(tmp_path: Path) -> None:
    found = os_compare.parse(
        report(tmp_path, "x.xml", a="pass", b="fail", c="error", d="skip:needs a Mac")
    )
    assert found == {
        "t.a::a": os_compare.Outcome("passed"),
        "t.a::b": os_compare.Outcome("failed", "boom"),
        "t.a::c": os_compare.Outcome("error", "setup broke"),
        "t.a::d": os_compare.Outcome("skipped", "needs a Mac"),
    }


def test_parse_keeps_the_worse_outcome_of_a_repeated_test(tmp_path: Path) -> None:
    path = tmp_path / "x.xml"
    path.write_text(
        '<testsuite><testcase classname="c" name="n"/>'
        '<testcase classname="c" name="n"><failure message="late"/></testcase></testsuite>'
    )
    assert os_compare.parse(str(path)) == {"c::n": os_compare.Outcome("failed", "late")}


@pytest.mark.parametrize(
    ("linux", "macos"), [("pass", "fail"), ("error", "pass"), ("pass", "error")]
)
def test_passed_on_one_and_failed_on_the_other_diverges(
    tmp_path: Path, linux: str, macos: str
) -> None:
    found = run(tmp_path, {"a": linux}, {"a": macos})
    assert [row.test for row in found.divergences] == ["t.a::a"]
    assert not found.skip_differences


def test_failed_on_both_is_not_a_divergence(tmp_path: Path) -> None:
    found = run(tmp_path, {"a": "fail", "b": "pass"}, {"a": "error", "b": "pass"})
    assert not found.divergences


def test_a_test_on_one_system_only_diverges(tmp_path: Path) -> None:
    found = run(tmp_path, {"a": "pass", "b": "pass"}, {"a": "pass", "c": "skip:x"})
    rows = {row.test: (row.linux.kind, row.macos.kind) for row in found.divergences}
    assert rows == {"t.a::b": ("passed", "absent"), "t.a::c": ("absent", "skipped")}


def test_a_skip_against_a_pass_is_information_only(tmp_path: Path) -> None:
    found = run(tmp_path, {"a": "skip:no fpcalc"}, {"a": "pass"})
    assert not found.divergences
    assert [row.test for row in found.skip_differences] == ["t.a::a"]
    assert not found.skipped_both


def test_a_test_skipped_on_both_is_information_only(tmp_path: Path) -> None:
    found = run(tmp_path, {"a": "skip:slow"}, {"a": "skip:slow"})
    assert not found.divergences
    assert [row.test for row in found.skipped_both] == ["t.a::a"]


def test_a_skip_against_a_failure_is_not_listed(tmp_path: Path) -> None:
    found = run(tmp_path, {"a": "skip:x"}, {"a": "fail"})
    assert not (found.divergences or found.skip_differences or found.skipped_both)


def test_totals_count_each_system(tmp_path: Path) -> None:
    found = run(tmp_path, {"a": "pass", "b": "fail", "c": "skip:x"}, {"a": "pass", "b": "pass"})
    linux, macos = found.totals
    assert (sum(linux.values()), linux["passed"], linux["failed"], linux["skipped"]) == (3, 1, 1, 1)
    assert (sum(macos.values()), macos["passed"], macos["failed"], macos["skipped"]) == (2, 2, 0, 0)


def test_render_lists_divergences_first_then_skips_grouped_by_reason(tmp_path: Path) -> None:
    found = run(
        tmp_path,
        {"a": "fail", "b": "skip:no fpcalc", "c": "skip:no fpcalc", "d": "skip:slow"},
        {"a": "pass", "b": "pass", "c": "pass", "d": "skip:slow"},
    )
    text = os_compare.render(found)
    assert text.index("Divergences (1)") < text.index("Skipped on one system")
    assert "| `t.a::a` | failed (boom) | passed |" in text
    assert "- 2 x skipped on Linux: no fpcalc" in text
    assert "### Skipped on both (1)" in text
    assert "- 1 x slow" in text
    assert "| Linux | 4 | 0 | 1 | 0 | 3 |" in text
    assert "| macOS | 4 | 3 | 0 | 0 | 1 |" in text


def test_render_without_differences_says_so(tmp_path: Path) -> None:
    text = os_compare.render(run(tmp_path, {"a": "pass"}, {"a": "pass"}))
    assert "No test differs" in text
    assert "Divergences" not in text


def test_main_exits_1_on_a_divergence_and_writes_the_summary(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    linux = report(tmp_path, "linux.xml", a="pass")
    macos = report(tmp_path, "macos.xml", a="fail")
    summary = tmp_path / "summary.md"
    assert os_compare.main([linux, macos, "--summary", str(summary)]) == 1
    assert "Divergences (1)" in capsys.readouterr().out
    assert "Divergences (1)" in summary.read_text()


def test_main_exits_0_when_only_skips_differ(tmp_path: Path) -> None:
    linux = report(tmp_path, "linux.xml", a="skip:x", b="skip:y")
    macos = report(tmp_path, "macos.xml", a="pass", b="skip:y")
    assert os_compare.main([linux, macos]) == 0


def test_main_exits_2_when_a_report_is_missing(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    linux = report(tmp_path, "linux.xml", a="pass")
    assert os_compare.main([linux, str(tmp_path / "macos.xml")]) == 2
    assert "macos.xml could not be read" in capsys.readouterr().out


def test_main_exits_2_when_a_report_is_not_xml_or_empty(tmp_path: Path) -> None:
    good = report(tmp_path, "linux.xml", a="pass")
    broken = tmp_path / "broken.xml"
    broken.write_text("<testsuite><testcase")
    assert os_compare.main([good, str(broken)]) == 2
    empty = tmp_path / "empty.xml"
    empty.write_text("<testsuites/>")
    assert os_compare.main([good, str(empty)]) == 2
