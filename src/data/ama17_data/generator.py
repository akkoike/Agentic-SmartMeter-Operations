"""Generation of meter readings (D-01), grid-asset readings (D-03) and postpaid billing.

Random access: every meter and asset draws its random numbers from a stream keyed by (seed, id, interval number), so
any 15-minute interval can be computed on its own. The live mock side (T-14) therefore produces exactly the values
that the 30-day backfill (nb_backfill) would produce for the same time. Only the prepaid balance is cumulative; it is
recomputed by replaying the consumption from the window start (state_at) or carried in a GeneratorState.

Scenario injection (spec 8) plugs in through the Adjustments protocol; with no adjustments the output is the normal
state (S1).
"""

import hashlib
import math
import random
from dataclasses import dataclass, field, replace
from datetime import date, datetime, timedelta, timezone
from typing import Iterator, Protocol

from .config import GeneratorConfig
from .topology import BILLING_FIELDS, Customer, Meter, Topology, build_topology, rng

EPOCH = datetime(1970, 1, 1, tzinfo=timezone.utc)


@dataclass
class IntervalBatch:
    interval_start: datetime
    readings: list[dict]  # D-01, the JSON shape APIM sends to Event Hubs (without dataType/requestId)
    feeder_readings: list[dict]  # D-03
    events: list[dict] = field(default_factory=list)  # D-02 (none in the normal state)


@dataclass
class GeneratorState:
    """Cumulative state carried from one interval to the next (prepaid balances only)."""
    next_interval: datetime
    balances: dict[str, float]
    top_up_disabled: set[str] = field(default_factory=set)

    def to_dict(self) -> dict:
        return {"nextInterval": _iso(self.next_interval), "balances": dict(self.balances),
                "topUpDisabled": sorted(self.top_up_disabled)}

    @classmethod
    def from_dict(cls, data: dict) -> "GeneratorState":
        ts = datetime.strptime(data["nextInterval"], "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)
        return cls(ts, {k: float(v) for k, v in data["balances"].items()}, set(data.get("topUpDisabled", [])))


class Adjustments(Protocol):
    """Scenario hooks. Factors default to 1, additions to 0, overrides to None."""

    def consumption_factor(self, meter_id: str, ts: datetime) -> float: ...  # true consumption (0 during an outage)
    def metered_factor(self, meter_id: str, ts: datetime) -> float: ...  # share the meter records (tampering)
    def commercial_loss_add_kwh(self, asset_id: str, ts: datetime) -> float: ...  # unmetered load at a transformer
    def balance_override(self, meter_id: str, ts: datetime) -> float | None: ...  # sets the prepaid balance; stops top-up
    def events(self, ts: datetime, step: timedelta) -> list[dict]: ...  # D-02 rows occurring in [ts, ts + step)


@dataclass
class Totals:
    """Ground truth accumulated during generation. Used for tests and for the demo's effect calculation."""
    metered_kwh: dict[str, float] = field(default_factory=dict)  # per meter, what the meter recorded
    hidden_kwh: dict[str, float] = field(default_factory=dict)  # per meter, consumption a tampered meter hid
    reported_kwh: dict[str, float] = field(default_factory=dict)  # per transformer, sum of sent importKWh
    supplied_kwh: dict[str, float] = field(default_factory=dict)  # per asset (transformer and feeder)
    unmetered_kwh: dict[str, float] = field(default_factory=dict)  # per transformer, illegal hook load
    technical_kwh: dict[str, float] = field(default_factory=dict)  # per transformer

    def add(self, bucket: dict[str, float], key: str, value: float) -> None:
        bucket[key] = bucket.get(key, 0.0) + value


def _diurnal_shape(config: GeneratorConfig) -> list[float]:
    """Weights per local interval of the day with peaks at 06-09 and 18-22 (spec 6.6), normalised to sum 1."""
    n = config.intervals_per_day
    hours = [(i + 0.5) * 24 / n for i in range(n)]
    raw = [0.45 + 0.9 * math.exp(-((h - 7.5) ** 2) / (2 * 1.1 ** 2)) + 1.3 * math.exp(-((h - 20.0) ** 2) / (2 * 1.4 ** 2))
           for h in hours]
    total = math.fsum(raw)  # fsum: exact on every Python (sum() changed its float algorithm in 3.12)
    return [w / total for w in raw]


def _season(config: GeneratorConfig, local: datetime) -> float:
    return 1 + config.season_amplitude * math.cos(2 * math.pi * (local.timetuple().tm_yday - 135) / 365.25)


def _iso(ts: datetime) -> str:
    return ts.strftime("%Y-%m-%dT%H:%M:%SZ")


def _stream_key(config: GeneratorConfig, *parts: str) -> int:
    return int.from_bytes(hashlib.sha256("/".join((str(config.seed), *parts)).encode()).digest()[:6], "big")


def _as_date(as_of: date | datetime | None, config: GeneratorConfig) -> date:
    """The day of a data time (UTC), as the snapshot's billing is judged by day; default the window end."""
    if as_of is None:
        return config.end.date()
    if isinstance(as_of, datetime):
        return (as_of.astimezone(timezone.utc) if as_of.tzinfo else as_of).date()
    return as_of


@dataclass(frozen=True)
class _Bill:
    """The values of one postpaid bill that do not depend on the as-of day (the payment may still lie ahead)."""
    kwh: float
    billed: float
    due: date
    paid: float
    paid_on: date | None


@dataclass(frozen=True)
class _MeterDraw:
    noise: float
    missing: bool
    voltage: float
    power_factor: float


class Dataset:
    def __init__(self, config: GeneratorConfig):
        self.config = config
        self.topology: Topology = build_topology(config)
        self.start = config.end - timedelta(days=config.days)
        self.step = timedelta(minutes=config.interval_minutes)
        self.totals = Totals()
        self._shape = _diurnal_shape(config)
        self._offset = timedelta(minutes=config.local_utc_offset_minutes)
        self._meter_key = {m.meter_id: _stream_key(config, "m", m.meter_id) for m in self.topology.meters}
        self._asset_key = {a.asset_id: _stream_key(config, "a", a.asset_id) for a in self.topology.transformers}
        self._feeder_key = {f: _stream_key(config, "f", f) for f in self.topology.feeders}
        self._by_transformer = {tr.asset_id: self.topology.meters_of(tr.asset_id) for tr in self.topology.transformers}
        self._prepaid = [c.meter_id for c in self.topology.customers if c.payment_type == "PREPAID"]
        self._meters = {m.meter_id: m for m in self.topology.meters}
        self._missing_cache: tuple[int, set[str]] = (-1, set())  # meters missing in the last computed interval
        self._legacy_months = tuple(self.billing_periods())  # the default window, oldest first: the bills of 0.2.0
        self._legacy_bills: dict[str, dict[tuple[date, date], _Bill]] = {}

    # ---------- time and random streams ----------
    def interval_number(self, ts: datetime) -> int:
        offset = ts - EPOCH
        if offset % self.step:
            raise ValueError(f"{ts} is not aligned to {self.config.interval_minutes} minutes")
        return offset // self.step

    def interval_starts(self, start: datetime | None = None, stop: datetime | None = None) -> Iterator[datetime]:
        ts, stop = start or self.start, stop or self.config.end
        while ts < stop:
            yield ts
            ts += self.step

    def _draw(self, meter_id: str, k: int) -> _MeterDraw:
        r = random.Random((self._meter_key[meter_id] << 22) ^ k)
        c = self.config
        noise = max(0.05, r.gauss(1.0, c.noise_sd))
        missing = r.random() < c.missing_probability
        voltage = min(250.0, max(210.0, r.gauss(230.0, 4.0)))
        return _MeterDraw(noise, missing, voltage, r.uniform(0.92, 0.98))

    def _day_slot(self, ts: datetime) -> tuple[float, int]:
        local = ts + self._offset
        slot = (local.hour * 60 + local.minute) // self.config.interval_minutes
        factor = (self.config.weekend_factor if local.weekday() >= 5 else 1.0) * _season(self.config, local)
        return factor, slot

    def _true_kwh(self, meter: Meter, ts: datetime, k: int, draw: _MeterDraw, adj: Adjustments | None) -> float:
        factor, slot = self._day_slot(ts)
        value = meter.daily_kwh * self._shape[slot] * factor * draw.noise
        return value * (adj.consumption_factor(meter.meter_id, ts) if adj else 1.0)

    # ---------- cumulative state ----------
    def initial_state(self) -> GeneratorState:
        c = self.config
        return GeneratorState(self.start, {m: rng(c, "balance", m).uniform(c.balance_min, c.balance_max) for m in self._prepaid})

    def state_at(self, ts: datetime) -> GeneratorState:
        """Prepaid balances at the start of interval `ts` in the normal state, replayed from the window start."""
        state = self.initial_state()
        if ts < self.start:
            raise ValueError("state_at needs a time at or after the window start")
        for t in self.interval_starts(self.start, ts):
            k = self.interval_number(t)
            for m in self._prepaid:
                meter = self._meters[m]
                draw = self._draw(m, k)
                self._charge(state, m, self._true_kwh(meter, t, k, draw, None) * meter.metered_fraction)
        state.next_interval = ts
        return state

    def _charge(self, state: GeneratorState, meter_id: str, metered: float) -> None:
        c = self.config
        state.balances[meter_id] -= metered * c.tariff_inr_per_kwh
        if state.balances[meter_id] < c.top_up_below and meter_id not in state.top_up_disabled:
            state.balances[meter_id] += c.top_up_amount

    # ---------- one interval ----------
    def batch_at(self, ts: datetime, state: GeneratorState, adj: Adjustments | None = None) -> IntervalBatch:
        """Computes interval `ts` and advances `state` to the next interval. `state.next_interval` must equal `ts`."""
        if state.next_interval != ts:
            raise ValueError(f"state is at {_iso(state.next_interval)}, not {_iso(ts)}")
        c, t, k = self.config, self.totals, self.interval_number(ts)
        readings, assets = [], []
        missing_now: set[str] = set()
        feeder_supply: dict[str, float] = {}
        for tr in self.topology.transformers:
            metered_sum = hidden_sum = reported_sum = 0.0
            for meter in self._by_transformer[tr.asset_id]:
                m = meter.meter_id
                draw = self._draw(m, k)
                true_kwh = self._true_kwh(meter, ts, k, draw, adj)
                metered = true_kwh * meter.metered_fraction * (adj.metered_factor(m, ts) if adj else 1.0)
                metered_sum += metered
                hidden_sum += true_kwh - metered
                if m in state.balances:
                    override = adj.balance_override(m, ts) if adj else None
                    if override is not None:
                        state.balances[m] = override
                        state.top_up_disabled.add(m)
                    self._charge(state, m, metered)
                row, sent = self._reading(m, ts, k, metered, draw, state)
                if draw.missing:
                    missing_now.add(m)
                reported_sum += sent
                readings.append(row)
                t.add(t.metered_kwh, m, metered)
                t.add(t.hidden_kwh, m, true_kwh - metered)
            ar = random.Random((self._asset_key[tr.asset_id] << 22) ^ k)
            technical = tr.technical_loss + ar.uniform(-c.technical_loss_jitter, c.technical_loss_jitter)
            unmetered = 0.0
            if tr.hotspot:
                target = min(0.6, max(0.0, tr.hotspot_loss + ar.gauss(0.0, 0.01)))
                unmetered = max(0.0, metered_sum / ((1 - target) * (1 + technical)) - metered_sum - hidden_sum)
            if adj:
                unmetered += adj.commercial_loss_add_kwh(tr.asset_id, ts)
            consumed = metered_sum + hidden_sum + unmetered
            supplied = consumed * (1 + technical)
            assets.append({"assetId": tr.asset_id, "assetType": "TRANSFORMER", "intervalStart": _iso(ts),
                           "suppliedKWh": round(supplied, 4)})
            feeder_supply[tr.feeder_id] = feeder_supply.get(tr.feeder_id, 0.0) + supplied
            t.add(t.reported_kwh, tr.asset_id, reported_sum)
            t.add(t.supplied_kwh, tr.asset_id, supplied)
            t.add(t.unmetered_kwh, tr.asset_id, unmetered)
            t.add(t.technical_kwh, tr.asset_id, consumed * technical)
        for feeder in self.topology.feeders:
            line = random.Random((self._feeder_key[feeder] << 22) ^ k).uniform(c.feeder_line_loss_min, c.feeder_line_loss_max)
            supplied = feeder_supply[feeder] * (1 + line)
            assets.append({"assetId": feeder, "assetType": "FEEDER", "intervalStart": _iso(ts),
                           "suppliedKWh": round(supplied, 4)})
            t.add(t.supplied_kwh, feeder, supplied)
        state.next_interval = ts + self.step
        self._missing_cache = (k, missing_now)
        events = adj.events(ts, self.step) if adj else []
        return IntervalBatch(ts, readings, assets, events)

    def _reading(self, meter_id: str, ts: datetime, k: int, metered: float, draw: _MeterDraw,
                 state: GeneratorState) -> tuple[dict, float]:
        c = self.config
        row = {"meterId": meter_id, "intervalStart": _iso(ts), "intervalMinutes": c.interval_minutes}
        if draw.missing:
            row.update({"importKWh": 0, "quality": "MISSING"})
            sent = 0.0
        elif self._was_missing(meter_id, k - 1):
            row.update({"importKWh": round(metered, 4), "quality": "ESTIMATED"})
            sent = row["importKWh"]
        else:
            current = metered * (60 / c.interval_minutes) * 1000 / (draw.voltage * draw.power_factor)
            row.update({"importKWh": round(metered, 4), "quality": "VALID", "exportKWh": 0.0,
                        "voltageV": round(draw.voltage, 2), "currentA": round(current, 2),
                        "powerFactor": round(draw.power_factor, 3)})
            sent = row["importKWh"]
        if meter_id in state.balances and not draw.missing:
            row["balance"] = round(state.balances[meter_id], 2)
        return row, sent

    def _was_missing(self, meter_id: str, k: int) -> bool:
        if self._missing_cache[0] == k:
            return meter_id in self._missing_cache[1]
        return self._draw(meter_id, k).missing

    def iter_intervals(self, start: datetime | None = None, stop: datetime | None = None,
                       adj: Adjustments | None = None) -> Iterator[IntervalBatch]:
        """Yields intervals in [start, stop) (default: the 30-day window). Resets the totals on each call."""
        self.totals = Totals()
        start = start or self.start
        state = self.initial_state() if start == self.start else self.state_at(start)
        for ts in self.interval_starts(start, stop):
            yield self.batch_at(ts, state, adj)
    # ---------- postpaid billing ----------
    # The bills follow a data time (as_of, T-97): the mock side sends, with every customer snapshot, the last
    # `billing_periods` calendar months before the month of its data time, paid as of that day. The default as_of is the
    # window end, which gives the data of version 0.2.0 unchanged (backfill, summary, version pin).
    # The values of one bill (kWh, amount, due date, the payment and its day) depend on the customer and the month only,
    # never on as_of; as_of decides whether the payment has happened yet. The months of the default window keep the
    # random stream of 0.2.0 (one stream per customer, drawn in period order); every other month has its own stream
    # rng(config, "billing", meterId, "YYYY-MM").

    def billing_periods(self, as_of: date | datetime | None = None) -> list[tuple[date, date]]:
        """The `billing_periods` calendar months before the month of `as_of` (default: the window end), oldest first."""
        periods = []
        month_start = _as_date(as_of, self.config).replace(day=1)
        for _ in range(self.config.billing_periods):
            prev_end = month_start - timedelta(days=1)
            month_start = prev_end.replace(day=1)
            periods.append((month_start, prev_end))
        periods.reverse()
        return periods

    def billing(self, as_of: date | datetime | None = None) -> list[dict]:
        """Monthly postpaid bills for the last `billing_periods` calendar months before the month of `as_of` (default:
        the window end; assumption, 02-spec D-61), paid as of that day. Consumption per month is modelled from the
        meter's profile (the 30-day readings do not cover six months). Sets each customer's arrearsAmount (overdue unpaid
        total as of `as_of`) and billingHistory."""
        rows, accounts = self._billing(_as_date(as_of, self.config), self.billing_periods(as_of))
        for cu in self.topology.customers:
            if cu.customer_id in accounts:
                cu.arrears_amount, cu.billing_history = accounts[cu.customer_id]
        return rows

    def customers_at(self, as_of: date | datetime) -> list[Customer]:
        """Copies of the customers with the bills, arrearsAmount and billingHistory as of `as_of` (T-97: the mock side
        sends these with each snapshot). The topology's customers are not changed."""
        _, accounts = self._billing(_as_date(as_of, self.config), self.billing_periods(as_of))
        return [replace(cu, arrears_amount=accounts[cu.customer_id][0], billing_history=accounts[cu.customer_id][1])
                if cu.customer_id in accounts else cu for cu in self.topology.customers]

    def bills_of(self, periods: list[str], as_of: date | datetime | None = None) -> list[dict]:
        """Bills of any calendar months ("YYYY-MM"), paid as of `as_of`. For checks that cover months which have left
        the window of the latest snapshot (Silver keeps them)."""
        months = []
        for text in sorted(set(periods)):
            start = datetime.strptime(text, "%Y-%m").date()
            stop = (start.replace(day=28) + timedelta(days=4)).replace(day=1) - timedelta(days=1)
            months.append((start, stop))
        return self._billing(_as_date(as_of, self.config), months)[0]

    def collection(self, as_of: date | datetime | None = None, due_before: date | None = None,
                   periods: list[str] | None = None) -> dict:
        """Collection efficiency (paid / billed) over the bills whose due date is before `due_before` (default: the day
        of `as_of`), paid as of `as_of`; the same rule as gold_collection_efficiency with the snapshot time. `periods`
        (default: the window of `as_of`) picks the months, as the periods present in Silver."""
        day = _as_date(as_of, self.config)
        due_before = due_before or day
        window_periods = self.billing_periods(as_of)
        window = [start.strftime("%Y-%m") for start, _ in window_periods]
        window_due = [start.strftime("%Y-%m") for start, stop in window_periods
                      if stop + timedelta(days=self.config.billing_due_days) < due_before]
        bills = self.bills_of(periods if periods is not None else window, as_of)
        by_period: dict[str, list[float]] = {}
        for b in bills:
            if b["dueDate"] < due_before.isoformat():
                by_period.setdefault(b["billingPeriod"], []).append(b)
        out = {}
        for period, rows in sorted(by_period.items()):
            paid, billed = math.fsum(b["paidAmount"] for b in rows), math.fsum(b["billedAmount"] for b in rows)
            out[period] = {"paidAmount": paid, "billedAmount": billed, "bills": len(rows),
                           "collectionEfficiency": paid / billed if billed else None}
        paid = math.fsum(v["paidAmount"] for v in out.values())
        billed = math.fsum(v["billedAmount"] for v in out.values())
        return {"asOf": day.isoformat(), "dueBefore": due_before.isoformat(), "window": window, "windowDue": window_due,
                "windowBills": len(window) * sum(1 for c in self.topology.customers if c.payment_type == "POSTPAID"),
                "collectionEfficiency": paid / billed if billed else None, "periods": out}

    def _billing(self, as_of: date, periods: list[tuple[date, date]]) -> tuple[list[dict], dict[str, tuple[float, list[dict]]]]:
        """Rows of `periods` for every postpaid customer, and per customer (arrearsAmount, billingHistory newest first)."""
        rows, accounts = [], {}
        for cu in self.topology.customers:
            if cu.payment_type != "POSTPAID":
                continue
            unpaid_total = 0.0
            mine = []
            for start, stop in periods:
                bill = self._bill(cu, start, stop)
                paid, paid_on = bill.paid, bill.paid_on
                if paid_on and paid_on >= as_of:  # not yet paid as of as_of
                    paid, paid_on = 0.0, None
                unpaid = round(bill.billed - paid, 2)
                if bill.due < as_of:  # arrears = overdue unpaid amounts only
                    unpaid_total += unpaid
                mine.append({
                    "customerId": cu.customer_id, "billingPeriod": start.strftime("%Y-%m"),
                    "billedKWh": round(bill.kwh, 2), "billedAmount": bill.billed, "dueDate": bill.due.isoformat(),
                    "paidAmount": paid, "daysPastDue": max(0, (as_of - bill.due).days) if unpaid > 0 else 0,
                    # mock-side only (not part of the I-04 billingHistory)
                    "periodStart": start.isoformat(), "periodEnd": stop.isoformat(),
                    "paidOn": paid_on.isoformat() if paid_on else None,
                })
            rows += mine
            accounts[cu.customer_id] = (round(unpaid_total, 2), [{k: row[k] for k in BILLING_FIELDS} for row in reversed(mine)])
        return rows, accounts

    def _bill(self, cu: Customer, start: date, stop: date) -> "_Bill":
        """The as_of-independent values of one bill (see the comment above billing_periods)."""
        if (start, stop) in self._legacy_months:
            if cu.meter_id not in self._legacy_bills:
                r = rng(self.config, "billing", cu.meter_id)  # the stream of 0.2.0, drawn in period order
                self._legacy_bills[cu.meter_id] = {m: self._draw_bill(r, cu, *m) for m in self._legacy_months}
            return self._legacy_bills[cu.meter_id][(start, stop)]
        return self._draw_bill(rng(self.config, "billing", cu.meter_id, start.strftime("%Y-%m")), cu, start, stop)

    def _draw_bill(self, r: random.Random, cu: Customer, start: date, stop: date) -> "_Bill":
        c, meter = self.config, self._meters[cu.meter_id]
        days = (stop - start).days + 1
        kwh = meter.daily_kwh * days * meter.metered_fraction * max(0.5, r.gauss(1.0, 0.05))
        billed = round(kwh * c.tariff_inr_per_kwh, 2)
        due = stop + timedelta(days=c.billing_due_days)
        if cu.payer_profile == "partial":
            paid = round(billed * min(1.0, max(0.0, r.gauss(cu.paid_ratio, 0.05))), 2)
            paid_on = (due + timedelta(days=r.randint(0, 20))) if paid else None
        else:
            paid = billed
            paid_on = due - timedelta(days=r.randint(0, 10))
        return _Bill(kwh, billed, due, paid, paid_on)

    def summary(self) -> dict:
        """Loss and collection figures computed from the ground truth, for checking the generated data."""
        t, topo = self.totals, self.topology
        transformers = [tr.asset_id for tr in topo.transformers]
        supplied = math.fsum(t.supplied_kwh[a] for a in transformers)
        reported = math.fsum(t.reported_kwh[a] for a in transformers)
        hidden = math.fsum(t.hidden_kwh.values())
        return {
            "meters": len(topo.meters), "transformers": len(transformers), "feeders": len(topo.feeders),
            "tamperedMeters": sum(1 for m in topo.meters if m.tampered),
            "hotspotTransformers": sum(1 for tr in topo.transformers if tr.hotspot),
            "lossRate": 1 - reported / supplied,
            "lossRateIfTamperedMetersFixed": 1 - (reported + hidden) / supplied,
            "transformerLossRate": {a: 1 - t.reported_kwh[a] / t.supplied_kwh[a] for a in transformers},
        }


def generate(config: GeneratorConfig | None = None) -> Dataset:
    return Dataset(config or GeneratorConfig())
