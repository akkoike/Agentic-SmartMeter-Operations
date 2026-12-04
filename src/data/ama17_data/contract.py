"""Contract C2: the JSON that APIM puts on Event Hubs for I-01 (readings), I-02 (events) and I-03 (feeder readings)
after it validates and reshapes the CIM XML (infra/apim/policies/i01-readings.xml, i02-events.xml,
i03-feeder-readings.xml; 04-architecture-review C2, D-66 (c)).

nb_backfill (T-66) writes these messages to Bronze, and the contract test (T-67) checks that APIM turns the mock
side's XML into the same JSON. The fields set by the route (PATH_FIELDS) are not compared.
"""

import re
from collections.abc import Iterable, Iterator, Mapping
from datetime import datetime, timedelta
from decimal import Decimal
from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from .generator import Adjustments, Dataset, IntervalBatch

SCHEMA_VERSION = "1.0"  # CIM header Revision sent by the mock HES
HES_ID = "MOCK-HES-JW"  # CIM header Source of the mock HES
MAX_READINGS_PER_BATCH = 500  # I-01: one feeder and one interval per batch, at most 500 meters (04 D-66 (a))
PATH_FIELDS = ("requestId", "batchId", "sentAt")

ROWS_KEY = {"readings": "readings", "events": "events", "feeder-readings": "feederReadings"}
ROW_ID = {"readings": ("meterId", "intervalStart"), "events": ("eventId",), "feeder-readings": ("assetId", "intervalStart")}
_BATCH_CODE = {"readings": "RD", "events": "EVT", "feeder-readings": "FDR"}
_RUN_ID = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$")


def _iso(ts: datetime) -> str:
    return ts.strftime("%Y-%m-%dT%H:%M:%SZ")


def envelope(data_type: str, rows: Iterable[dict], *, request_id: str, batch_id: str, sent_at: str,
             hes_id: str = HES_ID, schema_version: str = SCHEMA_VERSION) -> dict:
    """One message, with the keys in the order the APIM policies write them."""
    return {"dataType": data_type, "requestId": request_id, "batchId": batch_id, "hesId": hes_id, "sentAt": sent_at,
            "schemaVersion": schema_version, ROWS_KEY[data_type]: [dict(r) for r in rows]}


def interval_messages(dataset: "Dataset", batch: "IntervalBatch", *, request_id: str, batch_prefix: str,
                      sent_at: str | None = None, hes_id: str = HES_ID,
                      max_readings: int = MAX_READINGS_PER_BATCH) -> list[dict]:
    """Messages for one interval: I-01 per feeder (split at max_readings), one I-03, and one I-02 if any events.
    sent_at defaults to the end of the interval (assumption for the backfill; live sends set their own time).
    Batch IDs are `<batch_prefix>-<yyyyMMddHHmm>-<RD|FDR|EVT>-<nnnn>`."""
    if max_readings < 1:
        raise ValueError("max_readings must be at least 1")
    stamp = batch.interval_start.strftime("%Y%m%d%H%M")
    sent = sent_at or _iso(batch.interval_start + dataset.step)
    feeder_of = {m.meter_id: m.feeder_id for m in dataset.topology.meters}
    by_feeder: dict[str, list[dict]] = {}
    for row in batch.readings:
        by_feeder.setdefault(feeder_of[row["meterId"]], []).append(row)
    messages = []

    def add(data_type: str, rows: list[dict]) -> None:
        number = sum(1 for m in messages if m["dataType"] == data_type) + 1
        batch_id = f"{batch_prefix}-{stamp}-{_BATCH_CODE[data_type]}-{number:04d}"
        messages.append(envelope(data_type, rows, request_id=request_id, batch_id=batch_id, sent_at=sent,
                                 hes_id=hes_id))

    for rows in by_feeder.values():
        for i in range(0, len(rows), max_readings):
            add("readings", rows[i:i + max_readings])
    if batch.feeder_readings:
        add("feeder-readings", batch.feeder_readings)
    if batch.events:
        add("events", batch.events)
    return messages


def iter_messages(dataset: "Dataset", *, request_id: str, batch_prefix: str, start: datetime | None = None,
                  stop: datetime | None = None, adj: "Adjustments | None" = None, hes_id: str = HES_ID,
                  max_readings: int = MAX_READINGS_PER_BATCH) -> Iterator[dict]:
    """Messages for every interval in [start, stop) (default: the generator window)."""
    for batch in dataset.iter_intervals(start, stop, adj):
        yield from interval_messages(dataset, batch, request_id=request_id, batch_prefix=batch_prefix,
                                     hes_id=hes_id, max_readings=max_readings)


def backfill_ids(run_id: str) -> tuple[str, str]:
    """(requestId, batch prefix) for nb_backfill: `backfill-<runId>` and `bf-<runId>` (04 D-66 (c))."""
    if not _RUN_ID.match(run_id):
        raise ValueError("run_id must be 1-64 letters, digits, '-' or '_'")
    return f"backfill-{run_id}", f"bf-{run_id}"


def _normal(value):
    if isinstance(value, bool) or value is None or isinstance(value, str):
        return value
    if isinstance(value, (int, float)):
        return Decimal(repr(value)).normalize()
    if isinstance(value, Decimal):
        return value.normalize()
    if isinstance(value, Mapping):
        return {k: _normal(v) for k, v in value.items()}
    if isinstance(value, list):
        return [_normal(v) for v in value]
    raise TypeError(f"unexpected JSON value {value!r}")


def comparable(messages: Iterable[dict]) -> dict:
    """Route-independent view of messages for the contract test: per dataType, the distinct (hesId, schemaVersion)
    pairs and all rows sorted by their identity. Numbers compare by decimal value (0.0 == 0, 412.50 == 412.5), so the
    JSON may be parsed with floats or with Decimal. Batching does not matter."""
    result: dict[str, dict] = {}
    for message in messages:
        data_type = message["dataType"]
        entry = result.setdefault(data_type, {"headers": set(), "rows": []})
        entry["headers"].add((message["hesId"], message["schemaVersion"]))
        entry["rows"].extend(_normal(r) for r in message[ROWS_KEY[data_type]])
    for data_type, entry in result.items():
        key = ROW_ID[data_type]
        entry["headers"] = sorted(entry["headers"])
        entry["rows"].sort(key=lambda r: tuple(r[k] for k in key))
    return result
