"""Window launches (T-20; 04 D-66 (f)①): AQ-03 fires once per time window and the runner reads the meters itself."""

import json

from conftest import DATA_TIME, StubAgent, cus, make_catalog, prepaid_draft, prepaid_row

from ama17_agentrun.alerts import MAX_WINDOW_TARGETS, FreshPrepaidReader, handle_window
from ama17_agentrun.memory import MemoryGoldReader, MemoryProposalStore

WINDOW = json.dumps({"agent": "A-03", "rule": "AQ-03", "correlationId": "AQ-03-202611030600",
                     "dataTime": DATA_TIME.isoformat()}).encode()


class Source:
    def __init__(self, rows=(), error: Exception | None = None):
        self.rows, self.error, self.calls = list(rows), error, 0

    def low_credit(self, threshold):
        self.calls += 1
        if self.error:
            raise self.error
        return [r for r in self.rows if r["balance"] <= threshold]


def gold(*numbers, balance=500.0, daily_cost=50.0) -> MemoryGoldReader:
    """Gold as of the last daily run: every prepaid meter well funded (10 days left)."""
    rows = [dict(prepaid_row(n, balance=balance, days_left=balance / daily_cost), dailyCost=daily_cost) for n in numbers]
    return MemoryGoldReader(make_catalog(), prepaid_status=rows)


def low(n: int, balance: float) -> dict:
    return {"meterId": f"MTR-{n:04d}", "balance": balance, "balanceAt": "2026-11-03T05:45:00Z"}


def notice_reply(agent, message, attempt):
    facts = message["facts"]
    return {"proposals": [prepaid_draft("LOW_CREDIT_NOTICE", int(facts["meterId"][-4:]), balance=facts["balance"])]}


def test_window_launches_each_low_credit_meter_with_the_balance_from_the_eventhouse(make_runner):
    agent, proposals = StubAgent(notice_reply), MemoryProposalStore()
    runner = make_runner(agent=agent, reader=gold(2, 3), proposals=proposals)
    status, body = handle_window(WINDOW, runner, Source([low(2, 80.0), low(3, 300.0)]))
    assert status == 200 and body["meters"] == 1 and set(body["launches"]) == {"MTR-0002"}
    launch = body["launches"]["MTR-0002"]
    assert launch["httpStatus"] == 200 and launch["counts"]["registered"] == 1
    facts = agent.calls[0]["message"]["facts"]
    assert facts["balance"] == 80.0 and abs(facts["daysLeft"] - 1.6) < 1e-9  # 80 / 50 per day, not Gold's 10 days
    assert facts["allowedProposalTypes"] == ["LOW_CREDIT_NOTICE"]
    proposal = proposals.by_status("pending_review")[0]
    assert proposal["trigger"] == "alert" and proposal["correlationId"] == "AQ-03-202611030600:MTR-0002"
    assert proposal["target"] == {"customerId": cus(2), "meterId": "MTR-0002"}


def test_window_does_not_change_the_shared_runner(make_runner):
    agent = StubAgent(notice_reply)
    runner = make_runner(agent=agent, reader=gold(2))
    status, body = handle_window(WINDOW, runner, Source([low(2, 80.0)]))
    assert status == 200 and agent.calls
    assert runner.reader.prepaid_status()[0]["balance"] == 500.0  # other launches still read Gold unchanged


def test_window_takes_the_lowest_balances_up_to_the_limit(make_runner):
    numbers = range(1, MAX_WINDOW_TARGETS + 3)
    status, body = handle_window(WINDOW, make_runner(reader=gold(*numbers)), Source([low(n, 100.0 - n) for n in numbers]))
    assert status == 200 and body["meters"] == MAX_WINDOW_TARGETS + 2 and body["skippedOverWindowLimit"] == 2
    assert set(body["launches"]) == {f"MTR-{n:04d}" for n in range(3, MAX_WINDOW_TARGETS + 3)}


def test_the_same_window_runs_once(make_runner):
    agent = StubAgent(notice_reply)
    runner, source = make_runner(agent=agent, reader=gold(2)), Source([low(2, 80.0)])
    handle_window(WINDOW, runner, source)
    status, body = handle_window(WINDOW, runner, source)
    assert status == 200 and body["launches"]["MTR-0002"]["status"] == "duplicate" and len(agent.calls) == 1


def test_window_without_low_credit_meters_runs_nothing(make_runner):
    agent = StubAgent(notice_reply)
    status, body = handle_window(WINDOW, make_runner(agent=agent, reader=gold(2)), Source([low(2, 250.0)]))
    assert (status, body["meters"], body["launches"], agent.calls) == (200, 0, {}, [])


def test_bad_window_requests_and_source_failures(make_runner):
    runner = make_runner(reader=gold(2))
    good = {"agent": "A-03", "rule": "AQ-03", "correlationId": "w-1", "dataTime": "2026-11-03T06:00:00Z"}
    for change in ({"agent": "A-02"}, {"rule": "AQ-01"}, {"correlationId": ""}, {"dataTime": "2026-11-03T06:00:00"},
                   {"target": {"meterId": "MTR-0002"}}):
        assert handle_window(json.dumps(good | change).encode(), runner, Source())[0] == 400, change
    assert handle_window(b"", runner, Source())[0] == 400
    status, body = handle_window(WINDOW, runner, Source(error=RuntimeError("eventhouse down")))
    assert status == 500 and "eventhouse" not in json.dumps(body)


def test_fresh_reader_overlays_only_the_given_meters():
    reader = FreshPrepaidReader(gold(2, 3), {"MTR-0002": low(2, 40.0)})
    rows = {r["meterId"]: r for r in reader.prepaid_status()}
    assert rows["MTR-0002"]["balance"] == 40.0 and rows["MTR-0002"]["daysLeft"] == 0.8
    assert rows["MTR-0003"]["balance"] == 500.0 and rows["MTR-0003"]["daysLeft"] == 10.0
    assert reader.catalog().known({"meterId": "MTR-0002"})
