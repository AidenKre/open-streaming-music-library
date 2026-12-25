"""check.py's two coverage commands for the app."""

from __future__ import annotations

import argparse
import os
import re
from pathlib import Path

from tools.check_git import changed, inside, present
from tools.check_session import Session

PART_OF = re.compile(r"^part\s+of\b", re.M)


# --- coverage ----------------------------------------------------------------------

# A coverage run records nothing for these, even when a test loaded them
DECLARATION_ONLY = (
    "frontend/lib/api/token_permit.dart",
    "frontend/lib/database/statement_ids.dart",
    "frontend/lib/features/album/album.dart",
    "frontend/lib/features/album/album_viewmodel.dart",
    "frontend/lib/features/album/viewmodel/album_commands.dart",
    "frontend/lib/features/artist/artist.dart",
    "frontend/lib/features/artist/artist_viewmodel.dart",
    "frontend/lib/features/artist/viewmodel/artist_commands.dart",
    "frontend/lib/features/deletion_review/deletion_review.dart",
    "frontend/lib/features/deletion_review/deletion_review_viewmodel.dart",
    "frontend/lib/features/deletion_review/viewmodel/deletion_review_commands.dart",
    "frontend/lib/features/downloads/downloads.dart",
    "frontend/lib/features/downloads/downloads_viewmodel.dart",
    "frontend/lib/features/downloads/viewmodel/downloads_commands.dart",
    "frontend/lib/features/duplicates/duplicates_viewmodel.dart",
    "frontend/lib/features/duplicates/viewmodel/duplicates_commands.dart",
    "frontend/lib/features/get_info/get_info.dart",
    "frontend/lib/features/get_info/get_info_viewmodel.dart",
    "frontend/lib/features/get_info/viewmodel/get_info_commands.dart",
    "frontend/lib/features/item_menu/item_menu.dart",
    "frontend/lib/features/item_menu/item_menu_viewmodel.dart",
    "frontend/lib/features/item_menu/viewmodel/item_menu_commands.dart",
    "frontend/lib/features/library/library.dart",
    "frontend/lib/features/library/library_viewmodel.dart",
    "frontend/lib/features/library/viewmodel/library_commands.dart",
    "frontend/lib/features/manage_library/deletions_viewmodel.dart",
    "frontend/lib/features/manage_library/viewmodel/deletions_commands.dart",
    "frontend/lib/features/notifications/notifications_viewmodel.dart",
    "frontend/lib/features/notifications/viewmodel/notifications_commands.dart",
    "frontend/lib/features/player/player.dart",
    "frontend/lib/features/player/player_viewmodel.dart",
    "frontend/lib/features/player/viewmodel/player_commands.dart",
    "frontend/lib/features/player/viewmodel/preview_commands.dart",
    "frontend/lib/features/queue/queue.dart",
    "frontend/lib/features/queue/queue_viewmodel.dart",
    "frontend/lib/features/queue/viewmodel/queue_commands.dart",
    "frontend/lib/features/recently_added/recently_added_viewmodel.dart",
    "frontend/lib/features/recently_added/viewmodel/recently_added_commands.dart",
    "frontend/lib/features/recently_played/recently_played_viewmodel.dart",
    "frontend/lib/features/recently_played/viewmodel/recently_played_commands.dart",
    "frontend/lib/features/search/search_viewmodel.dart",
    "frontend/lib/features/search/viewmodel/search_commands.dart",
    "frontend/lib/features/settings/settings.dart",
    "frontend/lib/features/stats/stats_viewmodel.dart",
    "frontend/lib/features/stats/viewmodel/stats_commands.dart",
    "frontend/lib/features/suggestions/suggestions_viewmodel.dart",
    "frontend/lib/features/suggestions/viewmodel/suggestions_commands.dart",
    "frontend/lib/features/top_bar/top_bar.dart",
    "frontend/lib/features/top_bar/top_bar_viewmodel.dart",
    "frontend/lib/features/top_bar/viewmodel/top_bar_commands.dart",
    "frontend/lib/features/upload_review/upload_review_viewmodel.dart",
    "frontend/lib/features/upload_review/viewmodel/upload_review_commands.dart",
    "frontend/lib/features/uploads/uploads_viewmodel.dart",
    "frontend/lib/features/uploads/viewmodel/uploads_commands.dart",
    "frontend/lib/models/app/view_model.dart",
    "frontend/lib/models/item_kind.dart",
    "frontend/lib/models/library_permission_text.dart",
    "frontend/lib/models/library_sort.dart",
    "frontend/lib/models/media_kind.dart",
    "frontend/lib/models/server_blocked_reason.dart",
    "frontend/lib/models/server_file.dart",
    "frontend/lib/models/upload_filter.dart",
    "frontend/lib/services/local_resettable.dart",
    "frontend/lib/ui/design/line_look.dart",
    "frontend/lib/ui/design/tick_box.dart",
)


def library_files(front: Path) -> list[str]:
    """Every library in lib/, from frontend/: generated and part files are not one."""
    found = sorted(p.relative_to(front).as_posix() for p in (front / "lib").rglob("*.dart"))
    return [
        f
        for f in found
        if not f.endswith(".g.dart") and not PART_OF.search((front / f).read_text(errors="replace"))
    ]


def cmd_coverage_imports(session: Session, _args: argparse.Namespace) -> None:
    """A coverage run records only what a test loaded, so without this test a file no
    test imports would be absent from lcov.info instead of uncovered."""
    imports = [
        f"import 'package:frontend/{path[len('lib/') :]}' as lib_{i};"
        for i, path in enumerate(library_files(session.front))
    ]
    # analysis_options.yaml excludes test_shards/, so the unused imports pass
    lines = [
        "// Written by tools/check.py coverage-imports; not committed.",
        "import 'package:flutter_test/flutter_test.dart';",
        *imports,
        "",
        "void main() {",
        "  test('every library in lib/ loads', () {});",
        "}",
    ]
    out = session.front / "test_shards" / "coverage_imports_test.dart"
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text("".join(f"{line}\n" for line in lines))


def git_paths(root: Path, lcov: Path) -> set[str]:
    """Rewrites lcov.info's SF: paths as git names them (frontend/lib/...) and returns
    them. A second run changes nothing."""
    real_root = os.path.realpath(root)
    lines = lcov.read_text().splitlines()
    names: set[str] = set()
    for i, line in enumerate(lines):
        if not line.startswith("SF:"):
            continue
        path = line[len("SF:") :]
        if os.path.isabs(path):
            path = "".join(inside(real_root, path)) or path
        elif path.startswith("lib/"):
            path = "frontend/" + path
        names.add(path)
        lines[i] = "SF:" + path
    lcov.write_text("".join(f"{line}\n" for line in lines))
    return names


def cmd_coverage_assert(session: Session, args: argparse.Namespace) -> None:
    root = session.root
    lcov = session.front / "coverage" / "lcov.info"
    if not lcov.is_file():
        session.problem("frontend/coverage/lcov.info is missing; run flutter test --coverage first")
        return
    recorded = git_paths(root, lcov)
    unrecorded = [
        f
        for f in present(root, changed(root, args.base))
        if f.startswith("frontend/lib/")
        and f.endswith(".dart")
        and not f.endswith(".g.dart")
        and f not in recorded
        and f not in DECLARATION_ONLY
    ]
    if unrecorded:
        session.problem("these changed files have no record in coverage/lcov.info:", unrecorded)
