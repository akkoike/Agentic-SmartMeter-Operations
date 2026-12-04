"""Data clock (F-104): normal mode follows real time; accelerated mode advances 15 data minutes per real minute."""

from dataclasses import dataclass
from datetime import datetime, timedelta, timezone

INTERVAL = timedelta(minutes=15)
IST = timezone(timedelta(hours=5, minutes=30), "IST")


def floor_interval(ts: datetime) -> datetime:
    seconds = int(ts.timestamp())
    return datetime.fromtimestamp(seconds - seconds % int(INTERVAL.total_seconds()), timezone.utc)


@dataclass(frozen=True)
class DataClock:
    mode: str  # "normal" or "accelerated"
    anchor_real: datetime  # real time when the mode was set
    anchor_data: datetime  # data time at anchor_real (aligned to 15 minutes)
    speed: int = 15  # data minutes per real minute in accelerated mode

    def __post_init__(self):
        if self.mode not in ("normal", "accelerated"):
            raise ValueError("mode must be normal or accelerated")
        if self.anchor_data != floor_interval(self.anchor_data):
            raise ValueError("anchor_data must be aligned to 15 minutes")

    def now(self, real: datetime) -> datetime:
        """Data time for a real time, floored to the interval."""
        if self.mode == "normal":
            return floor_interval(real)
        elapsed = max(timedelta(0), real - self.anchor_real)
        return floor_interval(self.anchor_data + elapsed * self.speed)

    def completed_until(self, real: datetime) -> datetime:
        """End (exclusive) of the last fully elapsed data interval: intervals before this can be generated."""
        return self.now(real)

    def to_dict(self) -> dict:
        return {"mode": self.mode, "anchorReal": _iso(self.anchor_real), "anchorData": _iso(self.anchor_data),
                "speed": self.speed}

    @classmethod
    def from_dict(cls, data: dict) -> "DataClock":
        return cls(data["mode"], _parse(data["anchorReal"]), _parse(data["anchorData"]), int(data.get("speed", 15)))


def _iso(ts: datetime) -> str:
    return ts.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _parse(text: str) -> datetime:
    return datetime.strptime(text, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)


def utc_and_ist(ts: datetime) -> str:
    """Screen format (NFR-13): UTC and IST side by side."""
    return f"{ts.astimezone(timezone.utc):%Y-%m-%d %H:%M} UTC / {ts.astimezone(IST):%Y-%m-%d %H:%M} IST"
