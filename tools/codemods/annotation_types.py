"""The types `annotate_tests.py` writes for names it cannot read from the code.

FIXTURES: pytest's own fixtures, by parameter name. The project's fixtures are not
listed: their types come from their definitions' return annotations.

KNOWN: how to spell, and what to import for, a name pyright prints in an inferred
type when the file does not bind that name itself.

IMPORTS: the import that binds the first name of a spelling.
"""

from __future__ import annotations

FIXTURES = {
    "tmp_path": "Path",
    "tmp_path_factory": "pytest.TempPathFactory",
    "monkeypatch": "pytest.MonkeyPatch",
    "caplog": "pytest.LogCaptureFixture",
    "capsys": "pytest.CaptureFixture[str]",
    "capfd": "pytest.CaptureFixture[str]",
    "capsysbinary": "pytest.CaptureFixture[bytes]",
    "capfdbinary": "pytest.CaptureFixture[bytes]",
    "request": "pytest.FixtureRequest",
    "pytestconfig": "pytest.Config",
    "recwarn": "pytest.WarningsRecorder",
}

KNOWN = {
    "Path": "Path",
    "Iterator": "Iterator",
    "AsyncIterator": "AsyncIterator",
    "Callable": "Callable",
    "Mapping": "Mapping",
    "Sequence": "Sequence",
    "Self": "Self",
    "NoReturn": "NoReturn",
    "Connection": "sqlite3.Connection",
    "Cursor": "sqlite3.Cursor",
    "Row": "sqlite3.Row",
    "ModuleType": "ModuleType",
    "SimpleNamespace": "SimpleNamespace",
    "TracebackType": "TracebackType",
    "CompletedProcess": "subprocess.CompletedProcess",
    "Popen": "subprocess.Popen",
    "Thread": "threading.Thread",
    "TestClient": "TestClient",
    "FastAPI": "FastAPI",
    "LogRecord": "logging.LogRecord",
    "Logger": "logging.Logger",
    "BytesIO": "io.BytesIO",
    "ZipFile": "zipfile.ZipFile",
    "TarFile": "tarfile.TarFile",
    "MonkeyPatch": "pytest.MonkeyPatch",
}

IMPORTS = {
    "Path": "from pathlib import Path",
    "Iterator": "from collections.abc import Iterator",
    "AsyncIterator": "from collections.abc import AsyncIterator",
    "Callable": "from collections.abc import Callable",
    "Mapping": "from collections.abc import Mapping",
    "Sequence": "from collections.abc import Sequence",
    "Any": "from typing import Any",
    "Self": "from typing import Self",
    "NoReturn": "from typing import NoReturn",
    "ModuleType": "from types import ModuleType",
    "SimpleNamespace": "from types import SimpleNamespace",
    "TracebackType": "from types import TracebackType",
    "TestClient": "from fastapi.testclient import TestClient",
    "FastAPI": "from fastapi import FastAPI",
    "pytest": "import pytest",
    "sqlite3": "import sqlite3",
    "subprocess": "import subprocess",
    "threading": "import threading",
    "logging": "import logging",
    "io": "import io",
    "zipfile": "import zipfile",
    "tarfile": "import tarfile",
}
