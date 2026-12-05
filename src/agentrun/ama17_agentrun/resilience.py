"""Timeouts, retries and a circuit breaker for the external calls (Foundry, Content Safety, Storage). The timeout itself
is set on each client; this module retries transient failures and stops calling a failing dependency for a while.

Rate limiting is not a failure of the dependency (T-68, 2026-11-07): the S7 launch ran 4 A-02 runs in parallel, the
model deployment (50K tokens per minute) answered 429, the retries came after 0.5 to 1.5 seconds and failed again, and
five 429 in a row opened the shared Foundry breaker; the 9 queued runs then failed at once. Now a caller can
- keep such errors out of the breaker (`counts`), so only timeouts, connection errors and 5xx open it,
- wait as long as the service asks (`delay`, e.g. Retry-After) instead of the short exponential backoff,
- make the parallel runs back off together (`Throttle`), so they do not keep hitting the limit.
A success always closes the breaker (an in-flight success used to reset the count but leave it open: "circuit open
after 0 failures")."""

import random
import threading
import time
from collections.abc import Callable
from typing import TypeVar

T = TypeVar("T")


class CircuitOpen(RuntimeError):
    pass


class CircuitBreaker:
    """Opens after `failures` counted failures in a row and stays open `reset_seconds`; then calls go through again
    (half open). A success closes it and resets the count. `counts` decides which exceptions are failures of the
    dependency (default: every exception)."""

    def __init__(self, name: str, failures: int = 5, reset_seconds: float = 60.0, clock: Callable[[], float] = time.monotonic,
                 counts: Callable[[BaseException], bool] | None = None):
        self.name, self.failures, self.reset_seconds, self.clock = name, failures, reset_seconds, clock
        self.counts = counts or (lambda error: True)
        self._count, self._opened_at, self._opened_with = 0, None, 0
        self._lock = threading.Lock()

    @property
    def is_open(self) -> bool:
        with self._lock:
            return self._opened_at is not None and self.clock() - self._opened_at < self.reset_seconds

    def call(self, fn: Callable[[], T]) -> T:
        with self._lock:
            if self._opened_at is not None:
                if self.clock() - self._opened_at < self.reset_seconds:
                    raise CircuitOpen(f"{self.name}: circuit open after {self._opened_with} failures in a row")
                self._opened_at = None  # half open: let calls through; the next counted failure opens it again
        try:
            result = fn()
        except Exception as error:
            if self.counts(error):
                with self._lock:
                    self._count += 1
                    if self._count >= self.failures and self._opened_at is None:
                        self._opened_at, self._opened_with = self.clock(), self._count
            raise
        with self._lock:
            self._count, self._opened_at = 0, None
        return result


class Throttle:
    """A pause shared by the parallel callers of one dependency: after a 429 every caller waits until the time the
    service asked for, instead of each one retrying on its own."""

    def __init__(self, clock: Callable[[], float] = time.monotonic, sleep: Callable[[float], None] = time.sleep,
                 jitter: float = 0.0):
        self.clock, self.sleep, self.jitter = clock, sleep, jitter  # jitter spreads the callers that resume together
        self._until = 0.0
        self._lock = threading.Lock()

    def hold(self, seconds: float) -> None:
        with self._lock:
            self._until = max(self._until, self.clock() + max(0.0, seconds))

    def wait(self) -> float:
        with self._lock:
            pause = self._until - self.clock()
        if pause > 0:
            pause += self.jitter * random.random()
            self.sleep(pause)
            return pause
        return 0.0


def retry(fn: Callable[[], T], *, attempts: int = 3, base_delay: float = 0.5, retry_on: tuple[type[BaseException], ...] = (Exception,),
          breaker: CircuitBreaker | None = None, sleep: Callable[[float], None] = time.sleep,
          delay: Callable[[BaseException, int], float | None] | None = None, max_delay: float = 60.0) -> T:
    """Exponential backoff with jitter, or the delay `delay(error, attempt)` returns (e.g. Retry-After), at most
    `max_delay`. A breaker that is open fails at once and is not retried."""
    for attempt in range(1, attempts + 1):
        try:
            return breaker.call(fn) if breaker else fn()
        except CircuitOpen:
            raise
        except retry_on as error:
            if attempt == attempts:
                raise
            wanted = delay(error, attempt) if delay else None
            pause = wanted if wanted is not None else base_delay * 2 ** (attempt - 1) * (1 + random.random() / 2)
            sleep(min(max_delay, max(0.0, pause)))
    raise AssertionError("unreachable")
