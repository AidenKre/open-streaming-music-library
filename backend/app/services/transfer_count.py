"""In-process transfer count: how many byte receipts one sign-in has running."""

import threading


class TransferSlot:
    def __init__(self, count: "TransferCount", session_hash: str) -> None:
        self._count = count
        self.session_hash = session_hash
        self._released = False

    def release(self) -> bool:
        """Give the place back; True only the first time."""
        return self._count._release(self)


class TransferCount:
    """At most ``per_sign_in`` receiving transfers at once for one sign-in
    (its session hash); taking one never waits. There is no total and no count
    per user. Thread-safe (one lock) because requests may run on different
    event loops."""

    def __init__(self, per_sign_in: int) -> None:
        self._per_sign_in = per_sign_in
        self._by_sign_in: dict[str, int] = {}
        self._lock = threading.Lock()

    def try_acquire(self, session_hash: str) -> TransferSlot | None:
        with self._lock:
            held = self._by_sign_in.get(session_hash, 0)
            if held >= self._per_sign_in:
                return None
            self._by_sign_in[session_hash] = held + 1
            return TransferSlot(self, session_hash)

    def _release(self, slot: TransferSlot) -> bool:
        with self._lock:
            if slot._released:
                return False
            slot._released = True
            left = self._by_sign_in[slot.session_hash] - 1
            if left:
                self._by_sign_in[slot.session_hash] = left
            else:
                del self._by_sign_in[slot.session_hash]
            return True
