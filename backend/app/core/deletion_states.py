"""Closed vocabularies of deletion jobs.

A leaf: it imports nothing from the app, so the database, the job runtime and
the models can all name these lists.
"""

from typing import Literal, get_args

# The states in which a deletion job item has not ended.
DELETION_ITEM_OPEN_STATES = ("pending", "running")

# The states in which a deletion job item has ended (``deletion_job_items.status``).
DELETION_ITEM_TERMINAL_STATES = ("deleted", "already_deleted", "conflict", "busy", "failed")

# Closed vocabularies of the deletion job read model: nothing outside
# these lists is ever echoed to a client.
ItemErrorCode = Literal[
    "not_found",
    "conflict",
    "busy",
    "path_rejected",
    "rename",
    "recovery_required",
    "internal_error",
    "permission_refused",
    "other_copy_gone",
]
ItemDetailCode = Literal["master_missing", "storage_cleanup_pending"]
ITEM_ERROR_CODES: tuple[ItemErrorCode, ...] = get_args(ItemErrorCode)
ITEM_DETAIL_CODES: tuple[ItemDetailCode, ...] = get_args(ItemDetailCode)
