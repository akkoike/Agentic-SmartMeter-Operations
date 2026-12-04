"""Unit tests of the proposal pull and the status screen of the mock HES/MDMS (T-16; F-206, F-207, F-209)."""

import datetime as dt
import json
from urllib.parse import parse_qs, urlparse

import pytest
from fastapi.testclient import TestClient

from ama17_data import generate
from ama17_mock.app import create_app
from ama17_mock.pull import THEFT_CASE, ProposalPuller, RateLimiter, ground_truth, received_proposals
from ama17_mock.simulate import Simulator
from ama17_mock.store import MemoryStore, put_json

NOW = dt.datetime(2026, 11, 2, 1, 10, tzinfo=dt.timezone.utc)


class StubProposalApi:
    """I-05/I-06 as specified in spec 7.4/7.5: published proposals, ack with If-Match and a new ETag per change."""

    def __init__(self, proposals):
        self.items = {p["proposalId"]: {**p, "status": "published", "etag": '"1"'} for p in proposals}
        self.calls, self.acks = [], []

    def __call__(self, method, url, body, headers):
        self.calls.append((method, url, headers))
        parsed = urlparse(url)
        if method == "GET":
            limit = int(parse_qs(parsed.query)["limit"][0])
            published = [{k: v for k, v in p.items() if k != "status"} for p in self.items.values()
                         if p["status"] == "published"][:limit]
            return 200, {}, json.dumps({"items": published, "nextCursor": None}).encode()
        proposal_id = parsed.path.split("/")[-2]
        item = self.items[proposal_id]
        if headers.get("If-Match") != item["etag"]:
            return 412, {}, b""
        answer = json.loads(body)
        item["status"] = answer["status"]
        item["etag"] = f'"{int(item["etag"].strip(chr(34))) + 1}"'
        self.acks.append((proposal_id, answer))
        return 200, {"ETag": item["etag"]}, b""


def proposal(n: int, meter: str = "MTR-0002", kind: str = "LOW_CREDIT_NOTICE") -> dict:
    return {"proposalId": f"PRP-20261102-{n:06d}", "agent": "PREPAID_LIFECYCLE", "autonomyLevel": "L3",
            "proposalType": kind, "target": {"customerId": "CUS-X", "meterId": meter},
            "approvedBy": "approver01@contoso.example", "approvedAt": "2026-11-02T01:05:00Z"}


class FakeClock:
    def __init__(self):
        self.t = 0.0

    def __call__(self):
        return self.t

    def sleep(self, seconds):
        self.t += seconds


def puller(store, api, truth=lambda m: None, per_minute=40):
    clock = FakeClock()
    limiter = RateLimiter(per_minute, clock=clock, sleep=clock.sleep)
    return ProposalPuller(store, api, "https://apim.example/v1", "key", truth, limiter=limiter), clock


def test_pulls_published_proposals_and_answers_received_then_the_result():
    api = StubProposalApi([proposal(1), proposal(2)])
    store = MemoryStore()
    p, _ = puller(store, api)
    result = p.run(NOW)
    assert (result.fetched, result.received, result.reported, result.failures) == (2, 2, 2, [])
    assert [(pid, a["status"]) for pid, a in api.acks] == [
        ("PRP-20261102-000001", "received"), ("PRP-20261102-000001", "executed"),
        ("PRP-20261102-000002", "received"), ("PRP-20261102-000002", "executed")]
    assert all(a["reportedBy"] == "MOCK-HES-JW" and a["reportedAt"] == "2026-11-02T01:10:00Z" for _, a in api.acks)
    get = api.calls[0]
    assert get[0] == "GET" and "status=published" in get[1]
    assert get[2]["Ocp-Apim-Subscription-Key"] == "key" and get[2]["X-Request-Id"]
    assert len(received_proposals(store)) == 2
    assert p.run(NOW).fetched == 0  # answered proposals are no longer published


def test_one_pull_takes_at_most_20_proposals():
    api = StubProposalApi([proposal(n) for n in range(45)])
    p, _ = puller(MemoryStore(), api)
    fetched = [p.run(NOW).fetched for _ in range(3)]
    assert fetched == [20, 20, 5]
    assert all("limit=20" in url for method, url, _ in api.calls if method == "GET")


def test_requests_stay_within_the_rate_limit():
    api = StubProposalApi([proposal(n) for n in range(20)])
    store = MemoryStore()
    p, clock = puller(store, api, per_minute=40)
    times = []
    original = p.request
    p.request = lambda *a: times.append(clock()) or original(*a)
    result = p.run(NOW)
    assert result.requests == 41 == len(times)
    assert max(sum(1 for t in times if start <= t < start + 60) for start in times) <= 40
    assert clock() >= 60  # the 41st call waited for the window to move


def test_theft_case_results_follow_the_ground_truth(small_config, library):
    dataset = generate(small_config)
    tampered = next(m.meter_id for m in dataset.topology.meters if m.tampered)
    legit_low = next(m.meter_id for m in dataset.topology.meters if m.legit_low)
    api = StubProposalApi([proposal(1, tampered, THEFT_CASE), proposal(2, legit_low, THEFT_CASE),
                           proposal(3, "MTR-0001", THEFT_CASE), proposal(4, "MTR-9999", THEFT_CASE)])
    p, _ = puller(MemoryStore(), api, ground_truth(dataset, None))
    p.run(NOW)
    results = {pid: a["status"] for pid, a in api.acks if a["status"] != "received"}
    assert results == {"PRP-20261102-000001": "executed", "PRP-20261102-000002": "failed",
                       "PRP-20261102-000003": "failed", "PRP-20261102-000004": "failed"}


def test_s3_makes_mtr_0001_a_positive(small_config, library):
    dataset = generate(small_config)
    scenario = library.build("S3_theft", dataset.config.end, small_config.seed)
    api = StubProposalApi([proposal(1, "MTR-0001", THEFT_CASE)])
    p, _ = puller(MemoryStore(), api, ground_truth(dataset, scenario))
    p.run(NOW)
    assert api.acks[-1][1]["status"] == "executed"


def test_a_rejected_ack_is_recorded_and_the_result_is_not_sent():
    api = StubProposalApi([proposal(1)])
    api.items["PRP-20261102-000001"]["etag"] = '"9"'
    api_items_etag = '"1"'

    def stale(method, url, body, headers):  # the list still shows the old ETag
        status, h, b = api(method, url, body, headers)
        if method == "GET":
            data = json.loads(b)
            for item in data["items"]:
                item["etag"] = api_items_etag
            b = json.dumps(data).encode()
        return status, h, b

    store = MemoryStore()
    p, _ = puller(store, stale)
    result = p.run(NOW)
    assert result.received == 0 and result.failures == ["PRP-20261102-000001 received: HTTP 412"]
    assert api.acks == []
    assert received_proposals(store)[0]["acks"][0]["httpStatus"] == 412


def test_network_errors_do_not_stop_the_job():
    def broken(method, url, body, headers):
        raise OSError("reset")

    p, _ = puller(MemoryStore(), broken)
    assert p.run(NOW).failures == ["GET proposals: HTTP 0"]


def test_screen_shows_send_history_and_received_proposals_in_english_with_utc_and_ist(simulator):
    sim: Simulator = simulator()
    put_json(sim.store, "push", "last", {"at": "2026-11-02T01:00:00Z", "intervals": 1, "batchesSent": 5,
                                          "rowsSent": 2044, "cursor": "2026-11-02T00:15:00Z", "failure": "",
                                          "batches": [{"batchId": "HES-JW-20261102-0000-FD-01-RD-01",
                                                       "dataType": "readings", "rows": 500, "bytes": 519734,
                                                       "status": 202, "attempts": 1}]})
    put_json(sim.store, "push", "customers", {"at": "2026-11-02T01:00:00Z", "snapshotId": "MDMS-JW-20261102-0100-SNAP",
                                              "partCount": 4, "partsSent": 4, "failure": "", "parts": []})
    api = StubProposalApi([proposal(1)])
    p, _ = puller(sim.store, api)
    p.run(NOW)
    page = TestClient(create_app(sim, now=lambda: NOW)).get("/").text
    assert "Send history" in page and "Received proposals" in page
    assert "HES-JW-20261102-0000-FD-01-RD-01" in page and "MDMS-JW-20261102-0100-SNAP: 4/4 parts" in page
    assert "PRP-20261102-000001" in page and "LOW_CREDIT_NOTICE" in page and "executed (HTTP 200)" in page
    assert "2026-11-02 01:10 UTC / 2026-11-02 06:40 IST" in page


def test_screen_without_history_says_so(simulator):
    page = TestClient(create_app(simulator(), now=lambda: NOW)).get("/").text
    assert "Nothing sent yet." in page and "No proposals received yet." in page
