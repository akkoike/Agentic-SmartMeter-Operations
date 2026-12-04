"""Read-only tools of the agents (contract C4; design doc 7.5.3; 04 D-66 (f)③, D-67 (c)). All are GET: the agents have
no way to write or to reach OT (G-01, G-08).

Inputs are IDs and periods only. Outputs:
  - at most MAX_ROWS rows and MAX_BYTES bytes of JSON; anything longer is cut and the reply says so (truncated, note),
  - area tools return the Gold aggregate or the top N (N <= 20), never every meter of the area,
  - 15-minute values for at most 2 days (192 rows); a longer period comes as daily values,
  - fixed columns per tool, with no personal data (no name, address, phone, free-text remarks),
  - an ID or period outside the data gives empty rows; a malformed ID is a ToolError (HTTP 400).
"""

import json
import re
from collections.abc import Callable
from dataclasses import dataclass
from datetime import date, datetime, time, timedelta, timezone

from .contracts import ID_PATTERNS
from .ports import GoldReader, ToolReader
from .rules import Policy

MAX_ROWS = 200
MAX_BYTES = 32 * 1024
MAX_TOP = 20
MAX_DAYS = 31
FIFTEEN_MINUTE_DAYS = 2
OUTAGE_TYPES = ("POWER_OUTAGE", "POWER_RESTORE")
# Event types the HES sends (ama17_data.scenario.EVENT_TYPES); listed in the tool description so the agent can filter.
EVENT_TYPES = ("MAGNETIC_TAMPER", "COVER_OPEN", "POWER_OUTAGE", "POWER_RESTORE", "REVERSE_FLOW", "LOW_CREDIT", "RELAY_OPEN",
               "RELAY_CLOSE")

COLUMNS = {
    "energy_balance": ("assetId", "assetType", "date", "suppliedKWh", "meteredKWh", "lossKWh", "lossRate", "thresholdExceeded",
                       "baselineLossRate", "deteriorationPoints", "deteriorated", "meters"),
    "readings": ("meterId", "intervalStart", "importKWh", "exportKWh", "voltageV", "quality", "sourceQuality", "balance"),
    "daily": ("meterId", "date", "kWh", "missingRate", "maxDemandKW", "baselineRatio"),
    "events": ("eventId", "meterId", "occurredAt", "eventType", "severity"),
    "prepaid": ("customerId", "meterId", "vulnerableFlag", "timeZone", "preferredLanguage", "balance", "balanceAt",
                "dailyCost", "daysLeft", "lastNoticeAt"),
    "arrears": ("customerId", "meterId", "paymentType", "arrearsAmount", "maxDaysPastDue", "collectionEfficiency",
                "preferredLanguage", "lastNoticeAt"),
    "billing": ("billingPeriod", "billedKWh", "billedAmount", "dueDate", "paidAmount", "daysPastDue"),
    "theft": ("meterId", "transformerId", "date", "tamperEvents", "consumptionRatio", "peerRatio", "zoneLossRate", "score"),
}


class ToolError(ValueError):
    """Malformed input: HTTP 400."""


@dataclass(frozen=True)
class Tool:
    name: str
    summary: str
    params: dict[str, dict]  # name -> {"type", "required", "description", ("enum")}
    run: Callable[..., dict]


def _value(v):
    if isinstance(v, float):
        return round(v, 4)
    if isinstance(v, datetime):
        return v.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ") if v.tzinfo else v.strftime("%Y-%m-%dT%H:%M:%SZ")
    if isinstance(v, date):
        return v.isoformat()
    return v


def _project(rows: list[dict], kind: str) -> list[dict]:
    return [{c: _value(r.get(c)) for c in COLUMNS[kind] if c in r} for r in rows]


def _type_matches(event_type, wanted: set[str]) -> bool:
    # A part of a name matches too: an agent asking for TAMPER must not get "no tamper events" for MAGNETIC_TAMPER.
    name = str(event_type or "").upper()
    return any(w in name for w in wanted)


def reply(tool: str, params: dict, rows: list[dict], notes: list[str] | None = None, **extra) -> dict:
    """Cuts to MAX_ROWS and MAX_BYTES and says so."""
    notes = list(notes or [])
    total = len(rows)
    if total > MAX_ROWS:
        rows = rows[:MAX_ROWS]
        notes.append(f"cut to {MAX_ROWS} rows")
    body = {"tool": tool, "params": params, **extra, "rowCount": len(rows), "totalRows": total, "truncated": False,
            "notes": notes, "rows": rows}

    def size(b: dict) -> int:
        return len(json.dumps(b, ensure_ascii=False, separators=(",", ":")).encode("utf-8"))

    while size(body) > MAX_BYTES and body["rows"]:
        keep = max(0, int(len(body["rows"]) * (MAX_BYTES / size(body))) - 1)
        body["rows"] = body["rows"][:keep]
        body["rowCount"] = len(body["rows"])
        if f"cut to {MAX_BYTES} bytes" not in notes:
            notes.append(f"cut to {MAX_BYTES} bytes")
    body["truncated"] = body["rowCount"] < total or any(n.startswith("cut") or "limited" in n for n in notes)
    return body


def _id(kind: str, value: str | None, required: bool = True) -> str | None:
    if value is None or value == "":
        if required:
            raise ToolError(f"{kind} is required")
        return None
    if not re.fullmatch(ID_PATTERNS[kind], value):
        raise ToolError(f"{kind} has an unknown format")
    return value


def _when(value: str | None, name: str) -> datetime | None:
    if not value:
        return None
    try:
        parsed = datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError as error:
        raise ToolError(f"{name} must be an ISO 8601 date or time") from error
    return parsed.replace(tzinfo=timezone.utc) if parsed.tzinfo is None else parsed.astimezone(timezone.utc)


def _period(start: str | None, end: str | None, default_days: int, latest: date | None, notes: list[str]) -> tuple[datetime, datetime]:
    """[start, end) in UTC. Defaults to the last `default_days` up to the latest Gold date; at most MAX_DAYS."""
    anchor = datetime.combine((latest or datetime.now(timezone.utc).date()) + timedelta(days=1), time(), timezone.utc)
    to = _when(end, "to") or anchor
    frm = _when(start, "from") or to - timedelta(days=default_days)
    if frm >= to:
        raise ToolError("from must be before to")
    if to - frm > timedelta(days=MAX_DAYS):
        frm = to - timedelta(days=MAX_DAYS)
        notes.append(f"period limited to the last {MAX_DAYS} days")
    return frm, to


class Tools:
    def __init__(self, data: ToolReader, gold: GoldReader, policy: Policy):
        self.data, self.gold, self.policy = data, gold, policy
        p = {"assetId": {"type": "string", "required": True, "description": "Transformer (TR-nn) or feeder (FD-nn)"},
             "meterId": {"type": "string", "required": True, "description": "Meter ID (MTR-nnnn)"},
             "customerId": {"type": "string", "required": True, "description": "Pseudonymous customer ID (CUS-...)"},
             "from": {"type": "string", "required": False, "description": "Start, ISO 8601 UTC (default: 7 days before to)"},
             "to": {"type": "string", "required": False, "description": "End (exclusive), ISO 8601 UTC (default: after the latest Gold day)"}}
        self.registry = {t.name: t for t in [
            Tool("get_energy_balance", "Daily loss rate, baseline and deterioration of a transformer or feeder (Gold).",
                 {k: p[k] for k in ("assetId", "from", "to")}, self.get_energy_balance),
            Tool("get_meter_series", "15-minute values (up to 2 days) or daily values of one meter.",
                 {k: p[k] for k in ("meterId", "from", "to")} | {"granularity": {
                     "type": "string", "required": False, "enum": ["auto", "15min", "daily"],
                     "description": "auto: 15-minute values for up to 2 days, else daily"}}, self.get_meter_series),
            Tool("get_meter_events", "Events of one meter (tamper, outage, restore).",
                 {k: p[k] for k in ("meterId", "from", "to")} | {"types": {
                     "type": "string", "required": False,
                     "description": "Comma-separated event types, or omit for all: " + ", ".join(EVENT_TYPES)
                     + ". A part of a name matches every type that contains it (TAMPER matches MAGNETIC_TAMPER)."}},
                 self.get_meter_events),
            Tool("get_prepaid_status", "Balance, days left, protection flag, consent and notice dates of a prepaid customer.",
                 {"customerId": p["customerId"]}, self.get_prepaid_status),
            Tool("get_arrears", "Arrears, days past due, collection efficiency and the last 6 bills of a postpaid customer.",
                 {"customerId": p["customerId"]}, self.get_arrears),
            Tool("get_theft_features", "Daily theft features of one meter (tamper events, consumption and peer ratios, area loss).",
                 {k: p[k] for k in ("meterId", "from", "to")}, self.get_theft_features),
            Tool("get_area_candidates", "Top N meters of a transformer by the theft score (N <= 20), latest Gold day.",
                 {"assetId": p["assetId"], "top": {"type": "integer", "required": False, "description": "1 to 20 (default 10)"}},
                 self.get_area_candidates),
            Tool("get_outage_cluster", "Outage and restore events of the meters of a transformer since a time (aggregate).",
                 {"assetId": p["assetId"], "since": {"type": "string", "required": False,
                                                     "description": "ISO 8601 UTC (default: 6 hours before now)"}},
                 self.get_outage_cluster),
            Tool("get_policy", "Global-standard common rules (notice period, quiet hours, protected customers, consent).",
                 {"topic": {"type": "string", "required": False, "enum": ["all", "R-01", "R-02", "R-03", "R-04", "R-05"],
                            "description": "Rule to return (default all)"}}, self.get_policy),
        ]}

    def call(self, name: str, params: dict[str, str]) -> dict:
        tool = self.registry.get(name)
        if tool is None:
            raise ToolError(f"unknown tool {name}")
        unknown = sorted(set(params) - set(tool.params) - {"code"})
        if unknown:
            raise ToolError(f"unknown parameters {unknown}")
        return tool.run(**{k: v for k, v in params.items() if k in tool.params})

    # ---- tools ------------------------------------------------------------------------------------------------------
    def get_energy_balance(self, assetId=None, **period) -> dict:
        asset, notes = _id("assetId", assetId), []
        frm, to = _period(period.get("from"), period.get("to"), 7, self.data.latest_date(), notes)
        rows = self.data.energy_balance_range(asset, frm.date(), (to - timedelta(microseconds=1)).date())
        return reply("get_energy_balance", {"assetId": asset, "from": _value(frm), "to": _value(to)},
                     _project(sorted(rows, key=lambda r: r["date"]), "energy_balance"), notes)

    def get_meter_series(self, meterId=None, granularity="auto", **period) -> dict:
        meter, notes = _id("meterId", meterId), []
        if granularity not in ("auto", "15min", "daily"):
            raise ToolError("granularity must be auto, 15min or daily")
        frm, to = _period(period.get("from"), period.get("to"), 2, self.data.latest_date(), notes)
        short = to - frm <= timedelta(days=FIFTEEN_MINUTE_DAYS)
        if granularity == "15min" and not short:
            frm = to - timedelta(days=FIFTEEN_MINUTE_DAYS)
            notes.append("15-minute values limited to the last 2 days")
            short = True
        if granularity == "daily" or not short:
            rows = self.data.daily_meter(meter, frm.date(), (to - timedelta(microseconds=1)).date())
            body = _project(sorted(rows, key=lambda r: r["date"]), "daily")
            used = "daily"
        else:
            rows = self.data.readings(meter, frm, to)
            body = _project(sorted(rows, key=lambda r: r["intervalStart"]), "readings")
            used = "15min"
        return reply("get_meter_series", {"meterId": meter, "from": _value(frm), "to": _value(to)}, body, notes,
                     granularity=used)

    def get_meter_events(self, meterId=None, types=None, **period) -> dict:
        meter, notes = _id("meterId", meterId), []
        frm, to = _period(period.get("from"), period.get("to"), 7, self.data.latest_date(), notes)
        wanted = {t.strip().upper() for t in types.split(",") if t.strip()} if types else None
        rows = [r for r in self.data.events(meter, frm, to) if not wanted or _type_matches(r.get("eventType"), wanted)]
        return reply("get_meter_events", {"meterId": meter, "from": _value(frm), "to": _value(to),
                                          "types": sorted(wanted) if wanted else None},
                     _project(sorted(rows, key=lambda r: str(r["occurredAt"])), "events"), notes)

    def get_prepaid_status(self, customerId=None) -> dict:
        customer = _id("customerId", customerId)
        row = self.data.prepaid(customer)
        rows = []
        if row:
            out = _project([row], "prepaid")[0]
            out["consent"] = [{k: c.get(k) for k in ("type", "legalBasis", "grantedOn", "expiresOn", "withdrawnOn")}
                              for c in row.get("consent") or []]
            rows = [out]
        return reply("get_prepaid_status", {"customerId": customer}, rows)

    def get_arrears(self, customerId=None) -> dict:
        customer = _id("customerId", customerId)
        row = self.data.arrears_of(customer)
        rows = []
        if row:
            out = _project([row], "arrears")[0]
            bills = sorted(self.data.billing(customer), key=lambda b: str(b.get("billingPeriod")), reverse=True)[:6]
            out["billingHistory"] = _project(bills, "billing")
            rows = [out]
        return reply("get_arrears", {"customerId": customer}, rows)

    def get_theft_features(self, meterId=None, **period) -> dict:
        meter, notes = _id("meterId", meterId), []
        frm, to = _period(period.get("from"), period.get("to"), 7, self.data.latest_date(), notes)
        rows = self.data.theft_features_of(meter, frm.date(), (to - timedelta(microseconds=1)).date())
        return reply("get_theft_features", {"meterId": meter, "from": _value(frm), "to": _value(to)},
                     _project(sorted(rows, key=lambda r: r["date"]), "theft"), notes)

    def get_area_candidates(self, assetId=None, top=None) -> dict:
        """D-67 (c): within one transformer, by the Gold theft score (high first), then peerRatio (low first)."""
        asset, notes = _id("assetId", assetId), []
        try:
            n = 10 if top in (None, "") else int(top)
        except ValueError as error:
            raise ToolError("top must be an integer") from error
        if n > MAX_TOP:
            notes.append(f"top limited to {MAX_TOP}")
        n = min(max(n, 1), MAX_TOP)
        if not asset.startswith("TR-"):
            return reply("get_area_candidates", {"assetId": asset, "top": n}, [], ["candidates are listed per transformer"])
        latest = self.data.latest_date()
        rows = [r for r in self.gold.theft_features(latest) if r.get("transformerId") == asset] if latest else []
        ranked = area_order(rows)
        out = [dict(_project([r], "theft")[0], rank=i + 1) for i, r in enumerate(ranked[:n])]
        return reply("get_area_candidates", {"assetId": asset, "top": n}, out, notes, metersInArea=len(rows))

    def get_outage_cluster(self, assetId=None, since=None) -> dict:
        asset = _id("assetId", assetId)
        start = _when(since, "since") or datetime.now(timezone.utc) - timedelta(hours=6)
        meters = sorted(m.meter_id for m in self.data.catalog().meters.values() if asset in (m.transformer_id, m.feeder_id))
        events = self.data.outage_events(meters, start) if meters else []
        aggregate = outage_aggregate(asset, start, meters, events)
        notes = [f"metersOutSample limited to {MAX_TOP}"] if aggregate["metersOutNow"] > MAX_TOP else []
        return reply("get_outage_cluster", {"assetId": asset, "since": _value(start)}, [aggregate], notes)

    def get_policy(self, topic=None) -> dict:
        summary = self.policy.summary()
        topic = topic or "all"
        if topic != "all" and topic not in summary:
            raise ToolError("topic must be all or R-01 to R-05")
        rows = [summary] if topic == "all" else [{"version": summary["version"], "country": summary["country"], topic: summary[topic]}]
        return reply("get_policy", {"topic": topic}, rows)


def area_order(rows: list[dict]) -> list[dict]:
    """D-67 (c): the order of the meters of an area, by the Gold theft score (high first), then peerRatio (low first).
    get_area_candidates and the S7 pre-filtering (prefilter.theft_candidates) use the same order."""
    return sorted(rows, key=lambda r: (-(r.get("score") or 0), r.get("peerRatio") if r.get("peerRatio") is not None else 9,
                                       r.get("meterId") or ""))


def out_meters(events: list[dict]) -> list[str]:
    """Meters whose latest outage or restore event is an outage (still out)."""
    last: dict[str, dict] = {}
    for e in sorted(events, key=lambda e: str(e["occurredAt"])):
        if e.get("eventType") in OUTAGE_TYPES:
            last[e["meterId"]] = e
    return sorted(m for m, e in last.items() if e["eventType"] == "POWER_OUTAGE")


def outage_aggregate(asset: str, start: datetime, meters: list[str], events: list[dict]) -> dict:
    """The outage cluster of an area (get_outage_cluster; the A-04 facts use the same calculation)."""
    events = sorted(events, key=lambda e: str(e["occurredAt"]))
    out_now = out_meters(events)
    return {"assetId": asset, "since": _value(start), "metersInArea": len(meters),
            "outageEvents": sum(1 for e in events if e.get("eventType") == "POWER_OUTAGE"),
            "restoreEvents": sum(1 for e in events if e.get("eventType") == "POWER_RESTORE"),
            "metersOutNow": len(out_now), "metersOutSample": out_now[:MAX_TOP],
            "firstOutageAt": next((_value(e["occurredAt"]) for e in events if e["eventType"] == "POWER_OUTAGE"), None),
            "lastEventAt": _value(events[-1]["occurredAt"]) if events else None}


def openapi(base_url: str, tools: Tools) -> dict:
    """OpenAPI 3.0 definition for the Foundry OpenAPI tool (T-30). The function key goes in the x-functions-key header,
    stored in the Foundry project connection (04 D-47)."""
    paths = {}
    for t in tools.registry.values():
        parameters = [{"name": k, "in": "query", "required": v["required"], "description": v["description"],
                       "schema": {"type": v["type"], **({"enum": v["enum"]} if "enum" in v else {})}}
                      for k, v in t.params.items()]
        paths[f"/tools/{t.name}"] = {"get": {
            "operationId": t.name, "summary": t.summary, "parameters": parameters,
            "responses": {"200": {"description": "Rows (at most 200 and 32 KB; truncated says if cut)",
                                  "content": {"application/json": {"schema": {"type": "object"}}}},
                          "400": {"description": "Malformed ID or parameter"}}}}
    return {"openapi": "3.0.3", "info": {"title": "AMA-17 read-only tools", "version": "1.0.0"},
            "servers": [{"url": base_url.rstrip("/")}], "paths": paths,
            "components": {"securitySchemes": {"functionKey": {"type": "apiKey", "in": "header", "name": "x-functions-key"}}},
            "security": [{"functionKey": []}]}
