"""hespull: proposal pull of the mock HES/MDMS (F-206, F-207; spec 7.4, 7.5; 04 D-66 (a)).

Every run (5 minutes) fetches at most 20 published proposals, answers `received` and then the result (`executed` or
`failed`) with If-Match. No device is controlled. A theft case candidate (THEFT_CASE_CANDIDATE, agent A-02; S3 and S7)
is answered from the ground truth of the generator: `executed` when the meter really is tampered (inspection confirmed
it), `failed` when it is not (a false positive), so the conversion rate can be computed (02-spec success indicators).
Other proposals are answered `executed`. Requests are spaced so the job stays well inside APIM's 60 calls per minute,
which it shares with hespush (same subscription).
"""

import json
import time
import uuid
from collections import deque
from dataclasses import dataclass, field
from datetime import datetime
from typing import Callable

from ama17_data.generator import Dataset
from ama17_data.scenario import Scenario

from .cimxml import iso
from .sender import Request
from .store import Store

HES_ID = "MOCK-HES-JW"
THEFT_CASE = "THEFT_CASE_CANDIDATE"
MAX_ITEMS = 20
REQUESTS_PER_MINUTE = 40  # APIM allows 60 per minute per subscription; hespush uses the rest
PROPOSALS = ("proposals", "p")  # table and partition of the received proposals (shown on the screen)


class RateLimiter:
    """At most `per_minute` calls in any 60-second window (sleeps before a call when needed)."""

    def __init__(self, per_minute: int = REQUESTS_PER_MINUTE, clock: Callable[[], float] = time.monotonic,
                 sleep: Callable[[float], None] = time.sleep):
        self.per_minute, self.clock, self.sleep = per_minute, clock, sleep
        self.calls: deque[float] = deque()

    def wait(self) -> None:
        now = self.clock()
        while self.calls and now - self.calls[0] >= 60:
            self.calls.popleft()
        if len(self.calls) >= self.per_minute:
            self.sleep(60 - (now - self.calls[0]))
            now = self.clock()
            while self.calls and now - self.calls[0] >= 60:
                self.calls.popleft()
        self.calls.append(now)


def ground_truth(dataset: Dataset, scenario: Scenario | None) -> Callable[[str], bool | None]:
    """True when the meter is tampered (generator ground truth or the active scenario lowers its metering)."""
    tampered = {m.meter_id for m in dataset.topology.meters if m.tampered}
    if scenario is not None:
        tampered |= set(scenario.metered)
    known = {m.meter_id for m in dataset.topology.meters}
    return lambda meter_id: (meter_id in tampered) if meter_id in known else None


@dataclass
class PullResult:
    fetched: int = 0
    received: int = 0
    reported: int = 0
    requests: int = 0
    failures: list[str] = field(default_factory=list)


class ProposalPuller:
    def __init__(self, store: Store, request: Request, base_url: str, subscription_key: str,
                 truth: Callable[[str], bool | None], source: str = HES_ID, limiter: RateLimiter | None = None,
                 max_items: int = MAX_ITEMS, request_id: Callable[[], str] = lambda: str(uuid.uuid4())):
        self.store, self.request, self.base_url, self.key = store, request, base_url.rstrip("/"), subscription_key
        self.truth, self.source, self.max_items, self.request_id = truth, source, max_items, request_id
        self.limiter = limiter or RateLimiter()

    def _call(self, result: PullResult, method: str, path: str, body: dict | None = None,
              etag: str | None = None) -> tuple[int, dict, bytes]:
        self.limiter.wait()
        result.requests += 1
        headers = {"Ocp-Apim-Subscription-Key": self.key, "X-Request-Id": self.request_id(), "Accept": "application/json"}
        data = None
        if body is not None:
            data = json.dumps(body).encode("utf-8")
            headers["Content-Type"] = "application/json"
        if etag:
            headers["If-Match"] = etag
        try:
            return self.request(method, f"{self.base_url}/{path}", data, headers)
        except OSError as exc:
            return 0, {}, type(exc).__name__.encode()

    def outcome(self, proposal: dict) -> tuple[str, str]:
        if proposal.get("proposalType") == THEFT_CASE:
            truth = self.truth((proposal.get("target") or {}).get("meterId", ""))
            if truth:
                return "executed", "Inspection confirmed tampering (mock HES, ground truth)"
            if truth is None:
                return "failed", "Meter not found in the mock HES"
            return "failed", "Inspection found no tampering (mock HES, ground truth)"
        return "executed", "Executed in the mock HES (no device control)"

    def _save(self, record: dict) -> None:
        table, partition = PROPOSALS
        self.store.submit(table, partition, [{"PartitionKey": partition, "RowKey": record["proposalId"],
                                              "json": json.dumps(record)}])

    def run(self, now: datetime) -> PullResult:
        result = PullResult()
        status, _, body = self._call(result, "GET", f"proposals?status=published&limit={self.max_items}")
        if status != 200:
            result.failures.append(f"GET proposals: HTTP {status}")
            return result
        items = (json.loads(body or b"{}").get("items") or [])[: self.max_items]
        result.fetched = len(items)
        for item in items:
            record = {"proposalId": item["proposalId"], "proposal": item, "pulledAt": iso(now), "acks": []}
            etag = item.get("etag")
            for status_name, note in (("received", "Received"), self.outcome(item)):
                answer = {"status": status_name, "reportedAt": iso(now), "reportedBy": self.source, "note": note}
                code, headers, _ = self._call(result, "POST", f"proposals/{item['proposalId']}/ack", answer, etag)
                record["acks"].append({**answer, "httpStatus": code})
                if code not in (200, 201, 202, 204):
                    result.failures.append(f"{item['proposalId']} {status_name}: HTTP {code}")
                    break
                etag = headers.get("ETag") or headers.get("etag") or etag
                if status_name == "received":
                    result.received += 1
                else:
                    result.reported += 1
            self._save(record)
        return result


def received_proposals(store: Store, limit: int = 50) -> list[dict]:
    """Proposals pulled so far, newest first (for the screen)."""
    table, partition = PROPOSALS
    records = [json.loads(e["json"]) for e in store.query_partition(table, partition)]
    return sorted(records, key=lambda r: (r["pulledAt"], r["proposalId"]), reverse=True)[:limit]
