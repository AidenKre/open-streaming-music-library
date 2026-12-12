"""Compares the server's test results of two operating systems, from the two JUnit
XML files of one pytest run each.

  python3 tools/os_compare.py LINUX.xml MACOS.xml [--summary FILE]

A test is `classname::name`, as pytest writes it. Its outcome on each system is
passed, failed, error, skipped (with the skip message) or absent. Exit 1 when a test
passed on one system and failed or errored on the other, or when only one system
ran it. Exit 2 when an XML file is missing or unreadable. A test skipped on one
system and passed on the other, and a test skipped on both, are listed with their
reasons for a person to read: they do not change the exit code. The Markdown report
goes to stdout and is appended to --summary.
"""

from __future__ import annotations

import argparse
import sys
import xml.etree.ElementTree as ET
from collections import Counter
from collections.abc import Mapping, Sequence
from typing import NamedTuple

PASSED = "passed"
FAILED = "failed"
ERROR = "error"
SKIPPED = "skipped"
ABSENT = "absent"

# When a test appears twice in one file, the outcome that comes first here is kept.
SEVERITY = (ERROR, FAILED, SKIPPED, PASSED)
NAMES = ("Linux", "macOS")


class Outcome(NamedTuple):
    kind: str
    detail: str = ""

    def text(self) -> str:
        return f"{self.kind} ({self.detail})" if self.detail else self.kind


class Divergence(NamedTuple):
    test: str
    linux: Outcome
    macos: Outcome


class Comparison(NamedTuple):
    divergences: list[Divergence]
    skip_differences: list[Divergence]
    skipped_both: list[Divergence]
    totals: tuple[Counter[str], Counter[str]]


class ReportError(Exception):
    pass


def first_line(text: str | None) -> str:
    lines = (text or "").strip().splitlines()
    return lines[0].strip() if lines else ""


def outcome_of(case: ET.Element) -> Outcome:
    for tag, kind in (("error", ERROR), ("failure", FAILED), ("skipped", SKIPPED)):
        child = case.find(tag)
        if child is not None:
            return Outcome(kind, first_line(child.get("message") or child.text))
    return Outcome(PASSED)


def parse(path: str) -> dict[str, Outcome]:
    try:
        # Reason: the file is our own pytest run's report, not outside input.
        root = ET.parse(path).getroot()  # noqa: S314
    except (OSError, ET.ParseError) as error:
        raise ReportError(f"{path} could not be read: {error}") from error
    found: dict[str, Outcome] = {}
    for case in root.iter("testcase"):
        test = f"{case.get('classname', '')}::{case.get('name', '')}"
        outcome = outcome_of(case)
        old = found.get(test)
        if old is None or SEVERITY.index(outcome.kind) < SEVERITY.index(old.kind):
            found[test] = outcome
    if not found:
        raise ReportError(f"{path} holds no test results")
    return found


def compare(linux: Mapping[str, Outcome], macos: Mapping[str, Outcome]) -> Comparison:
    divergences: list[Divergence] = []
    skip_differences: list[Divergence] = []
    skipped_both: list[Divergence] = []
    absent = Outcome(ABSENT)
    for test in sorted(set(linux) | set(macos)):
        row = Divergence(test, linux.get(test, absent), macos.get(test, absent))
        kinds = {row.linux.kind, row.macos.kind}
        if ABSENT in kinds or (PASSED in kinds and kinds & {FAILED, ERROR}):
            divergences.append(row)
        elif kinds == {SKIPPED, PASSED}:
            skip_differences.append(row)
        elif kinds == {SKIPPED}:
            skipped_both.append(row)
    totals = (
        Counter(o.kind for o in linux.values()),
        Counter(o.kind for o in macos.values()),
    )
    return Comparison(divergences, skip_differences, skipped_both, totals)


def cell(text: str) -> str:
    return text.replace("|", "\\|").replace("\n", " ")


def divergence_lines(found: Comparison) -> list[str]:
    if not found.divergences:
        return ["No test differs in a way that matters.", ""]
    lines = [
        f"### Divergences ({len(found.divergences)})",
        "",
        "| Test | Linux | macOS |",
        "| --- | --- | --- |",
    ]
    lines.extend(
        f"| `{cell(row.test)}` | {cell(row.linux.text())} | {cell(row.macos.text())} |"
        for row in found.divergences
    )
    return [*lines, ""]


def skip_reason(row: Divergence) -> str:
    if row.linux.kind != row.macos.kind:
        linux_skipped = row.linux.kind == SKIPPED
        name, skipped = (NAMES[0], row.linux) if linux_skipped else (NAMES[1], row.macos)
        return f"skipped on {name}: {skipped.detail or 'no reason given'}"
    if row.linux.detail == row.macos.detail:
        return row.linux.detail or "no reason given"
    return f"Linux: {row.linux.detail or 'none'}; macOS: {row.macos.detail or 'none'}"


def skip_lines(title: str, rows: Sequence[Divergence]) -> list[str]:
    if not rows:
        return []
    groups: dict[str, list[Divergence]] = {}
    for row in rows:
        groups.setdefault(skip_reason(row), []).append(row)
    lines = [f"### {title} ({len(rows)})", ""]
    for reason, group in sorted(groups.items(), key=lambda item: (-len(item[1]), item[0])):
        lines.append(f"- {len(group)} x {reason}")
        lines.extend(f"  - `{row.test}`" for row in group)
    return [*lines, ""]


def total_lines(found: Comparison) -> list[str]:
    lines = [
        "| | Tests | Passed | Failed | Errors | Skipped |",
        "| --- | --- | --- | --- | --- | --- |",
    ]
    for name, count in zip(NAMES, found.totals):
        lines.append(
            f"| {name} | {sum(count.values())} | {count[PASSED]} | {count[FAILED]}"
            f" | {count[ERROR]} | {count[SKIPPED]} |"
        )
    return [*lines, ""]


def render(found: Comparison) -> str:
    lines = ["## Linux and macOS test results", "", *divergence_lines(found)]
    lines += skip_lines("Skipped on one system, passed on the other", found.skip_differences)
    lines += skip_lines("Skipped on both", found.skipped_both)
    lines += ["### Totals", "", *total_lines(found)]
    return "\n".join(lines)


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Compares two JUnit XML reports.")
    parser.add_argument("linux")
    parser.add_argument("macos")
    parser.add_argument("--summary")
    args = parser.parse_args(argv)
    try:
        found = compare(parse(args.linux), parse(args.macos))
        text = render(found)
        code = 1 if found.divergences else 0
    except ReportError as error:
        text = f"## Linux and macOS test results\n\nNo comparison: {error}\n"
        code = 2
    sys.stdout.write(text + "\n")
    if args.summary:
        with open(args.summary, "a", encoding="utf-8") as out:
            out.write(text + "\n")
    return code


if __name__ == "__main__":
    sys.exit(main())
