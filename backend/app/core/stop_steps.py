"""Stop steps that all run, whichever of them raises."""

import logging
from collections.abc import Callable


class StopSteps:
    """Runs each step it is called with. A step that raises stops no later one: the
    first error is raised by ``raise_first``, a later one is logged by type."""

    def __init__(self, logger: logging.Logger) -> None:
        self._logger = logger
        self._error: Exception | None = None

    def __call__[**P, R](self, fn: Callable[P, R], *args: P.args, **kwargs: P.kwargs) -> R | None:
        try:
            return fn(*args, **kwargs)
        # Reason: The rest still stops; the first error is raised at the end.
        except Exception as e:  # noqa: BLE001
            if self._error is None:
                self._error = e
            else:
                self._logger.warning("stop step failed: %s", type(e).__name__)
            return None

    def raise_first(self) -> None:
        if self._error is not None:
            raise self._error
