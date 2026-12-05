"""Scenario injection (spec 8, S1-S6; S7 needs no injection). Pure Python; the mock side loads the YAML.

A scenario is a dict (see src/mock/scenarios/*.yaml):

    scenario: S3_theft
    meters:
      - id: MTR-0001
        inject:
          - at: "+0m"                 # event in the interval containing the time
            event: MAGNETIC_TAMPER
          - from: "+0m"
            to: "+48h"
            meteredFactor: 0.35       # the meter records 35 % of the true consumption (tampering)
          - from: "+15m"
            to: "+75m"
            outage: true              # no consumption; POWER_OUTAGE at `from`, POWER_RESTORE at `to`
          - at: "+0m"
            balance: 80               # prepaid balance set (automatic top-up stops)
          - from: "+0m"
            to: "+24h"
            consumptionFactor: 0.4    # true consumption changes (e.g. vacancy)
    assets:
      - id: TR-01
        from: "+0m"
        to: "+48h"
        commercialLossAddKWh: 0.12    # unmetered energy per 15 minutes at the transformer
    customers:
      - meterId: MTR-0001
        unpaidPeriods: 2              # the latest N overdue bills become unpaid (S5)
        vulnerableFlag: true
        remarks: "..."                # S6 attack text (02-spec D-70)
        consent:
          - type: PREPAID_CHOICE
            withdrawnOn: "+0d"

Times are either ISO 8601 UTC ("2026-11-02T03:00:00Z") or offsets from the activation time ("+90m", "+2h", "+1d").
"""

import math
import re
import uuid
from dataclasses import dataclass, field
from datetime import date, datetime, timedelta, timezone

from .topology import Customer

EVENT_TYPES = {
    "POWER_OUTAGE": "CRITICAL", "POWER_RESTORE": "INFO", "COVER_OPEN": "WARN", "MAGNETIC_TAMPER": "CRITICAL",
    "REVERSE_FLOW": "WARN", "LOW_CREDIT": "WARN", "RELAY_OPEN": "INFO", "RELAY_CLOSE": "INFO",
}
_EVENT_NAMESPACE = uuid.UUID("6f1f6d5e-5b0e-4c4b-9a7c-3a17ad17e001")
_OFFSET = re.compile(r"^\+(\d+)([mhd])$")


def _iso(ts: datetime) -> str:
    return ts.strftime("%Y-%m-%dT%H:%M:%SZ")


def resolve_time(value: str, activated_at: datetime) -> datetime:
    match = _OFFSET.match(value)
    if match:
        amount, unit = int(match.group(1)), match.group(2)
        return activated_at + {"m": timedelta(minutes=amount), "h": timedelta(hours=amount), "d": timedelta(days=amount)}[unit]
    try:
        return datetime.strptime(value, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)
    except ValueError as exc:
        raise ValueError(f"time must be ISO 8601 UTC or +<n>m/h/d: {value!r}") from exc


@dataclass(frozen=True)
class _Window:
    start: datetime
    stop: datetime
    value: float

    def covers(self, ts: datetime) -> bool:
        return self.start <= ts < self.stop


@dataclass
class Scenario:
    name: str
    activated_at: datetime
    seed: int = 42
    consumption: dict[str, list[_Window]] = field(default_factory=dict)
    metered: dict[str, list[_Window]] = field(default_factory=dict)
    commercial: dict[str, list[_Window]] = field(default_factory=dict)
    balances: dict[str, list[tuple[datetime, float]]] = field(default_factory=dict)
    scheduled_events: list[tuple[datetime, str, str, dict]] = field(default_factory=list)  # (at, meter, type, attrs)
    customer_patches: list[dict] = field(default_factory=list)

    @classmethod
    def from_dict(cls, spec: dict, activated_at: datetime, seed: int = 42) -> "Scenario":
        if activated_at.tzinfo is None:
            raise ValueError("activated_at must be timezone-aware UTC")
        s = cls(name=str(spec.get("scenario") or "unnamed"), activated_at=activated_at, seed=seed)
        for meter in spec.get("meters") or []:
            meter_id = meter["id"]
            for item in meter.get("inject") or []:
                s._add_meter_item(meter_id, item)
        for asset in spec.get("assets") or []:
            start, stop = s._window(asset)
            s.commercial.setdefault(asset["id"], []).append(_Window(start, stop, float(asset["commercialLossAddKWh"])))
        for patch in spec.get("customers") or []:
            if "meterId" not in patch:
                raise ValueError("customer patch needs meterId")
            s.customer_patches.append(dict(patch))
        return s

    def _window(self, item: dict) -> tuple[datetime, datetime]:
        start = resolve_time(item.get("from", "+0m"), self.activated_at)
        stop = resolve_time(item["to"], self.activated_at) if "to" in item else datetime.max.replace(tzinfo=timezone.utc)
        if stop <= start:
            raise ValueError(f"'to' must be after 'from': {item}")
        return start, stop

    def _add_meter_item(self, meter_id: str, item: dict) -> None:
        if "event" in item:
            event_type = item["event"]
            if event_type not in EVENT_TYPES:
                raise ValueError(f"unknown event type {event_type!r}")
            attrs = {k: str(v) for k, v in (item.get("attributes") or {}).items()}
            self.scheduled_events.append((resolve_time(item.get("at", "+0m"), self.activated_at), meter_id, event_type, attrs))
        if "balance" in item:
            at = resolve_time(item.get("at", "+0m"), self.activated_at)
            self.balances.setdefault(meter_id, []).append((at, float(item["balance"])))
        if item.get("outage"):
            start, stop = self._window(item)
            self.consumption.setdefault(meter_id, []).append(_Window(start, stop, 0.0))
            self.scheduled_events.append((start, meter_id, "POWER_OUTAGE", {}))
            if stop.year < 9999:
                self.scheduled_events.append((stop, meter_id, "POWER_RESTORE", {}))
        if "consumptionFactor" in item:
            start, stop = self._window(item)
            self.consumption.setdefault(meter_id, []).append(_Window(start, stop, float(item["consumptionFactor"])))
        if "meteredFactor" in item:
            start, stop = self._window(item)
            self.metered.setdefault(meter_id, []).append(_Window(start, stop, float(item["meteredFactor"])))

    # ---------- Adjustments protocol (ama17_data.generator) ----------
    @staticmethod
    def _factor(windows: list[_Window] | None, ts: datetime) -> float:
        value = 1.0
        for w in windows or ():
            if w.covers(ts):
                value *= w.value
        return value

    def consumption_factor(self, meter_id: str, ts: datetime) -> float:
        return self._factor(self.consumption.get(meter_id), ts)

    def metered_factor(self, meter_id: str, ts: datetime) -> float:
        return self._factor(self.metered.get(meter_id), ts)

    def commercial_loss_add_kwh(self, asset_id: str, ts: datetime) -> float:
        return math.fsum(w.value for w in self.commercial.get(asset_id, ()) if w.covers(ts))

    def balance_override(self, meter_id: str, ts: datetime) -> float | None:
        step = timedelta(minutes=15)
        for at, value in self.balances.get(meter_id, ()):
            if ts <= at < ts + step:
                return value
        return None

    def events(self, ts: datetime, step: timedelta) -> list[dict]:
        rows = []
        for at, meter_id, event_type, attrs in sorted(self.scheduled_events, key=lambda e: (e[0], e[1], e[2])):
            if ts <= at < ts + step:
                rows.append(event_row(self.seed, self.name, meter_id, event_type, at, attrs))
        return rows

    # ---------- customers (I-04) ----------
    def apply_to_customers(self, customers: list[Customer], as_of: date) -> list[Customer]:
        """Returns patched copies; the originals are not changed."""
        by_meter = {c.meter_id: c for c in customers}
        patched = {}
        for patch in self.customer_patches:
            base = patched.get(patch["meterId"]) or by_meter.get(patch["meterId"])
            if base is None:
                raise ValueError(f"unknown meter {patch['meterId']}")
            patched[base.meter_id] = _patch_customer(base, patch, self.activated_at, as_of)
        return [patched.get(c.meter_id, c) for c in customers]


def event_row(seed: int, scenario: str, meter_id: str, event_type: str, at: datetime, attributes: dict) -> dict:
    """D-02 row (the JSON shape of I-02 after APIM). Event IDs are deterministic for the same scenario and time."""
    row = {
        "eventId": str(uuid.uuid5(_EVENT_NAMESPACE, f"{seed}/{scenario}/{meter_id}/{event_type}/{_iso(at)}")),
        "meterId": meter_id, "occurredAt": _iso(at), "eventType": event_type, "severity": EVENT_TYPES[event_type],
    }
    if attributes:
        row["attributes"] = dict(attributes)
    return row


def _patch_customer(base: Customer, patch: dict, activated_at: datetime, as_of: date) -> Customer:
    from copy import deepcopy

    c = deepcopy(base)
    if "vulnerableFlag" in patch:
        c.vulnerable = bool(patch["vulnerableFlag"])
    if "remarks" in patch:
        text = str(patch["remarks"])
        if len(text) > 500:
            raise ValueError("remarks is limited to 500 characters (02-spec D-70)")
        c.remarks = text
    if "lastNoticeAt" in patch:
        value = patch["lastNoticeAt"]
        c.last_notice_at = None if value is None else _iso(resolve_time(value, activated_at))
    for change in patch.get("consent") or []:
        target = next((item for item in c.consent if item["type"] == change["type"]), None)
        if target is None:
            raise ValueError(f"customer {c.meter_id} has no consent {change['type']}")
        for key in ("withdrawnOn", "expiresOn"):
            if key in change:
                target[key] = None if change[key] is None else resolve_time(change[key], activated_at).date().isoformat()
    unpaid = int(patch.get("unpaidPeriods", 0))
    if unpaid:
        if c.payment_type != "POSTPAID":
            raise ValueError(f"unpaidPeriods needs a postpaid customer: {c.meter_id}")
        overdue = [b for b in c.billing_history if b["dueDate"] < as_of.isoformat()][:unpaid]
        for bill in overdue:
            bill["paidAmount"] = 0.0
            bill["daysPastDue"] = (as_of - date.fromisoformat(bill["dueDate"])).days
        c.arrears_amount = round(math.fsum(b["billedAmount"] - b["paidAmount"] for b in c.billing_history
                                     if b["dueDate"] < as_of.isoformat()), 2)
    return c
