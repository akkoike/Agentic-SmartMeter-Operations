"""Unit tests of the high-loss areas and the S7 launch of the review screen (T-68; 03 D-65, 04 D-67 (c), D-47, D-48;
FR-09, FR-10, FR-15, FR-17). The S7 theft candidates go to the proposal API logic of T-26 in the same process."""

import json
import re
from concurrent.futures import Future
from datetime import datetime, timezone

import pytest
from fastapi.testclient import TestClient
from test_review import APPROVER, STRANGER, VIEWER, VIGILANCE, InProcessApi, LedgerView, proposal, signed_in

from ama17_propapi.clock import FixedClock
from ama17_propapi.ledger import MemoryLedger
from ama17_propapi.service import ProposalService
from ama17_review.app import create_app
from ama17_review.areas import MemoryRuns, investigations, latest_reconciliation

# S7 is started by Vigilance (E) only (04 D-86 (c)). Head-end (B) and the field office (C) may look at /theft.
ADMIN = VIGILANCE
FIELD = signed_in("Field.Dispatcher", oid="22222222-3333-4444-5555-666666666666", upn="field01@contoso.example")
NOW = datetime(2026, 11, 3, 7, 0, tzinfo=timezone.utc)
S7 = f"S7:TR-05:20261103T050000Z:{ADMIN['x-ms-client-principal-id']}"


def a01(day: str, finished: str, exceeded, rates, launch="L-1") -> dict:
    record = {"goldDate": day, "assets": len(rates), "thresholdExceeded": exceeded, "deteriorated": [], "lossRates": rates}
    return {"PartitionKey": f"launch|{day}", "RowKey": launch, "kind": "launch", "agent": "A-01", "trigger": "daily",
            "status": "done", "dataTime": "2026-11-03T06:00:00Z", "startedAt": finished, "finishedAt": finished,
            "target": "{}", "correlationId": f"pl-{day}:A-01", "record": json.dumps(record), "candidates": 0}


RUNS = [
    a01("2026-11-01", "2026-11-02T06:01:00Z", ["TR-09"], {"TR-09": 0.30}, "L-OLD"),
    a01("2026-11-02", "2026-11-03T06:01:00Z", ["FD-01", "TR-04", "TR-05"],
        {"TR-04": 0.3412, "TR-05": 0.3301, "FD-01": 0.2204, "TR-01": 0.0651}, "L-20261103-A01"),
    {"PartitionKey": "launch|2026-11-03", "RowKey": "L-20261103-S7", "kind": "launch", "agent": "A-02", "trigger": "manual",
     "status": "done", "dataTime": "2026-11-03T05:00:00Z", "startedAt": "2026-11-03T05:00:00Z", "target": '{"assetId": "TR-05"}',
     "correlationId": S7, "candidates": 13, "executed": 13, "skippedByQuota": 0, "registered": 12, "rejectedByGuardrail": 1,
     "record": json.dumps({"meters": 50, "matched": 13, "notRunAboveTop": [], "area": {"assetId": "TR-05", "top": 15}})},
]


class StubLauncher:
    def __init__(self, reply=(200, {"status": "done", "counts": {"candidates": 13, "registered": 13}}), finish=True):
        self.reply, self.finish, self.bodies = reply, finish, []

    def busy(self, asset_id):
        return False

    def start(self, asset_id, body):
        self.bodies.append(body)
        future = Future()
        if self.finish:
            future.set_result(self.reply)
        return future


def s7_candidate(n: int, confidence: float) -> dict:
    p = proposal(n, "THEFT_CASE_CANDIDATE", "L2", "single", correlationId=S7, trigger="manual")
    p.update(agentId="A-02", agent="THEFT_PATTERN", target={"meterId": f"MTR-{n:04d}"}, confidence=confidence, messages=[])
    return p


@pytest.fixture
def env():
    ledger = MemoryLedger()
    for p in (s7_candidate(154, 0.99), s7_candidate(151, 0.35), proposal(1)):
        ledger.add(p)
    api = InProcessApi(ProposalService(ledger, FixedClock(NOW)))
    launcher = StubLauncher()
    app = create_app(LedgerView(ledger), api, now=lambda: NOW, runs=MemoryRuns(RUNS), launcher=launcher)
    return TestClient(app), ledger, api, launcher


def pid(n):
    return f"PRP-20261103-{n:012X}"


# ---- the list ---------------------------------------------------------------------------------------------------------

def test_latest_reconciliation_and_investigations_from_the_run_records():
    recon = latest_reconciliation(MemoryRuns(RUNS).launches())
    assert recon.gold_date == "2026-11-02" and recon.exceeded == ["FD-01", "TR-04", "TR-05"] and recon.launch_id == "L-20261103-A01"
    running = [{"PartitionKey": "correlation", "RowKey": "S7:TR-04:20261103T065900Z:x", "status": "running", "at": "2026-11-03T06:59:00+00:00"}]
    found = investigations(MemoryRuns(RUNS).launches(), running)
    assert [(i.asset_id, i.status) for i in found] == [("TR-04", "running"), ("TR-05", "done")]
    assert found[1].counts == {"candidates": 13, "executed": 13, "skippedByQuota": 0, "registered": 12, "rejectedByGuardrail": 1}


def test_areas_page_is_english_with_utc_and_ist(env):
    client, _, _, _ = env
    page = client.get("/theft", headers=FIELD).text
    for text in ("High-loss areas", "Gold day 2026-11-02", "34.1%", "33.0%", "22.0%", "3 areas over the threshold",
                 "2026-11-03 06:00 UTC / 2026-11-03 11:30 IST", "synthetic demo data", "estimate", "one by one (L2)",
                 "registered 12", "Investigations (S7)", "correlationId=S7%3ATR-05"):
        assert text in page, text
    assert page.index("TR-04") < page.index("TR-05") < page.index("FD-01")  # highest loss first
    assert "6.5%" not in page  # TR-01 is below the threshold: not listed
    assert not re.search(r"[\u3040-\u30ff\u4e00-\u9fff]", page)  # no Japanese on the screen


@pytest.mark.parametrize("headers", [FIELD, APPROVER])
def test_only_vigilance_sees_the_start_button(env, headers):
    client, _, _, _ = env
    assert "Start investigation" not in client.get("/theft", headers=headers).text
    page = client.get("/theft", headers=ADMIN).text
    assert page.count("Start investigation (S7)") == 2  # TR-04 and TR-05; a feeder is investigated per transformer
    assert 'action="/theft/areas/TR-04/investigate"' in page and 'action="/theft/areas/FD-01/investigate"' not in page


# ---- the launch ----------------------------------------------------------------------------------------------------

@pytest.mark.parametrize("headers, status", [({}, 401), (STRANGER, 403), (VIEWER, 403), (APPROVER, 403), (FIELD, 403)])
def test_only_vigilance_can_start_an_investigation(env, headers, status):
    client, _, _, launcher = env
    response = client.post("/theft/areas/TR-04/investigate", headers=headers, follow_redirects=False)
    assert response.status_code == status and launcher.bodies == []


def test_the_old_urls_lead_to_the_theft_page(env):
    client, _, _, launcher = env
    assert client.get("/areas", headers=ADMIN, follow_redirects=False).headers["location"] == "/theft"
    response = client.post("/areas/TR-04/investigate", headers=ADMIN, follow_redirects=False)
    assert response.status_code == 307 and response.headers["location"] == "/theft/areas/TR-04/investigate"
    assert client.post("/areas/TR-04/investigate", headers=ADMIN).status_code == 200 and len(launcher.bodies) == 1


def test_admin_starts_s7_with_a_fixed_c3_request(env):
    client, _, _, launcher = env
    response = client.post("/theft/areas/TR-04/investigate", headers=ADMIN, follow_redirects=False,
                           data={"agent": "A-01", "trigger": "daily", "assetId": "TR-01", "dataTime": "2020-01-01T00:00:00Z"})
    assert response.status_code == 303
    (body,) = launcher.bodies
    oid = ADMIN["x-ms-client-principal-id"]
    assert body == {"agent": "A-02", "trigger": "manual", "target": {"assetId": "TR-04"},
                    "correlationId": f"S7:TR-04:20261103T070000Z:{oid}", "dataTime": "2026-11-03T07:00:00Z"}
    assert "vigilance01" not in body["correlationId"]  # object ID only (D-48)
    page = client.get(response.headers["location"], headers=ADMIN).text
    assert "13 candidates, 13 proposals waiting for one-by-one approval" in page


def test_data_time_follows_the_data_clock_when_it_runs_ahead(env):
    client, ledger, api, _ = env
    launcher = StubLauncher()
    ahead = [dict(r, dataTime="2026-11-03T10:00:00Z") if r["agent"] == "A-01" else r for r in RUNS]
    app = create_app(LedgerView(ledger), api, now=lambda: NOW, runs=MemoryRuns(ahead), launcher=launcher)
    TestClient(app).post("/theft/areas/TR-04/investigate", headers=ADMIN, follow_redirects=False)
    assert launcher.bodies[0]["dataTime"] == "2026-11-03T10:00:00Z"  # accelerated mode (D-10)


@pytest.mark.parametrize("asset, status", [("TR-01", 404), ("TR-09", 404), ("FD-01", 400), ("XX-04", 400)])
def test_only_transformers_over_the_threshold_in_the_latest_record(env, asset, status):
    client, _, _, launcher = env
    assert client.post(f"/theft/areas/{asset}/investigate", headers=ADMIN, follow_redirects=False).status_code == status
    assert launcher.bodies == []


def test_a_running_investigation_is_not_started_twice(env):
    client, ledger, api, _ = env
    launcher = StubLauncher()
    running = RUNS + [{"PartitionKey": "correlation", "RowKey": "S7:TR-04:20261103T065900Z:x", "status": "running",
                       "at": "2026-11-03T06:59:00+00:00"}]
    app = create_app(LedgerView(ledger), api, now=lambda: NOW, runs=MemoryRuns(running), launcher=launcher)
    assert TestClient(app).post("/theft/areas/TR-04/investigate", headers=ADMIN, follow_redirects=False).status_code == 409
    assert launcher.bodies == []


def test_a_long_launch_returns_at_once_and_keeps_running(env):
    client, ledger, api, _ = env
    launcher = StubLauncher(finish=False)  # the runner takes minutes (13 runs, 4 at a time)
    app = create_app(LedgerView(ledger), api, now=lambda: NOW, runs=MemoryRuns(RUNS), launcher=launcher, launch_wait=0.05)
    response = TestClient(app).post("/theft/areas/TR-04/investigate", headers=ADMIN, follow_redirects=False)
    assert response.status_code == 303 and "started" in response.headers["location"] and len(launcher.bodies) == 1


def test_runner_refusal_is_shown(env):
    client, ledger, api, _ = env
    launcher = StubLauncher(reply=(429, {"status": "rate_limited"}))
    app = create_app(LedgerView(ledger), api, now=lambda: NOW, runs=MemoryRuns(RUNS), launcher=launcher)
    response = TestClient(app).post("/theft/areas/TR-04/investigate", headers=ADMIN)
    assert "was not run: HTTP 429" in response.text


def test_without_a_launcher_the_areas_are_shown_but_not_started(env):
    _, ledger, api, _ = env
    client = TestClient(create_app(LedgerView(ledger), api, now=lambda: NOW, runs=MemoryRuns(RUNS)))
    assert "Launch not configured" in client.get("/theft", headers=ADMIN).text
    assert client.post("/theft/areas/TR-04/investigate", headers=ADMIN).status_code == 503


# ---- S7 candidates are approved one by one (L2, whatever the confidence) ----------------------------------------------

def test_s7_candidates_are_one_by_one_and_bulk_is_403(env):
    client, ledger, api, _ = env
    page = client.get(f"/theft?status=all&correlationId={S7}", headers=ADMIN).text
    assert "2 proposals" in page and page.count("One by one") == 2 and 'name="ids"' not in page
    response = client.post("/bulk-approve", headers=ADMIN,
                           data={"group": "A-02", "ids": [pid(154), pid(151)], "reason": "Looks right.", f"etag_{pid(154)}": '"1"'})
    assert response.status_code == 403 and api.calls == []  # the screen refuses; nothing goes to the proposal API
    # Even with the key, the right role and a forged bulk request, the proposal API refuses (confidence 0.99 does not matter).
    status, reply = api.decide(pid(154), {"decision": "approve", "reason": "bulk", "approvalMode": "bulk",
                                          "operator": {"objectId": ADMIN["x-ms-client-principal-id"], "upn": "a@b",
                                                       "actingRole": "Vigilance.Approver"}}, '"1"')
    assert status == 403 and ledger.get(pid(154)).proposal["status"] == "pending_review"
    response = client.post(f"/theft/proposals/{pid(154)}/decision", headers=ADMIN, follow_redirects=False,
                           data={"decision": "approve", "reason": "Seal checked on site plan.", "etag": '"1"'})
    assert response.status_code == 303 and ledger.get(pid(154)).proposal["status"] == "published"
    assert ledger.get(pid(154)).proposal["approvedBy"]["approvalMode"] == "single"


@pytest.mark.parametrize("headers", [APPROVER, FIELD])
def test_roles_that_only_look_at_theft_cannot_decide_it(env, headers):
    client, ledger, api, _ = env
    assert client.get(f"/theft/proposals/{pid(151)}", headers=headers).status_code == 200
    response = client.post(f"/theft/proposals/{pid(151)}/decision", headers=headers,
                           data={"decision": "reject", "reason": "Vacant house.", "etag": '"1"'})
    assert response.status_code == 403 and api.calls == [] and ledger.get(pid(151)).proposal["status"] == "pending_review"


def test_vigilance_decides_and_the_record_names_the_person_and_the_role(env):
    client, ledger, api, _ = env
    client.post(f"/theft/proposals/{pid(151)}/decision", headers=ADMIN,
                data={"decision": "reject", "reason": "Vacant house.", "etag": '"1"'})
    assert api.calls[-1][1]["operator"]["upn"] == "vigilance01@contoso.example"
    assert api.calls[-1][1]["operator"]["actingRole"] == "Vigilance.Approver"
    assert ledger.get(pid(151)).proposal["status"] == "rejected"
