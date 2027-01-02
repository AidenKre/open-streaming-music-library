"""The key-set file: each answer's top-level JSON keys, shared with the app.

``tests/contracts/answer_keys.json`` lists the sorted keys of each answer's JSON
body: of the response models named in the table below, and of the real errors.
The app's tests read the same file (``expectAnswerKeys``), so a field renamed on
one side and not the other fails a test. This test never writes the file unless
``OSML_WRITE_ANSWER_KEYS=1`` is set, which rewrites it from the code.
"""

import json
import os
from pathlib import Path
from typing import Any

from pydantic import BaseModel

from app.core.api_errors import database_busy_error, server_busy
from app.models.api_return_models import UploadLimitsInfo, UploadsCapabilities
from app.models.batch_edit import (
    BatchEditAccepted,
    BatchEditedTrack,
    BatchEditRefused,
    BatchEditResponse,
    BatchEditStatus,
    RenamedAlbum,
)
from app.models.deletions import DeletionJobItemOut
from app.models.uploads import (
    KnownFileOut,
    KnownFilesOut,
    UploadBatchOut,
    UploadItemOut,
    UploadTallyOut,
    UploadUsageOut,
)
from app.services.storage_ledger import StorageLimitExceeded
from app.services.track_edit_errors import (
    batch_revision_conflict,
    name_in_use,
    unexpected_artist_merge,
)
from app.services.upload_errors import upload_storage_refused

ANSWER_KEYS_FILE = Path(__file__).parent / "contracts" / "answer_keys.json"

# A response model's class name -> the model. Keys are the aliases.
ANSWER_KEY_MODELS: dict[str, type[BaseModel]] = {
    "BatchEditAccepted": BatchEditAccepted,
    "BatchEditRefused": BatchEditRefused,
    "BatchEditResponse": BatchEditResponse,
    "BatchEditStatus": BatchEditStatus,
    "BatchEditedTrack": BatchEditedTrack,
    "DeletionJobItemOut": DeletionJobItemOut,
    "KnownFileOut": KnownFileOut,
    "KnownFilesOut": KnownFilesOut,
    "RenamedAlbum": RenamedAlbum,
    "UploadBatchOut": UploadBatchOut,
    "UploadItemOut": UploadItemOut,
    "UploadLimitsInfo": UploadLimitsInfo,
    "UploadTallyOut": UploadTallyOut,
    "UploadUsageOut": UploadUsageOut,
    "UploadsCapabilities": UploadsCapabilities,
}


def _error_bodies() -> dict[str, Any]:
    """An error code -> the body its real error answers. The conflict of a batch
    edit, and a track in it, have names of their own: a single edit answers the
    same code with another body."""
    conflict: Any = batch_revision_conflict([("uuid-1", 5)]).detail
    refusal = StorageLimitExceeded(needed=10, used=95, limit=100, sizes_unknown=0)
    return {
        "batch_revision_conflict": conflict,
        "batch_revision_conflict_track": conflict["conflicts"][0],
        "database_busy": database_busy_error().detail,
        "name_in_use": name_in_use().to_http().detail,
        "server_busy": server_busy().to_http().detail,
        "storage_limit_exceeded": upload_storage_refused(refusal).to_http().detail,
        "unexpected_artist_merge": unexpected_artist_merge(4, "Nonet").to_http().detail,
    }


def _model_keys(model: type[BaseModel]) -> list[str]:
    return sorted(field.alias or name for name, field in model.model_fields.items())


def expected_answer_keys() -> dict[str, list[str]]:
    keys = {name: _model_keys(model) for name, model in ANSWER_KEY_MODELS.items()}
    keys.update({code: sorted(body) for code, body in _error_bodies().items()})
    return dict(sorted(keys.items()))


def render_answer_keys(keys: dict[str, list[str]]) -> str:
    return json.dumps(keys, indent=2, sort_keys=True) + "\n"


def differences(file_keys: dict[str, list[str]]) -> list[str]:
    """What differs between a key file's content and the tables; empty if none."""
    expected = expected_answer_keys()
    found = []
    for name in sorted(set(expected) | set(file_keys)):
        if name not in file_keys:
            found.append(f"{name}: missing from the file")
        elif name not in expected:
            found.append(f"{name}: in the file, not in the tables")
        elif file_keys[name] != expected[name]:
            found.append(f"{name}: file {file_keys[name]} != tables {expected[name]}")
    return found


def test_answer_keys_file_matches_the_tables() -> None:
    if os.environ.get("OSML_WRITE_ANSWER_KEYS") == "1":
        ANSWER_KEYS_FILE.parent.mkdir(parents=True, exist_ok=True)
        ANSWER_KEYS_FILE.write_text(render_answer_keys(expected_answer_keys()), encoding="utf-8")
    text = ANSWER_KEYS_FILE.read_text(encoding="utf-8")
    assert differences(json.loads(text)) == []
    assert text == render_answer_keys(expected_answer_keys())


def test_a_stale_file_fails(tmp_path: Path) -> None:
    scratch = tmp_path / "answer_keys.json"
    stale = expected_answer_keys()
    stale["database_busy_renamed"] = stale.pop("database_busy")
    scratch.write_text(render_answer_keys(stale), encoding="utf-8")
    found = differences(json.loads(scratch.read_text(encoding="utf-8")))
    assert found == [
        "database_busy: missing from the file",
        "database_busy_renamed: in the file, not in the tables",
    ]


def test_a_changed_key_list_fails() -> None:
    stale = expected_answer_keys()
    stale["database_busy"] = ["error", "message", "retry_after", "retryable"]
    assert len(differences(stale)) == 1

    stale = expected_answer_keys()
    stale["BatchEditedTrack"] = ["file_written", "revision", "uuid_id"]
    assert differences(stale) == [
        "BatchEditedTrack: file ['file_written', 'revision', 'uuid_id']"
        " != tables ['master_written', 'revision', 'uuid_id']"
    ]
