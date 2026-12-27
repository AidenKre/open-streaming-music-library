from enum import StrEnum


class WriteMode(StrEnum):
    """Where a metadata edit is persisted: ``db_only`` writes the database
    row; ``db_and_master`` also rewrites the master file's tags. The value is
    part of the request shape."""

    db_only = "db_only"
    db_and_master = "db_and_master"
