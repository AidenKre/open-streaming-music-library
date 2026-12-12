"""A clock that moves only when a test moves it.

Each caller owns its own instance: nothing is shared between tests and there
is nothing to tear down. It answers as a monotonic clock, a wall clock
(``time``) and as a plain callable, so one object serves every code path that
takes an injected clock.
"""


class ManualClock:
    def __init__(self, now: float = 1000.0) -> None:
        self.now = now

    def __call__(self) -> float:
        return self.now

    def monotonic(self) -> float:
        return self.now

    def time(self) -> float:
        return self.now

    def advance(self, seconds: float) -> None:
        self.now += seconds
