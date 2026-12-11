"""tools/check_codegen.py: the CI cache key of the generated Dart code changes with
every input build_runner reads, and only with those."""

from __future__ import annotations

from pathlib import Path

import pytest

from tools import check, check_codegen
from tools.tests.conftest import Checkout
from tools.tests.test_check_core import run

VERSIONS = '{"frameworkVersion": "3.44.0", "dartSdkVersion": "3.11.0"}'
PACKAGE = {
    "pubspec.yaml": "name: frontend\n",
    "pubspec.lock": "packages:\n  drift:\n    source: hosted\n",
    "build.yaml": "targets: {}\n",
    "analysis_options.yaml": "formatter: {}\n",
    "lib/database/database.dart": (
        "import 'package:drift/drift.dart';\n"
        "import 'package:frontend/models/row.dart';\n"
        "import '../services/reset.dart' if (dart.library.io) '../services/reset_io.dart';\n"
        "part 'tables.dart';\n"
        "part 'database.g.dart';\n"
        "@DriftDatabase(tables: [Rows])\n"
        "class AppDatabase {}\n"
    ),
    "lib/database/tables.dart": "part of 'database.dart';\nclass Rows {}\n",
    "lib/models/row.dart": "export 'row_type.dart';\n",
    "lib/models/row_type.dart": "class RowType {}\n",
    "lib/services/reset.dart": "class Reset {}\n",
    "lib/services/reset_io.dart": "class Reset {}\n",
    "lib/ui/page.dart": "import 'package:frontend/database/database.dart';\nclass Page {}\n",
    "test/page_test.dart": "import 'package:frontend/ui/page.dart';\n",
}


def write(front: Path, name: str, text: str = "// changed\n") -> None:
    path = front / name
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)


@pytest.fixture
def front(tmp_path: Path) -> Path:
    for name, text in PACKAGE.items():
        write(tmp_path, name, text)
    return tmp_path


def key(front: Path, versions: str = VERSIONS) -> str | None:
    return check_codegen.cache_key(front, versions)


@pytest.mark.parametrize(
    "name",
    [
        "lib/database/database.dart",
        "lib/database/tables.dart",
        "lib/database/new.dart",
        "lib/models/row.dart",
        "lib/models/row_type.dart",
        "lib/services/reset.dart",
        "lib/services/reset_io.dart",
        "pubspec.yaml",
        "pubspec.lock",
        "pubspec_overrides.yaml",
        "build.yaml",
        "analysis_options.yaml",
        "drift_schemas/default/drift_schema_v1.json",
        "test/drift/default/migration_test.dart",
    ],
)
def test_a_changed_or_added_input_changes_the_key(front: Path, name: str) -> None:
    before = key(front)
    write(front, name)
    assert key(front) not in (before, None)


@pytest.mark.parametrize("name", ["lib/models/row_type.dart", "lib/services/reset.dart"])
def test_a_deleted_input_changes_the_key(front: Path, name: str) -> None:
    before = key(front)
    (front / name).unlink()
    assert key(front) != before


def test_the_flutter_and_dart_versions_change_the_key(front: Path) -> None:
    assert key(front) != key(front, VERSIONS.replace("3.11.0", "3.11.1"))


def test_the_key_format_changes_the_key(front: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    before = key(front)
    monkeypatch.setattr(check_codegen, "KEY_FORMAT", "2")
    assert key(front) != before


@pytest.mark.parametrize("name", ["lib/ui/page.dart", "test/page_test.dart", "lib/ui/new.dart"])
def test_a_file_the_database_library_does_not_reach_leaves_the_key(front: Path, name: str) -> None:
    before = key(front)
    write(front, name)
    assert key(front) == before


def test_generated_code_leaves_the_key(front: Path) -> None:
    before = key(front)
    write(front, "lib/database/database.g.dart")
    assert key(front) == before


def test_a_new_import_brings_its_file_into_the_key(front: Path) -> None:
    write(front, "lib/models/row_type.dart", "import 'package:frontend/ui/page.dart';\n")
    before = key(front)
    write(front, "lib/ui/page.dart")
    assert key(front) != before


@pytest.mark.parametrize(
    "name",
    [
        "lib/ui/page.dart",  # a library with drift annotations
        "test/drift_test.dart",  # a generated part, wherever it is
        "lib/database/queries.drift",
    ],
)
def test_every_drift_source_and_what_it_reaches_is_an_input(front: Path, name: str) -> None:
    text = {
        "lib/ui/page.dart": "@DriftAccessor()\nclass Dao {}\n",
        "test/drift_test.dart": "import 'helper.dart';\npart 'drift_test.g.dart';\n",
        "lib/database/queries.drift": "import 'package:frontend/ui/extra.dart';\n",
    }[name]
    write(front, name, text)
    write(front, "test/helper.dart")
    write(front, "lib/ui/extra.dart")
    sources = set(check_codegen.codegen_sources(front))
    assert front / name in sources
    if name.startswith("test/"):
        assert front / "test/helper.dart" in sources
    if name.endswith(".drift"):
        assert front / "lib/ui/extra.dart" in sources


@pytest.mark.parametrize(
    "text",
    [
        "import augment 'x.dart';\n",
        "import\n  ('x.dart');\n",
        "export something_odd;\n",
    ],
)
def test_a_directive_it_cannot_read_makes_every_source_an_input(front: Path, text: str) -> None:
    write(front, "lib/models/row_type.dart", text)
    assert set(check_codegen.codegen_sources(front)) == set(check_codegen._sources(front))
    before = key(front)
    write(front, "test/page_test.dart")
    assert key(front) != before


def test_a_pubspec_without_a_name_makes_every_source_an_input(front: Path) -> None:
    write(front, "pubspec.yaml", "description: x\n")
    assert set(check_codegen.codegen_sources(front)) == set(check_codegen._sources(front))


def test_a_package_from_a_folder_is_never_cached(front: Path) -> None:
    write(front, "pubspec.lock", "packages:\n  local:\n    source: path\n")
    assert key(front) is None


def test_the_generated_files_are_every_generated_part_the_sources_name(front: Path) -> None:
    write(front, "test/drift_test.dart", "part 'drift_test.g.dart';\n")
    assert check_codegen.generated_files(front) == [
        "lib/database/database.g.dart",
        "test/drift_test.g.dart",
    ]


def test_codegen_key_prints_the_step_outputs(
    checkout: Checkout, capsys: pytest.CaptureFixture[str]
) -> None:
    front = checkout.repo / "frontend"
    for name, text in PACKAGE.items():
        write(front, name, text)
    versions = checkout.repo / "versions.json"
    versions.write_text(VERSIONS)
    assert run("codegen-key", "--versions", str(versions)) == check.OK
    assert capsys.readouterr().out == (
        f"key=codegen-{key(front)}\npaths<<EOF\nfrontend/lib/database/database.g.dart\nEOF\n"
    )


def test_codegen_key_without_a_cacheable_key_prints_an_empty_one(
    checkout: Checkout, capsys: pytest.CaptureFixture[str]
) -> None:
    versions = checkout.repo / "versions.json"
    versions.write_text(VERSIONS)
    assert run("codegen-key", "--versions", str(versions)) == check.OK
    assert capsys.readouterr().out.startswith("key=\npaths<<EOF\n")


def test_codegen_key_refuses_empty_versions(checkout: Checkout) -> None:
    versions = checkout.repo / "versions.json"
    versions.write_text("\n")
    assert run("codegen-key", "--versions", str(versions)) == check.USAGE
