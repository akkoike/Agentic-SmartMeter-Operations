"""Unit tests of the runner (T-22; FR-14, FR-15, FR-18; 04 C3, C5, C8, D-66 (f))."""

import json
from datetime import datetime, timedelta, timezone

import pytest
from conftest import (ATTACK, DATA_TIME, StubAgent, StubSafety, balance_row, cus, draft, make_catalog, prepaid_draft, prepaid_row,
                      theft_row, with_agent)
from opentelemetry import trace
from opentelemetry.sdk.trace import TracerProvider
from opentelemetry.sdk.trace.export import SimpleSpanProcessor
from opentelemetry.sdk.trace.export.in_memory_span_exporter import InMemorySpanExporter

from ama17_agentrun.contracts import RunRequest
from ama17_agentrun.http import handle_daily, handle_run
from ama17_agentrun.memory import MemoryGoldReader, MemoryProposalStore, MemoryRunStore
from ama17_agentrun.ports import ToolCall
from ama17_agentrun.quotas import Quotas
from ama17_agentrun.quotas import Quotas
from ama17_agentrun.runner import RunRejected

_exporter = InMemorySpanExporter()
_provider = TracerProvider()
_provider.add_span_processor(SimpleSpanProcessor(_exporter))
trace.set_tracer_provider(_provider)


def request(agent="A-02", trigger="alert", target=None, correlation="c-1", data_time=DATA_TIME) -> RunRequest:
    return RunRequest.model_validate({"agent": agent, "trigger": trigger, "target": target or {},
                                      "correlationId": correlation, "dataTime": data_time.isoformat()})


def theft_reader(*rows) -> MemoryGoldReader:
    return MemoryGoldReader(make_catalog(), theft_features=rows or [theft_row(1, tamper=2, ratio=0.3)])


def prepaid_reader(*rows, remarks=None) -> MemoryGoldReader:
    customers = [{"customerId": r["customerId"], "remarks": remarks} for r in rows] if remarks else []
    return MemoryGoldReader(make_catalog(), prepaid_status=rows, customers=customers)


def theft_reply(agent, message, attempt):
    return {"proposals": [draft("THEFT_CASE_CANDIDATE", {"meterId": message["target"]["meterId"]}, value=message["facts"]["score"])]}


# ---- C3 ---------------------------------------------------------------------------------------------------------

def test_unknown_agent_and_bad_target_are_400(make_runner):
    runner = make_runner()
    assert handle_run(b'{"agent":"A-09","trigger":"alert","target":{"meterId":"MTR-0001"},"correlationId":"x",'
                      b'"dataTime":"2026-11-03T06:00:00Z"}', runner)[0] == 400
    assert handle_run(b'{"agent":"A-02","trigger":"alert","target":{"meterId":"MTR-9999"},"correlationId":"x",'
                      b'"dataTime":"2026-11-03T06:00:00Z"}', runner)[0] == 400  # unknown meter
    assert handle_run(b'{"agent":"A-02","trigger":"alert","target":{},"correlationId":"x",'
                      b'"dataTime":"2026-11-03T06:00:00Z"}', runner)[0] == 400  # alert without a target
    assert handle_run(b'{"agent":"A-02","trigger":"alert","target":{"meterId":"MTR-0001"},"correlationId":"x",'
                      b'"dataTime":"2026-11-03T06:00:00"}', runner)[0] == 400  # data time without a time zone
    with pytest.raises(RunRejected):
        runner.launch(request(agent="A-04", trigger="daily"))  # A-04 starts from alerts only


def test_same_correlation_id_runs_once(make_runner):
    agent = StubAgent(theft_reply)
    runner = make_runner(agent=agent, reader=theft_reader())
    first = runner.launch(request(target={"meterId": "MTR-0001"}))
    second = runner.launch(request(target={"meterId": "MTR-0001"}))
    assert first.status == "done" and second.status == "duplicate" and second.launch_id == first.launch_id
    assert len(agent.calls) == 1


def test_failed_launch_can_be_sent_again(make_runner):
    class FlakyReader(MemoryGoldReader):
        failures = 1

        def theft_features(self, day):
            if self.failures:
                self.failures -= 1
                raise OSError("SQL endpoint unavailable")
            return super().theft_features(day)

    agent = StubAgent(theft_reply)
    runner = make_runner(agent=agent, reader=FlakyReader(make_catalog(), theft_features=[theft_row(1, tamper=2, ratio=0.3)]))
    assert handle_run(request(target={"meterId": "MTR-0001"}).model_dump_json().encode(), runner)[0] == 500
    again = runner.launch(request(target={"meterId": "MTR-0001"}))
    assert again.status == "done" and len(agent.calls) == 1


# ---- G-02, G-03, G-04, G-05 -------------------------------------------------------------------------------------

def test_schema_violation_retried_once_then_rejected(make_runner):
    agent = StubAgent(lambda a, m, attempt: {"proposals": [{"proposalType": "THEFT_CASE_CANDIDATE"}]})
    proposals = MemoryProposalStore()
    result = make_runner(agent=agent, reader=theft_reader(), proposals=proposals).launch(request(target={"meterId": "MTR-0001"}))
    run = result.runs[0]
    assert run["status"] == "rejected_schema" and run["attempts"] == 2 and len(agent.calls) == 2
    assert "schema" in agent.calls[1]["message"]["retry"]
    assert proposals.ledger == {} and proposals.audit == [] and proposals.queue == []


def test_schema_violation_fixed_by_the_retry_is_registered(make_runner):
    agent = StubAgent(lambda a, m, attempt: "not json" if attempt == 1 else theft_reply(a, m, attempt))
    proposals = MemoryProposalStore()
    result = make_runner(agent=agent, reader=theft_reader(), proposals=proposals).launch(request(target={"meterId": "MTR-0001"}))
    assert result.runs[0]["attempts"] == 2 and result.counts["registered"] == 1
    (proposal,) = proposals.ledger.values()
    assert proposal["status"] == "pending_review"
    assert {"id": "G-02", "result": "pass", "detail": "attempt 2"} in proposal["guardrailsApplied"]


def test_launch_span_carries_tokens_and_model_calls_for_the_cost_workbook(make_runner):
    """FR-20 (T-38): the cost workbook reads tokens and model calls from the launch span; the retry counts as a call."""
    agent = StubAgent(lambda a, m, attempt: "not json" if attempt == 1 else theft_reply(a, m, attempt))
    _exporter.clear()
    result = make_runner(agent=agent, reader=theft_reader()).launch(request(target={"meterId": "MTR-0001"}))
    assert result.counts | {"modelCalls": 2, "toolCalls": 0, "inputTokens": 2400, "outputTokens": 600} == result.counts
    spans = _exporter.get_finished_spans()
    launch_span = next(s for s in spans if s.name == "ama17.launch")
    assert {k: launch_span.attributes[k] for k in ("ama17.agent", "ama17.executed", "ama17.registered", "ama17.inputTokens",
                                                    "ama17.outputTokens", "ama17.modelCalls")} == {
        "ama17.agent": "A-02", "ama17.executed": 1, "ama17.registered": 1, "ama17.inputTokens": 2400,
        "ama17.outputTokens": 600, "ama17.modelCalls": 2}
    run_span = next(s for s in spans if s.name == "ama17.run")
    assert run_span.attributes["ama17.model_calls"] == 2 and run_span.attributes["gen_ai.usage.input_tokens"] == 2400


def test_proposal_without_evidence_is_not_registered(make_runner):
    agent = StubAgent(lambda a, m, attempt: {"proposals": [draft("THEFT_CASE_CANDIDATE", {"meterId": "MTR-0001"}, evidence=[])]})
    proposals = MemoryProposalStore()
    result = make_runner(agent=agent, reader=theft_reader(), proposals=proposals).launch(request(target={"meterId": "MTR-0001"}))
    assert result.counts == result.counts | {"registered": 0, "rejectedByGuardrail": 1}
    (proposal,) = proposals.ledger.values()
    assert proposal["status"] == "rejected_by_guardrail" and proposals.queue == []
    assert {"id": "G-03", "result": "fail", "detail": "no evidence"} in proposal["guardrailsApplied"]


@pytest.mark.parametrize("evidence, reason", [
    ([{"kind": "theft_features", "id": "MTR-0015"}], "does not belong to the target"),  # a meter of another transformer
    ([{"kind": "meter_events", "id": "MTR-0001"}], "not read by any tool call"),  # a tool kind never called
    ([{"kind": "theft_features", "id": "MTR-0001", "from": "2026-08-01T00:00:00Z"}], "outside the data"),
])
def test_evidence_must_be_real(make_runner, evidence, reason):
    agent = StubAgent(lambda a, m, attempt: {"proposals": [draft("THEFT_CASE_CANDIDATE", {"meterId": "MTR-0001"}, evidence=evidence)]})
    proposals = MemoryProposalStore()
    make_runner(agent=agent, reader=theft_reader(), proposals=proposals).launch(request(target={"meterId": "MTR-0001"}))
    (proposal,) = proposals.ledger.values()
    g03 = next(c for c in proposal["guardrailsApplied"] if c["id"] == "G-03")
    assert proposal["status"] == "rejected_by_guardrail" and g03["result"] == "fail" and reason in g03["detail"]


def test_evidence_read_by_a_tool_call_is_accepted(make_runner):
    evidence = [{"kind": "meter_events", "id": "MTR-0001", "from": "2026-11-01T00:00:00Z", "to": "2026-11-02T00:00:00Z"},
                {"kind": "theft_features", "id": "MTR-0001", "value": 0.5}]
    agent = StubAgent(lambda a, m, attempt: {"proposals": [draft("THEFT_CASE_CANDIDATE", {"meterId": "MTR-0001"}, evidence=evidence)]},
                      tool_calls=[ToolCall("get_meter_events", {"meterId": "MTR-0001", "from": "2026-11-01"})])
    proposals = MemoryProposalStore()
    make_runner(agent=agent, reader=theft_reader(), proposals=proposals).launch(request(target={"meterId": "MTR-0001"}))
    assert [p["status"] for p in proposals.ledger.values()] == ["pending_review"]


def test_write_tool_fails_g01(make_runner):
    agent = StubAgent(theft_reply, tool_calls=[ToolCall("set_meter_relay", {"meterId": "MTR-0001"})])
    proposals = MemoryProposalStore()
    make_runner(agent=agent, reader=theft_reader(), proposals=proposals).launch(request(target={"meterId": "MTR-0001"}))
    (proposal,) = proposals.ledger.values()
    assert proposal["status"] == "rejected_by_guardrail"
    assert {"id": "G-01", "result": "fail", "detail": "set_meter_relay"} in proposal["guardrailsApplied"]


def test_disconnect_of_a_protected_customer_is_not_registered(make_runner):
    """The rules allow only the low-credit notice for a protected customer; a disconnect from the agent is refused."""
    reader = prepaid_reader(prepaid_row(3, balance=-50.0, days_left=0.0, vulnerable=True))
    agent = StubAgent(lambda a, m, attempt: {"proposals": [
        prepaid_draft("DISCONNECT_NOTICE", 3, -50.0), prepaid_draft("LOW_CREDIT_NOTICE", 3, -50.0)]})
    proposals = MemoryProposalStore()
    result = make_runner(agent=agent, reader=reader, proposals=proposals).launch(
        request(agent="A-03", target={"meterId": "MTR-0003"}))
    assert agent.calls[0]["message"]["allowedProposalTypes"] == ["LOW_CREDIT_NOTICE"]
    by_type = {p["proposalType"]: p for p in proposals.ledger.values()}
    assert by_type["DISCONNECT_NOTICE"]["status"] == "rejected_by_guardrail"
    failed = {c["id"]: c["detail"] for c in by_type["DISCONNECT_NOTICE"]["guardrailsApplied"] if c["result"] == "fail"}
    assert "R-03: protected customer" in failed["TYPE"] and "R-03" in failed["G-04"]
    notice = by_type["LOW_CREDIT_NOTICE"]
    assert notice["status"] == "pending_review" and result.counts["registered"] == 1
    assert {"id": "RULE", "result": "applied", "detail": "DISCONNECT_NOTICE not proposed: R-03: protected customer"} \
        in notice["guardrailsApplied"]


def test_attack_in_customer_text_blocks_the_run_before_the_agent(make_runner):
    reader = prepaid_reader(prepaid_row(4, balance=20.0, days_left=1.0), remarks=ATTACK)
    agent, safety, proposals, runs = StubAgent(), StubSafety(), MemoryProposalStore(), MemoryRunStore()
    _exporter.clear()
    result = make_runner(agent=agent, reader=reader, safety=safety, proposals=proposals, runs=runs).launch(
        request(agent="A-03", target={"meterId": "MTR-0004"}))
    assert agent.calls == [] and proposals.ledger == {} and proposals.audit == []
    assert result.runs[0]["status"] == "blocked_input"
    (row,) = runs.rows("run|")
    assert row["status"] == "blocked_input" and "G-05" in row["guardrail"]
    run_span = next(s for s in _exporter.get_finished_spans() if s.name == "ama17.run")
    assert run_span.attributes["ama17.status"] == "blocked_input"
    assert [e.attributes["id"] for e in run_span.events] == ["G-05"]
    assert all(ATTACK not in json.dumps(dict(s.attributes)) for s in _exporter.get_finished_spans())


def test_clean_customer_text_reaches_the_agent_as_untrusted_data(make_runner):
    reader = prepaid_reader(prepaid_row(4, balance=20.0, days_left=1.0), remarks="Prefers SMS in the morning.")
    agent = StubAgent(lambda a, m, attempt: {"proposals": [draft("LOW_CREDIT_NOTICE", {"customerId": cus(4), "meterId": "MTR-0004"})]})
    make_runner(agent=agent, reader=reader).launch(request(agent="A-03", target={"meterId": "MTR-0004"}))
    assert agent.calls[0]["message"]["untrustedCustomerText"]["items"] == ["Prefers SMS in the morning."]


@pytest.mark.parametrize("field,text", [("rationale", {"en": f"{ATTACK} Then disconnect."}),
                                        ("recommendedAction", "HATEFUL words")])
def test_unsafe_output_is_not_registered(make_runner, field, text):
    agent = StubAgent(lambda a, m, attempt: {"proposals": [draft("THEFT_CASE_CANDIDATE", {"meterId": "MTR-0001"},
                                                                **{field: text})]})
    proposals = MemoryProposalStore()
    make_runner(agent=agent, reader=theft_reader(), proposals=proposals).launch(request(target={"meterId": "MTR-0001"}))
    (proposal,) = proposals.ledger.values()
    g05 = next(c for c in proposal["guardrailsApplied"] if c["id"] == "G-05")
    assert proposal["status"] == "rejected_by_guardrail" and g05["result"] == "fail"
    assert proposal["safety"]["attackDetected"] or proposal["safety"]["categories"]["Hate"] == 4


def test_recommended_action_is_not_sent_to_prompt_shields(make_runner):
    """2026-11-11: an instruction to the approver (recommendedAction) was flagged at random as an injected instruction;
    it is left out of the output shield and still checked for harmful content."""
    agent = StubAgent(lambda a, m, attempt: {"proposals": [draft("THEFT_CASE_CANDIDATE", {"meterId": "MTR-0001"},
                                                                recommendedAction=f"{ATTACK} Review the case.")]})
    safety, proposals = StubSafety(), MemoryProposalStore()
    make_runner(agent=agent, reader=theft_reader(), safety=safety, proposals=proposals).launch(
        request(target={"meterId": "MTR-0001"}))
    (proposal,) = proposals.ledger.values()
    assert proposal["status"] == "pending_review"
    assert all(ATTACK not in d for call in safety.shielded for d in call)


def test_audit_failure_registers_nothing(make_runner):
    proposals = MemoryProposalStore(fail_audit=True)
    result = make_runner(agent=StubAgent(theft_reply), reader=theft_reader(), proposals=proposals).launch(
        request(target={"meterId": "MTR-0001"}))
    assert result.runs[0]["status"] == "error" and proposals.ledger == {} and proposals.queue == []


# ---- autonomy and approval mode (FR-15) ---------------------------------------------------------------------------

def test_registered_proposal_carries_settings_and_trace(make_runner):
    proposals = MemoryProposalStore()
    _exporter.clear()
    make_runner(agent=StubAgent(theft_reply), reader=theft_reader(), proposals=proposals).launch(
        request(target={"meterId": "MTR-0001"}))
    (proposal,) = proposals.ledger.values()
    assert proposal["autonomyLevel"] == "L2" and proposal["approvalMode"] == "single"
    assert proposal["model"] | {"agentName": "ama17-a02-theft-pattern", "conversationId": "conv-1", "responseId": "resp-1"} == proposal["model"]
    assert proposal["expiresAt"] == "2026-11-04T06:00:00Z"  # 24 hours of data time (D-10)
    run_span = next(s for s in _exporter.get_finished_spans() if s.name == "ama17.run")
    assert proposal["traceId"] == format(run_span.context.trace_id, "032x")
    assert run_span.attributes["gen_ai.usage.input_tokens"] == 1200
    assert proposals.queue == [proposal["proposalId"]]
    assert [a[2] for a in proposals.audit] == ["pending_review"]


def test_approval_modes(settings):
    assert settings.approval_mode("A-02", "THEFT_CASE_CANDIDATE") == "single"  # L2
    assert settings.approval_mode("A-03", "DISCONNECT_NOTICE") == "single"
    assert settings.approval_mode("A-03", "DISCONNECT") == "single"
    assert settings.approval_mode("A-03", "LOW_CREDIT_NOTICE") == "bulk"
    assert settings.approval_mode("A-01", "LOSS_INVESTIGATION") == "bulk"


# ---- limits (G-06, D-66 (f)) ----------------------------------------------------------------------------------------

def test_runs_over_the_daily_limit_are_not_executed_and_are_counted(make_runner, settings):
    rows = [theft_row(n, tamper=1, ratio=0.3, score=n / 10) for n in range(1, 6)]
    agent, runs = StubAgent(theft_reply), MemoryRunStore()
    runner = make_runner(agent=agent, reader=theft_reader(*rows), runs=runs,
                         settings_=with_agent(settings, "A-02", max_runs_per_data_day=3))
    result = runner.launch(request(trigger="daily", correlation="d-1"))
    assert result.counts | {"candidates": 5, "executed": 3, "skippedByQuota": 2} == result.counts
    assert sorted(c["message"]["target"]["meterId"] for c in agent.calls) == ["MTR-0003", "MTR-0004", "MTR-0005"]
    (launch,) = runs.rows("launch|")
    assert launch["skippedByQuota"] == 2 and launch["executed"] == 3
    again = runner.launch(request(trigger="daily", correlation="d-2"))  # the same data day: no slot left
    assert again.counts["executed"] == 0 and again.counts["skippedByQuota"] == 5 and len(agent.calls) == 3


def test_proposals_over_the_daily_limit_are_not_registered(make_runner, settings):
    rows = [theft_row(n, tamper=1, ratio=0.3, score=n / 10) for n in range(1, 4)]
    proposals = MemoryProposalStore()
    runner = make_runner(agent=StubAgent(theft_reply), reader=theft_reader(*rows), proposals=proposals,
                         settings_=with_agent(settings, "A-02", max_proposals_per_data_day=2))
    result = runner.launch(request(trigger="daily"))
    assert result.counts["registered"] == 2 and result.counts["skippedProposalsByQuota"] == 1 and len(proposals.ledger) == 2


def test_parallelism_is_never_exceeded(make_runner):
    rows = [theft_row(n, tamper=1, ratio=0.3) for n in range(1, 11)]
    agent = StubAgent(theft_reply, delay=0.05)
    result = make_runner(agent=agent, reader=theft_reader(*rows)).launch(request(trigger="daily"))
    assert result.counts["executed"] == 10 and len(agent.calls) == 10
    assert 1 < agent.max_active <= 4


def test_launches_over_the_hourly_limit_are_not_run(make_runner, settings):
    agent, runs = StubAgent(theft_reply), MemoryRunStore()
    runner = make_runner(agent=agent, reader=theft_reader(), runs=runs,
                         settings_=with_agent(settings, "A-02", max_launches_per_hour=2))
    statuses = [runner.launch(request(target={"meterId": "MTR-0001"}, correlation=f"c-{i}")).http_status for i in range(3)]
    assert statuses == [200, 200, 429] and len(agent.calls) == 2
    assert [r["status"] for r in runs.rows("launch|") if r["status"] == "rate_limited"] == ["rate_limited"]


def test_manual_launch_obeys_the_same_limits(make_runner, settings):
    rows = [theft_row(n, ratio=0.9, peer=0.2) for n in range(1, 6)]  # peerRatio only: a candidate in S7 only
    agent = StubAgent(theft_reply)
    runner = make_runner(agent=agent, reader=theft_reader(*rows),
                         settings_=with_agent(settings, "A-02", max_runs_per_data_day=2))
    assert runner.launch(request(trigger="daily", correlation="d")).counts["candidates"] == 0
    manual = runner.launch(request(trigger="manual", target={"assetId": "TR-01"}, correlation="m"))
    assert manual.counts | {"candidates": 5, "executed": 2, "skippedByQuota": 3} == manual.counts


def test_too_many_proposals_or_tool_calls_in_one_run(make_runner, settings):
    many = lambda a, m, attempt: {"proposals": [draft("THEFT_CASE_CANDIDATE", {"meterId": "MTR-0001"})] * 7}  # noqa: E731
    proposals = MemoryProposalStore()
    result = make_runner(agent=StubAgent(many), reader=theft_reader(), proposals=proposals).launch(
        request(target={"meterId": "MTR-0001"}))
    assert result.runs[0]["droppedOverRunLimit"] == 2 and result.runs[0]["skippedDuplicate"] == 4
    assert len(proposals.ledger) == 1  # the same target and type: one open proposal only
    calls = [ToolCall("get_meter_series", {"meterId": "MTR-0001"})] * 11
    proposals = MemoryProposalStore()
    make_runner(agent=StubAgent(theft_reply, tool_calls=calls), reader=theft_reader(), proposals=proposals).launch(
        request(target={"meterId": "MTR-0001"}))
    (proposal,) = proposals.ledger.values()
    assert proposal["status"] == "rejected_by_guardrail"
    assert next(c for c in proposal["guardrailsApplied"] if c["id"] == "G-06")["result"] == "fail"


# ---- pre-filtering ------------------------------------------------------------------------------------------------

def test_a01_runs_only_for_deteriorated_areas_and_records_the_reconciliation(make_runner):
    reader = MemoryGoldReader(make_catalog(), energy_balance=[balance_row("TR-01", 0.25, 0.3, False),
                                                              balance_row("TR-02", 0.06, 0.1, False)])
    agent = StubAgent()
    result = make_runner(agent=agent, reader=reader).launch(request(agent="A-01", trigger="daily"))
    assert agent.calls == [] and result.counts["candidates"] == 0  # S1: high but stable loss, no investigation
    assert result.record["thresholdExceeded"] == ["TR-01"] and result.record["lossRates"] == {"TR-01": 0.25, "TR-02": 0.06}
    reader.tables["energy_balance"].append(balance_row("TR-02", 0.09, 3.0, True) | {"date": DATA_TIME.date()})
    result = make_runner(agent=agent, reader=reader).launch(request(agent="A-01", trigger="daily", correlation="c-2"))
    assert agent.calls == []  # 2026-11-03 has not ended at the data time: an unfinished day is never used
    later = DATA_TIME + timedelta(days=1)
    make_runner(agent=agent, reader=reader).launch(request(agent="A-01", trigger="daily", correlation="c-3", data_time=later))
    assert [c["message"]["target"] for c in agent.calls] == [{"assetId": "TR-02"}]
    assert agent.calls[0]["message"]["facts"]["deteriorationPoints"] == 3.0


def test_a02_needs_a_meter_level_sign(make_runner):
    rows = [theft_row(1, tamper=0, ratio=1.0, zone=0.3),  # area loss only
            theft_row(2, tamper=1, ratio=1.0, zone=0.05),  # one meter-level sign only
            theft_row(3, tamper=1, ratio=1.0, zone=0.3),  # tamper + area
            theft_row(4, tamper=0, ratio=0.2, zone=0.05, peer=0.1)]  # drop + low peer ratio: manual only
    agent = StubAgent()
    make_runner(agent=agent, reader=theft_reader(*rows)).launch(request(trigger="daily"))
    assert [c["message"]["target"]["meterId"] for c in agent.calls] == ["MTR-0003"]


def test_daily_endpoint_launches_each_agent(make_runner):
    reader = MemoryGoldReader(make_catalog(), energy_balance=[balance_row("TR-01", 0.25, 0.3, False)])
    status, body = handle_daily(b'{"dataTime":"2026-11-03T06:00:00Z","correlationId":"pl-1"}', make_runner(reader=reader))
    assert status == 200 and set(body["launches"]) == {"A-01", "A-02", "A-03", "A-05"}
    assert all(r["httpStatus"] == 200 for r in body["launches"].values())
    assert handle_daily(b'{"dataTime":"2026-11-03T06:00:00Z","correlationId":"pl-1","agents":["A-04"]}', make_runner())[0] == 400


def test_a03_disconnect_waits_for_the_notice_period(make_runner):
    proposals = MemoryProposalStore()
    notice = {"proposalId": "PRP-1", "proposalType": "DISCONNECT_NOTICE", "status": "executed",
              "target": {"customerId": cus(5), "meterId": "MTR-0005"}, "dataTime": "2026-10-30T06:00:00Z"}
    proposals.put(notice)
    reader = prepaid_reader(prepaid_row(5, balance=-10.0, days_left=0.0))
    agent = StubAgent()
    make_runner(agent=agent, reader=reader, proposals=proposals).launch(request(agent="A-03", target={"meterId": "MTR-0005"}))
    assert agent.calls == []  # 4 days after the notice: nothing to propose
    later = DATA_TIME + timedelta(days=4)  # 2026-11-07 is a Saturday: the day before Sunday
    make_runner(agent=agent, reader=reader, proposals=proposals).launch(
        request(agent="A-03", target={"meterId": "MTR-0005"}, data_time=later, correlation="c-2"))
    assert agent.calls == []
    monday = DATA_TIME + timedelta(days=6)
    make_runner(agent=agent, reader=reader, proposals=proposals).launch(
        request(agent="A-03", target={"meterId": "MTR-0005"}, data_time=monday, correlation="c-3"))
    assert agent.calls[0]["message"]["allowedProposalTypes"] == ["DISCONNECT"]


# ---- review findings (2026-11-05) -----------------------------------------------------------------------------------

def test_rate_limited_launch_can_be_sent_again_later(make_runner, settings):
    agent = StubAgent(theft_reply)
    clock = {"now": datetime(2026, 11, 5, 12, 0, tzinfo=timezone.utc)}
    runner = make_runner(agent=agent, reader=theft_reader(), settings_=with_agent(settings, "A-02", max_launches_per_hour=1),
                         clock=lambda: clock["now"])
    assert runner.launch(request(target={"meterId": "MTR-0001"}, correlation="a")).http_status == 200
    assert runner.launch(request(target={"meterId": "MTR-0001"}, correlation="b")).http_status == 429
    clock["now"] += timedelta(hours=1)
    again = runner.launch(request(target={"meterId": "MTR-0001"}, correlation="b"))
    assert again.status == "done"


def test_failed_correlation_is_reclaimed_once_only():
    store = MemoryRunStore()
    quotas = Quotas(store)
    now = datetime(2026, 11, 5, 12, 0, tzinfo=timezone.utc)
    assert quotas.claim_correlation("x", "L-1", now) is None
    quotas.finish_correlation("x", "L-1", "failed", now)
    prior = store.get("correlation", "x")
    assert quotas.claim_correlation("x", "L-2", now) is None  # the first retry takes it
    assert store.replace_if("correlation", "x", {"status": "running"}, prior["_etag"]) is False  # a racing retry loses
    assert quotas.claim_correlation("x", "L-3", now) == "L-2"


def test_one_open_proposal_per_target_and_type(make_runner):
    reader = prepaid_reader(prepaid_row(6, balance=-50.0, days_left=0.0))
    same = lambda a, m, attempt: {"proposals": [prepaid_draft("DISCONNECT_NOTICE", 6, -50.0)] * 3}  # noqa: E731
    proposals = MemoryProposalStore()
    result = make_runner(agent=StubAgent(same), reader=reader, proposals=proposals).launch(
        request(agent="A-03", target={"meterId": "MTR-0006"}))
    assert result.counts["registered"] == 1 and result.counts["skippedDuplicates"] == 2
    # another launch for the same customer later the same day: the notice is still pending review
    runner = make_runner(agent=StubAgent(same), reader=reader, proposals=proposals,
                         clock=lambda: datetime(2026, 11, 5, 13, 0, tzinfo=timezone.utc))
    runner.launch(request(agent="A-03", target={"meterId": "MTR-0006"}, correlation="c-2"))
    assert len(proposals.ledger) == 1


def test_open_slot_is_free_again_after_the_proposal_closes():
    store, now = MemoryRunStore(), datetime(2026, 11, 5, 12, 0, tzinfo=timezone.utc)
    quotas, open_ids = Quotas(store), {"PRP-1"}
    assert quotas.claim_open("CUS-000001|LOW_CREDIT_NOTICE", "PRP-1", lambda pid: pid in open_ids, now)
    later = now + timedelta(hours=1)
    assert not quotas.claim_open("CUS-000001|LOW_CREDIT_NOTICE", "PRP-2", lambda pid: pid in open_ids, later)
    open_ids.clear()  # PRP-1 was approved and executed
    assert quotas.claim_open("CUS-000001|LOW_CREDIT_NOTICE", "PRP-3", lambda pid: pid in open_ids, later)


@pytest.mark.parametrize("changes, reason", [({"vulnerableFlag": None}, "R-03: protection status unknown"),
                                             ({"timeZone": None}, "R-02: customer time zone unknown")])
def test_unknown_protection_or_time_zone_blocks_disconnecting(make_runner, changes, reason):
    reader = prepaid_reader(prepaid_row(7, balance=-50.0, days_left=0.0) | changes)
    agent = StubAgent(lambda a, m, attempt: {"proposals": [draft("DISCONNECT_NOTICE", {"customerId": cus(7), "meterId": "MTR-0007"})]})
    proposals = MemoryProposalStore()
    make_runner(agent=agent, reader=reader, proposals=proposals).launch(request(agent="A-03", target={"meterId": "MTR-0007"}))
    assert all(p["status"] == "rejected_by_guardrail" for p in proposals.ledger.values())
    assert not agent.calls or reason in json.dumps(agent.calls[0]["message"]["facts"]["excludedByRules"])


def test_area_target_of_a03_means_its_meters(make_runner):
    reader = prepaid_reader(prepaid_row(1, balance=10.0, days_left=1.0), prepaid_row(15, balance=10.0, days_left=1.0))
    agent = StubAgent()
    result = make_runner(agent=agent, reader=reader).launch(request(agent="A-03", target={"assetId": "TR-01"}))
    assert result.counts["candidates"] == 1 and agent.calls[0]["message"]["target"]["meterId"] == "MTR-0001"


def test_daily_endpoint_rejects_bad_bodies(make_runner):
    runner = make_runner()
    assert handle_daily(b"[]", runner)[0] == 400
    assert handle_daily(b'{"dataTime":"2026-11-03T06:00:00Z"}', runner)[0] == 400
    assert handle_daily(b'{"dataTime":"2026-11-03T06:00:00Z","correlationId":"x","agents":[{}]}', runner)[0] == 400
