"""Lightweight in-memory sliding-window rate limiter."""

from __future__ import annotations

import math
import threading
import time
from collections import deque
from typing import Callable

from .models import AppError


class SlidingWindowRateLimiter:
    """Thread-safe per-client sliding-window limiter over 60-second windows."""

    def __init__(
        self,
        limit_per_min: int = 120,
        window_seconds: float = 60.0,
        clock: Callable[[], float] = time.monotonic,
    ) -> None:
        self.limit_per_min = max(1, int(limit_per_min))
        self.window_seconds = max(1.0, float(window_seconds))
        self._clock = clock
        self._lock = threading.Lock()
        self._buckets: dict[str, deque[float]] = {}

    def check(self, client_key: str) -> tuple[bool, float | None]:
        """Check and record one request for client_key. Returns (allowed, retry_after_sec)."""
        now = self._clock()
        cutoff = now - self.window_seconds

        with self._lock:
            bucket = self._buckets.get(client_key)
            if bucket is None:
                bucket = deque()
                self._buckets[client_key] = bucket

            while bucket and bucket[0] <= cutoff:
                bucket.popleft()

            if len(bucket) >= self.limit_per_min:
                retry_after = max(0.1, (bucket[0] + self.window_seconds) - now)
                return False, round(retry_after, 2)

            bucket.append(now)

            # Opportunistic bounded cleanup if many distinct keys accumulate.
            if len(self._buckets) > 2048:
                stale_keys = [
                    k for k, dq in self._buckets.items() if not dq or dq[-1] <= cutoff
                ]
                for k in stale_keys:
                    self._buckets.pop(k, None)

            return True, None

    def enforce(self, client_key: str) -> None:
        """Raise structured HTTP 429 AppError if rate limit is exceeded."""
        allowed, retry_after = self.check(client_key)
        if not allowed:
            seconds = retry_after if retry_after is not None else 1.0
            header_seconds = str(max(1, math.ceil(seconds)))
            raise AppError(
                status_code=429,
                code="RATE_LIMITED",
                message=f"Rate limit exceeded ({self.limit_per_min} requests/min)",
                retry_after=seconds,
                headers={"Retry-After": header_seconds},
            )

    def reset(self) -> None:
        with self._lock:
            self._buckets.clear()
