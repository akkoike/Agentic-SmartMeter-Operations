"""Unit tests of the Foundry registration script for A-01..A-05 (T-30, T-37; infra/scripts/postdeploy/foundry_agents.py,
3d-foundry-agents.ps1). Offline: only the local definitions are built; Foundry is not called."""

import importlib.util
import json
import re

import pytest
from conftest import REPO

from ama17_agentrun.config import load_settings

SCRIPT = REPO / "infra" / "scripts" / "postdeploy" / "foundry_agents.py"
WRAPPER = REPO / "infra" / "scripts" / "postdeploy" / "3d-foundry-agents.ps1"
OUTPUTS = {"rxFuncAgentrunName": "func-test"}


@pytest.fixture(scope="module")
def script():
    spec = importlib.util.spec_from_file_location("foundry_agents", SCRIPT)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def test_every_configured_agent_is_registered_by_default(script):
    configured = sorted(load_settings().agents)
    assert script.AGENTS == configured == ["A-01", "A-02", "A-03", "A-04", "A-05"]
    text = WRAPPER.read_text(encoding="utf-8")
    validate = re.search(r"\[ValidateSet\(([^)]*)\)\]\[string\[\]\]\$Agents = @\(([^)]*)\)", text)
    assert validate, "3d-foundry-agents.ps1: -Agents parameter not found"
    listed = [re.findall(r"'(A-\d\d)'", group) for group in validate.groups()]
    assert listed == [configured, configured]  # the allowed values and the default are all five agents


def test_a04_and_a05_definitions_have_only_their_read_only_tools(script):
    wanted = script.wanted(["A-04", "A-05"], OUTPUTS)
    settings = load_settings()
    for agent_id, d in wanted.items():
        agent = settings.agent(agent_id)
        operations = sorted(v["get"]["operationId"] for v in d["openapi"]["paths"].values())
        assert operations == sorted(agent.tools)
        assert d["name"] == agent.foundry_agent
        assert d["openapi"]["servers"][0]["url"] == "https://func-test.azurewebsites.net/api"
        assert d["instructions"] and d["promptVersion"]
    assert sorted(wanted["A-04"]["openapi"]["paths"]) != sorted(wanted["A-05"]["openapi"]["paths"])


def test_output_schema_carries_the_installment_choice_only(script):
    schema = script.wanted(["A-05"], OUTPUTS)["A-05"]["outputSchema"]
    text = json.dumps(schema)
    assert "installmentPlan" in text and "installments" in text
    for amount in ("installmentAmount", "finalInstallmentAmount", "amounts"):  # amounts are computed by the runner
        assert f'"{amount}"' not in text


def test_fingerprint_is_stable_and_changes_with_the_definition(script):
    first = {k: v["fingerprint"] for k, v in script.wanted(script.AGENTS, OUTPUTS).items()}
    again = {k: v["fingerprint"] for k, v in script.wanted(script.AGENTS, OUTPUTS).items()}
    assert first == again
    assert len(set(first.values())) == 5
    other = script.wanted(["A-04"], {"rxFuncAgentrunName": "func-other"})["A-04"]["fingerprint"]
    assert other != first["A-04"]  # another runner URL is another definition -> a new version


def test_unknown_agent_is_refused(script, monkeypatch, capsys):
    monkeypatch.setattr("sys.argv", ["foundry_agents.py", "plan", "--agents", "A-06"])
    with pytest.raises(SystemExit):
        script.main()
    assert "invalid choice" in capsys.readouterr().err
