"""Unit tests of the A-01 and A-02 definitions (T-24; FR-09, FR-10; 04 D-29, D-67 (a)(c))."""

import sys
from dataclasses import replace
from datetime import date, datetime, timedelta, timezone

import pytest
from conftest import REPO, StubAgent, balance_row, draft, make_catalog, theft_row
from test_runner import request

from ama17_agentrun.agents import definition, load_prompt
from ama17_agentrun.memory import MemoryGoldReader, MemoryLakehouse, MemoryProposalStore
from ama17_agentrun.prefilter import theft_signs
from ama17_agentrun.rules import load_policy
from ama17_agentrun.tools import Tools


# ---- A-02 candidate condition (D-29; peerRatio only when a person starts the run, D-67 (c)) ----------------------

@pytest.mark.parametrize("row, daily, manual", [
    (dict(tamper=1, ratio=1.0, peer=1.0, zone=0.30), True, True),  # tamper + area loss
    (dict(tamper=0, ratio=0.3, peer=1.0, zone=0.30), True, True),  # consumption drop + area loss
    (dict(tamper=1, ratio=0.3, peer=1.0, zone=0.05), True, True),  # two meter-level signs
    (dict(tamper=0, ratio=1.0, peer=1.0, zone=0.30), False, False),  # area loss only
    (dict(tamper=1, ratio=1.0, peer=1.0, zone=0.05), False, False),  # one sign only
    (dict(tamper=0, ratio=1.0, peer=0.5, zone=0.30), False, True),  # low peer ratio + area loss: S7 only
    (dict(tamper=0, ratio=1.0, peer=0.5, zone=0.05), False, False),  # low peer ratio alone: never
    (dict(tamper=0, ratio=1.0, peer=0.75, zone=0.30), False, False),  # peer ratio above the threshold 0.7
])
def test_theft_candidate_condition(settings, row, daily, manual):
    r = theft_row(1, **row)

    def candidate(is_manual: bool) -> bool:
        signs = theft_signs(r, settings, is_manual)
        return len(signs) >= 2 and bool(set(signs) - {"areaLoss"})

    assert candidate(False) == daily and candidate(True) == manual


def test_peer_ratio_alone_never_starts_a_daily_or_alert_run(make_runner):
    reader = MemoryGoldReader(make_catalog(), theft_features=[theft_row(n, peer=0.5, zone=0.3) for n in range(1, 6)])
    agent = StubAgent()
    runner = make_runner(agent=agent, reader=reader)
    assert runner.launch(request(trigger="daily", correlation="d")).counts["candidates"] == 0
    assert runner.launch(request(trigger="alert", target={"meterId": "MTR-0001"}, correlation="a")).counts["candidates"] == 0
    manual = runner.launch(request(trigger="manual", target={"assetId": "TR-01"}, correlation="m"))
    assert manual.counts["candidates"] == 5 and agent.calls[0]["message"]["facts"]["signs"] == ["lowPeerRatio", "areaLoss"]


# ---- A-01 numbers are the computed ones (FR-09) ---------------------------------------------------------------------

def a01_reader():
    return MemoryGoldReader(make_catalog(), energy_balance=[balance_row("TR-02", 0.3213, 2.4, True)])


def a01_draft(loss_value=0.3213, text="Loss rose to 32.1% (baseline 29.7%, up 2.4 points)."):
    return {"proposals": [draft("LOSS_INVESTIGATION", {"assetId": "TR-02"}, value=loss_value,
                                summary={"en": text}, rationale={"en": "Two meters show a falling consumption."})]}


@pytest.mark.parametrize("loss_value, text, ok, reason", [
    (0.3213, "Loss rose to 32.1% (baseline 29.7%, up 2.4 points).", True, ""),
    (0.32, "Loss rose to 32.1%.", False, "computed lossRate"),  # the evidence rounds the computed value
    (0.3213, "Loss rose to 33.0%.", False, "not a computed loss rate"),
    (0.3213, "Loss rose by 3.1 points.", False, "not the computed deterioration"),
])
def test_a01_loss_rate_must_match_the_calculation(make_runner, loss_value, text, ok, reason):
    proposals = MemoryProposalStore()
    agent = StubAgent(lambda a, m, attempt: a01_draft(loss_value, text))
    make_runner(agent=agent, reader=a01_reader(), proposals=proposals).launch(request(agent="A-01", trigger="daily"))
    (proposal,) = proposals.ledger.values()
    num = next(c for c in proposal["guardrailsApplied"] if c["id"] == "NUM")
    assert (proposal["status"] == "pending_review") == ok and (num["result"] == "pass") == ok and reason in num["detail"]
    assert agent.calls[0]["message"]["facts"]["lossRate"] == 0.3213  # the agent gets the computed value


def test_a02_needs_the_meter_theft_features_as_evidence(make_runner):
    reader = MemoryGoldReader(make_catalog(), theft_features=[theft_row(1, tamper=2, ratio=0.3, score=0.62)])
    proposals = MemoryProposalStore()
    agent = StubAgent(lambda a, m, attempt: {"proposals": [draft("THEFT_CASE_CANDIDATE", {"meterId": "MTR-0001"}, value=0.5)]})
    make_runner(agent=agent, reader=reader, proposals=proposals).launch(request(target={"meterId": "MTR-0001"}))
    (proposal,) = proposals.ledger.values()
    assert proposal["status"] == "rejected_by_guardrail"
    assert "computed score 0.62" in next(c for c in proposal["guardrailsApplied"] if c["id"] == "NUM")["detail"]


# ---- S1: no A-01 proposal in the normal state (FR-09; 03 R-26) -------------------------------------------------------

def generator_balance(days: int = 30) -> list[dict]:
    """gold_energy_balance of the transformers computed from the generator's normal state (the rules of T-19:
    loss = 1 - metered / supplied per UTC day, baseline = mean of the previous 28 days with at least 7, deteriorated
    when the loss rises 2 points or more above it)."""
    sys.path.insert(0, str(REPO / "src" / "data"))
    from ama17_data import GeneratorConfig, generate

    dataset = generate(replace(GeneratorConfig(), days=days, feeders=1, transformers_per_feeder=2, meters_per_transformer=50))
    of = {m.meter_id: m.transformer_id for m in dataset.topology.meters}
    supplied: dict[tuple[str, date], float] = {}
    metered: dict[tuple[str, date], float] = {}
    for batch in dataset.iter_intervals():
        day = batch.interval_start.date()
        for r in batch.feeder_readings:
            if r["assetType"] == "TRANSFORMER":
                supplied[(r["assetId"], day)] = supplied.get((r["assetId"], day), 0.0) + r["suppliedKWh"]
        for r in batch.readings:
            key = (of[r["meterId"]], day)
            metered[key] = metered.get(key, 0.0) + (r["importKWh"] or 0.0)
    rows = []
    for asset in sorted({k[0] for k in supplied}):
        history: list[float] = []
        for day in sorted(d for a, d in supplied if a == asset):
            loss = 1 - metered.get((asset, day), 0.0) / supplied[(asset, day)]
            window = history[-28:]
            base = sum(window) / len(window) if len(window) >= 7 else None
            points = (loss - base) * 100 if base is not None else None
            rows.append(balance_row(asset, loss, points or 0.0, points is not None and points >= 2.0)
                        | {"date": day, "baselineLossRate": base, "deteriorationPoints": points})
            history.append(loss)
    return rows


def test_s1_makes_no_a01_proposal(make_runner):
    rows = generator_balance()
    assert {r["assetId"] for r in rows} == {"TR-01", "TR-02"} and max(r["lossRate"] for r in rows) > 0.2  # high, stable loss
    agent = StubAgent()
    runner = make_runner(agent=agent, reader=MemoryGoldReader(make_catalog(), energy_balance=rows))
    days = sorted({r["date"] for r in rows})
    for day in days:
        result = runner.launch(request(agent="A-01", trigger="daily", correlation=f"s1-{day}",
                                       data_time=datetime.combine(day + timedelta(days=1), datetime.min.time(), timezone.utc)))
        assert result.counts["candidates"] == 0 and result.record["deteriorated"] == []
    assert agent.calls == []
    assert result.record["thresholdExceeded"] == ["TR-02"]  # the hotspot is over 10%: recorded only (L4)


# ---- definitions ----------------------------------------------------------------------------------------------------

@pytest.mark.parametrize("agent_id, tools", [
    ("A-01", {"get_energy_balance", "get_meter_series", "get_theft_features"}),
    ("A-02", {"get_meter_events", "get_meter_series", "get_theft_features", "get_energy_balance", "get_area_candidates"}),
])
def test_definition_has_the_prompt_tools_and_schema(settings, agent_id, tools):
    agent = settings.agent(agent_id)
    data = MemoryLakehouse(make_catalog())
    d = definition(agent, Tools(data, data, load_policy()), "https://func-ama17-agentrun-dev-ins-002.azurewebsites.net/api")
    assert d["model"] == "gpt-54-mini" and d["temperature"] == 0.2 and d["promptVersion"] == load_prompt(agent).version
    assert {op["get"]["operationId"] for op in d["openapi"]["paths"].values()} == tools
    assert "proposals" in d["outputSchema"]["properties"] and "untrustedCustomerText" in d["instructions"]
    assert "R-06" in d["instructions"] if agent_id == "A-02" else "Never recompute" in d["instructions"]


def test_proposal_records_the_prompt_version(make_runner):
    proposals = MemoryProposalStore()
    make_runner(agent=StubAgent(lambda a, m, attempt: a01_draft()), reader=a01_reader(), proposals=proposals).launch(
        request(agent="A-01", trigger="daily"))
    (proposal,) = proposals.ledger.values()
    assert proposal["model"]["promptVersion"] == "2026-11-09.1" and proposal["model"]["settingsVersion"] == "2026-11-10.1"


# ---- Foundry tool-call items (T-30: openapi_call items name the call "<OpenAPI tool>_<operationId>") -------------

def test_foundry_openapi_calls_are_parsed_to_tool_names(settings):
    from types import SimpleNamespace as NS

    from ama17_agentrun.azure_clients import FoundryAgents

    items = [NS(type="openapi_call", name="ama17_tools_get_meter_events", arguments='{"meterId": "MTR-0151", "from": "2026-10-29T00:00:00Z"}'),
             NS(type="openapi_call_output", name="ama17_tools_get_meter_events", output="{}"),
             NS(type="openapi_call", name="ama17_tools_get_meter_series", arguments="not json"),
             NS(type="message")]
    response = NS(output=items, output_text='{"proposals": []}', id="resp_1", model="gpt-54-mini",
                  usage=NS(input_tokens=10, output_tokens=5), model_extra={"agent_reference": {"version": "2"}})
    responses = NS(create=lambda **kw: requests.append(kw) or response)
    requests = []
    client = NS(conversations=NS(create=lambda: NS(id="conv_1")), responses=responses)
    agents = FoundryAgents.__new__(FoundryAgents)
    agents.openai = NS(with_options=lambda **kw: client)
    agents.breaker = None
    result = agents.invoke(settings.agent("A-02"), "{}")
    assert [(c.name, c.arguments) for c in result.tool_calls] == [
        ("get_meter_events", {"meterId": "MTR-0151", "from": "2026-10-29T00:00:00Z"}),
        ("get_meter_series", {"raw": "not json"})]
    assert result.agent_version == "2" and result.conversation_id == "conv_1"
    # the rate limit counts max_output_tokens when the request arrives: the request carries the agent's G-06 limit
    assert requests[0]["max_output_tokens"] == settings.agent("A-02").max_output_tokens == 2000


@pytest.mark.parametrize("agent_id", ["A-01", "A-02", "A-03", "A-04", "A-05"])
def test_instructions_ask_for_plain_language_for_the_officer(settings, agent_id):
    """User's request (2026-11-09): the texts the officer reads have no internal names, rule or check IDs."""
    text = load_prompt(settings.agent(agent_id)).text
    assert "## Plain language" in text and "general business reader" in text and "rule or check IDs" in text
