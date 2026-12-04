"""Data side of the demo reset (nb_reset, T-33; requirement ②). Pure Python on the ama17_data wheel, so the notebook
and the unit tests run the same code.

After a demo the Eventhouse, Bronze, Silver and Gold hold the scenario's live data (outage and tamper events, the 35 %
metering, the low balance) and, after the accelerated clock, intervals ahead of real time. The mock is put back to the
normal state at `until` first (ama17_mock.reset, requirement ③). nb_reset then:

  1. finds where the received data stops being the normal data: every interval of [scan_start, until) is compared with
     the generator in the normal state (readings count, kWh and balance sums, grid kWh, no events); intervals at or after
     `until` are always removed. `affected_from` is the first interval that differs (or `until`).
  2. deletes everything from that interval on: Eventhouse tables (soft delete; RawIngest only with its OneLake
     availability turned off, which the service requires, then on again so Bronze is exported again), Silver (Delta
     DELETE) and the dated Gold tables (pl_daily recomputes Gold).
  3. writes the normal data of [affected_from, until) as contract C2 messages and ingests them into RawIngest, like
     nb_backfill_gap (requestId backfill-gap-reset-<time>), so the live data that follows from the mock continues them.
"""

import base64
import json
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from pathlib import Path

from ama17_data import GeneratorConfig, contract, generate

KWH_TOLERANCE = 1e-3  # sums of values rounded to 4 decimals: only float summation differs
BALANCE_TOLERANCE = 1e-2  # balances are rounded to 2 decimals
EVENTHOUSE_TABLES = (("Readings", "intervalStart"), ("FeederReadings", "intervalStart"), ("MeterEvents", "occurredAt"))
SILVER_TABLES = (("silver_readings", "intervalStart"), ("silver_feeder", "intervalStart"), ("silver_events", "occurredAt"))
GOLD_TABLES = ("gold_energy_balance", "gold_daily_meter", "gold_theft_features")


@dataclass(frozen=True)
class Totals:
    readings: int
    kwh: float
    balance: float
    feeders: int
    feeder_kwh: float
    events: int = 0


def kql_time(ts: datetime) -> str:
    return f"datetime({ts.astimezone(timezone.utc):%Y-%m-%dT%H:%M:%SZ})"


def iso(ts: datetime) -> str:
    return ts.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def parse(text: str) -> datetime:
    return datetime.fromisoformat(str(text).replace("Z", "+00:00")).astimezone(timezone.utc)


def floor15(ts: datetime) -> datetime:
    seconds = int(ts.timestamp())
    return datetime.fromtimestamp(seconds - seconds % 900, timezone.utc)


def run_id(now: datetime) -> str:
    """requestId backfill-gap-reset-<time>: counted with the other live intervals rebuilt in Fabric (nb_backfill_gap)."""
    return "gap-reset-" + now.astimezone(timezone.utc).strftime("%Y%m%d%H%M")


def scan_start(config: GeneratorConfig, until: datetime, scan_days: float, scan_from: str = "") -> datetime:
    """Start of the comparison: scan_from if given, else scan_days before `until`, never before the switch time."""
    start = parse(scan_from) if scan_from else until - timedelta(days=scan_days)
    return max(floor15(start), config.end)


def normal_batches(config: GeneratorConfig, start: datetime, stop: datetime):
    """(dataset, batch) of every interval of [start, stop) in the normal state, as the mock generates them live."""
    dataset = generate(config)
    state = dataset.state_at(start)
    ts = start
    while ts < stop:
        yield dataset, dataset.batch_at(ts, state)
        ts += dataset.step


def totals_of(batch) -> Totals:
    return Totals(len(batch.readings), sum(r["importKWh"] for r in batch.readings),
                  sum(r["balance"] for r in batch.readings if "balance" in r), len(batch.feeder_readings),
                  sum(r["suppliedKWh"] for r in batch.feeder_readings), len(batch.events))


def expected_totals(config: GeneratorConfig, start: datetime, stop: datetime) -> dict[datetime, Totals]:
    return {batch.interval_start: totals_of(batch) for _, batch in normal_batches(config, start, stop)}


OBSERVED_QUERY = """
let since = {since};
let r = Readings | where intervalStart >= since
  | summarize arg_max(ingestion_time(), importKWh, balance) by meterId, intervalStart
  | summarize readings = count(), kwh = sum(importKWh), balance = sum(balance) by intervalStart;
let f = FeederReadings | where intervalStart >= since
  | summarize arg_max(ingestion_time(), suppliedKWh) by assetId, intervalStart
  | summarize feeders = count(), feederKwh = sum(suppliedKWh) by intervalStart;
let e = MeterEvents | where occurredAt >= since | summarize events = count() by intervalStart = bin(occurredAt, 15m);
r | join kind=fullouter f on intervalStart | join kind=fullouter e on intervalStart
| project intervalStart = coalesce(intervalStart, intervalStart1, intervalStart2), readings = coalesce(readings, 0),
  kwh = coalesce(kwh, 0.0), balance = coalesce(balance, 0.0), feeders = coalesce(feeders, 0),
  feederKwh = coalesce(feederKwh, 0.0), events = coalesce(events, 0)
"""


def observed_query(since: datetime) -> str:
    return OBSERVED_QUERY.format(since=kql_time(since))


def observed_totals(rows: list[dict]) -> dict[datetime, Totals]:
    return {parse(r["intervalStart"]): Totals(int(r["readings"]), float(r["kwh"]), float(r["balance"]), int(r["feeders"]),
                                              float(r["feederKwh"]), int(r["events"])) for r in rows}


def differs(seen: Totals | None, normal: Totals) -> str:
    """Why an interval is not the normal data ('' when it is)."""
    if seen is None:
        return "missing"
    if seen.events:
        return f"{seen.events} events"
    if seen.readings != normal.readings or seen.feeders != normal.feeders:
        return f"{seen.readings} readings, {seen.feeders} grid readings"
    if abs(seen.kwh - normal.kwh) > KWH_TOLERANCE or abs(seen.feeder_kwh - normal.feeder_kwh) > KWH_TOLERANCE:
        return f"kWh {seen.kwh:.4f} (normal {normal.kwh:.4f}), grid {seen.feeder_kwh:.4f} (normal {normal.feeder_kwh:.4f})"
    if abs(seen.balance - normal.balance) > BALANCE_TOLERANCE:
        return f"balance sum {seen.balance:.2f} (normal {normal.balance:.2f})"
    return ""


def affected_from(observed: dict[datetime, Totals], expected: dict[datetime, Totals], until: datetime) -> tuple[datetime, str]:
    """(first interval to rebuild, why). Every interval at or after `until` is removed whatever it holds, so the
    answer is at most `until` (nothing to rebuild when it equals `until`)."""
    for ts in sorted(expected):
        if ts >= until:
            break
        why = differs(observed.get(ts), expected[ts])
        if why:
            return ts, why
    ahead = sorted(ts for ts in observed if ts >= until)
    return until, (f"{len(ahead)} intervals at or after {iso(until)}" if ahead else "nothing differs")


def raw_ingest_predicate(since: datetime) -> str:
    """RawIngest messages of readings, grid readings and events whose data time is `since` or later (one message holds
    one interval). Customer snapshots stay: the latest complete one wins (I-04 is sent again after the reset)."""
    return ("RawIngest | where dataType in ('readings', 'feeder-readings', 'events') "
            "| extend dataTime = todatetime(case(dataType == 'readings', readings[0].intervalStart, "
            "dataType == 'feeder-readings', feederReadings[0].intervalStart, events[0].occurredAt)) "
            f"| where dataTime >= {kql_time(since)}")


def delete_commands(since: datetime, whatif: bool) -> list[tuple[str, str]]:
    """(table, soft delete command). The predicate uses only where/extend (Learn: soft delete limitations)."""
    option = " with (whatif=true)" if whatif else ""
    return [(t, f".delete table {t} records{option} <| {p}") for t, p in predicates(since)]


def predicates(since: datetime) -> list[tuple[str, str]]:
    """(table, query of the records to delete): the same query counts them for the plan (read only)."""
    return ([(t, f"{t} | where {column} >= {kql_time(since)}") for t, column in EVENTHOUSE_TABLES]
            + [("RawIngest", raw_ingest_predicate(since))])


def mirroring_command(enabled: bool, latency_minutes: int = 5) -> str:
    """OneLake availability of RawIngest (Bronze): it must be off while records are deleted (Learn: Turn on OneLake
    availability), and on again with Backfill=true so the whole table is exported again (without it only new rows are;
    found 2026-11-07) and the latency of src/fabric/kqldb_ama17/OneLake.kql."""
    if enabled:
        return (".alter-merge table RawIngest policy mirroring dataformat=parquet "
                f"with (IsEnabled=true, Backfill=true, TargetLatencyInMinutes={latency_minutes})")
    return ".alter-merge table RawIngest policy mirroring dataformat=parquet with (IsEnabled=false)"


def lake_deletes(since: datetime) -> list[tuple[str, str]]:
    """(table, Spark SQL) for Silver from the interval on and the dated Gold tables from its day on."""
    ts = since.astimezone(timezone.utc).strftime("%Y-%m-%d %H:%M:%S")
    day = since.astimezone(timezone.utc).strftime("%Y-%m-%d")
    return ([(t, f"DELETE FROM {t} WHERE {column} >= TIMESTAMP '{ts}'") for t, column in SILVER_TABLES]
            + [(t, f"DELETE FROM {t} WHERE date >= DATE '{day}'") for t in GOLD_TABLES])


def write_normal_messages(config: GeneratorConfig, start: datetime, stop: datetime, rid: str, out: Path) -> dict:
    """Contract C2 messages of [start, stop) in the normal state, one JSON Lines file per UTC day (c2gap-YYYYMMDD.jsonl,
    the shape of nb_backfill_gap). Returns counts."""
    request_id, prefix = contract.backfill_ids(rid)
    out = Path(out)
    out.mkdir(parents=True, exist_ok=True)
    counts = {"messages": 0, "readings": 0, "feederReadings": 0, "events": 0, "files": 0, "intervals": 0}
    handle, day = None, None
    try:
        for dataset, batch in normal_batches(config, start, stop):
            ts = batch.interval_start
            if ts.date() != day:
                if handle:
                    handle.close()
                day = ts.date()
                handle = (out / f"c2gap-{day:%Y%m%d}.jsonl").open("w", encoding="utf-8")
                counts["files"] += 1
            for message in contract.interval_messages(dataset, batch, request_id=request_id, batch_prefix=prefix):
                handle.write(json.dumps(message, separators=(",", ":")) + "\n")
                counts["messages"] += 1
            counts["readings"] += len(batch.readings)
            counts["feederReadings"] += len(batch.feeder_readings)
            counts["events"] += len(batch.events)
            counts["intervals"] += 1
    finally:
        if handle:
            handle.close()
    return counts


def operator_from_jwt(token: str) -> dict:
    """objectId and UPN of the user who runs the notebook, from the claims of their Fabric token (the token was issued
    to this session by Fabric; only these two claims are read, for the audit record)."""
    payload = token.split(".")[1]
    claims = json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)))
    upn = claims.get("upn") or claims.get("unique_name") or claims.get("preferred_username") or ""
    if not claims.get("oid") or not upn:
        raise ValueError("the token has no oid or upn claim")
    return {"objectId": claims["oid"], "upn": upn}


def completeness_query(switch: datetime, meters: int) -> str:
    """After the reset: every interval since the switch time holds all meters once (no gap, no duplicate)."""
    return (f"Readings | where intervalStart >= {kql_time(switch)} | summarize n = count() by intervalStart "
            f"| summarize intervals = count(), complete = countif(n == {meters}), duplicated = countif(n > {meters}), "
            "firstAt = min(intervalStart), lastAt = max(intervalStart)")
