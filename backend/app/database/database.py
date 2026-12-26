from pathlib import Path

from app.database.batch_edit_jobs import (
    BatchEditJobsPart,
)
from app.database.browse import (
    BrowsePart,
)
from app.database.conversion_jobs import (
    ConversionJobsPart,
)
from app.database.conversion_queue import (
    ConversionQueuePart,
)
from app.database.core import (
    DatabaseContext,
)
from app.database.cover_art import (
    CoverArtPart,
)
from app.database.deletion import (
    DeletionPart,
)
from app.database.edit_journal import EditJournalPart
from app.database.history import (
    HistoryPart,
)
from app.database.identity import (
    IdentityPart,
)
from app.database.import_queue import (
    ImportQueuePart,
)
from app.database.known_files import KnownFilesPart
from app.database.lastfm import (
    LastfmPart,
)
from app.database.schema import (
    SchemaPart,
)
from app.database.size_pass_queries import (
    SizePassQueriesPart,
)
from app.database.storage import (
    StoragePart,
)
from app.database.storage_usage import (
    StorageUsagePart,
)
from app.database.tracks import (
    TracksPart,
)
from app.database.upload_page import (
    UploadPagePart,
)
from app.database.upload_queue import (
    UploadQueuePart,
)
from app.database.uploads import (
    UploadsPart,
)
from app.database.users import (
    UsersPart,
)

# DatabaseContext is re-exported: other modules import it from here.
__all__ = ["Database", "DatabaseContext", "server_database"]


class Database(
    SchemaPart,
    UsersPart,
    LastfmPart,
    StoragePart,
    StorageUsagePart,
    HistoryPart,
    UploadsPart,
    UploadPagePart,
    KnownFilesPart,
    UploadQueuePart,
    ImportQueuePart,
    IdentityPart,
    CoverArtPart,
    TracksPart,
    EditJournalPart,
    BatchEditJobsPart,
    ConversionJobsPart,
    ConversionQueuePart,
    SizePassQueriesPart,
    DeletionPart,
    BrowsePart,
):
    """The server's database: one class, composed from one part per domain.

    A method is defined in exactly one place: in its domain's part
    (``app/database/<domain>.py``) or in ``DatabaseCore``
    (``app/database/core.py``, what several domains share)."""


def server_database(app_data_dir: Path) -> Database:
    """The server's database under ``app_data_dir`` (creates nothing)."""
    return Database(
        DatabaseContext(
            database_path=Path(app_data_dir) / "database" / "database.db",
            init_sql_path=Path(__file__).parent / "init.sql",
        )
    )
