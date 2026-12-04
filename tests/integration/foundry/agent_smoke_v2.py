"""Smoke test of Foundry Agent Service with the new agents (Prompt agents, Responses API) on the standard setup
(T-10, design doc D-Q03; user decision 2026-11-04 to build the demo agents on the new agents).

Checks, with synthetic prompts only:
  required  - a Prompt agent answers through the Responses API for each model deployment (gpt-54-mini, gpt-54),
  required  - the conversation keeps its items (stored by the project capability host in the BYO Cosmos DB),
  info      - server-side agent traces reach Application Insights (local auth stays disabled there, D-39).
Every agent version and conversation the test creates is deleted at the end.

The Foundry account has no public access: run it only while the account temporarily allows this PC's public IP
(AMA17_FOUNDRY_TEST_IPS at deployment) and with the corporate VPN disconnected. The operator needs Foundry User.

Usage:  python tests/integration/foundry/agent_smoke_v2.py [--plan] [--env dev]
"""

from __future__ import annotations

import argparse
import json
import sys
import time
import urllib.request
from datetime import datetime, timedelta, timezone
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
MODELS = ["gpt-54-mini", "gpt-54"]


def load_outputs(env: str) -> dict:
    return json.loads((REPO / ".azure" / env / "outputs.json").read_text(encoding="utf-8-sig"))


def http_json(url: str, token: str, body: dict | None = None) -> dict:
    data = json.dumps(body).encode("utf-8") if body is not None else None
    request = urllib.request.Request(url, data=data, method="POST" if data else "GET")
    request.add_header("Authorization", f"Bearer {token}")
    if data:
        request.add_header("Content-Type", "application/json")
    with urllib.request.urlopen(request, timeout=120) as response:
        return json.loads(response.read().decode("utf-8-sig"))


def query_traces(credential, workspace_resource_id: str, since: datetime) -> list:
    arm = credential.get_token("https://management.azure.com/.default").token
    workspace = http_json(f"https://management.azure.com{workspace_resource_id}?api-version=2023-09-01", arm)
    customer_id = workspace["properties"]["customerId"]
    la = credential.get_token("https://api.loganalytics.io/.default").token
    query = (
        "union isfuzzy=true AppDependencies, AppRequests, AppTraces "
        f"| where TimeGenerated > datetime({since.strftime('%Y-%m-%dT%H:%M:%SZ')}) "
        "| summarize n=count() by Type, AppRoleName"
    )
    result = http_json(f"https://api.loganalytics.io/v1/workspaces/{customer_id}/query", la, {"query": query, "timespan": "PT2H"})
    return result["tables"][0]["rows"]


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--plan", action="store_true")
    parser.add_argument("--env", default="dev")
    args = parser.parse_args()
    outputs = load_outputs(args.env)
    endpoint = outputs["rxFoundryProjectEndpoint"]

    if args.plan:
        print(f"Project endpoint: {endpoint}")
        print(f"CREATE Prompt agent versions for {', '.join(MODELS)}; conversations; ONE response each; DELETE all")
        print("READ   Application Insights for server-side agent traces")
        return 0

    from azure.ai.projects import AIProjectClient
    from azure.ai.projects.models import PromptAgentDefinition
    from azure.identity import AzureCliCredential

    results: list[tuple[str, bool, str, bool]] = []

    def record(name: str, ok: bool, detail: str, info: bool = False) -> None:
        results.append((name, ok, detail, info))
        print(f"{'OK' if ok else ('INFO' if info else 'NG')}  {name}  {detail}")

    started = datetime.now(timezone.utc)
    credential = AzureCliCredential()
    created_agents: list[tuple[str, str]] = []
    created_conversations: list[str] = []
    with AIProjectClient(credential=credential, endpoint=endpoint) as project, project.get_openai_client() as openai:
        try:
            for model in MODELS:
                agent = project.agents.create_version(
                    agent_name=f"ama17-smoke-{model}",
                    definition=PromptAgentDefinition(model=model, instructions="Reply with one short English sentence."),
                )
                created_agents.append((agent.name, agent.version))
                conversation = openai.conversations.create()
                created_conversations.append(conversation.id)
                watch = time.monotonic()
                response = openai.responses.create(
                    conversation=conversation.id,
                    input="Say hello to the AMA-17 demo.",
                    extra_body={"agent_reference": {"name": agent.name, "type": "agent_reference"}},
                )
                elapsed = time.monotonic() - watch
                text = response.output_text or ""
                record(f"Prompt agent answers ({model})", response.status == "completed" and bool(text),
                       f"status={response.status} ({elapsed:.1f} s) {text}")
                items = list(openai.conversations.items.list(conversation.id))
                record(f"Conversation keeps its items ({model})", len(items) >= 2, f"items={len(items)}")
        finally:
            for name, version in created_agents:
                try:
                    project.agents.delete_version(agent_name=name, agent_version=version)
                except Exception as error:  # noqa: BLE001 - cleanup must continue
                    print(f"cleanup agent {name}: {error}")
            for conversation_id in created_conversations:
                try:
                    openai.conversations.delete(conversation_id)
                except Exception as error:  # noqa: BLE001
                    print(f"cleanup conversation {conversation_id}: {error}")
            print("Deleted the test agents and conversations")

    rows: list = []
    for _ in range(6):
        time.sleep(30)
        rows = query_traces(credential, outputs["rxLogAnalyticsId"], started - timedelta(minutes=1))
        if rows:
            break
    record("Server-side agent traces reached Application Insights", bool(rows),
           ", ".join(":".join(str(c) for c in r) for r in rows), info=True)

    failed = [r for r in results if not r[1] and not r[3]]
    print(f"{len(results) - len(failed)} passed, {len(failed)} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
