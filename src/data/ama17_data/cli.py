"""Command line: python -m ama17_data generate --out <dir> [--seed 42] [--days 30] [--end 2026-11-02T00:00:00Z]
              python -m ama17_data collection --as-of <data time> [--due-before <day>] [--periods 2026-05,...]

`collection` prints the collection efficiency of the bills as the mock side sends them at that data time (T-97), for
infra/scripts/postdeploy/3g-demo-data.ps1 -Verify. `generate` is unchanged by it (bills as of the window end).

`generate` writes gzip JSON Lines (one object per line) plus small JSON files. The output is synthetic and is not committed:
  readings.jsonl.gz         D-01 (JSON shape of the ingest API after APIM)
  feeder_readings.jsonl.gz  D-03
  customers.jsonl           D-04 fields sent to Azure (no name, address or phone)
  customers_mock.jsonl      D-04 with the fictional name, address and phone (mock side only)
  billing.jsonl             postpaid monthly bills for the last 6 months (02-spec D-61)
  ground_truth.json         tampered meters and hidden/unmetered energy (for checking detection; never sent)
  summary.json              loss rate, loss rate if tampered meters were fixed, collection efficiency
  manifest.json             generator version, configuration, row counts and SHA-256 of every file (04 D-66)
"""

import argparse
import gzip
import hashlib
import io
import json
import math
import sys
from dataclasses import asdict, replace
from datetime import datetime, timezone
from pathlib import Path

from .config import GeneratorConfig
from .generator import generate


def _parse_end(text: str) -> datetime:
    return datetime.strptime(text, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)


def _gzip_text(path: Path) -> io.TextIOWrapper:
    # mtime=0 and LF line ends keep the bytes (and the manifest hash) identical for the same seed and version on any OS.
    return io.TextIOWrapper(gzip.GzipFile(filename=path, mode="wb", mtime=0), encoding="utf-8", newline="\n")


def write_dataset(config: GeneratorConfig, out: Path) -> dict:
    out.mkdir(parents=True, exist_ok=True)
    dataset = generate(config)
    dumps = lambda o: json.dumps(o, ensure_ascii=False, separators=(",", ":"))  # noqa: E731
    row_counts = {"readings": 0, "feeder_readings": 0}
    with _gzip_text(out / "readings.jsonl.gz") as readings, _gzip_text(out / "feeder_readings.jsonl.gz") as feeder:
        for batch in dataset.iter_intervals():
            readings.writelines(dumps(r) + "\n" for r in batch.readings)
            feeder.writelines(dumps(r) + "\n" for r in batch.feeder_readings)
            row_counts["readings"] += len(batch.readings)
            row_counts["feeder_readings"] += len(batch.feeder_readings)
    billing = dataset.billing()
    row_counts["billing"] = len(billing)
    row_counts["customers"] = len(dataset.topology.customers)
    (out / "billing.jsonl").write_text("".join(dumps(b) + "\n" for b in billing), encoding="utf-8", newline="\n")
    customers = dataset.topology.customers
    (out / "customers.jsonl").write_text("".join(dumps(c.transport()) + "\n" for c in customers), encoding="utf-8", newline="\n")
    (out / "customers_mock.jsonl").write_text("".join(dumps(c.mock_record()) + "\n" for c in customers), encoding="utf-8", newline="\n")
    t = dataset.totals
    truth = {
        "tamperedMeters": [{"meterId": m.meter_id, "transformerId": m.transformer_id, "meteredFraction": round(m.metered_fraction, 3),
                            "hiddenKWh": round(t.hidden_kwh[m.meter_id], 2)} for m in dataset.topology.meters if m.tampered],
        "legitLowConsumptionMeters": [m.meter_id for m in dataset.topology.meters if m.legit_low],
        "unpaidCustomers": [{"customerId": c.customer_id, "meterId": c.meter_id, "arrearsAmount": round(c.arrears_amount, 2),
                             "lastNoticeAt": c.last_notice_at} for c in customers if c.payer_profile == "partial"],
        "unmeteredKWh": {a: round(v, 2) for a, v in t.unmetered_kwh.items() if v},
        "hotspotTransformers": [tr.asset_id for tr in dataset.topology.transformers if tr.hotspot],
        "scenarioMeters": ["MTR-0001", "MTR-0002", "MTR-0003"],
    }
    (out / "ground_truth.json").write_text(json.dumps(truth, indent=2), encoding="utf-8", newline="\n")
    summary = dataset.summary()
    due = [b for b in billing if b["dueDate"] < config.end.date().isoformat()]
    billed = math.fsum(b["billedAmount"] for b in due)
    summary["collectionEfficiency"] = math.fsum(b["paidAmount"] for b in due) / billed if billed else None
    by_period: dict[str, list[float]] = {}
    for b in due:
        by_period.setdefault(b["billingPeriod"], [0.0, 0.0])
        by_period[b["billingPeriod"]][0] += b["paidAmount"]
        by_period[b["billingPeriod"]][1] += b["billedAmount"]
    summary["collectionEfficiencyByPeriod"] = {p: round(v[0] / v[1], 4) for p, v in sorted(by_period.items())}
    summary["window"] = {"start": dataset.start.isoformat(), "end": config.end.isoformat(), "days": config.days}
    (out / "summary.json").write_text(json.dumps(summary, indent=2), encoding="utf-8", newline="\n")
    _write_manifest(config, out, row_counts)
    return summary


def _write_manifest(config: GeneratorConfig, out: Path, row_counts: dict[str, int]) -> None:
    """Version, configuration, row counts and SHA-256 of every file, so nb_backfill can prove it used the same
    generator as the mock side (04 D-66)."""
    from . import __version__

    files = {}
    for path in sorted(out.iterdir()):
        if path.name == "manifest.json" or not path.is_file():
            continue
        digest = hashlib.sha256()
        with path.open("rb") as f:
            for chunk in iter(lambda: f.read(1 << 20), b""):
                digest.update(chunk)
        files[path.name] = {"sha256": digest.hexdigest(), "bytes": path.stat().st_size}
    settings = {k: (v.isoformat() if isinstance(v, datetime) else v) for k, v in asdict(config).items()}
    manifest = {"generator": "ama17_data", "version": __version__, "config": settings, "rows": row_counts, "files": files}
    (out / "manifest.json").write_text(json.dumps(manifest, indent=2), encoding="utf-8", newline="\n")


def _parse_day(text: str):
    return datetime.strptime(text, "%Y-%m-%d").date()


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="ama17_data")
    sub = parser.add_subparsers(dest="command", required=True)
    gen = sub.add_parser("generate", help="generate the synthetic dataset")
    gen.add_argument("--out", type=Path, required=True)
    gen.add_argument("--seed", type=int, default=GeneratorConfig.seed)
    gen.add_argument("--days", type=int, default=GeneratorConfig.days)
    gen.add_argument("--end", type=_parse_end, default=GeneratorConfig.end)
    gen.add_argument("--feeders", type=int, default=GeneratorConfig.feeders)
    gen.add_argument("--transformers-per-feeder", type=int, default=GeneratorConfig.transformers_per_feeder)
    gen.add_argument("--meters-per-transformer", type=int, default=GeneratorConfig.meters_per_transformer)
    col = sub.add_parser("collection", help="collection efficiency of the bills as of a data time (T-97; for checks)")
    col.add_argument("--as-of", type=_parse_end, required=True, help="data time of the snapshot, e.g. 2026-12-01T21:15:00Z")
    col.add_argument("--due-before", type=_parse_day, help="count bills due before this day (default: the day of --as-of)")
    col.add_argument("--periods", help="comma-separated months YYYY-MM (default: the window of --as-of)")
    col.add_argument("--seed", type=int, default=GeneratorConfig.seed)
    args = parser.parse_args(argv)
    if args.command == "collection":
        dataset = generate(replace(GeneratorConfig(), seed=args.seed, days=1))  # bills need the topology only
        periods = [p for p in args.periods.split(",") if p] if args.periods else None
        print(json.dumps(dataset.collection(args.as_of, args.due_before, periods), indent=2))
        return 0
    config = replace(GeneratorConfig(), seed=args.seed, days=args.days, end=args.end, feeders=args.feeders,
                     transformers_per_feeder=args.transformers_per_feeder,
                     meters_per_transformer=args.meters_per_transformer)
    summary = write_dataset(config, args.out)
    print(json.dumps({k: v for k, v in summary.items() if k != "transformerLossRate"}, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
