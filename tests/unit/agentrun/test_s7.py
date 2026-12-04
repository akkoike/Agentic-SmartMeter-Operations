"""Unit tests of the S7 high-loss area investigation in the runner (T-68; 03 D-65, 04 D-67 (c), D-29; FR-09, FR-10,
FR-15): top N candidates in the get_area_candidates order with an area summary, peerRatio only for trigger=manual,
L2 (one by one) whatever the confidence, and the run span links the proposals."""

import sys
from dataclasses import replace

import pytest
from conftest import GOLD_DAY, REPO, StubAgent, draft, make_catalog, theft_row
from test_runner import _exporter, request, theft_reply

from ama17_agentrun.memory import MemoryGoldReader, MemoryLakehouse, MemoryProposalStore
from ama17_agentrun.ports import Catalog, MeterInfo
from ama17_agentrun.prefilter import area_top, theft_candidates
from ama17_agentrun.rules import load_policy
from ama17_agentrun.tools import Tools


def low_peer_rows(n: int = 10) -> list[dict]:
    """TR-01 (MTR-0001..0010): peerRatio below 0.7 with area loss and nothing else, so a candidate in S7 only. The
    score falls with the meter number; MTR-0004 and MTR-0005 tie on the score and differ in peerRatio."""
    rows = [theft_row(i, ratio=1.0, peer=0.2 + i / 100, zone=0.31, score=1 - i / 20) for i in range(1, n + 1)]
    if n >= 5:
        rows[3]["score"] = rows[4]["score"] = 0.82
        rows[3]["peerRatio"], rows[4]["peerRatio"] = 0.5, 0.3
    return rows


def generator_area():
    """The generator's data (small configuration, as in test_tools): TR-02 is a hotspot with 12 tampered meters."""
    sys.path.insert(0, str(REPO / "src" / "data"))
    from ama17_data import GeneratorConfig, generate

    dataset = generate(replace(GeneratorConfig(), days=7, feeders=1, transformers_per_feeder=2, meters_per_transformer=50))
    kwh: dict[str, float] = {}
    for batch in dataset.iter_intervals():
        for r in batch.readings:
            kwh[r["meterId"]] = kwh.get(r["meterId"], 0.0) + (r["importKWh"] or 0.0)
    meters = [m for m in dataset.topology.meters if m.transformer_id == "TR-02"]
    rows = []
    for m in meters:
        others = [kwh[o.meter_id] for o in meters if o.meter_id != m.meter_id]
        peer = kwh[m.meter_id] / (sum(others) / len(others))
        score = max(0.0, 1 - peer) * 0.5 + min(1.0, max(0.0, 0.3 - 0.10) * 5) * 0.2
        rows.append({"meterId": m.meter_id, "transformerId": "TR-02", "date": GOLD_DAY, "tamperEvents": 0,
                     "consumptionRatio": 1.0, "peerRatio": peer, "zoneLossRate": 0.3, "score": score})
    catalog = Catalog({m.meter_id: MeterInfo(m.meter_id, f"CUS-{i:06X}", m.transformer_id, m.feeder_id)
                       for i, m in enumerate(dataset.topology.meters)})
    return rows, catalog, {m.meter_id for m in meters if m.tampered}, {m.meter_id for m in meters if m.legit_low}


def with_prefilter(settings, **changes):
    return replace(settings, prefilter=settings.prefilter | changes)


# ---- top N and the area summary -----------------------------------------------------------------------------------

def test_area_top_is_a_setting_capped_at_20(settings):
    assert area_top(settings) == 15  # config/agents.json prefilter.areaTop
    assert area_top(with_prefilter(settings, areaTop=50)) == 20 and area_top(with_prefilter(settings, areaTop=0)) == 1


def test_manual_area_launch_passes_only_the_top_n_with_an_area_summary(make_runner, settings):
    agent = StubAgent(theft_reply)
    reader = MemoryGoldReader(make_catalog_tr01(), theft_features=low_peer_rows())
    runner = make_runner(agent=agent, reader=reader, settings_=with_prefilter(settings, areaTop=4))
    result = runner.launch(request(trigger="manual", target={"assetId": "TR-01"}, correlation="S7:TR-01:1:x"))
    assert result.counts | {"candidates": 4, "executed": 4} == result.counts
    sent = sorted(c["message"]["target"]["meterId"] for c in agent.calls)
    # get_area_candidates order: score high first, then the lower peerRatio (MTR-0005 before MTR-0004)
    assert sent == ["MTR-0001", "MTR-0002", "MTR-0003", "MTR-0005"]
    area = {c["message"]["target"]["meterId"]: c["message"]["facts"]["area"] for c in agent.calls}
    assert area["MTR-0001"] == {"assetId": "TR-01", "date": "2026-11-02", "metersInArea": 10, "zoneLossRate": 0.31,
                                "candidatesInArea": 10, "top": 4, "passedToAgent": 4,
                                "signCounts": {"areaLoss": 10, "lowPeerRatio": 10}, "rank": 1}
    assert area["MTR-0005"]["rank"] == 4
    assert result.record["notRunAboveTop"] == ["MTR-0004", "MTR-0006", "MTR-0007", "MTR-0008", "MTR-0009", "MTR-0010"]
    assert all(len(c["message"]["facts"]) == 10 for c in agent.calls)  # one meter's facts and the summary, not the area
    assert "MTR-0006" not in str([c["message"] for c in agent.calls])


def test_tool_and_prefilter_use_the_same_order(settings):
    rows = low_peer_rows()
    data = MemoryLakehouse(make_catalog_tr01(), theft_features=rows)
    top = Tools(data, data, load_policy()).call("get_area_candidates", {"assetId": "TR-01", "top": "4"})
    pre = theft_candidates(MemoryGoldReader(make_catalog_tr01(), theft_features=rows), GOLD_DAY, {"assetId": "TR-01"},
                           with_prefilter(settings, areaTop=4), manual=True)
    assert [r["meterId"] for r in top["rows"]] == [c.target["meterId"] for c in pre.candidates]


def test_s7_on_a_hotspot_puts_the_labelled_meters_in_the_candidates(settings):
    """FR-10 / 03 R-23: with the generator's data the 12 tampered meters of the hotspot are all among the S7 candidates
    (top 15); a legitimately low household may also be a candidate (a negative, counted as a false positive)."""
    rows, catalog, tampered, legit_low = generator_area()
    pre = theft_candidates(MemoryGoldReader(catalog, theft_features=rows), GOLD_DAY, {"assetId": "TR-02"}, settings, manual=True)
    chosen = {c.target["meterId"] for c in pre.candidates}
    assert len(tampered) == 12 and tampered <= chosen and len(chosen) <= 15
    assert chosen - tampered <= legit_low  # any extra candidate is a legitimate low consumer, never a normal meter
    precision = len(chosen & tampered) / len(chosen)
    assert precision >= 12 / 15
    daily = theft_candidates(MemoryGoldReader(catalog, theft_features=rows), GOLD_DAY, {"assetId": "TR-02"}, settings, manual=False)
    assert daily.candidates == []  # peerRatio alone never makes a candidate outside S7


# ---- peerRatio only for trigger=manual ----------------------------------------------------------------------------

@pytest.mark.parametrize("trigger, target", [("daily", None), ("alert", {"assetId": "TR-01"}), ("alert", {"meterId": "MTR-0001"})])
def test_no_peer_ratio_only_candidate_without_a_person(make_runner, trigger, target):
    agent = StubAgent(theft_reply)
    runner = make_runner(agent=agent, reader=MemoryGoldReader(make_catalog_tr01(), theft_features=low_peer_rows()))
    assert runner.launch(request(trigger=trigger, target=target, correlation=f"{trigger}-1")).counts["candidates"] == 0
    assert agent.calls == []


# ---- L2 whatever the confidence, and the run span links the proposals -----------------------------------------------

def test_s7_candidates_are_l2_one_by_one_even_at_high_confidence(make_runner):
    proposals = MemoryProposalStore()
    reply = lambda a, m, attempt: {"proposals": [draft("THEFT_CASE_CANDIDATE", {"meterId": m["target"]["meterId"]},  # noqa: E731
                                                       value=m["facts"]["score"], confidence=0.99)]}
    _exporter.clear()
    result = make_runner(agent=StubAgent(reply), reader=MemoryGoldReader(make_catalog_tr01(), theft_features=low_peer_rows(3)),
                         proposals=proposals).launch(request(trigger="manual", target={"assetId": "TR-01"}, correlation="S7:TR-01:2:x"))
    assert result.counts["registered"] == 3
    for p in proposals.ledger.values():
        assert (p["autonomyLevel"], p["approvalMode"], p["status"], p["trigger"]) == ("L2", "single", "pending_review", "manual")
        assert p["confidence"] == 0.99 and p["correlationId"] == "S7:TR-01:2:x"
    spans = [s for s in _exporter.get_finished_spans() if s.name == "ama17.run"]
    linked = {pid for s in spans for pid in str(s.attributes.get("ama17.proposal_ids", "")).split(",") if pid}
    assert linked == set(proposals.ledger)


def test_launch_and_run_log_lines_link_the_area_to_its_proposals(make_runner, caplog):
    """3h-s7.ps1 -Verify reads these lines (logs are kept; spans are sampled). IDs and counts only."""
    import json as _json
    import logging

    proposals = MemoryProposalStore()
    caplog.set_level(logging.INFO, logger="ama17.agentrun")
    make_runner(agent=StubAgent(theft_reply), reader=MemoryGoldReader(make_catalog_tr01(), theft_features=low_peer_rows(3)),
                proposals=proposals).launch(request(trigger="manual", target={"assetId": "TR-01"}, correlation="S7:TR-01:3:x"))
    lines = [r.getMessage() for r in caplog.records]
    (launch,) = [_json.loads(m.split(" ", 1)[1]) for m in lines if m.startswith("ama17.launch ")]
    runs = [_json.loads(m.split(" ", 1)[1]) for m in lines if m.startswith("ama17.run ")]
    assert launch["target"] == {"assetId": "TR-01"} and launch["trigger"] == "manual" and launch["counts"]["executed"] == 3
    assert launch["notRunAboveTop"] == [] and launch["dataTime"] == "2026-11-03T06:00:00Z"
    assert {r["target"]["meterId"] for r in runs} == {"MTR-0001", "MTR-0002", "MTR-0003"}
    assert {p for r in runs for p in r["proposalIds"]} == set(proposals.ledger)
    assert all(r["launchId"] == launch["launchId"] for r in runs)



# ---- 2026-11-07 incident: 12 of 13 runs stopped by the Foundry breaker ------------------------------------------------

class FailingAgent(StubAgent):
    """Answers like theft_reply, but raises for the meters in `fail` (the breaker or 429 to the end)."""

    def __init__(self, fail):
        super().__init__(theft_reply)
        self.fail = set(fail)

    def invoke(self, agent, prompt, conversation_id=None):
        import json as _json

        from ama17_agentrun.resilience import CircuitOpen

        if _json.loads(prompt)["target"]["meterId"] in self.fail:
            raise CircuitOpen("foundry: circuit open after 5 failures in a row")
        return super().invoke(agent, prompt, conversation_id)


def test_failed_runs_give_their_slots_back_and_the_area_can_be_run_again(make_runner, settings):
    from ama17_agentrun.memory import MemoryRunStore

    runs, proposals = MemoryRunStore(), MemoryProposalStore()
    reader = MemoryGoldReader(make_catalog_tr01(), theft_features=low_peer_rows(5))
    fail = {"MTR-0001", "MTR-0003", "MTR-0004", "MTR-0005"}
    first = make_runner(agent=FailingAgent(fail), reader=reader, runs=runs, proposals=proposals).launch(
        request(trigger="manual", target={"assetId": "TR-01"}, correlation="S7:TR-01:a:x"))
    assert first.counts | {"executed": 5, "failed": 4, "slotsReleased": 4, "registered": 1} == first.counts
    assert len(runs.rows("quota-runs|A-02|2026-11-03")) == 1  # only the run that got an answer keeps its slot
    agent = StubAgent(theft_reply)
    second = make_runner(agent=agent, reader=reader, runs=runs, proposals=proposals).launch(
        request(trigger="manual", target={"assetId": "TR-01"}, correlation="S7:TR-01:b:x"))
    # MTR-0002 already has an open theft candidate: not run again; the four failed meters run now
    assert sorted(c["message"]["target"]["meterId"] for c in agent.calls) == sorted(fail)
    assert second.record["openProposal"] == ["MTR-0002"] and second.counts["registered"] == 4
    assert len(runs.rows("quota-runs|A-02|2026-11-03")) == 5


def test_a_run_that_got_an_answer_keeps_its_slot(make_runner):
    from ama17_agentrun.memory import MemoryRunStore

    runs = MemoryRunStore()
    broken = StubAgent(lambda a, m, attempt: "not json at all")  # answered, but the output is unusable
    result = make_runner(agent=broken, reader=MemoryGoldReader(make_catalog_tr01(), theft_features=low_peer_rows(2)),
                         runs=runs).launch(request(trigger="manual", target={"assetId": "TR-01"}, correlation="S7:TR-01:c:x"))
    assert result.counts["slotsReleased"] == 0 and len(runs.rows("quota-runs|A-02|2026-11-03")) == 2


# ---- 2026-11-08 incident: a launch that failed with HTTP 500 kept the slots it had taken -------------------------------

class BreakingRunStore:
    """A MemoryRunStore whose Table fails (circuit open) after `ok` slot inserts, like the daily A-02 launch of T-39."""

    def __init__(self, ok: int):
        from ama17_agentrun.memory import MemoryRunStore

        self.inner, self.ok = MemoryRunStore(), ok

    def insert(self, pk, rk, entity):
        from ama17_agentrun.resilience import CircuitOpen

        if pk.startswith("quota-runs|"):
            if self.ok <= 0:
                raise CircuitOpen("table-runs: circuit open after 5 failures in a row")
            self.ok -= 1
        return self.inner.insert(pk, rk, entity)

    def __getattr__(self, name):
        return getattr(self.inner, name)


def test_a_launch_that_fails_while_taking_slots_gives_them_back(make_runner):
    from ama17_agentrun.resilience import CircuitOpen

    runs, agent = BreakingRunStore(ok=3), StubAgent(theft_reply)
    reader = MemoryGoldReader(make_catalog_tr01(), theft_features=low_peer_rows(5))
    with pytest.raises(CircuitOpen):
        make_runner(agent=agent, reader=reader, runs=runs).launch(
            request(trigger="manual", target={"assetId": "TR-01"}, correlation="S7:TR-01:e:x"))
    assert agent.calls == [] and runs.rows("quota-runs|A-02|2026-11-03") == []
    assert runs.get("correlation", "S7:TR-01:e:x")["status"] == "failed"
    runs.ok = 99  # the Table is back: the next launch of the same data day is not skipped by quota
    second = make_runner(agent=agent, reader=reader, runs=runs).launch(
        request(trigger="manual", target={"assetId": "TR-01"}, correlation="S7:TR-01:f:x"))
    assert second.counts | {"candidates": 5, "executed": 5, "skippedByQuota": 0, "registered": 5} == second.counts


def test_a_failed_launch_keeps_the_slots_of_runs_that_got_an_answer(make_runner):
    """Only unanswered runs give their slot back: a run the agent answered was charged (model calls)."""
    from ama17_agentrun import runner as runner_module

    runs = BreakingRunStore(ok=99)
    reader = MemoryGoldReader(make_catalog_tr01(), theft_features=low_peer_rows(3))
    r = make_runner(agent=StubAgent(theft_reply), reader=reader, runs=runs)
    original = runner_module.Runner._run

    def run_or_stop(self, request_, candidate, *args):
        if candidate.target["meterId"] == "MTR-0002":
            raise KeyboardInterrupt  # not caught by _run: the launch stops
        return original(self, request_, candidate, *args)

    with pytest.MonkeyPatch.context() as mp:
        mp.setattr(runner_module.Runner, "_run", run_or_stop)
        with pytest.raises(KeyboardInterrupt):
            r.launch(request(trigger="manual", target={"assetId": "TR-01"}, correlation="S7:TR-01:g:x"))
    # MTR-0001 and MTR-0003 were answered and keep their slots; the stopped run gives its slot back
    assert len(runs.rows("quota-runs|A-02|2026-11-03")) == 2


def test_a02_runs_two_at_a_time(make_runner, settings):
    assert settings.agent("A-02").parallelism == 2 and settings.parallelism == 4
    agent = StubAgent(theft_reply, delay=0.05)
    make_runner(agent=agent, reader=MemoryGoldReader(make_catalog_tr01(), theft_features=low_peer_rows(8))).launch(
        request(trigger="manual", target={"assetId": "TR-01"}, correlation="S7:TR-01:d:x"))
    assert len(agent.calls) == 8 and agent.max_active == 2

def make_catalog_tr01():
    return make_catalog()
