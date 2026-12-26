"""The ``edit_journal`` rows once they are written: how they are read and ended.

One part of ``Database`` (``app/database/database.py``). It imports the shared
core and never another part.
"""

from collections.abc import Collection

from app.database.core import DatabaseCore


class EditJournalPart(DatabaseCore):
    def delete_journal_entries(self, entry_ids: Collection[int], *, owner_id: int) -> None:
        raise NotImplementedError

    def finish_swaps(
        self, entry_ids: Collection[int], *, late: Collection[int] = (), owner_id: int
    ) -> None:
        raise NotImplementedError
