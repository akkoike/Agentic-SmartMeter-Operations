"""Global-standard common rules (spec 5.5.1 R-01 to R-05; 02 FR-11, D-09, D-10, D-16) in code, read from
config/rules.json. Countries can override any value; the demo uses the defaults only.

Clocks: quiet hours and the days before weekends and holidays use the customer's local time (`timeZone`) of the data
time (D-09); periods (the 7 days after a disconnect notice) are counted in data time (D-10).
"""

import json
from dataclasses import dataclass, field
from datetime import date, datetime, time, timedelta
from pathlib import Path
from zoneinfo import ZoneInfo

from .config import CONFIG_DIR

LOW_CREDIT_NOTICE, DISCONNECT_NOTICE, DISCONNECT, RECONNECT = "LOW_CREDIT_NOTICE", "DISCONNECT_NOTICE", "DISCONNECT", "RECONNECT"
PREPAID_TYPES = (LOW_CREDIT_NOTICE, DISCONNECT_NOTICE, DISCONNECT, RECONNECT)
DISCONNECTING = (DISCONNECT_NOTICE, DISCONNECT)
WEEKDAYS = ("MONDAY", "TUESDAY", "WEDNESDAY", "THURSDAY", "FRIDAY", "SATURDAY", "SUNDAY")


@dataclass(frozen=True)
class Policy:
    version: str
    country: str | None
    notice_days: float
    quiet_start: time
    quiet_end: time
    weekend: frozenset[str]
    holidays: frozenset[date]
    low_credit_days: float
    disconnect_balance: float
    protected_allows: frozenset[str]
    required_consents: tuple[str, ...]

    def summary(self) -> dict:
        """The rules as given to the agents (get_policy) and shown with each A-03 proposal."""
        return {"version": self.version, "country": self.country or "GLOBAL", "R-01": {"noticeDays": self.notice_days},
                "R-02": {"quietHours": f"{self.quiet_start:%H:%M}-{self.quiet_end:%H:%M}",
                         "weekend": sorted(self.weekend), "alsoBlocked": "the day before a weekend day or holiday",
                         "holidays": sorted(d.isoformat() for d in self.holidays)},
                "R-03": {"protectedAllows": sorted(self.protected_allows)},
                "R-04": {"requiredConsents": list(self.required_consents)},
                "R-05": {"lowCreditDays": self.low_credit_days}}


def _merge(base: dict, override: dict) -> dict:
    out = dict(base)
    for key, value in override.items():
        out[key] = _merge(out[key], value) if isinstance(value, dict) and isinstance(out.get(key), dict) else value
    return out


def load_policy(country: str | None = None, path: Path | None = None) -> Policy:
    raw = json.loads((path or CONFIG_DIR / "rules.json").read_text(encoding="utf-8"))
    values = _merge(raw["default"], raw.get("countries", {}).get(country or "", {}))
    weekend = frozenset(d.upper() for d in values["weekend"])
    if not weekend <= set(WEEKDAYS):
        raise ValueError(f"unknown weekday in weekend: {sorted(weekend - set(WEEKDAYS))}")
    return Policy(version=raw["version"], country=country, notice_days=float(values["noticeDays"]),
                  quiet_start=time.fromisoformat(values["quietHours"]["start"]),
                  quiet_end=time.fromisoformat(values["quietHours"]["end"]), weekend=weekend,
                  holidays=frozenset(date.fromisoformat(d) for d in values["holidays"]),
                  low_credit_days=float(values["lowCreditDays"]), disconnect_balance=float(values["disconnectBalance"]),
                  protected_allows=frozenset(values["protectedAllows"]), required_consents=tuple(values["requiredConsents"]))


def _day(value) -> date | None:
    """A date from "2026-11-05", "2026-11-05T00:00:00.0000000Z" (Silver timestamps as JSON) or a date/datetime."""
    if value in (None, ""):
        return None
    if isinstance(value, datetime):
        return value.date()
    if isinstance(value, date):
        return value
    return date.fromisoformat(str(value)[:10])


def consent_problem(consent: list[dict] | None, on: date, required: tuple[str, ...]) -> str | None:
    """None if every required consent is granted, not expired and not withdrawn on the data date (R-04, D-16)."""
    for kind in required:
        items = [c for c in consent or [] if c.get("type") == kind]
        if not items:
            return f"R-04: no {kind} consent"
        valid = [c for c in items
                 if _day(c.get("grantedOn")) and _day(c["grantedOn"]) <= on
                 and not (_day(c.get("expiresOn")) and _day(c["expiresOn"]) < on)
                 and not (_day(c.get("withdrawnOn")) and _day(c["withdrawnOn"]) <= on)]
        if not valid:
            withdrawn = any(c.get("withdrawnOn") for c in items)
            return f"R-04: {kind} consent {'withdrawn' if withdrawn else 'expired or not yet granted'}"
    return None


def blocked_time(data_time: datetime, time_zone: str | None, policy: Policy) -> str | None:
    """None if a disconnect notice or a disconnect may be proposed at this data time in the customer's local time (R-02):
    not at night, not on a weekend day or holiday, and not on the day before one. An unknown time zone blocks."""
    if not time_zone:
        return "R-02: customer time zone unknown"
    local = data_time.astimezone(ZoneInfo(time_zone))
    now = local.time()
    start, end = policy.quiet_start, policy.quiet_end
    quiet = (now >= start or now < end) if start > end else (start <= now < end)
    if quiet:
        return f"R-02: night in local time ({local:%H:%M} {time_zone})"
    for day, label in ((local.date(), "on"), (local.date() + timedelta(days=1), "day before")):
        if WEEKDAYS[day.weekday()] in policy.weekend:
            return f"R-02: {label} {WEEKDAYS[day.weekday()].lower()} in local time ({local:%Y-%m-%d} {time_zone})"
        if day in policy.holidays:
            return f"R-02: {label} a holiday ({day.isoformat()})"
    return None


@dataclass
class PrepaidState:
    """What the runner knows of one prepaid customer: gold_prepaid_status plus the proposal history (ledger)."""
    customer_id: str
    meter_id: str
    vulnerable: bool | None  # None = unknown, treated as protected (fail closed)
    consent: list[dict]
    time_zone: str | None  # None = unknown: no disconnect notice or disconnect
    balance: float | None
    days_left: float | None
    notice_at: datetime | None = None  # data time of the latest disconnect notice that reached the customer side
    disconnected: bool = False
    open_types: frozenset[str] = frozenset()  # proposal types already waiting for review or execution


@dataclass
class PrepaidDecision:
    allowed: set[str] = field(default_factory=set)
    excluded: dict[str, str] = field(default_factory=dict)  # proposal type -> rule that excluded it

    def rules_applied(self) -> list[str]:
        return [f"{t}: {why}" for t, why in sorted(self.excluded.items())]


def prepaid_decision(state: PrepaidState, data_time: datetime, policy: Policy) -> PrepaidDecision:
    """Which A-03 proposal types the rules allow for this customer now. Used before the run (G-04, only allowed types
    are offered) and after it (a proposal of another type is not registered)."""
    decision = PrepaidDecision()
    problem = consent_problem(state.consent, data_time.date(), policy.required_consents)
    if problem:
        decision.excluded = {t: problem for t in PREPAID_TYPES}
        return decision
    wanted: set[str] = set()
    funded = state.balance is not None and state.balance > policy.disconnect_balance
    if state.disconnected and funded:
        wanted.add(RECONNECT)
    if (not state.disconnected and state.days_left is not None and state.days_left <= policy.low_credit_days
            and (funded or state.vulnerable is not False)):
        # Once the credit is used up, the disconnect notice takes over; protected customers keep getting notices (R-03).
        wanted.add(LOW_CREDIT_NOTICE)
    if not state.disconnected and not funded and state.balance is not None:
        if state.notice_at is None:
            wanted.add(DISCONNECT_NOTICE)
            decision.excluded[DISCONNECT] = "R-01: no disconnect notice yet"
        elif data_time - state.notice_at >= timedelta(days=policy.notice_days):
            wanted.add(DISCONNECT)
        else:
            decision.excluded[DISCONNECT] = (f"R-01: {policy.notice_days:g} days after the notice not passed "
                                             f"(notice {state.notice_at:%Y-%m-%dT%H:%MZ}, data time)")
    for proposal_type in sorted(wanted):
        if state.vulnerable is not False and proposal_type not in policy.protected_allows:
            decision.excluded[proposal_type] = ("R-03: protected customer" if state.vulnerable
                                                else "R-03: protection status unknown")
        elif proposal_type in DISCONNECTING and (why := blocked_time(data_time, state.time_zone, policy)):
            decision.excluded[proposal_type] = why
        elif proposal_type in state.open_types:
            decision.excluded[proposal_type] = "open proposal of the same type"
        else:
            decision.allowed.add(proposal_type)
    return decision
