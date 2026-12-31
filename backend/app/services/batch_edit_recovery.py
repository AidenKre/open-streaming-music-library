"""Start-up recovery of the batch edits a stopped server was running.

A batch it had saved has its receipt and no job any more, and the edit journal's own
recovery finishes its files. One it had not saved changed nothing: it runs again."""

from app.core.operator_log import operator_logger
from app.database.database import Database
from app.services.startup_recovery import StartupStep


def startup_step(database: Database, *, boot_id: str) -> StartupStep:
    """Not fatal: a batch that is not put back waits for the next start."""

    def reclaim() -> None:
        count = database.reclaim_batch_edits(boot_id=boot_id)
        if count > 0:
            operator_logger.info("%d interrupted batch edit(s) will run again.", count)

    return StartupStep("batch edits", reclaim)
