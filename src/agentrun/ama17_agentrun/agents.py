"""Agent definitions (design doc 7.5.4; T-24, T-25, T-36): the instructions in agents/<id>.md (versioned with a
front-matter `promptVersion`), the model and temperature, the read-only tools the agent may call (a subset of the OpenAPI
definition of tools.py) and the output schema. T-30 registers them as Foundry Prompt agents."""

import re
from dataclasses import dataclass
from pathlib import Path

from .config import AgentSettings
from .contracts import agent_output_schema
from .tools import Tools, openapi

ROOT = Path(__file__).resolve().parents[1]
# Name of the OpenAPI tool registered with each agent. Foundry reports each call as "<this>_<operationId>".
OPENAPI_TOOL = "ama17_tools"


def tool_name(reported: str) -> str:
    """The tools.py name of a call reported by Foundry (openapi_call items prefix it with the OpenAPI tool name)."""
    return reported.removeprefix(OPENAPI_TOOL + "_")


@dataclass(frozen=True)
class Prompt:
    agent_id: str
    version: str
    text: str


def load_prompt(agent: AgentSettings) -> Prompt:
    raw = (ROOT / agent.prompt).read_text(encoding="utf-8")
    match = re.match(r"^---\n(.*?)\n---\n(.*)$", raw.replace("\r\n", "\n"), re.S)
    if not match:
        raise ValueError(f"{agent.prompt}: front matter missing")
    meta = dict(line.split(": ", 1) for line in match.group(1).splitlines() if ": " in line)
    if meta.get("agent") != agent.agent_id or not meta.get("promptVersion"):
        raise ValueError(f"{agent.prompt}: agent or promptVersion does not match")
    return Prompt(agent.agent_id, meta["promptVersion"], match.group(2).strip())


def definition(agent: AgentSettings, tools: Tools, tools_base_url: str) -> dict:
    """What T-30 registers: model, instructions, temperature, one OpenAPI tool with only this agent's operations, and
    the JSON schema of the output (structured output)."""
    unknown = set(agent.tools) - set(tools.registry)
    if unknown:
        raise ValueError(f"{agent.agent_id}: unknown tools {sorted(unknown)}")
    prompt = load_prompt(agent)
    spec = openapi(tools_base_url, tools)
    spec["paths"] = {p: v for p, v in spec["paths"].items() if v["get"]["operationId"] in agent.tools}
    return {"name": agent.foundry_agent, "model": agent.model, "temperature": agent.temperature,
            "instructions": prompt.text, "promptVersion": prompt.version, "openapi": spec,
            "outputSchema": agent_output_schema(), "metadata": {"agentId": agent.agent_id, "promptVersion": prompt.version}}
