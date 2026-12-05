"""Backfill of the past 30 days (nb_backfill, T-66; design doc 7.4.5, 04 D-66 (c)). Pure Python on the ama17_data wheel
(T-63), so the notebook and the local unit tests run the same code.

1. ensure_dataset: the generator writes the dataset and its manifest once per (version, seed, configuration) into
   OneLake Files; later runs (after nb_reset) read it again instead of generating it again (03 R-21).
2. write_messages: the readings and grid readings of the dataset become contract C2 messages (one JSON Lines file per
   UTC day), the same JSON that APIM puts on Event Hubs; requestId backfill-<runId>, batchId bf-<runId>-...
3. The notebook ingests the files into the Eventhouse table RawIngest, whose update policies route them (T-62).
Customers are not part of the backfill; they arrive through I-04.
"""

import gzip
import json
from dataclasses import asdict
from datetime import datetime, timezone
from pathlib import Path

from ama17_data import GeneratorConfig, __version__, contract, generate
from ama17_data.cli import write_dataset
from ama17_data.generator import IntervalBatch


def dataset_folder(root: Path, config: GeneratorConfig) -> Path:
    return Path(root) / f"{__version__}-seed{config.seed}-{config.end:%Y%m%d%H%M}-{config.days}d-{config.meter_count}m"


def ensure_dataset(config: GeneratorConfig, folder: Path, force: bool = False) -> tuple[dict, bool]:
    """(manifest, generated now?). Generates only when the folder has no manifest of this version and configuration."""
    manifest_path = Path(folder) / "manifest.json"
    if manifest_path.exists() and not force:
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        expected = {k: (v.isoformat() if isinstance(v, datetime) else v) for k, v in asdict(config).items()}
        if manifest["version"] == __version__ and manifest["config"] == json.loads(json.dumps(expected)):
            return manifest, False
    write_dataset(config, Path(folder))
    return json.loads(manifest_path.read_text(encoding="utf-8")), True


def _parse(text: str) -> datetime:
    return datetime.strptime(text, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)


def _intervals(path: Path):
    """Yields (intervalStart, rows) from a gzip JSON Lines file written interval by interval."""
    current, rows = None, []
    with gzip.open(path, "rt", encoding="utf-8") as f:
        for line in f:
            row = json.loads(line)
            if row["intervalStart"] != current:
                if rows:
                    yield current, rows
                current, rows = row["intervalStart"], []
            rows.append(row)
    if rows:
        yield current, rows


def write_messages(config: GeneratorConfig, folder: Path, run_id: str, out: Path) -> dict:
    """Writes contract C2 messages, one file per UTC day (c2-YYYYMMDD.jsonl). Returns counts per data type."""
    request_id, prefix = contract.backfill_ids(run_id)
    dataset = generate(config)  # topology and interval length only; the values come from the files
    out = Path(out)
    out.mkdir(parents=True, exist_ok=True)
    counts = {"messages": 0, "readings": 0, "feederReadings": 0, "files": 0}
    handle, day = None, None
    feeder = _intervals(Path(folder) / "feeder_readings.jsonl.gz")
    try:
        for start, readings in _intervals(Path(folder) / "readings.jsonl.gz"):
            feeder_start, feeder_rows = next(feeder)
            if feeder_start != start:
                raise ValueError(f"readings and grid readings are not aligned at {start}")
            ts = _parse(start)
            if ts.date() != day:
                if handle:
                    handle.close()
                day = ts.date()
                handle = (out / f"c2-{day:%Y%m%d}.jsonl").open("w", encoding="utf-8")
                counts["files"] += 1
            batch = IntervalBatch(ts, readings, feeder_rows, [])
            for message in contract.interval_messages(dataset, batch, request_id=request_id, batch_prefix=prefix):
                handle.write(json.dumps(message, separators=(",", ":")) + "\n")
                counts["messages"] += 1
            counts["readings"] += len(readings)
            counts["feederReadings"] += len(feeder_rows)
    finally:
        if handle:
            handle.close()
    return counts


def switch_time(config: GeneratorConfig) -> str:
    """End of the backfill: the live mock data starts here (AMA17_MOCK_SWITCH_TIME of the mock side)."""
    return config.end.strftime("%Y-%m-%dT%H:%M:%SZ")


def missing_intervals(switch: datetime, until: datetime, present: dict[datetime, int], step,
                      expected: int) -> tuple[list, list]:
    """(missing, partial) interval starts in [switch, until): missing have no reading at all, partial fewer than
    `expected` (the meter count). Only missing intervals are filled; a partial one would be duplicated, so it is reported."""
    missing, partial, ts = [], [], switch
    while ts < until:
        n = present.get(ts, 0)
        if n == 0:
            missing.append(ts)
        elif n < expected:
            partial.append(ts)
        ts += step
    return missing, partial


def gap_messages(config: GeneratorConfig, switch: datetime, missing: list, run_id: str, out: Path) -> dict:
    """C2 messages of the live intervals the Eventhouse lost (06 open item #21, T-31), exactly as the mock produced them:
    the mock computes the state once at the switch time (state_at) and then advances interval by interval (batch_at)
    with no scenario, so this does the same from the switch to the last missing interval and writes only the missing
    ones (one file per UTC day, c2gap-YYYYMMDD.jsonl). requestId backfill-<runId>: they never went through APIM."""
    if not missing:
        return {"messages": 0, "readings": 0, "feederReadings": 0, "events": 0, "files": 0}
    request_id, prefix = contract.backfill_ids(run_id)
    dataset = generate(config)
    wanted = set(missing)
    state = dataset.state_at(switch)
    out = Path(out)
    out.mkdir(parents=True, exist_ok=True)
    counts = {"messages": 0, "readings": 0, "feederReadings": 0, "events": 0, "files": 0}
    handle, day, ts = None, None, switch
    try:
        while ts <= max(wanted):
            batch = dataset.batch_at(ts, state)
            if ts in wanted:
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
            ts += dataset.step
    finally:
        if handle:
            handle.close()
    return counts


PRESENT_INTERVALS_QUERY = ("Readings | where intervalStart >= datetime({switch}) "
                           "| summarize n = count() by intervalStart")


def file_day(name: str) -> str:
    """UTC day (YYYY-MM-DD) of a c2-YYYYMMDD.jsonl file."""
    stem = Path(name).stem.removeprefix("c2-")
    return f"{stem[:4]}-{stem[4:6]}-{stem[6:8]}"


def pending_files(files: list, ingested_days: set) -> list:
    """Files whose day is not in the Eventhouse yet. One file is one ingestion (all or nothing), so a rerun after a
    failure ingests only the missing days."""
    return [f for f in files if file_day(Path(f).name) not in ingested_days]


# Days already in RawIngest: the day of a message is the day of its interval start (sentAt is the interval end).
INGESTED_DAYS_QUERY = ("RawIngest | where requestId startswith 'backfill-' "
                       "| summarize by day = format_datetime(startofday(sentAt - 1s), 'yyyy-MM-dd')")


def ingest_command(table: str, url: str) -> str:
    """Kusto command that ingests one JSON Lines file from OneLake with the caller's identity."""
    return f".ingest async into table {table} (h'{url};impersonate') with (format='multijson')"
