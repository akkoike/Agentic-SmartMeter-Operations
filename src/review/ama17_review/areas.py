"""High-loss areas and the S7 investigation (T-68; 03 D-65, 04 D-67 (c), D-33, D-47, D-48).

The list is the reconciliation record of A-01 (L4: recorded without approval): the latest daily A-01 launch in the
runner's Table `runs` carries the Gold day, the loss rate of every area and the areas over the absolute threshold
(`thresholdExceeded`). The screen reads it with its managed identity (Storage Table Data Reader), read only.

An administrator starts the investigation of one transformer: POST /runs of the closed runner (agent A-02,
trigger manual, target assetId) through the VNet integration and the runner's private endpoint, with the function
key from Key Vault (`agentrun-review-key`). The runner picks the top N candidates and gives A-02 those and an area
summary only; every theft candidate is L2 (approved one by one). A launch can take longer than the 230 seconds an HTTP
request may stay open in front of Azure Functions, so the request runs in the background and the screen shows the
launch from `runs` once it is recorded."""

import json
import logging
import re
import threading
import urllib.error
import urllib.request
from concurrent.futures import Future, ThreadPoolExecutor
from dataclasses import dataclass, field
from datetime import datetime, timezone

TRANSFORMER = re.compile(r"^TR-\d{2}$")
CORRELATION_PREFIX = "S7"
log = logging.getLogger("ama17.review")


def parse_time(value) -> datetime | None:
    if value is None or value == "":
        return None
    if isinstance(value, datetime):
        return value if value.tzinfo else value.replace(tzinfo=timezone.utc)
    try:
        t = datetime.fromisoformat(str(value).replace("Z", "+00:00"))
    except ValueError:
        return None
    return t if t.tzinfo else t.replace(tzinfo=timezone.utc)


def _json(value, default):
    if isinstance(value, (dict, list)):
        return value
    try:
        return json.loads(value) if value else default
    except (TypeError, ValueError):
        return default


@dataclass
class Reconciliation:
    """The latest A-01 record: Gold day, loss rate per area, areas over the threshold and deteriorated areas."""
    launch_id: str
    data_time: datetime
    gold_date: str
    loss_rates: dict[str, float]
    exceeded: list[str]
    deteriorated: list[str]


@dataclass
class Investigation:
    """One S7 launch (A-02, trigger manual, target assetId) as the runner recorded it, or still running."""
    asset_id: str
    correlation_id: str
    status: str  # running | done | duplicate | rate_limited | failed
    started_at: datetime | None
    launch_id: str = ""
    counts: dict = field(default_factory=dict)
    record: dict = field(default_factory=dict)


def latest_reconciliation(launches: list[dict]) -> Reconciliation | None:
    best = None
    for row in launches:
        if row.get("agent") != "A-01" or row.get("status") != "done":
            continue
        record = _json(row.get("record"), {})
        if not record.get("goldDate"):
            continue
        key = (record["goldDate"], str(row.get("finishedAt") or row.get("startedAt") or ""))
        if best is None or key > best[0]:
            best = (key, row, record)
    if best is None:
        return None
    _, row, record = best
    return Reconciliation(launch_id=str(row.get("RowKey", "")), data_time=parse_time(row.get("dataTime")) or datetime.now(timezone.utc),
                          gold_date=record["goldDate"], loss_rates={k: float(v) for k, v in record.get("lossRates", {}).items()},
                          exceeded=list(record.get("thresholdExceeded", [])), deteriorated=list(record.get("deteriorated", [])))


def investigations(launches: list[dict], running: list[dict]) -> list[Investigation]:
    """S7 launches, newest first: the launch rows of A-02 with trigger manual and an area target, and the correlation
    rows of S7 launches the runner has not finished yet."""
    out, finished = [], set()
    for row in launches:
        target = _json(row.get("target"), {})
        if row.get("agent") != "A-02" or row.get("trigger") != "manual" or "assetId" not in target:
            continue
        finished.add(row.get("correlationId"))
        counts = {k: row.get(k) for k in ("candidates", "executed", "skippedByQuota", "registered", "rejectedByGuardrail")
                  if row.get(k) is not None}
        out.append(Investigation(target["assetId"], str(row.get("correlationId", "")), str(row.get("status", "")),
                                 parse_time(row.get("startedAt")), str(row.get("RowKey", "")), counts, _json(row.get("record"), {})))
    for row in running:
        correlation = str(row.get("RowKey", ""))
        parts = correlation.split(":")
        if correlation in finished or len(parts) < 3 or parts[0] != CORRELATION_PREFIX or row.get("status") != "running":
            continue
        out.append(Investigation(parts[1], correlation, "running", parse_time(row.get("at")), str(row.get("launchId", ""))))
    return sorted(out, key=lambda i: i.started_at or datetime.min.replace(tzinfo=timezone.utc), reverse=True)


def correlation_id(asset_id: str, at: datetime, object_id: str) -> str:
    """S7:<asset>:<UTC time>:<object ID of the administrator> (C3 pattern; the object ID only, never the UPN; D-48)."""
    return f"{CORRELATION_PREFIX}:{asset_id}:{at.astimezone(timezone.utc):%Y%m%dT%H%M%SZ}:{object_id}"


def run_request(asset_id: str, data_time: datetime, correlation: str) -> dict:
    """C3 of the S7 launch. Agent, trigger and the kind of target are fixed here, never taken from the browser."""
    return {"agent": "A-02", "trigger": "manual", "target": {"assetId": asset_id}, "correlationId": correlation,
            "dataTime": data_time.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")}


class MemoryRuns:
    """The runner's Table `runs` for the unit tests and the local preview."""

    def __init__(self, rows=()):
        self.rows = list(rows)

    def launches(self) -> list[dict]:
        return [r for r in self.rows if str(r.get("PartitionKey", "")).startswith("launch|")]

    def running(self) -> list[dict]:
        return [r for r in self.rows if r.get("PartitionKey") == "correlation"
                and str(r.get("RowKey", "")).startswith(CORRELATION_PREFIX + ":")]


class TableRuns:
    """Table `runs` of stama17devins002 with the app's managed identity (read only)."""

    def __init__(self, table_endpoint: str, credential, max_rows: int = 5000):
        from azure.data.tables import TableClient

        self.table = TableClient(endpoint=table_endpoint, table_name="runs", credential=credential)
        self.max_rows = max_rows

    def _query(self, flt: str) -> list[dict]:
        rows = []
        for entity in self.table.query_entities(flt):
            rows.append(dict(entity))
            if len(rows) >= self.max_rows:
                break
        return rows

    def launches(self) -> list[dict]:
        return self._query("PartitionKey ge 'launch|' and PartitionKey lt 'launch}' and (agent eq 'A-01' or agent eq 'A-02')")

    def running(self) -> list[dict]:
        return self._query(f"PartitionKey eq 'correlation' and RowKey ge '{CORRELATION_PREFIX}:' and RowKey lt '{CORRELATION_PREFIX};'")


class RunnerClient:
    """POST /runs of the runner with its function key from Key Vault (04 D-47). No retry: the runner answers a
    repeated correlationId as a duplicate, and a launch that outlives the request keeps running in the runner."""

    def __init__(self, base_url: str, key_provider, timeout: float = 600.0):
        self.base_url, self.key_provider, self.timeout = base_url.rstrip("/"), key_provider, timeout

    def launch(self, body: dict) -> tuple[int, dict]:
        request = urllib.request.Request(f"{self.base_url}/runs", data=json.dumps(body).encode("utf-8"), method="POST",
                                         headers={"Content-Type": "application/json", "x-functions-key": self.key_provider()})
        try:
            with urllib.request.urlopen(request, timeout=self.timeout) as response:
                return response.status, json.loads(response.read() or b"{}")
        except urllib.error.HTTPError as error:
            try:
                return error.code, json.loads(error.read() or b"{}")
            except json.JSONDecodeError:
                return error.code, {"error": f"HTTP {error.code}"}
        except (urllib.error.URLError, TimeoutError, ConnectionError) as error:
            return 504, {"error": f"no answer from the runner ({type(error).__name__}); the launch may still be running"}


class BackgroundLauncher:
    """Runs RunnerClient.launch in a thread so that the page does not wait for the whole launch. One launch per area at
    a time in this process; the runner's quotas and the correlationId protect across processes."""

    def __init__(self, client, workers: int = 2):
        self.client = client
        self.pool = ThreadPoolExecutor(max_workers=workers, thread_name_prefix="s7")
        self.inflight: dict[str, Future] = {}
        self.lock = threading.Lock()

    def busy(self, asset_id: str) -> bool:
        with self.lock:
            future = self.inflight.get(asset_id)
            return future is not None and not future.done()

    def start(self, asset_id: str, body: dict) -> Future | None:
        with self.lock:
            future = self.inflight.get(asset_id)
            if future is not None and not future.done():
                return None
            future = self.pool.submit(self._launch, body)
            self.inflight[asset_id] = future
            return future

    def _launch(self, body: dict) -> tuple[int, dict]:
        status, reply = self.client.launch(body)
        log.info("S7 launch %s answered %s %s", body.get("correlationId"), status, reply.get("status") or reply.get("error", ""))
        return status, reply
