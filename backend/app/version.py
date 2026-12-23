"""The server version, sent to Last.fm as ``User-Agent: OSML/<version>``.

Kept equal to ``pyproject.toml`` by ``tests/test_version.py``.
"""

OSML_VERSION = "0.1.0"

# Raised only when a server change breaks older apps.
MIN_APP_NUMBER = 1
