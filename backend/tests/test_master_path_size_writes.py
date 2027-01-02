"""Every call in ``app/services/`` that puts a file at a master path, or takes one away,
is listed here with the transaction that writes the track's size, or the reason none is
needed. A call that is not in the table fails until it is added; a row
whose call is gone fails until it is removed."""

import ast
from pathlib import Path

SERVICES = Path(__file__).parent.parent / "app" / "services"

# The calls that move or replace a file: ``os.replace`` as the attribute of ``os``, the
# others by name (called plain or as a method).
CALLED = frozenset(
    {
        "move_file",
        "place_no_replace",
        "replay_staged_copy",
        "move_to_new_path",
        "move_all_to_new_paths",
    }
)

# (file under app/services/, the function that makes the call) -> the transaction that
# writes the size, or why none is needed.
MASTER_PATH_CALLS: dict[tuple[str, str], str] = {
    ("conversion.py", "_place_at_new_path"): (
        "complete_conversion_job in the commit callable of move_to_new_path, with the size of "
        "stat_snapshot(dest)"
    ),
    ("conversion.py", "_swap_in_place"): (
        "complete_conversion_job writes the staged copy's size before the swap, then "
        "write_conversion_identity writes it again from the placed file"
    ),
    ("track_editor.py", "_relocate"): (
        "apply_track_metadata_edit in the commit callable of move_to_new_path, with the size of "
        "stat_snapshot(dest)"
    ),
    ("track_editor.py", "_swap_in"): (
        "apply_track_metadata_edit or apply_batch_metadata_edit with the staged copy's size, "
        "committed before the swap"
    ),
    ("track_editor.py", "_save_batch"): (
        "apply_batch_metadata_edit in the commit callable of move_all_to_new_paths, with the "
        "size of stat_snapshot(dest)"
    ),
    ("master_replace.py", "move_to_new_path"): (
        "none here: the caller's commit callable writes the size"
    ),
    ("master_replace.py", "move_all_to_new_paths"): (
        "none here: the caller's commit callable writes the size"
    ),
    ("organizer.py", "_move_and_add"): (
        "add_track (_insert_track_in), or refresh_track_audio_properties for a track whose file "
        "was lost, writes the stat's size"
    ),
    (
        "upload_publish.py",
        "_move",
    ): "publish_upload_commit (_insert_track_in) writes the stat's size",
    ("journal_settle.py", "_change"): (
        "start-up recovery's write through refresh_track_audio_properties or _record_new_file_in, "
        "the size of the file read (NULL when it cannot be read)"
    ),
    ("journal_settle.py", "_move"): (
        "start-up recovery's write through refresh_track_audio_properties or _record_new_file_in, "
        "the size of the file read (NULL when it cannot be read)"
    ),
    ("journal_recovery.py", "replay_staged_copy"): (
        "none: runtime recovery writes no track row; the in-place commit already wrote the "
        "staged copy's size"
    ),
    ("journal_recovery.py", "_reconcile_inplace"): (
        "none: runtime recovery writes no track row; the in-place commit already wrote the "
        "staged copy's size"
    ),
    ("master_paths.py", "put_back_file"): (
        "none: a deletion's restore puts the same bytes back under an unchanged row"
    ),
    ("deletion_worker.py", "_delete_live"): "none: the track's row goes with the file",
    ("encoded_cache.py", "insert"): "none: not a master path (the transcode cache)",
    ("file_ops.py", "rename_into"): "none here: the callers of move_file write the size",
    ("upload_receipt.py", "rename"): "none: a staged upload part, not a master path",
    ("cover_art_manager.py", "_write_whole"): (
        "none: not a master path (a cover-art image, written under a temporary name and "
        "renamed onto its own name; no track's size depends on it)"
    ),
}


def _called_name(node: ast.Call) -> str | None:
    func = node.func
    if isinstance(func, ast.Attribute):
        if func.attr in CALLED:
            return func.attr
        if func.attr == "replace" and isinstance(func.value, ast.Name) and func.value.id == "os":
            return "os.replace"
    elif isinstance(func, ast.Name) and func.id in CALLED:
        return func.id
    return None


def _calls_in(source: str) -> dict[str | None, set[str]]:
    calls: dict[str | None, set[str]] = {}

    def visit(node: ast.AST, function: str | None) -> None:
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
            function = node.name
        if isinstance(node, ast.Call) and (name := _called_name(node)) is not None:
            calls.setdefault(function, set()).add(name)
        for child in ast.iter_child_nodes(node):
            visit(child, function)

    visit(ast.parse(source), None)
    return calls


def _services_calls() -> dict[tuple[str, str | None], set[str]]:
    found: dict[tuple[str, str | None], set[str]] = {}
    for path in sorted(SERVICES.rglob("*.py")):
        for function, names in _calls_in(path.read_text()).items():
            found[(str(path.relative_to(SERVICES)), function)] = names
    return found


def _comparison(
    found: dict[tuple[str, str | None], set[str]], table: dict[tuple[str, str], str]
) -> tuple[list[tuple[str, str | None]], list[tuple[str, str]]]:
    """The two lists the inventory test reports: calls with no row, rows with no call."""
    return sorted(set(found) - set(table)), sorted(set(table) - set(found))


def test_every_call_that_places_a_master_file_has_its_row() -> None:
    found = _services_calls()

    missing, gone = _comparison(found, MASTER_PATH_CALLS)
    assert not missing, (
        f"a call that moves or replaces a file has no row in MASTER_PATH_CALLS (add the "
        f"transaction that writes the size, or the reason none is needed): "
        f"{[(key, sorted(found[key])) for key in missing]}"
    )
    assert not gone, f"a row in MASTER_PATH_CALLS has no call any more: {gone}"


def test_every_row_says_what_writes_the_size_or_why_nothing_does() -> None:
    for key, reason in MASTER_PATH_CALLS.items():
        assert reason.strip(), key


def test_the_scan_sees_each_shape_of_call() -> None:
    def calls(source: str) -> set[str]:
        tree = ast.parse(source)
        return {
            name
            for node in ast.walk(tree)
            if isinstance(node, ast.Call) and (name := _called_name(node)) is not None
        }

    assert calls("os.replace(a, b)") == {"os.replace"}
    assert calls("move_file(a, b)") == {"move_file"}
    assert calls("self._organizer.place_no_replace(a, b)") == {"place_no_replace"}
    assert calls("x = replay_staged_copy(a)") == {"replay_staged_copy"}
    assert calls("move_to_new_path(lib, u, intent='x')") == {"move_to_new_path"}
    assert calls("name.replace('a', 'b')") == set()
    assert calls("path.replace(other)") == set()


def test_the_comparison_reports_an_unlisted_call_and_an_orphan_row() -> None:
    planted = _calls_in("def sneaky_writer(a, b):\n    os.replace(a, b)\n")
    found = {("planted.py", function): names for function, names in planted.items()}
    table = {("orphan.py", "gone_function"): "a row whose call no longer exists"}

    missing, gone = _comparison(found, table)

    assert missing == [("planted.py", "sneaky_writer")]
    assert gone == [("orphan.py", "gone_function")]
    assert _comparison(found, {**table, ("planted.py", "sneaky_writer"): "listed"}) == (
        [],
        [("orphan.py", "gone_function")],
    )
