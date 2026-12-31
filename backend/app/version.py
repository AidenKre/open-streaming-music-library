"""The server version, sent to Last.fm as ``User-Agent: OSML/<version>``.

Kept equal to ``pyproject.toml`` by ``tests/test_version.py``.
"""

OSML_VERSION = "0.1.0"

# Raised by one with each API change that breaks the other side; the app holds the
# same number and says which of the two needs an update.
# Brittle: after a raise the app and the server must both be updated, and the tests do
# not notice every break (see tests/api_facts.py). To be worked out in more detail.
BREAKING_CHANGE_COUNT = 3
