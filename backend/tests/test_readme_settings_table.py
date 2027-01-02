"""The README's "## Settings" section lists every server setting in a table.

Every field of ``Settings`` appears exactly once as a table row, by its
environment name, and no row names something that is not a field. The test
reads only the text under ``## Settings``, up to the next ``## `` heading, so
the Last.fm guide's table is not counted.
"""

from pathlib import Path

from app.config import Settings

README = Path(__file__).resolve().parent.parent / "README.md"
SECTION = "## Settings"

# A test-only setting: backend/tests/test_readme_lastfm_guide.py forbids its
# name anywhere in the README, so it has no row.
EXEMPT = {"OSML_INSECURE_LASTFM_API_URL"}


def _section() -> str:
    text = README.read_text(encoding="utf-8")
    start_marker = "\n" + SECTION + "\n"
    assert text.count(start_marker) == 1
    start = text.index(start_marker) + 1
    end = text.find("\n## ", start + len(SECTION))
    return text[start:] if end < 0 else text[start:end]


def _row_names() -> list[str]:
    names = []
    for line in _section().splitlines():
        if not line.startswith("|"):
            continue
        first = line.split("|")[1].strip()
        if first in ("Setting", "") or set(first) <= set("-: "):
            continue
        assert first.startswith("`") and first.endswith("`"), line
        names.append(first.strip("`"))
    return names


def _field_names() -> set[str]:
    return {name.upper() for name in Settings.model_fields}


def test_exempt_names_are_fields_and_not_in_the_readme() -> None:
    text = README.read_text(encoding="utf-8")
    for name in EXEMPT:
        assert name in _field_names()
        assert name not in text


def test_every_setting_is_one_row_of_the_table() -> None:
    names = _row_names()
    expected = _field_names() - EXEMPT
    assert sorted(set(names) - expected) == [], "rows that are not settings"
    assert sorted(expected - set(names)) == [], "settings without a row"
    assert sorted(n for n in set(names) if names.count(n) > 1) == [], "repeated rows"
    assert len(names) == len(expected)


def test_the_readme_has_the_retention_section_after_the_settings() -> None:
    text = README.read_text(encoding="utf-8")
    heading = "\n## What the server keeps, and for how long\n"
    assert text.count(heading) == 1
    assert text.index(heading) > text.index("\n" + SECTION + "\n")
    body = text[text.index(heading) :]
    body = body[: body.find("\n## ", len(heading))]
    for fact in ("UPLOAD_RETENTION_S", "UPLOAD_STAGE_EXPIRY_S"):
        assert fact in body
