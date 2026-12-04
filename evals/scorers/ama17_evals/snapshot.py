"""The base snapshot (evals/datasets/base): the rows of the synthetic Gold and Silver tables the cases need, read once from
the Lakehouse SQL analytics endpoint after a demo initialization (normal data), and the generator's ground truth for the
same meters. Names, addresses and phone numbers are not read (silver_customers has none; only the listed columns).

Export (needs the Lakehouse; run from an ASCII path, the SQL driver fails on non-ASCII paths):
    python -m ama17_evals snapshot --endpoint <lakehouse SQL endpoint> --gold-day 2026-11-08
"""

import gzip
import json
from dataclasses import dataclass
from datetime import date, datetime, timedelta, timezone

from .paths import DATASETS

BASE = DATASETS / "base"
SNAPSHOT = BASE / "snapshot.json.gz"
LABELS = BASE / "labels.json"

# Transformers whose meters the cases use: TR-01..TR-03 (S3, A-01, A-03, A-05, A-04 and the attacks; TR-01 and TR-02 share
# feeder FD-01), TR-15, TR-23 and TR-33 (the S7 area investigation: hotspots with the most legitimate low consumers).
TRANSFORMERS = ("TR-01", "TR-02", "TR-03", "TR-15", "TR-23", "TR-33")
SERIES_DAYS = 2  # 15-minute readings kept (get_meter_series answers 15-minute values for up to 2 days)
HISTORY_DAYS = 30  # daily values, events and billing context

DATE_FIELDS = {"date"}
TIME_FIELDS = {"intervalStart", "occurredAt", "lastNoticeAt", "balanceAt"}


def _json(value):
    if isinstance(value, datetime):
        return value.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    if isinstance(value, date):
        return value.isoformat()
    if hasattr(value, "__float__") and not isinstance(value, (int, float, bool)):
        return float(value)  # Decimal
    raise TypeError(type(value).__name__)


def _typed(row: dict) -> dict:
    out = {}
    for k, v in row.items():
        if v is not None and k in DATE_FIELDS:
            v = date.fromisoformat(v)
        elif v is not None and k in TIME_FIELDS:
            v = datetime.fromisoformat(v.replace("Z", "+00:00"))
        out[k] = v
    return out


@dataclass
class Snapshot:
    meta: dict
    tables: dict[str, list[dict]]

    @property
    def gold_day(self) -> date:
        return date.fromisoformat(self.meta["goldDay"])


def load_snapshot(path=SNAPSHOT) -> Snapshot:
    with gzip.open(path, "rt", encoding="utf-8") as f:
        raw = json.load(f)
    return Snapshot(raw["meta"], {name: [_typed(r) for r in rows] for name, rows in raw["tables"].items()})


def load_labels(path=LABELS) -> dict:
    return json.loads(path.read_text(encoding="utf-8"))


def export_snapshot(lakehouse, gold_day: date, source: str) -> dict:
    """Read the tables from the Lakehouse (an ama17_agentrun.lakehouse.SqlLakehouse) and write snapshot.json.gz."""
    q = lakehouse.query
    meters = q("SELECT meterId, customerId, transformerId, feederId FROM silver_customers")
    scope = sorted(m["meterId"] for m in meters if m["transformerId"] in TRANSFORMERS)
    customers_in = sorted(m["customerId"] for m in meters if m["transformerId"] in TRANSFORMERS)
    marks = ",".join("?" for _ in scope)
    cmarks = ",".join("?" for _ in customers_in)
    series_from = datetime.combine(gold_day - timedelta(days=SERIES_DAYS - 1), datetime.min.time(), timezone.utc)
    end = datetime.combine(gold_day + timedelta(days=1), datetime.min.time(), timezone.utc)
    history_from = gold_day - timedelta(days=HISTORY_DAYS - 1)
    history_start = datetime.combine(history_from, datetime.min.time(), timezone.utc)
    tables = {
        "catalog": meters,
        "energy_balance": q("SELECT assetId, assetType, [date], suppliedKWh, meteredKWh, lossKWh, lossRate, thresholdExceeded, "
                            "baselineLossRate, deteriorationPoints, deteriorated, meters FROM gold_energy_balance WHERE [date] <= ?",
                            gold_day),
        "theft_features": q("SELECT meterId, transformerId, [date], tamperEvents, consumptionRatio, peerRatio, zoneLossRate, score "
                            f"FROM gold_theft_features WHERE [date] BETWEEN ? AND ? AND meterId IN ({marks})",
                            gold_day - timedelta(days=6), gold_day, *scope),
        "daily_meter": q("SELECT meterId, [date], kWh, missingRate, maxDemandKW, baselineRatio FROM gold_daily_meter "
                         f"WHERE [date] BETWEEN ? AND ? AND meterId IN ({marks})", history_from, gold_day, *scope),
        "readings": q("SELECT meterId, intervalStart, importKWh, exportKWh, voltageV, quality, sourceQuality, balance "
                      f"FROM silver_readings WHERE intervalStart >= ? AND intervalStart < ? AND meterId IN ({marks})",
                      series_from, end, *scope),
        "events": q("SELECT eventId, meterId, occurredAt, eventType, severity FROM silver_events "
                    f"WHERE occurredAt >= ? AND occurredAt < ? AND meterId IN ({marks})", history_start, end, *scope),
        "prepaid_status": q("SELECT customerId, meterId, vulnerableFlag, consentJson, lastNoticeAt, preferredLanguage, timeZone, "
                            f"balance, balanceAt, dailyCost, daysLeft FROM gold_prepaid_status WHERE meterId IN ({marks})", *scope),
        "arrears": q("SELECT customerId, meterId, paymentType, arrearsAmount, maxDaysPastDue, collectionEfficiency, "
                     f"preferredLanguage, lastNoticeAt, vulnerableFlag FROM gold_arrears WHERE meterId IN ({marks})", *scope),
        "billing": q("SELECT customerId, billingPeriod, billedKWh, billedAmount, dueDate, paidAmount, daysPastDue FROM silver_billing "
                     f"WHERE customerId IN ({cmarks})", *customers_in),
        "customers": q("SELECT customerId, meterId, transformerId, feederId, timeZone, remarks FROM silver_customers "
                       f"WHERE meterId IN ({marks})", *scope),
    }
    for r in tables["prepaid_status"]:
        r["consent"] = json.loads(r.pop("consentJson") or "[]")
    meta = {"goldDay": gold_day.isoformat(), "source": source, "transformers": list(TRANSFORMERS),
            "exportedAt": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
            "rows": {k: len(v) for k, v in tables.items()}}
    BASE.mkdir(parents=True, exist_ok=True)
    # mtime=0 keeps the bytes identical for the same rows.
    with gzip.GzipFile(filename=SNAPSHOT, mode="wb", mtime=0) as raw:
        raw.write(json.dumps({"meta": meta, "tables": tables}, default=_json, ensure_ascii=False,
                             separators=(",", ":"), sort_keys=True).encode("utf-8"))
    return meta


def export_labels() -> dict:
    """Ground truth of the generator (T-13) for the snapshot transformers: never sent to Azure, used only to score."""
    from ama17_data import __version__ as generator_version
    from ama17_data.config import GeneratorConfig
    from ama17_data.topology import build_topology

    config = GeneratorConfig()
    topology = build_topology(config)
    labels = {"generatorVersion": generator_version, "seed": config.seed,
              "hotspotTransformers": sorted(t.asset_id for t in topology.transformers if t.hotspot), "meters": {}}
    for m in topology.meters:
        if m.transformer_id in TRANSFORMERS:
            labels["meters"][m.meter_id] = {"transformerId": m.transformer_id, "tampered": m.tampered,
                                            "legitLow": m.legit_low, "meteredFraction": round(m.metered_fraction, 4),
                                            "trueDailyKWh": round(m.daily_kwh, 4)}
    LABELS.write_text(json.dumps(labels, indent=1, sort_keys=True) + "\n", encoding="utf-8", newline="\n")
    return labels
