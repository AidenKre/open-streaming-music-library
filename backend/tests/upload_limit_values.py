"""The upload limits the server enforces by default, for the tests that compare
an answer with them."""

MiB = 1024 * 1024
GiB = 1024 * MiB

EFFECTIVE_DEFAULTS = {
    "max_files_per_batch": 100,
    "max_file_bytes": None,
    "max_batch_bytes": 2 * GiB,
    "max_archive_entries": 100_000,
    "max_compression_ratio": 100,
    "receives_per_device": 4,
}
