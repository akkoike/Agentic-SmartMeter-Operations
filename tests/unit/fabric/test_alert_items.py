"""Activator act_ama17 and pipelines pl_trigger_agent / pl_daily (T-20): the definitions wire the alert queries to the
runner the way 04 D-33 and D-66 (f) require. Pure JSON checks; no Fabric."""

import json
import re
from pathlib import Path

import pytest

from act_ama17.definition import PARAMETERS, RULES, build

REPO = Path(__file__).resolve().parents[3]
SCHEMA = (REPO / "src" / "fabric" / "kqldb_ama17" / "DatabaseSchema.kql").read_text(encoding="utf-8")
TRIGGER = json.loads((REPO / "src" / "fabric" / "pl_trigger_agent" / "pipeline-content.json").read_text(encoding="utf-8"))
DAILY = json.loads((REPO / "src" / "fabric" / "pl_daily" / "pipeline-content.json").read_text(encoding="utf-8"))
RUN_AGENT_SCRIPT = (REPO / "infra" / "scripts" / "postdeploy" / "3e-fabric-run-agent.ps1").read_text(encoding="utf-8")
WS, PL, DB = "11111111-1111-1111-1111-111111111111", "22222222-2222-2222-2222-222222222222", "33333333-3333-3333-3333-333333333333"
ALERT_FIELDS = {"rule", "agent", "trigger", "route", "alertKey", "target", "dataTime", "meters"}


@pytest.fixture(scope="module")
def entities():
    return build(WS, PL, DB)


def by_type(entities, kind):
    return [e for e in entities if e["type"] == kind]


def instance(entity):
    return json.loads(entity["payload"]["definition"]["instance"])


def notebook_parameters() -> set[str]:
    cell = re.search(r"\$parametersCell = @'\r?\n(.*?)\r?\n'@", RUN_AGENT_SCRIPT, re.S).group(1)
    return {line.split("=")[0].strip() for line in cell.splitlines() if "=" in line}


def test_every_reference_resolves(entities):
    ids = [e["uniqueIdentifier"] for e in entities]
    assert len(ids) == len(set(ids))
    container = by_type(entities, "container-v1")[0]["uniqueIdentifier"]
    assert all(e["payload"]["parentContainer"]["targetUniqueIdentifier"] == container for e in entities if e["type"] != "container-v1")
    sources = {e["uniqueIdentifier"] for e in by_type(entities, "kqlSource-v1")}
    views = by_type(entities, "timeSeriesView-v1")
    events = {e["uniqueIdentifier"]: e for e in views if e["payload"]["definition"]["type"] == "Event"}
    rules = [e for e in views if e["payload"]["definition"]["type"] == "Rule"]
    assert len(sources) == len(events) == len(rules) == 4
    for event in events.values():
        assert instance(event)["steps"][0]["rows"][0]["arguments"][0]["value"] in sources
    action = by_type(entities, "fabricItemAction-v1")[0]
    assert action["payload"]["fabricItem"] == {"itemId": PL, "workspaceId": WS, "itemType": "Pipeline"}
    for rule in rules:
        steps = {s["name"]: s for s in instance(rule)["steps"]}
        assert steps["FieldsDefaultsStep"]["rows"][0]["arguments"][0]["arguments"][0]["value"] in events
        assert steps["EventDetectStep"]["rows"][0]["kind"] == "OnEveryValue"
        binding = {a["name"]: a for a in steps["ActStep"]["rows"][0]["arguments"]}
        assert binding["fabricJobConnectionDocumentId"]["value"] == action["uniqueIdentifier"]
        assert (binding["itemId"]["value"], binding["workspaceId"]["value"]) == (PL, WS)
        assert rule["payload"]["definition"]["settings"]["shouldRun"] is True


def test_rules_pass_every_pipeline_parameter_from_an_alert_field(entities):
    rule = next(e for e in by_type(entities, "timeSeriesView-v1") if e["payload"]["definition"]["type"] == "Rule")
    binding = {a["name"]: a for a in next(s for s in instance(rule)["steps"] if s["name"] == "ActStep")["rows"][0]["arguments"]}
    passed = {p["arguments"][0]["value"]: p["arguments"][1]["values"][0]["arguments"][0]["value"] for p in binding["parameters"]["values"]}
    assert set(passed) == set(TRIGGER["properties"]["parameters"])
    assert set(passed.values()) <= ALERT_FIELDS
    assert passed["correlation_id"] == "alertKey"  # one alert, one launch (the runner runs a correlationId once)


def test_alert_functions_return_the_fields_the_rules_use():
    for name in ("AlertOutageOn", "AlertTamperOn", "AlertLowCreditOn", "AlertConsumptionDropOn"):
        body = SCHEMA[SCHEMA.index(f") {name}("):]
        body = body[:body.index("\n}\n")]
        projected = set(re.findall(r"(\w+) = ", body[body.rindex("| project rule"):]))
        assert projected == ALERT_FIELDS, name


def test_each_source_queries_one_window_equal_to_its_interval():
    functions = set(re.findall(r"^\.create-or-alter function .*?\) (\w+)\(", SCHEMA, re.M))
    for rule, _, query, seconds in RULES:
        m = re.fullmatch(r"let e = AlertWindowEnd\((\d+)m\); (\w+)\(e - (\d+)m, e\)", query)
        assert m and m.group(1) == m.group(3) and int(m.group(1)) * 60 == seconds, rule
        assert m.group(2) in functions and "AlertWindowEnd" in functions


def test_invocations_stay_within_10_per_minute():
    """Rows per window are capped in KQL (maxRows; AQ-03 one row); the Activator limit is 50 per user per minute."""
    caps = {name: int(n) for name, n in re.findall(r"\) (Alert\w+On)\(.*?maxRows: int = (\d+)", SCHEMA)}
    caps["AlertLowCreditOn"] = 1
    per_minute = sum(caps[f"{query.split('; ')[1].split('(')[0]}On"] / (seconds / 60) for _, _, query, seconds in RULES)
    assert per_minute <= 10


def test_definition_is_stable_between_builds():
    assert json.dumps(build(WS, PL, DB)) == json.dumps(build(WS, PL, DB))
    stopped = build(WS, PL, DB, run=False)
    assert all(e["payload"]["definition"]["settings"]["shouldRun"] is False for e in stopped
               if e["type"] == "timeSeriesView-v1" and e["payload"]["definition"]["type"] == "Rule")
    assert all(e["payload"]["runSettings"]["isStopped"] is True for e in by_type(stopped, "kqlSource-v1"))


def test_kql_sources_take_the_shape_the_portal_writes(entities):
    """The documented eventhouseItem.targetUniqueIdentifier is rejected by the API; the portal writes the database item."""
    for source in by_type(entities, "kqlSource-v1"):
        payload = source["payload"]
        assert payload["eventhouseItem"] == {"itemId": DB, "workspaceId": WS, "itemType": "KustoDatabase"}
        assert payload["runSettings"]["isStopped"] is False and payload["queryParameters"] == []
    for view in by_type(entities, "timeSeriesView-v1"):
        assert instance(view)["templateVersion"] == "1.3.1"


def test_trigger_pipeline_passes_its_parameters_to_nb_run_agent():
    activity = TRIGGER["properties"]["activities"][0]
    assert activity["type"] == "TridentNotebook" and activity["typeProperties"]["notebookId"] == "{{NB_RUN_AGENT_ID}}"
    passed = activity["typeProperties"]["parameters"]
    assert set(passed) == set(TRIGGER["properties"]["parameters"])
    assert set(passed) <= notebook_parameters()
    assert all(v["value"]["value"] == f"@pipeline().parameters.{k}" for k, v in passed.items())


def test_daily_pipeline_runs_silver_gold_then_the_daily_launches():
    activities = {a["name"]: a for a in DAILY["properties"]["activities"]}
    assert activities["silver"]["typeProperties"]["notebookId"] == "{{NB_SILVER_ID}}"
    assert activities["gold"]["dependsOn"] == [{"activity": "silver", "dependencyConditions": ["Succeeded"]}]
    run = activities["run_agents"]
    assert run["dependsOn"] == [{"activity": "gold", "dependencyConditions": ["Succeeded"]}]
    assert run["typeProperties"]["parameters"]["route"]["value"] == "daily"
    assert set(run["typeProperties"]["parameters"]) <= notebook_parameters()
    # A-05 is back in the daily run (T-70: the mock sets lastNoticeAt from the data time; out since T-37).
    assert DAILY["properties"]["parameters"]["agents"]["defaultValue"] == "A-01,A-02,A-03,A-05"
    tokens = set(re.findall(r"\{\{(\w+)\}\}", json.dumps(DAILY) + json.dumps(TRIGGER)))
    assert tokens == {"WORKSPACE_ID", "NB_SILVER_ID", "NB_GOLD_ID", "NB_RUN_AGENT_ID"}
    # Fabric: "Session tag can only contain letters, numbers, and underscores" (2026-11-06)
    for activity in DAILY["properties"]["activities"] + TRIGGER["properties"]["activities"]:
        assert re.fullmatch(r"[A-Za-z0-9_]+", activity["typeProperties"]["sessionTag"])
