"""Send jobs of the mock HES/MDMS (design doc 6.1; spec 7.2, 7.3; 04 D-66 (a)(b), D-67 (b)).

hespush (I-01 to I-03): reads only the partition of the interval to send (PartitionKey = yyyyMMddHHmm) from the
tables readings, feeder and events, and sends the rows whose sentAt is empty. Batches are cut from all rows of the
interval, so a batch and its batchId never change on a resend; sentAt is written only after APIM answers 202. The push
cursor (state table) moves to the next interval only when every batch of the interval is sent; a failure stops the run
and the next run starts again at the same interval.

custpush (I-04): one snapshot of the pseudonymised customer fields (with the active scenario's patches), one part per
feeder, halved while a part exceeds the size limit. All parts share snapshotId and partCount. The bills (billingHistory,
arrearsAmount) are made as of the data time of the snapshot (T-97), so a month whose due date has passed carries its
payments. The lastNoticeAt of a customer with arrears is set from the data time of the snapshot (T-70, see
recent_notices); the scenario's patches are applied after it, so the S5 target (lastNoticeAt null) is the only customer
outside the reminder interval.
"""

import hashlib
import json
import uuid
from dataclasses import dataclass, field, replace
from datetime import datetime, timedelta, timezone
from typing import Callable

from ama17_data.generator import Dataset
from ama17_data.scenario import Scenario

from . import cimxml
from .sender import HttpSender
from .simulate import partition_of
from .store import Store, get_json, put_json, write_partition

HES_ID = "MOCK-HES-JW"
MAX_BYTES = 900_000  # cut below the APIM limit of 1 MB (spec 7.1): size, not row count, is the limit
MAX_METERS = 500  # I-01: one feeder and one interval per batch (04 D-66 (a))
SIZE_STAMP = datetime(2000, 1, 1, tzinfo=timezone.utc)  # fixed-width timestamp for size checks
# A-05 reminder interval: the same value as prefilter.reminderDays in src/agentrun/config/agents.json (the mock image
# does not carry that file; tests/unit/mock/test_push.py checks that the two agree).
REMINDER_DAYS = 14
# The mock's latest reminder is 1 to NOTICE_MAX_DAYS whole days before the data day of the snapshot, so it is at most
# NOTICE_MAX_DAYS + 1 days old when sent and stays inside the interval for at least REMINDER_DAYS - NOTICE_MAX_DAYS - 1
# more days (missed daily custpush runs, the Bronze -> Gold delay, a few hours of accelerated mode).
NOTICE_MAX_DAYS = REMINDER_DAYS // 2
NOTICE_HOURS_UTC = (3, 12)  # 08:30 to 17:30 IST: office hours of the mock MDMS


def last_notice_at(customer_id: str, data_time: datetime) -> str:
    """Latest reminder of a customer with arrears: deterministic per customer, relative to the data day (UTC)."""
    digest = hashlib.sha256(f"lastNoticeAt/{customer_id}".encode("utf-8")).digest()
    days = 1 + digest[0] % NOTICE_MAX_DAYS
    hour = NOTICE_HOURS_UTC[0] + digest[1] % (NOTICE_HOURS_UTC[1] - NOTICE_HOURS_UTC[0] + 1)
    day = data_time.astimezone(timezone.utc).replace(hour=0, minute=0, second=0, microsecond=0)
    return cimxml.iso(day - timedelta(days=days) + timedelta(hours=hour))


def recent_notices(customers: list, data_time: datetime) -> list:
    """Copies of the customers with arrears (as of the data time of the snapshot, T-97) whose lastNoticeAt follows the
    data time (T-70). The generator's value is fixed at its end date, so with a moving data clock every customer with
    arrears would pass the reminder interval and A-05 would remind in the normal state (FR-13). Customers without
    arrears are returned as they are."""
    return [replace(c, last_notice_at=last_notice_at(c.customer_id, data_time)) if c.arrears_amount > 0 else c
            for c in customers]


def fit(rows: list, build: Callable[[list], bytes], max_bytes: int) -> list[list]:
    """Splits rows in halves until every part's XML is within max_bytes."""
    if len(build(rows)) <= max_bytes:
        return [rows]
    if len(rows) == 1:
        raise ValueError("a single row exceeds the size limit")
    middle = len(rows) // 2
    return fit(rows[:middle], build, max_bytes) + fit(rows[middle:], build, max_bytes)


@dataclass
class Batch:
    data_type: str  # readings / feeder-readings / events (the API path)
    batch_id: str
    table: str
    partition: str
    entities: list[dict]
    build: Callable[[str, datetime], bytes]  # (message_id, timestamp) -> XML

    @property
    def sent(self) -> bool:
        return all(e.get("sentAt") for e in self.entities)


@dataclass
class PushResult:
    intervals: int = 0
    batches_sent: int = 0
    rows_sent: int = 0
    largest_bytes: int = 0
    cursor: datetime | None = None
    failure: str = ""
    sent: list[dict] = field(default_factory=list)  # {batchId, dataType, rows, bytes, status, attempts}


class HesPusher:
    def __init__(self, store: Store, dataset: Dataset, sender: HttpSender, start: datetime, source: str = HES_ID,
                 batch_prefix: str = "HES-JW", max_bytes: int = MAX_BYTES, max_intervals: int = 8,
                 request_id: Callable[[], str] = lambda: str(uuid.uuid4())):
        self.store, self.dataset, self.sender = store, dataset, sender
        self.start, self.source, self.prefix = start, source, batch_prefix
        self.max_bytes, self.max_intervals, self.request_id = max_bytes, max_intervals, request_id
        self.feeder_of = {m.meter_id: m.feeder_id for m in dataset.topology.meters}
        self.step = dataset.step

    def cursor(self) -> datetime:
        data = get_json(self.store, "push", "cursor")
        if data:
            return datetime.strptime(data["next"], "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)
        return self.start

    def _batches_of(self, data_type: str, table: str, partition: str, entities: list[dict], label: str,
                    builder: Callable, limit: int | None = None) -> list[Batch]:
        rows_of = {e["RowKey"]: json.loads(e["payload"]) for e in entities}
        groups = [entities[i:i + limit] for i in range(0, len(entities), limit)] if limit else [entities]
        batches = []
        for group in groups:
            def size(es):
                return builder([rows_of[e["RowKey"]] for e in es], message_id="X" * 64, timestamp=SIZE_STAMP,
                               source=self.source)
            for part in fit(group, size, self.max_bytes):
                number = len(batches) + 1
                rows = [rows_of[e["RowKey"]] for e in part]
                batches.append(Batch(
                    data_type, f"{label}-{number:02d}", table, partition, part,
                    lambda message_id, ts, rows=rows: builder(rows, message_id=message_id, timestamp=ts, source=self.source)))
        return batches

    def batches(self, ts: datetime) -> list[Batch]:
        """All batches of one interval, sent or not, read from that interval's partition only."""
        partition = partition_of(ts)
        stamp = f"{self.prefix}-{ts:%Y%m%d-%H%M}"
        result = []
        readings = sorted(self.store.query_partition("readings", partition), key=lambda e: e["RowKey"])
        by_feeder: dict[str, list[dict]] = {}
        for entity in readings:
            by_feeder.setdefault(self.feeder_of[entity["RowKey"]], []).append(entity)
        for feeder in sorted(by_feeder):
            result += self._batches_of("readings", "readings", partition, by_feeder[feeder], f"{stamp}-{feeder}-RD",
                                       cimxml.readings_xml, MAX_METERS)
        feeder_rows = sorted(self.store.query_partition("feeder", partition), key=lambda e: e["RowKey"])
        if feeder_rows:
            result += self._batches_of("feeder-readings", "feeder", partition, feeder_rows, f"{stamp}-FDR", cimxml.feeder_xml)
        events = sorted(self.store.query_partition("events", partition),
                        key=lambda e: (json.loads(e["payload"])["occurredAt"], e["RowKey"]))
        if events:
            result += self._batches_of("events", "events", partition, events, f"{stamp}-EVT", cimxml.events_xml)
        return result

    def run(self, generated_until: datetime, now: datetime) -> PushResult:
        """Sends the generated intervals from the cursor, oldest first, at most max_intervals per run."""
        result = PushResult(cursor=self.cursor())
        ts = result.cursor
        while ts < generated_until and result.intervals < self.max_intervals:
            if not self._push_interval(ts, now, result):
                break
            ts += self.step
            put_json(self.store, "push", "cursor", {"next": cimxml.iso(ts)})
            result.intervals += 1
            result.cursor = ts
        put_json(self.store, "push", "last", {
            "at": cimxml.iso(now), "intervals": result.intervals, "batchesSent": result.batches_sent,
            "rowsSent": result.rows_sent, "cursor": cimxml.iso(result.cursor), "failure": result.failure,
            "batches": result.sent[-20:]})
        return result

    def _push_interval(self, ts: datetime, now: datetime, result: PushResult) -> bool:
        for batch in self.batches(ts):
            if batch.sent:
                continue
            body = batch.build(batch.batch_id, now)
            outcome = self.sender.send(batch.data_type, body, self.request_id())
            result.largest_bytes = max(result.largest_bytes, len(body))
            result.sent.append({"batchId": batch.batch_id, "dataType": batch.data_type, "rows": len(batch.entities),
                                "bytes": len(body), "status": outcome.status, "attempts": outcome.attempts})
            if not outcome.accepted:
                result.failure = f"{batch.batch_id}: HTTP {outcome.status} {outcome.error}".strip()
                return False
            stamped = [{**e, "sentAt": cimxml.iso(now)} for e in batch.entities]
            write_partition(self.store, batch.table, batch.partition, stamped)
            result.batches_sent += 1
            result.rows_sent += len(stamped)
        return True


@dataclass
class CustomerResult:
    snapshot_id: str
    part_count: int
    parts_sent: int = 0
    largest_bytes: int = 0
    failure: str = ""
    parts: list[dict] = field(default_factory=list)


class CustomerPusher:
    def __init__(self, dataset: Dataset, sender: HttpSender, source: str = HES_ID, snapshot_prefix: str = "MDMS-JW",
                 max_bytes: int = MAX_BYTES, request_id: Callable[[], str] = lambda: str(uuid.uuid4())):
        self.sender, self.source, self.prefix = sender, source, snapshot_prefix
        self.max_bytes, self.request_id = max_bytes, request_id
        self.dataset = dataset

    def customers(self, data_time: datetime) -> list:
        """The customers with the bills as of the data time (T-97): the `billing_periods` months before the month of the
        data time, paid as of its day; arrearsAmount and daysPastDue as of that day. A bill of the same month has the
        same amount and payment whatever the data time. The generator's customers are not changed."""
        return self.dataset.customers_at(data_time)

    def parts(self, data_time: datetime, scenario: Scenario | None) -> list[list[dict]]:
        customers = recent_notices(self.customers(data_time), data_time)  # before the patches: a scenario's lastNoticeAt wins
        customers = scenario.apply_to_customers(customers, data_time.date()) if scenario else customers
        by_feeder: dict[str, list[dict]] = {}
        for customer in customers:
            by_feeder.setdefault(customer.feeder_id, []).append(customer.transport())

        def size(rows):
            return cimxml.customers_xml(rows, snapshot_id="X" * 64, timestamp=SIZE_STAMP, source=self.source,
                                        part_number=99, part_count=99)
        parts = []
        for feeder in sorted(by_feeder):
            parts += fit(by_feeder[feeder], size, self.max_bytes)
        return parts

    def run(self, data_time: datetime, scenario: Scenario | None, now: datetime, store: Store | None = None) -> CustomerResult:
        parts = self.parts(data_time, scenario)
        result = CustomerResult(f"{self.prefix}-{data_time:%Y%m%d-%H%M}-SNAP", len(parts))
        for number, rows in enumerate(parts, start=1):
            body = cimxml.customers_xml(rows, snapshot_id=result.snapshot_id, timestamp=now, source=self.source,
                                        part_number=number, part_count=len(parts))
            outcome = self.sender.send("customers", body, self.request_id())
            result.largest_bytes = max(result.largest_bytes, len(body))
            result.parts.append({"partNumber": number, "customers": len(rows), "bytes": len(body),
                                 "status": outcome.status, "attempts": outcome.attempts})
            if not outcome.accepted:
                result.failure = f"part {number}/{len(parts)}: HTTP {outcome.status} {outcome.error}".strip()
                break
            result.parts_sent += 1
        if store is not None:
            put_json(store, "push", "customers", {"at": cimxml.iso(now), "snapshotId": result.snapshot_id,
                                                  "partCount": result.part_count, "partsSent": result.parts_sent,
                                                  "failure": result.failure, "parts": result.parts})
        return result
