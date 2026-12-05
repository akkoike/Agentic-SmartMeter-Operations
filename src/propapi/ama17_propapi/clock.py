"""The data clock of the receiving side (02 D-10: periods and expiry are counted in data time).

Azure never connects to the mock side (OT boundary), so the clock is what Azure has received: the end of the latest
15-minute interval in the Eventhouse table Readings. In normal mode it follows the wall clock within minutes; in
accelerated mode it runs with the data. When it cannot be read, now() is None and nothing expires on that run (a wrong
expiry would drop proposals; a late one only delays it by a timer period)."""

import json
import threading
import time
import urllib.request
from datetime import datetime, timedelta, timezone

KUSTO_SCOPE = "https://kusto.kusto.windows.net/.default"


class FixedClock:
    def __init__(self, now: datetime | None):
        self.value = now

    def now(self) -> datetime | None:
        return self.value


class EventhouseClock:
    def __init__(self, query_uri: str, database: str, credential, cache_seconds: float = 60.0, timeout: float = 15.0):
        self.uri, self.database, self.credential = query_uri.rstrip("/"), database, credential
        self.cache_seconds, self.timeout = cache_seconds, timeout
        self._cached: tuple[float, datetime | None] | None = None
        self._lock = threading.Lock()

    def now(self) -> datetime | None:
        with self._lock:
            if self._cached and time.monotonic() - self._cached[0] < self.cache_seconds:
                return self._cached[1]
        try:
            body = {"db": self.database, "csl": "Readings | summarize t = max(intervalStart)"}
            request = urllib.request.Request(f"{self.uri}/v1/rest/query", data=json.dumps(body).encode("utf-8"), method="POST",
                                             headers={"Authorization": "Bearer " + self.credential.get_token(KUSTO_SCOPE).token,
                                                      "Content-Type": "application/json"})
            with urllib.request.urlopen(request, timeout=self.timeout) as response:
                value = json.loads(response.read())["Tables"][0]["Rows"][0][0]
            now = datetime.fromisoformat(value.replace("Z", "+00:00")) + timedelta(minutes=15) if value else None
        except Exception:  # noqa: BLE001 - an unknown clock expires nothing
            now = None
        if now is not None and now.tzinfo is None:
            now = now.replace(tzinfo=timezone.utc)
        with self._lock:
            self._cached = (time.monotonic(), now)
        return now
