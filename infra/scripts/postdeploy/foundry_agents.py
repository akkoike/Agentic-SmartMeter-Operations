"""Register the AMA-17 agents A-01..A-05 in Foundry Agent Service (T-30, T-37; design doc 7.5.4; 04 D-49, D-54).

Each agent is a Prompt agent built from ama17_agentrun.agents.definition(): model, instructions (agents/<id>.md),
temperature, one OpenAPI tool with only that agent's read-only operations, authenticated with the project connection
ama17-tools (the runner's function key, T-29), and the JSON schema of the output. A new version is created only when
the prompt version, settings version, model, tools or schema changed (metadata.fingerprint).

The Foundry account has no public access: run only inside the D-54 window (AMA17_FOUNDRY_TEST_IPS) from the operator
PC with the corporate VPN disconnected.

  python foundry_agents.py plan|apply|verify [--agents A-01 ... A-05] [--env dev]
"""

import argparse
import hashlib
import json
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(REPO / "src" / "agentrun"))

from ama17_agentrun.agents import OPENAPI_TOOL, definition  # noqa: E402
from ama17_agentrun.config import load_settings  # noqa: E402
from ama17_agentrun.memory import MemoryLakehouse  # noqa: E402
from ama17_agentrun.ports import Catalog  # noqa: E402
from ama17_agentrun.rules import load_policy  # noqa: E402
from ama17_agentrun.tools import Tools  # noqa: E402

CONNECTION = "ama17-tools"
# Every agent of config/agents.json (T-30: A-01..A-03, T-37: A-04, A-05). 3d-foundry-agents.ps1 has the same list.
AGENTS = ["A-01", "A-02", "A-03", "A-04", "A-05"]


def wanted(agent_ids: list[str], outputs: dict) -> dict[str, dict]:
    settings = load_settings()
    data = MemoryLakehouse(Catalog())
    tools = Tools(data, data, load_policy())
    base = f"https://{outputs['rxFuncAgentrunName']}.azurewebsites.net/api"
    result = {}
    for agent_id in agent_ids:
        d = definition(settings.agent(agent_id), tools, base)
        d["settingsVersion"] = settings.version
        body = json.dumps({k: d[k] for k in ("model", "temperature", "instructions", "openapi", "outputSchema")}, sort_keys=True)
        d["fingerprint"] = hashlib.sha256(body.encode()).hexdigest()[:16]
        result[agent_id] = d
    return result


def build(d: dict, connection_id: str):
    from azure.ai.projects.models import (OpenApiFunctionDefinition, OpenApiProjectConnectionAuthDetails,
                                          OpenApiProjectConnectionSecurityScheme, OpenApiTool, PromptAgentDefinition,
                                          PromptAgentDefinitionTextOptions, TextResponseFormatJsonSchema)

    tool = OpenApiTool(openapi=OpenApiFunctionDefinition(
        name=OPENAPI_TOOL, description="Read-only data of the AMA-17 demo (Gold and Silver, IDs and periods only).",
        spec=d["openapi"],
        auth=OpenApiProjectConnectionAuthDetails(security_scheme=OpenApiProjectConnectionSecurityScheme(project_connection_id=connection_id))))
    # strict=False: the schema has optional fields, which strict structured output does not accept; the runner checks it.
    text = PromptAgentDefinitionTextOptions(format=TextResponseFormatJsonSchema(
        name="ama17_proposals", schema=d["outputSchema"], strict=False, description="Proposals of one run (contract C5)."))
    return PromptAgentDefinition(model=d["model"], instructions=d["instructions"], temperature=d["temperature"],
                                 tools=[tool], text=text)


def latest(project, name: str):
    try:
        versions = list(project.agents.list_versions(agent_name=name))
    except Exception:  # noqa: BLE001 - not found
        return None
    return max(versions, key=lambda v: int(v.version)) if versions else None


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("mode", choices=["plan", "apply", "verify"])
    parser.add_argument("--agents", nargs="+", choices=AGENTS, default=AGENTS)
    parser.add_argument("--env", default="dev")
    args = parser.parse_args()
    outputs = json.loads((REPO / ".azure" / args.env / "outputs.json").read_text(encoding="utf-8-sig"))
    targets = wanted(args.agents, outputs)

    from azure.ai.projects import AIProjectClient
    from azure.identity import AzureCliCredential

    failed = False
    with AIProjectClient(credential=AzureCliCredential(), endpoint=outputs["rxFoundryProjectEndpoint"]) as project:
        connection_id = project.connections.get(CONNECTION).id
        for agent_id, d in targets.items():
            current = latest(project, d["name"])
            meta = dict(getattr(current, "metadata", None) or {}) if current else {}
            same = meta.get("fingerprint") == d["fingerprint"]
            label = f"{agent_id} {d['name']} (prompt {d['promptVersion']}, settings {d['settingsVersion']}, {d['fingerprint']})"
            if args.mode == "plan":
                print(("NOCHANGE " if same else ("UPDATE   " if current else "CREATE   ")) + label +
                      (f" over version {current.version}" if current and not same else ""))
            elif args.mode == "apply":
                if same:
                    print(f"NOCHANGE {label} version {current.version}")
                    continue
                version = project.agents.create_version(
                    agent_name=d["name"], definition=build(d, connection_id),
                    metadata={"agentId": agent_id, "promptVersion": d["promptVersion"], "settingsVersion": d["settingsVersion"],
                              "fingerprint": d["fingerprint"]})
                print(f"CREATED  {label} version {version.version}")
            else:
                ok = bool(current) and same
                tools = getattr(current.definition, "tools", None) if current else None
                ok = ok and bool(tools)
                print(("OK  " if ok else "NG  ") + label + (f" version {current.version}" if current else " missing"))
                failed |= not ok
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
