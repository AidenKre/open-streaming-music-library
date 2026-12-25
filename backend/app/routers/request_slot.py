"""The work pool slot a request holds while it runs a tool or rewrites a file."""

from collections.abc import Iterator
from contextlib import contextmanager

from starlette.datastructures import State

from app.core.api_errors import server_busy
from app.services.work_pool import Slot, WorkSource, acquire_for


@contextmanager
def request_slot(state: State, kind: WorkSource, *, wait_s: float) -> Iterator[Slot]:
    """A slot for work of ``kind``, given back however the block ends. When none comes
    free within ``wait_s`` seconds, or the server stops, the answer is ``server_busy``."""
    slot = acquire_for(
        state.work_pool, kind, should_stop=state.import_stop.is_set, timeout_s=wait_s
    )
    if slot is None:
        raise server_busy().to_http()
    try:
        yield slot
    finally:
        slot.release()
