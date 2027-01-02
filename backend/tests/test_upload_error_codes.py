"""The checked-in list of upload error codes (the app's test reads the same file)."""

import ast
import json
from pathlib import Path

from app.core.api_errors import operation_conflict
from app.services import upload_errors
from app.services.storage_ledger import StorageLimitExceeded
from app.services.upload_errors import UploadError, upload_storage_refused

CODES_FILE = Path(__file__).parent / "contracts" / "upload_error_codes.json"


def _codes_the_module_produces() -> set[str]:
    """Every code an ``UploadError`` has: the literal second argument of each
    construction in ``upload_errors.py``, the ledger's codes ``upload_storage_refused``
    passes on (the strings its ``exc.code`` is compared with, and the one of the
    limit's refusal), and the shared ``operation_conflict``."""
    tree = ast.parse(Path(upload_errors.__file__).read_text())
    limit = StorageLimitExceeded(needed=1, used=1, limit=1, sizes_unknown=0)
    codes = {operation_conflict(UploadError).code, upload_storage_refused(limit).code}
    for node in ast.walk(tree):
        if (
            isinstance(node, ast.Call)
            and isinstance(node.func, ast.Name)
            and node.func.id == "UploadError"
            and len(node.args) >= 2
            and isinstance(node.args[1], ast.Constant)
            and isinstance(node.args[1].value, str)
        ):
            codes.add(node.args[1].value)
        if isinstance(node, ast.Compare) and ast.unparse(node.left) == "exc.code":
            for comparator in node.comparators:
                for part in ast.walk(comparator):
                    if isinstance(part, ast.Constant) and isinstance(part.value, str):
                        codes.add(part.value)
    return codes


def test_the_module_gives_codes_to_find() -> None:
    assert {
        "upload_limit_exceeded",
        "storage_limit_exceeded",
        "insufficient_storage",
        "free_space_unknown",
        "operation_conflict",
    } <= _codes_the_module_produces()


def test_the_checked_in_list_holds_exactly_the_codes_the_module_produces() -> None:
    listed = json.loads(CODES_FILE.read_text())

    assert list(listed) == ["codes"]
    assert listed["codes"] == sorted(_codes_the_module_produces())


def test_the_list_is_written_sorted_with_two_space_indent_and_a_trailing_newline() -> None:
    text = CODES_FILE.read_text()
    codes = json.loads(text)["codes"]

    assert codes == sorted(set(codes))
    assert text == json.dumps({"codes": codes}, indent=2) + "\n"
